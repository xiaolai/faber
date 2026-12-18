#if DirectStudio && !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Observation
#if canImport(Virtualization)
import Virtualization
#endif

/// Thin visual control-room view model over `FaberRuntime` (`RouteManifest` + `LiveSessionManager`)
/// and `FaberDaemonCore` (`AppDaemonBridgeProtocol` for binary FBM1 media streams).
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

    // MARK: - Daemon Streamed Frame State (Single-Path Media Stream / Zero JSON Polling)

    var decodedDaemonFrames: [LivePlatform: DecodedMediaFrame] = [:]
    var webNavigationError: String?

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

    let sessionManager: LiveSessionManager
    let daemonBridge: (any AppDaemonBridgeProtocol)?
    let userDefaults: UserDefaults
    let captureOutputDirectory: URL
    var lastWallStateModToken: String?
    var lastSessionsModToken: String?

    init(
        manifest: RouteManifest? = nil,
        sessionManager: LiveSessionManager = LiveSessionManager(),
        daemonBridge: (any AppDaemonBridgeProtocol)? = nil,
        captureOutputDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        let initialManifest = manifest ?? RouteManifest.sampleStarter()
        self.manifest = initialManifest
        self.validationResult = RouteValidator.validate(initialManifest)
        self.selectedRouteId = initialManifest.routes.first?.id ?? ""
        self.selectedFlowId = initialManifest.flows.first?.id
        self.sessionManager = sessionManager
        self.daemonBridge = daemonBridge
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

    var effectiveRemoteHost: String? {
        let trimmed = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var effectiveWebBaseURL: String? {
        RouteManifest.normalizedWebBaseURL(webBaseURL)
    }

    var effectiveBundleId: String? {
        let trimmed = targetBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Route & Flow Stepping

    func selectRoute(_ routeId: String) {
        guard manifest.route(id: routeId) != nil else { return }
        selectedRouteId = routeId
        webNavigationError = nil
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

    // MARK: - Platform Selection, Deep Links & Capabilities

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

    // MARK: - Daemon FBM1 Media Stream Sync (Replaces JSON Polling)

    /// Subscribes to `faberd` binary `FBM1` frame stream via `AppDaemonBridgeProtocol` without JSON file polling.
    func consumeDaemonFrames(from client: AppDaemonBridgeProtocol, sessionPlatformMap: [String: LivePlatform]) async {
        client.startMediaStreamListener()
        for await frame in client.mediaFrames {
            if Task.isCancelled { break }
            if let matched = sessionPlatformMap.first(where: { MediaFrameHeader.sessionHash($0.key) == frame.header.sessionHash }),
               let decoded = DecodedMediaFrame.decode(from: frame, sessionId: matched.key) {
                decodedDaemonFrames[matched.value] = decoded
            }
        }
    }
}
#endif
