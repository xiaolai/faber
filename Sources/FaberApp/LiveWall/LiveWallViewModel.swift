#if !FABER_APP_STORE
import AppKit
import FaberRuntime
import Foundation
import Observation
#if canImport(Virtualization)
import Virtualization
#endif

/// Thin visual control-room view model over `FaberRuntime` (`RouteManifest` + `LiveSessionManager`).
/// Strictly honors Decision #221: zero duplicated business logic, pure JSON contract projection,
/// and live zero-typing sync with CLI `faber live ...` runs via `~/.faber/live-wall-state.json`.
@Observable
@MainActor
final class LiveWallViewModel {
    // MARK: - Repository & Route Graph State

    var repoURL: URL?
    var manifest: RouteManifest
    var validationResult: RouteValidationResult
    var repoLoadError: String?
    var isShowingRepoImporter: Bool = false

    var selectedRouteId: String
    var selectedFlowId: String?
    var activeFlowStepIndex: Int = 0
    var isShowingFlowAfterState: Bool = false

    // MARK: - Surface Environment Controls

    var appearance: LiveTheme = .light
    var fixture: LiveWallFixtureOption = .populated
    var posture: LiveWallPostureOption = .phone
    var webBaseURL: String = ""
    var remoteHost: String = ""

    /// Platforms currently displayed side-by-side on the Live Wall Matrix.
    var selectedPlatforms: Set<LivePlatform> = [.web, .macos, .ios, .android]

    // MARK: - Runtime Capabilities, Active Sessions & Frame Captures

    var statusReport: LiveStatusReport?
    var isRefreshingStatus: Bool = false
    var statusError: String?
    var capturedFramePaths: [LivePlatform: String] = [:]
    var capturedFrameTimestamps: [LivePlatform: Date] = [:]
    var platformErrors: [LivePlatform: String] = [:]
    var activeSessions: [LivePlatform: LiveSession] = [:]
    var attachedVMMetadata: [LivePlatform: LiveSession] = [:]
    var busyPlatforms: Set<LivePlatform> = []
    var lastSessionFeedback: String?
    var lastSessionError: String?
    var lastFlowReport: LiveFlowReport?
    var targetBundleId: String = ""
    var allowHostWindow: Bool = false
    var settleMs: Int = 500

    // MARK: - Web Live Rendering State

    var webIsLoading: Bool = false
    var webNavigationError: String?
    var webShowCapturedPNG: Bool = false
    var webReloadNonce: Int = 0

    #if canImport(Virtualization)
    /// Optional attached live `VZVirtualMachine` instances (keyed by `.macos` or `.linux`).
    var attachedVirtualMachines: [LivePlatform: VZVirtualMachine] = [:]
    #endif

    // MARK: - Click-to-Pin Issues

    var isPinModeEnabled: Bool = false
    var draftPinNote: String = ""
    var pinnedIssues: [PinnedIssue] = []
    var exportFormat: PinnedIssueExportFormat = .json
    var lastExportFeedback: String?

    // MARK: - Direct Interactive Surface Tap & Keyboard Input

    var tapFeedbacks: [LivePlatform: LiveTapFeedback] = [:]
    var tapSettleNanoseconds: UInt64 = LiveWallMetrics.tapSettleNanoseconds

    static let lastOpenedRepoDefaultsKey = "faber.liveWall.lastOpenedRepoPath"

    private let sessionManager: LiveSessionManager
    private let userDefaults: UserDefaults
    let captureOutputDirectory: URL
    private var lastWallStateModToken: String?
    private var lastSessionsModToken: String?

    init(
        manifest: RouteManifest? = nil,
        sessionManager: LiveSessionManager = LiveSessionManager(),
        captureOutputDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        let initialManifest = manifest ?? RouteManifest.sampleStarter()
        self.manifest = initialManifest
        self.validationResult = RouteValidator.validate(initialManifest)
        self.selectedRouteId = initialManifest.routes.first?.id ?? ""
        self.selectedFlowId = initialManifest.flows.first?.id
        self.sessionManager = sessionManager
        self.userDefaults = userDefaults
        self.captureOutputDirectory = captureOutputDirectory ?? sessionManager.liveWallStateStore.fileURL
            .deletingLastPathComponent()
            .appendingPathComponent("live-wall-captures", isDirectory: true)

        if let defaultWeb = initialManifest.effectiveDefaultWebBaseURL {
            self.webBaseURL = defaultWeb
        }
        if let defaultBundle = initialManifest.effectiveDefaultMacOSBundleID {
            self.targetBundleId = defaultBundle
        }

        if manifest == nil {
            self.syncFromSharedStateIfAvailable(force: true)
            if self.repoURL == nil {
                self.restoreLastOpenedRepositoryIfAvailable()
            }
            if self.repoURL == nil {
                // Startup fallback stays clean without surfacing a stale missing-repo load error.
                self.repoLoadError = nil
            }
        } else {
            self.lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
            self.lastSessionsModToken = sessionManager.sessionsModificationToken()
        }

        let env = ProcessInfo.processInfo.environment
        if let rawAppearance = env["FABER_LAUNCH_APPEARANCE"]?.lowercased(),
           let parsedTheme = LiveTheme.parse(rawAppearance) {
            self.appearance = parsedTheme
        }
        if env["FABER_LAUNCH_DEMO_PIN"] == "1" {
            self.isPinModeEnabled = true
            if self.manifest.route(id: "chat-populated") != nil {
                self.selectedRouteId = "chat-populated"
            }
            _ = self.addPinnedIssue(
                platform: .web,
                normalizedX: 0.42,
                normalizedY: 0.68,
                note: "Verify composer glass edge fade in populated thread"
            )
            _ = self.addPinnedIssue(
                platform: .macos,
                normalizedX: 0.74,
                normalizedY: 0.24,
                note: "Check Info Card Orbit trailing clearance"
            )
        }
    }

    // MARK: - Computed Projections

    var selectedRoute: RouteDefinition? {
        manifest.route(id: selectedRouteId) ?? manifest.routes.first
    }

    var selectedFlow: RouteFlow? {
        guard let selectedFlowId else { return nil }
        return manifest.flow(id: selectedFlowId)
    }

    var currentFlowStep: RouteFlowStep? {
        guard let flow = selectedFlow, !flow.steps.isEmpty else { return nil }
        let clamped = min(max(activeFlowStepIndex, 0), flow.steps.count - 1)
        return flow.steps[clamped]
    }

    /// Routes grouped deterministically by `RouteDefinition.group` in declaration order.
    var groupedRoutes: [(group: String, routes: [RouteDefinition])] {
        var order: [String] = []
        var map: [String: [RouteDefinition]] = [:]
        for route in manifest.routes {
            if map[route.group] == nil {
                order.append(route.group)
            }
            map[route.group, default: []].append(route)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    /// Ordered platforms currently visible in the Live Wall Matrix.
    var orderedSelectedPlatforms: [LivePlatform] {
        LivePlatform.allCases.filter { selectedPlatforms.contains($0) }
    }

    var repoDisplayName: String {
        if let repoURL {
            return repoURL.lastPathComponent
        }
        return "\(manifest.app) (Starter)"
    }

    var hasHTTPWebURL: Bool {
        let link = resolvedDeepLink(for: .web).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return link.hasPrefix("http://") || link.hasPrefix("https://")
    }

    /// Structured JSON preview of the currently active route, fixture, theme, and posture.
    var activeContextJSONPreview: String {
        let route = selectedRoute
        let payload: [String: Any] = [
            "app": manifest.app,
            "routeId": route?.id ?? "",
            "title": route?.title ?? "",
            "group": route?.group ?? "",
            "fixture": fixture.rawValue,
            "theme": appearance.rawValue,
            "posture": posture.devicePosture.rawValue,
            "deepLink": resolvedDeepLink(for: .web),
            "platforms": (route?.platforms ?? []).map(\.rawValue),
        ]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                  withJSONObject: payload,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    // MARK: - Repository Loading

    /// Loads `contracts/faber.routes.json` from a repository directory (or directly from a `.json` file URL).
    func loadRepository(at url: URL) {
        loadRepositoryInternal(at: url, persistToSharedState: true, applyManifestDefaults: true)
    }

    /// Records a repository file-importer failure both in-memory and in shared Live Wall state.
    func recordRepositoryImportError(_ message: String) {
        repoLoadError = message
        lastSessionError = message
        recordStudioError(platform: nil, action: "open-repo", message: message, updateFrameError: false)
    }

    @discardableResult
    private func loadRepositoryInternal(
        at url: URL,
        persistToSharedState: Bool,
        applyManifestDefaults: Bool
    ) -> Bool {
        let manifestURL: URL
        let resolvedRepoURL: URL
        if url.pathExtension.lowercased() == "json" {
            manifestURL = url.standardizedFileURL
            resolvedRepoURL = manifestURL.deletingLastPathComponent().deletingLastPathComponent()
        } else {
            resolvedRepoURL = url.standardizedFileURL
            manifestURL = RouteManifest.manifestURL(inRepo: resolvedRepoURL)
        }

        do {
            let loaded = try RouteManifest.load(from: manifestURL)
            self.manifest = loaded
            self.repoURL = resolvedRepoURL
            self.validationResult = RouteValidator.validate(loaded, manifestPath: manifestURL.path)
            self.repoLoadError = nil
            self.selectedRouteId = loaded.routes.first?.id ?? ""
            self.selectedFlowId = loaded.flows.first?.id
            self.activeFlowStepIndex = 0
            self.isShowingFlowAfterState = false
            self.userDefaults.set(resolvedRepoURL.path, forKey: Self.lastOpenedRepoDefaultsKey)

            if applyManifestDefaults {
                if let defaultWeb = loaded.effectiveDefaultWebBaseURL {
                    self.webBaseURL = defaultWeb
                    self.webNavigationError = nil
                    self.webReloadNonce += 1
                }
                if let defaultBundle = loaded.effectiveDefaultMacOSBundleID {
                    self.targetBundleId = defaultBundle
                }
            }

            if persistToSharedState {
                persistStudioWallState(actionMessage: "Loaded repository '\(loaded.app)'", clearBannerError: true)
            }
            return true
        } catch {
            let msg = error.localizedDescription
            self.repoLoadError = msg
            if persistToSharedState {
                recordStudioError(platform: nil, action: "open-repo", message: msg, updateFrameError: false)
            }
            return false
        }
    }

    /// Loads the built-in 12-route / 4-flow Sample App starter manifest.
    func loadSample() {
        let sample = RouteManifest.sampleStarter()
        self.manifest = sample
        self.repoURL = nil
        self.validationResult = RouteValidator.validate(sample)
        self.repoLoadError = nil
        self.selectedRouteId = sample.routes.first?.id ?? ""
        self.selectedFlowId = sample.flows.first?.id
        self.activeFlowStepIndex = 0
        self.isShowingFlowAfterState = false
        self.userDefaults.removeObject(forKey: Self.lastOpenedRepoDefaultsKey)
        _ = try? sessionManager.liveWallStateStore.update { state in
            state.repoPath = nil
        }
        persistStudioWallState(actionMessage: "Loaded Sample App starter")
    }

    private func restoreLastOpenedRepositoryIfAvailable() {
        guard let savedPath = userDefaults.string(forKey: Self.lastOpenedRepoDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !savedPath.isEmpty else {
            return
        }
        let savedURL = URL(fileURLWithPath: savedPath).standardizedFileURL
        let manifestURL = (savedURL.pathExtension.lowercased() == "json")
            ? savedURL
            : RouteManifest.manifestURL(inRepo: savedURL)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            userDefaults.removeObject(forKey: Self.lastOpenedRepoDefaultsKey)
            return
        }
        _ = loadRepositoryInternal(
            at: savedURL,
            persistToSharedState: true,
            applyManifestDefaults: true
        )
    }

    // MARK: - Route & Flow Stepping

    func selectRoute(_ routeId: String) {
        guard manifest.route(id: routeId) != nil else { return }
        selectedRouteId = routeId
        webNavigationError = nil
        webShowCapturedPNG = false
        persistStudioWallState()
    }

    func selectFlow(_ flowId: String) {
        guard let flow = manifest.flow(id: flowId) else { return }
        selectedFlowId = flowId
        activeFlowStepIndex = 0
        isShowingFlowAfterState = false
        if let firstStep = flow.steps.first {
            selectedRouteId = firstStep.fromRoute
        }
        persistStudioWallState()
    }

    /// Steps forward through `Before -> Action -> After` across all steps in the selected flow.
    func stepFlowForward() {
        guard let flow = selectedFlow, !flow.steps.isEmpty else { return }
        if !isShowingFlowAfterState {
            isShowingFlowAfterState = true
            let step = flow.steps[min(activeFlowStepIndex, flow.steps.count - 1)]
            selectedRouteId = step.toRoute
        } else if activeFlowStepIndex + 1 < flow.steps.count {
            activeFlowStepIndex += 1
            isShowingFlowAfterState = false
            let step = flow.steps[activeFlowStepIndex]
            selectedRouteId = step.fromRoute
        }
        persistStudioWallState()
    }

    /// Steps backward through `After -> Before` and previous flow steps.
    func stepFlowBackward() {
        guard let flow = selectedFlow, !flow.steps.isEmpty else { return }
        if isShowingFlowAfterState {
            isShowingFlowAfterState = false
            let step = flow.steps[min(activeFlowStepIndex, flow.steps.count - 1)]
            selectedRouteId = step.fromRoute
        } else if activeFlowStepIndex > 0 {
            activeFlowStepIndex -= 1
            isShowingFlowAfterState = true
            let step = flow.steps[activeFlowStepIndex]
            selectedRouteId = step.toRoute
        }
        persistStudioWallState()
    }

    var canStepFlowBackward: Bool {
        guard let flow = selectedFlow, !flow.steps.isEmpty else { return false }
        return isShowingFlowAfterState || activeFlowStepIndex > 0
    }

    var canStepFlowForward: Bool {
        guard let flow = selectedFlow, !flow.steps.isEmpty else { return false }
        return !isShowingFlowAfterState || activeFlowStepIndex + 1 < flow.steps.count
    }

    // MARK: - Platform Selection & Deep-Link Resolution

    func togglePlatform(_ platform: LivePlatform) {
        if selectedPlatforms.contains(platform) {
            if selectedPlatforms.count > 1 {
                selectedPlatforms.remove(platform)
            }
        } else {
            selectedPlatforms.insert(platform)
        }
        persistStudioWallState()
    }

    func resolvedDeepLink(for platform: LivePlatform) -> String {
        let base: String? = {
            guard platform == .web else { return nil }
            return effectiveWebBaseURL
                ?? RouteManifest.normalizedWebBaseURL(activeSessions[.web]?.metadata["baseURL"])
                ?? manifest.effectiveDefaultWebBaseURL
        }()
        guard let route = selectedRoute else {
            return base ?? ""
        }
        return manifest.resolveDeepLink(
            for: route,
            fixture: fixture.rawValue,
            theme: appearance,
            baseURL: base
        )
    }

    func updateWebNavigationState(isLoading: Bool, error: String?) {
        let previousNavError = webNavigationError
        webIsLoading = isLoading
        webNavigationError = error
        if let error, !error.isEmpty {
            let isDuplicate = (platformErrors[.web] == error)
            platformErrors[.web] = error
            if !isDuplicate {
                recordStudioError(platform: .web, action: "navigate", message: error)
            }
        } else if !isLoading {
            // Clear stale Web navigation errors once the page loads cleanly.
            if let currentErr = platformErrors[.web],
               currentErr.hasPrefix("HTTP ") || currentErr.localizedCaseInsensitiveContains("connect") || currentErr == previousNavError {
                platformErrors[.web] = nil
                clearStudioPlatformError(.web, actionMessage: "Web surface loaded")
            }
        }
    }

    func capability(for platform: LivePlatform) -> LiveCapabilityStatus? {
        statusReport?.capabilities.first { $0.platform == platform }
    }

    /// Returns `true` when `platform` is currently unconfigured (e.g. HarmonyOS with no local SDK or SSH runner).
    func isPlatformNotConfigured(_ platform: LivePlatform) -> Bool {
        guard let cap = capability(for: platform) else { return false }
        return Self.isNotConfigured(capability: cap)
    }

    nonisolated static func isNotConfigured(capability cap: LiveCapabilityStatus) -> Bool {
        guard cap.implemented, !cap.available else { return false }
        let remoteTarget = (!cap.host.isEmpty && cap.host != "local") ? cap.host : nil
        if remoteTarget != nil {
            return false
        }
        return cap.platform == .harmony || cap.platform == .macos || cap.platform == .windows
    }

    /// Resolves the effective SSH host for `platform`:
    /// non-empty UI `remoteHost` overrides per-platform `runners.json` profiles (`"local"` forces local),
    /// while an empty `remoteHost` falls back to `sessionManager.runnerRegistry`.
    func resolvedHost(for platform: LivePlatform) -> String? {
        try? sessionManager.runnerRegistry.resolvedHost(for: platform, explicitHost: effectiveRemoteHost)
    }

    /// Resolves the target bundle/process identifier appropriate for `platform`.
    /// Prevents macOS reverse-DNS bundle IDs (e.g. `im.mochie.app`) from being forwarded as Windows `--process`.
    func effectiveBundleId(for platform: LivePlatform) -> String? {
        switch platform {
        case .macos:
            return effectiveBundleId ?? manifest.defaultBundleID(for: .macos)
        case .windows, .ios, .android, .harmony:
            return manifest.defaultBundleID(for: platform)
        case .web, .linux:
            return nil
        }
    }

    /// Formats the capability status label shown in the right-hand `Live Capabilities` inspector.
    func capabilityStatusLabel(for cap: LiveCapabilityStatus) -> String {
        guard cap.implemented else { return "Phase 3" }
        let remoteTarget = (!cap.host.isEmpty && cap.host != "local") ? cap.host : nil
        if cap.available {
            if cap.platform == .harmony && cap.devices.isEmpty {
                return remoteTarget.map { "Ready (no device · \($0))" } ?? "Ready (no device)"
            }
            return remoteTarget.map { "Ready (\($0))" } ?? "Ready"
        }
        if cap.platform == .harmony || cap.platform == .macos || cap.platform == .windows {
            return remoteTarget.map { "Offline (\($0))" } ?? "Not Configured"
        }
        return remoteTarget.map { "Offline (\($0))" } ?? "Installed: No"
    }

    /// Formats the compact capability badge label shown on each platform surface card.
    func capabilityPillLabel(for cap: LiveCapabilityStatus?, platform: LivePlatform) -> String {
        guard let cap else { return "Tier \(platform.tier)" }
        if cap.implemented && cap.available {
            let remoteTarget = (!cap.host.isEmpty && cap.host != "local") ? cap.host : nil
            if cap.platform == .harmony && cap.devices.isEmpty {
                return remoteTarget.map { "Ready · No Device · \($0)" } ?? "Ready · No Device"
            }
            return remoteTarget.map { "Ready · \($0)" } ?? "Ready"
        }
        if cap.implemented {
            if cap.platform == .harmony || cap.platform == .macos || cap.platform == .windows {
                let remoteTarget = (!cap.host.isEmpty && cap.host != "local") ? cap.host : nil
                return remoteTarget.map { "Offline · \($0)" } ?? "Not Configured"
            }
            return "Implemented"
        }
        return "Tier \(cap.tier) Stub"
    }

    // MARK: - Live CLI-to-Studio State Sync

    /// Lightweight mtime-gated watch loop that mirrors `faber live ...` CLI actions into the Live Wall
    /// whenever Live Wall is visible, without spawning subprocesses or polling SSH hosts.
    func runLiveSyncLoop() async {
        syncFromSharedStateIfAvailable(force: false)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: LiveWallMetrics.syncPollIntervalNanoseconds)
            if Task.isCancelled { break }
            syncFromSharedStateIfAvailable(force: false)
        }
    }

    func syncFromSharedStateIfAvailable(force: Bool = false) {
        let wallToken = sessionManager.liveWallStateStore.modificationToken()
        let sessionsToken = sessionManager.sessionsModificationToken()
        let wallChanged = force || (wallToken != nil && wallToken != lastWallStateModToken)
        let sessionsChanged = force || (sessionsToken != nil && sessionsToken != lastSessionsModToken)

        guard wallChanged || sessionsChanged else { return }

        if wallChanged, let state = sessionManager.liveWallStateStore.loadIfExists() {
            applySharedWallState(state)
            lastWallStateModToken = wallToken
        } else if wallToken == nil {
            lastWallStateModToken = nil
        }

        if sessionsChanged {
            let sessions = sessionManager.loadActiveSessions()
            applyActiveSessions(sessions)
            lastSessionsModToken = sessionsToken
        }
    }

    private func applySharedWallState(_ state: LiveWallState) {
        if let repoPath = state.repoPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !repoPath.isEmpty {
            let incomingURL = URL(fileURLWithPath: repoPath).standardizedFileURL
            if repoURL?.standardizedFileURL.path != incomingURL.path {
                _ = loadRepositoryInternal(
                    at: incomingURL,
                    persistToSharedState: false,
                    applyManifestDefaults: true
                )
            }
        }

        if let routeId = state.selectedRouteId, manifest.route(id: routeId) != nil {
            selectedRouteId = routeId
        }
        if let flowId = state.selectedFlowId, manifest.flow(id: flowId) != nil {
            selectedFlowId = flowId
        }
        if let theme = state.appearance {
            appearance = theme
        }
        if let rawFixture = state.fixture,
           let matchedFixture = LiveWallFixtureOption.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(rawFixture) == .orderedSame }) {
            fixture = matchedFixture
        }
        if let statePosture = state.posture,
           let matchedPosture = LiveWallPostureOption.allCases.first(where: { $0.devicePosture == statePosture }) {
            posture = matchedPosture
        }
        if let incomingBase = state.webBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !incomingBase.isEmpty {
            if webBaseURL != incomingBase {
                webBaseURL = incomingBase
                webNavigationError = nil
                webReloadNonce += 1
            }
        }
        if let incomingBundle = state.targetBundleId?.trimmingCharacters(in: .whitespacesAndNewlines), !incomingBundle.isEmpty {
            targetBundleId = incomingBundle
        }
        if let incomingAllowHost = state.allowHostWindow {
            allowHostWindow = incomingAllowHost
        }
        if let incomingHost = state.remoteHost {
            remoteHost = incomingHost
        }

        if let activeList = state.activePlatforms {
            for p in activeList {
                selectedPlatforms.insert(p)
            }
        }

        for (rawKey, frame) in state.capturedFrames {
            guard let platform = LivePlatform.parse(rawKey) else { continue }
            selectedPlatforms.insert(platform)
            if let err = frame.error, !err.isEmpty {
                platformErrors[platform] = err
            } else {
                platformErrors.removeValue(forKey: platform)
                if !frame.path.isEmpty {
                    capturedFramePaths[platform] = frame.path
                    capturedFrameTimestamps[platform] = Date()
                }
            }
        }

        if let sharedPins = state.pinnedIssues {
            pinnedIssues = sharedPins
        }

        if let bannerErr = state.lastBannerError {
            if let p = bannerErr.platform {
                lastSessionError = "[\(p.shortTitle)] \(bannerErr.message)"
            } else {
                lastSessionError = bannerErr.message
            }
        } else if let err = state.lastErrorMessage, !err.isEmpty {
            lastSessionError = err
        } else {
            lastSessionError = nil
            if let msg = state.lastActionMessage, !msg.isEmpty {
                lastSessionFeedback = msg
            }
        }
    }

    private func applyActiveSessions(_ sessions: [LiveSession]) {
        var syncedSessions: [LivePlatform: LiveSession] = [:]
        var syncedVMs: [LivePlatform: LiveSession] = [:]
        for session in sessions {
            syncedSessions[session.platform] = session
            selectedPlatforms.insert(session.platform)
            if session.platform == .macos || session.platform == .linux {
                syncedVMs[session.platform] = session
            }
            if session.platform == .web,
               effectiveWebBaseURL == nil,
               let sessionBase = RouteManifest.normalizedWebBaseURL(session.metadata["baseURL"]) {
                webBaseURL = sessionBase
                webReloadNonce += 1
            }
            if session.platform == .macos,
               effectiveBundleId == nil,
               let sessionBundle = session.metadata["bundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !sessionBundle.isEmpty {
                targetBundleId = sessionBundle
            }
        }
        activeSessions = syncedSessions
        attachedVMMetadata = syncedVMs
        #if canImport(Virtualization)
        for platform in Array(attachedVirtualMachines.keys) where syncedVMs[platform] == nil {
            attachedVirtualMachines.removeValue(forKey: platform)
        }
        #endif
    }

    private func persistStudioWallState(
        actionMessage: String? = nil,
        clearBannerError: Bool = false
    ) {
        _ = try? sessionManager.liveWallStateStore.update { state in
            if let repoPath = repoURL?.standardizedFileURL.path {
                state.repoPath = repoPath
            }
            state.selectedRouteId = selectedRouteId
            state.selectedFlowId = selectedFlowId
            state.appearance = appearance
            state.fixture = fixture.rawValue
            state.posture = posture.devicePosture
            state.webBaseURL = effectiveWebBaseURL
            state.targetBundleId = effectiveBundleId
            state.allowHostWindow = allowHostWindow
            state.remoteHost = effectiveRemoteHost
            state.activePlatforms = orderedSelectedPlatforms
            if let actionMessage {
                state.lastActionMessage = actionMessage
            }
            if clearBannerError {
                state.clearBannerErrorIfMatching(platform: nil)
            }
        }
        lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
        lastSessionsModToken = sessionManager.sessionsModificationToken()
    }

    // MARK: - Live Session & Status Actions (Off-MainActor)

    var isPerformingAnySessionAction: Bool {
        !busyPlatforms.isEmpty
    }

    func isPlatformBusy(_ platform: LivePlatform) -> Bool {
        busyPlatforms.contains(platform)
    }

    func isSessionActive(for platform: LivePlatform) -> Bool {
        activeSessions[platform] != nil
    }

    func activeSession(for platform: LivePlatform) -> LiveSession? {
        activeSessions[platform]
    }

    #if canImport(Virtualization)
    func attachVirtualMachine(_ vm: VZVirtualMachine, for platform: LivePlatform) {
        guard platform == .macos || platform == .linux else { return }
        attachedVirtualMachines[platform] = vm
    }
    #endif

    /// Probes live adapter capabilities and syncs active sessions & attached VM metadata off `@MainActor`.
    func refreshStatus() async {
        let host = effectiveRemoteHost
        let manager = self.sessionManager
        isRefreshingStatus = true
        statusError = nil

        let result: Result<LiveStatusReport, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.status(host: host) }
        }.value

        isRefreshingStatus = false
        switch result {
        case .success(let report):
            applyStatusReport(report)
            syncFromSharedStateIfAvailable(force: false)
        case .failure(let error):
            statusError = error.localizedDescription
        }
    }

    func refreshCapabilities() {
        Task {
            await refreshStatus()
        }
    }

    /// Synchronous capability refresh helper primarily for deterministic unit tests.
    func refreshCapabilitiesSynchronously() {
        let host = effectiveRemoteHost
        do {
            let report = try sessionManager.status(host: host)
            applyStatusReport(report)
            self.statusError = nil
        } catch {
            self.statusError = error.localizedDescription
        }
    }

    /// Starts a live session for `platform` via `LiveSessionManager` off `@MainActor`
    /// and automatically captures an initial PNG frame (surfacing capture errors inside the card).
    @discardableResult
    func startSession(for platform: LivePlatform, device: String? = nil) async -> LiveSession? {
        if isPlatformNotConfigured(platform) {
            platformErrors.removeValue(forKey: platform)
            return nil
        }
        let manager = self.sessionManager
        let resolvedBaseURL: String? = (platform == .web)
            ? (effectiveWebBaseURL ?? manifest.effectiveDefaultWebBaseURL)
            : nil
        let options = LiveStartOptions(
            device: device,
            posture: posture.devicePosture,
            host: effectiveRemoteHost,
            baseURL: resolvedBaseURL,
            bundleId: effectiveBundleId(for: platform),
            allowHostWindow: allowHostWindow
        )

        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)

        let result: Result<LiveSession, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.start(platform: platform, options: options, source: "studio") }
        }.value

        switch result {
        case .success(let session):
            activeSessions[platform] = session
            if platform == .macos || platform == .linux {
                attachedVMMetadata[platform] = session
            }
            if platform == .web {
                webShowCapturedPNG = false
                webNavigationError = nil
                webReloadNonce += 1
            }
            persistStudioWallState(actionMessage: "Started \(platform.shortTitle) session (\(session.sessionId))")

            if let capReceipt = await performCapture(for: platform) {
                lastSessionFeedback = "Started \(platform.shortTitle) (\(session.sessionId)) & captured frame (\(capReceipt.bytes) bytes)"
            }
            busyPlatforms.remove(platform)
            return session
        case .failure(let error):
            busyPlatforms.remove(platform)
            let msg = error.localizedDescription
            platformErrors[platform] = msg
            lastSessionError = "[\(platform.shortTitle)] \(msg)"
            recordStudioError(platform: platform, action: "start", message: msg)
            return nil
        }
    }

    /// Stops the active live session for `platform` via `LiveSessionManager` off `@MainActor`.
    @discardableResult
    func stopSession(for platform: LivePlatform) async -> LiveActionReceipt? {
        let manager = self.sessionManager
        let existingId = activeSessions[platform]?.sessionId
        let host = effectiveRemoteHost

        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)
        defer { busyPlatforms.remove(platform) }

        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.stop(platform: platform, sessionId: existingId, host: host, source: "studio") }
        }.value

        switch result {
        case .success(let receipt):
            activeSessions.removeValue(forKey: platform)
            attachedVMMetadata.removeValue(forKey: platform)
            #if canImport(Virtualization)
            attachedVirtualMachines.removeValue(forKey: platform)
            #endif
            lastSessionFeedback = receipt.detail
            clearStudioPlatformError(platform, actionMessage: receipt.detail)
            return receipt
        case .failure(let error):
            let msg = error.localizedDescription
            platformErrors[platform] = msg
            lastSessionError = "[\(platform.shortTitle)] \(msg)"
            recordStudioError(platform: platform, action: "stop", message: msg)
            return nil
        }
    }

    /// Navigates `platform` to `routeId` (or `selectedRoute`) via `LiveSessionManager` off `@MainActor`
    /// and automatically captures an updated live PNG frame.
    @discardableResult
    func navigate(to routeId: String? = nil, platform: LivePlatform) async -> LiveActionReceipt? {
        if isPlatformNotConfigured(platform) {
            platformErrors.removeValue(forKey: platform)
            return nil
        }
        guard let targetRouteId = routeId ?? selectedRoute?.id, !targetRouteId.isEmpty else {
            let msg = "No route selected to navigate."
            lastSessionError = msg
            recordStudioError(platform: platform, action: "navigate", message: msg, updateFrameError: false)
            return nil
        }
        let manager = self.sessionManager
        let currentManifest = self.manifest
        let currentTheme = self.appearance
        let currentFixture = self.fixture.rawValue
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device
        let explicitBase = (platform == .web) ? effectiveWebBaseURL : nil
        let currentRepoPath = repoURL?.standardizedFileURL.path
        let hostWindowOptIn = allowHostWindow

        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)

        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try manager.navigate(
                    manifest: currentManifest,
                    routeId: targetRouteId,
                    platform: platform,
                    theme: currentTheme,
                    fixture: currentFixture,
                    host: host,
                    device: device,
                    baseURL: explicitBase,
                    repoPath: currentRepoPath,
                    allowHostWindow: hostWindowOptIn,
                    source: "studio"
                )
            }
        }.value

        switch result {
        case .success(let receipt):
            selectedRouteId = targetRouteId
            if platform == .web {
                webShowCapturedPNG = false
                webNavigationError = nil
                webReloadNonce += 1
            }
            lastSessionFeedback = receipt.detail
            applyActiveSessions(manager.loadActiveSessions())
            persistStudioWallState(actionMessage: receipt.detail)

            if let capReceipt = await performCapture(for: platform) {
                lastSessionFeedback = "Navigated \(platform.shortTitle) -> '\(targetRouteId)' (\(capReceipt.bytes) bytes)"
            }
            busyPlatforms.remove(platform)
            return receipt
        case .failure(let error):
            busyPlatforms.remove(platform)
            let msg = error.localizedDescription
            platformErrors[platform] = msg
            lastSessionError = "[\(platform.shortTitle)] \(msg)"
            recordStudioError(platform: platform, action: "navigate", message: msg)
            return nil
        }
    }

    /// Captures a live PNG snapshot for `platform` off `@MainActor` and updates `capturedFramePaths[platform]`.
    @discardableResult
    func captureSnapshot(for platform: LivePlatform) async -> LiveCaptureReceipt? {
        if isPlatformNotConfigured(platform) {
            platformErrors.removeValue(forKey: platform)
            return nil
        }
        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)
        defer { busyPlatforms.remove(platform) }

        return await performCapture(for: platform)
    }

    // MARK: - Direct Interactive Surface Tap & Text/Key Input

    /// Maps a click inside a card's aspect-fit frame to native device pixel coordinates and forwards
    /// the tap to the active VM/device, ignoring clicks in empty letterbox margins.
    @discardableResult
    func handleSurfaceTap(
        platform: LivePlatform,
        containerPoint: CGPoint,
        containerSize: CGSize,
        imagePixelSize: CGSize,
        displayAspectSize: CGSize? = nil
    ) async -> LiveActionReceipt? {
        guard platform != .web, !isPinModeEnabled, !isPlatformBusy(platform) else {
            return nil
        }
        guard let mapped = LiveSurfaceCoordinateMapper.mapTap(
            point: containerPoint,
            containerSize: containerSize,
            imagePixelSize: imagePixelSize,
            displayAspectSize: displayAspectSize
        ) else {
            return nil
        }

        let feedback = LiveTapFeedback(
            normalizedContainerPoint: mapped.normalizedContainerPoint,
            pixelX: mapped.pixelX,
            pixelY: mapped.pixelY
        )
        tapFeedbacks[platform] = feedback
        return await sendTap(
            platform: platform,
            pixelX: mapped.pixelX,
            pixelY: mapped.pixelY,
            feedbackId: feedback.id
        )
    }

    @discardableResult
    func sendTap(
        platform: LivePlatform,
        pixelX: Int,
        pixelY: Int,
        feedbackId: UUID? = nil
    ) async -> LiveActionReceipt? {
        await performInputAndRefresh(
            platform: platform,
            action: .tap(x: Double(pixelX), y: Double(pixelY), target: nil),
            successMessage: "Tapped \(platform.shortTitle) at (\(pixelX), \(pixelY)) & refreshed frame",
            feedbackId: feedbackId
        )
    }

    @discardableResult
    func sendText(platform: LivePlatform, text: String) async -> LiveActionReceipt? {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }
        return await performInputAndRefresh(
            platform: platform,
            action: .type(text: trimmed, target: nil),
            successMessage: "Sent text to \(platform.shortTitle) & refreshed frame"
        )
    }

    @discardableResult
    func sendKey(platform: LivePlatform, key: LiveQuickKey) async -> LiveActionReceipt? {
        let keyName = key.platformKeyName(for: platform)
        return await performInputAndRefresh(
            platform: platform,
            action: .key(name: keyName),
            successMessage: "Sent '\(key.displayName)' key to \(platform.shortTitle) & refreshed frame"
        )
    }

    private func performInputAndRefresh(
        platform: LivePlatform,
        action: LiveInputAction,
        successMessage: String,
        feedbackId: UUID? = nil
    ) async -> LiveActionReceipt? {
        guard platform != .web else { return nil }

        let manager = self.sessionManager
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device
        let hostWindowOptIn = allowHostWindow

        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)
        defer {
            busyPlatforms.remove(platform)
            if let feedbackId, tapFeedbacks[platform]?.id == feedbackId {
                tapFeedbacks.removeValue(forKey: platform)
            }
        }

        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                switch action {
                case .tap(let x, let y, nil) where x != nil && y != nil:
                    return try manager.tap(
                        platform: platform,
                        x: Int(x!.rounded()),
                        y: Int(y!.rounded()),
                        host: host,
                        device: device,
                        allowHostWindow: hostWindowOptIn,
                        source: "studio"
                    )
                default:
                    return try manager.sendInput(
                        platform: platform,
                        action: action,
                        host: host,
                        device: device,
                        allowHostWindow: hostWindowOptIn,
                        source: "studio"
                    )
                }
            }
        }.value

        switch result {
        case .success(let receipt):
            if tapSettleNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: tapSettleNanoseconds)
            }
            if await performCapture(for: platform) != nil {
                lastSessionFeedback = successMessage
            }
            return receipt
        case .failure(let error):
            let msg = error.localizedDescription
            platformErrors[platform] = msg
            lastSessionError = "[\(platform.shortTitle)] \(msg)"
            recordStudioError(platform: platform, action: action.actionName, message: msg)
            return nil
        }
    }

    private func performCapture(for platform: LivePlatform) async -> LiveCaptureReceipt? {
        let manager = self.sessionManager
        let routeSlug = RuntimeInputSanitizer.sanitizeFilenameComponent(selectedRoute?.id ?? "snapshot")
        let fileName = "\(platform.rawValue)-\(routeSlug)-\(appearance.rawValue)-\(UUID().uuidString.prefix(8).lowercased()).png"
        let outURL = captureOutputDirectory.appendingPathComponent(fileName, isDirectory: false)
        let currentTheme = self.appearance
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device
        let bundleId = effectiveBundleId(for: platform)
        let captureURL: String? = (platform == .web || platform == .macos || platform == .windows)
            ? resolvedDeepLink(for: platform)
            : nil
        let currentRepoPath = repoURL?.standardizedFileURL.path
        let hostWindowOptIn = allowHostWindow

        let result: Result<LiveCaptureReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try manager.snapshot(
                    platform: platform,
                    outputPath: outURL.path,
                    theme: currentTheme,
                    waylandDisplay: nil,
                    host: host,
                    device: device,
                    bundleId: bundleId,
                    url: captureURL,
                    repoPath: currentRepoPath,
                    allowHostWindow: hostWindowOptIn,
                    source: "studio"
                )
            }
        }.value

        switch result {
        case .success(let receipt):
            platformErrors.removeValue(forKey: platform)
            capturedFramePaths[platform] = receipt.outputPath
            capturedFrameTimestamps[platform] = Date()
            lastSessionFeedback = "Captured \(platform.shortTitle) frame (\(receipt.bytes) bytes)"
            recordStudioFrameSuccess(receipt, platform: platform)
            return receipt
        case .failure(let error):
            let msg = error.localizedDescription
            platformErrors[platform] = msg
            lastSessionError = "[\(platform.shortTitle)] \(msg)"
            recordStudioFrameError(msg, platform: platform)
            return nil
        }
    }

    private func recordStudioFrameSuccess(_ receipt: LiveCaptureReceipt, platform: LivePlatform) {
        _ = try? sessionManager.liveWallStateStore.update { state in
            if let repoPath = repoURL?.standardizedFileURL.path {
                state.repoPath = repoPath
            }
            state.selectedRouteId = selectedRoute?.id
            state.appearance = appearance
            state.fixture = fixture.rawValue
            state.recordCapturedFrame(
                LiveWallCapturedFrame(
                    platform: platform,
                    path: receipt.outputPath,
                    routeId: selectedRoute?.id,
                    theme: appearance,
                    fixture: fixture.rawValue,
                    bytes: receipt.bytes,
                    source: "studio",
                    error: nil
                ),
                actionMessage: "Captured \(platform.shortTitle) frame (\(receipt.bytes) bytes)"
            )
        }
        lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
        lastSessionsModToken = sessionManager.sessionsModificationToken()
    }

    private func recordStudioFrameError(_ errorMessage: String, platform: LivePlatform) {
        recordStudioError(platform: platform, action: "capture", message: errorMessage, updateFrameError: true)
    }

    private func clearStudioPlatformError(_ platform: LivePlatform, actionMessage: String? = nil) {
        _ = try? sessionManager.liveWallStateStore.update { state in
            state.clearPlatformError(platform, actionMessage: actionMessage)
        }
        lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
        lastSessionsModToken = sessionManager.sessionsModificationToken()
    }

    private func recordStudioError(
        platform: LivePlatform?,
        action: String,
        message: String,
        updateFrameError: Bool = true
    ) {
        _ = try? sessionManager.liveWallStateStore.update { state in
            if let repoPath = repoURL?.standardizedFileURL.path {
                state.repoPath = repoPath
            }
            state.selectedRouteId = selectedRoute?.id
            state.selectedFlowId = selectedFlowId
            state.appearance = appearance
            state.fixture = fixture.rawValue
            state.posture = posture.devicePosture
            state.webBaseURL = effectiveWebBaseURL
            state.targetBundleId = effectiveBundleId
            state.allowHostWindow = allowHostWindow
            state.remoteHost = effectiveRemoteHost
            state.activePlatforms = orderedSelectedPlatforms
            state.recordError(
                platform: platform,
                source: "studio",
                action: action,
                message: message,
                routeId: selectedRoute?.id,
                theme: appearance,
                fixture: fixture.rawValue,
                updateFrameError: updateFrameError
            )
        }
        lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
        lastSessionsModToken = sessionManager.sessionsModificationToken()
    }

    /// Executes a declarative route flow on `platform` off `@MainActor` and updates `capturedFramePaths[platform]`.
    @discardableResult
    func runFlow(flowId: String? = nil, platform: LivePlatform) async -> LiveFlowReport? {
        guard let targetFlowId = flowId ?? selectedFlowId, !targetFlowId.isEmpty else {
            let msg = "No flow selected to run."
            lastSessionError = msg
            recordStudioError(platform: platform, action: "flow", message: msg, updateFrameError: false)
            return nil
        }
        let manager = self.sessionManager
        let currentManifest = self.manifest
        let flowDir = captureOutputDirectory
            .appendingPathComponent("flows", isDirectory: true)
            .appendingPathComponent("\(RuntimeInputSanitizer.sanitizeFilenameComponent(targetFlowId))-\(UUID().uuidString.prefix(6).lowercased())", isDirectory: true)
        let currentTheme = self.appearance
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device
        let bundleId = effectiveBundleId(for: platform)
        let currentSettleMs = settleMs
        let currentRepoPath = repoURL?.standardizedFileURL.path
        let hostWindowOptIn = allowHostWindow

        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)
        defer { busyPlatforms.remove(platform) }

        let result: Result<LiveFlowReport, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try manager.runFlow(
                    manifest: currentManifest,
                    flowId: targetFlowId,
                    platform: platform,
                    outputDirectory: flowDir,
                    theme: currentTheme,
                    host: host,
                    device: device,
                    bundleId: bundleId,
                    settleMs: currentSettleMs,
                    repoPath: currentRepoPath,
                    allowHostWindow: hostWindowOptIn,
                    source: "studio"
                )
            }
        }.value

        switch result {
        case .success(let report):
            lastFlowReport = report
            if let lastShot = report.steps.compactMap(\.screenshotPath).last {
                capturedFramePaths[platform] = lastShot
                capturedFrameTimestamps[platform] = Date()
            }
            if report.ok {
                platformErrors.removeValue(forKey: platform)
                lastSessionFeedback = "Flow '\(report.flowId)' passed on \(platform.shortTitle) (\(report.steps.count) step(s))"
                clearStudioPlatformError(platform, actionMessage: lastSessionFeedback)
            } else {
                let err = report.errors.first ?? "Flow '\(report.flowId)' failed on \(platform.shortTitle)."
                platformErrors[platform] = err
                lastSessionError = err
                recordStudioError(platform: platform, action: "flow", message: err)
            }
            return report
        case .failure(let error):
            let msg = error.localizedDescription
            platformErrors[platform] = msg
            lastSessionError = "[\(platform.shortTitle)] \(msg)"
            recordStudioError(platform: platform, action: "flow", message: msg)
            return nil
        }
    }

    /// Executes the selected declarative flow across all configured active platforms in `orderedSelectedPlatforms`.
    func runFlowAcrossSelectedPlatforms(flowId: String? = nil) async {
        let targets = orderedSelectedPlatforms.filter { !isPlatformNotConfigured($0) }
        for platform in targets {
            _ = await runFlow(flowId: flowId, platform: platform)
        }
    }

    // MARK: - Private Runtime Sync Helpers

    private var effectiveRemoteHost: String? {
        let trimmed = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var effectiveWebBaseURL: String? {
        RouteManifest.normalizedWebBaseURL(webBaseURL)
    }

    private var effectiveBundleId: String? {
        let trimmed = targetBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func applyStatusReport(_ report: LiveStatusReport) {
        statusReport = report
        applyActiveSessions(report.activeSessions)
        reconcileStalePlatformErrors(against: report)
    }

    /// Clears persisted platform errors that contradict the fresh capability probe or current runner mode
    /// (for example: a stale `nonexistent.invalid` SSH error when the runner is now `Ready · win-runner`,
    /// or a stale local `screencapture` error on macOS when `Host Window` opt-in is off or remote offload is active).
    func reconcileStalePlatformErrors(against report: LiveStatusReport) {
        var clearedAny = false
        for cap in report.capabilities {
            guard let err = platformErrors[cap.platform], !err.isEmpty else { continue }
            if Self.isStaleError(err, for: cap, allowHostWindow: allowHostWindow) {
                platformErrors.removeValue(forKey: cap.platform)
                clearStudioPlatformError(cap.platform, actionMessage: nil)
                clearedAny = true
            }
        }
        if clearedAny && platformErrors.isEmpty && lastSessionError != nil {
            lastSessionError = nil
        }
    }

    /// Reconciles local UI errors when the user changes `allowHostWindow` or `remoteHost`.
    func handleRunnerConfigChanged() {
        if let macErr = platformErrors[.macos],
           macErr.contains("/usr/sbin/screencapture") || macErr.contains("No local macOS VM provisioned") {
            platformErrors.removeValue(forKey: .macos)
            clearStudioPlatformError(.macos, actionMessage: nil)
        }
        if let report = statusReport {
            reconcileStalePlatformErrors(against: report)
        }
        persistStudioWallState()
    }

    nonisolated static func isStaleError(
        _ errorMessage: String,
        for capability: LiveCapabilityStatus,
        allowHostWindow: Bool
    ) -> Bool {
        let lower = errorMessage.lowercased()
        let activeHost = capability.host.trimmingCharacters(in: .whitespacesAndNewlines)

        // 0. Unconfigured platforms (e.g. HarmonyOS without SDK/SSH runner) render a neutral
        //    "Not Configured" state instead of a stale red capture failure card.
        if Self.isNotConfigured(capability: capability) {
            return true
        }

        // 1. Stale SSH resolution / connectivity error from a different host (e.g. test host `nonexistent.invalid`)
        //    when the currently configured runner is live and ready.
        if capability.available {
            if lower.contains("nonexistent.invalid") {
                return true
            }
            if lower.contains("/usr/bin/ssh"),
               !activeHost.isEmpty,
               activeHost != "local",
               !lower.contains(activeHost.lowercased()) {
                return true
            }
            if capability.platform == .macos,
               lower.contains("not authorized to send apple events to system events") || lower.contains("(-1743)") {
                return true
            }
        }

        // 2. macOS-specific stale local `screencapture` errors when `Host Window` opt-in is OFF
        //    (whether Not Configured locally or switched to a remote SSH Mac mini).
        if capability.platform == .macos,
           lower.contains("/usr/sbin/screencapture") {
            if !allowHostWindow && (activeHost.isEmpty || activeHost == "local") {
                return true
            }
            if capability.available && !activeHost.isEmpty && activeHost != "local" && !lower.contains(activeHost.lowercased()) {
                return true
            }
        }

        return false
    }

    // MARK: - Click-to-Pin Issues

    func pinnedIssues(for platform: LivePlatform) -> [PinnedIssue] {
        pinnedIssues.filter { $0.platform == platform && $0.routeId == selectedRouteId }
    }

    @discardableResult
    func addPinnedIssue(
        platform: LivePlatform,
        normalizedX: Double,
        normalizedY: Double,
        note: String? = nil
    ) -> PinnedIssue {
        let trimmedDraft = draftPinNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNote = (note ?? trimmedDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = PinnedIssue(
            routeId: selectedRoute?.id ?? "unknown",
            platform: platform,
            fixture: fixture.rawValue,
            theme: appearance,
            posture: posture.devicePosture,
            normalizedPoint: NormalizedSurfacePoint(x: normalizedX, y: normalizedY),
            note: effectiveNote.isEmpty ? "Visual issue pinned on \(platform.shortTitle)" : effectiveNote
        )
        pinnedIssues.append(issue)
        if note == nil {
            draftPinNote = ""
        }
        persistPinnedIssuesToSharedStore()
        return issue
    }

    func updatePinnedIssueNote(id: UUID, note: String) {
        guard let idx = pinnedIssues.firstIndex(where: { $0.id == id }) else { return }
        pinnedIssues[idx].note = note
        persistPinnedIssuesToSharedStore()
    }

    func removePinnedIssue(id: UUID) {
        pinnedIssues.removeAll { $0.id == id }
        persistPinnedIssuesToSharedStore()
    }

    func clearPinnedIssues() {
        pinnedIssues.removeAll()
        lastExportFeedback = nil
        persistPinnedIssuesToSharedStore()
    }

    private func persistPinnedIssuesToSharedStore() {
        let snapshot = pinnedIssues
        _ = try? sessionManager.liveWallStateStore.update { state in
            state.pinnedIssues = snapshot
        }
        lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
    }

    func exportPinnedIssuesJSON() -> String {
        PinnedIssueExporter.exportJSON(app: manifest.app, issues: pinnedIssues)
    }

    func exportPinnedIssuesMarkdown() -> String {
        PinnedIssueExporter.exportMarkdown(app: manifest.app, issues: pinnedIssues)
    }

    @discardableResult
    func copyPinnedIssuesToPasteboard(format: PinnedIssueExportFormat? = nil) -> String {
        let fmt = format ?? exportFormat
        let payload = (fmt == .json) ? exportPinnedIssuesJSON() : exportPinnedIssuesMarkdown()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(payload, forType: .string)
        lastExportFeedback = "Copied \(pinnedIssues.count) issue(s) as \(fmt.displayName)"
        return payload
    }
}
#endif
