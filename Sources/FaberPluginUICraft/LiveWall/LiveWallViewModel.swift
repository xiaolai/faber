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
    var openedRouteManifest: String?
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
    @ObservationIgnored var statusTicket = UUID()
    @ObservationIgnored var listTicket = UUID()
    var isRefreshingStatus: Bool = false
    var statusError: String?
    var capturedFramePaths: [LivePlatform: String] = [:]
    var capturedFrameTimestamps: [LivePlatform: Date] = [:]
    var platformErrors: [LivePlatform: String] = [:]
    var activeSessions: [LivePlatform: LiveSession] = [:]
    var attachedVMMetadata: [LivePlatform: LiveSession] = [:]
    var wallProjectGeneration = UUID()
    var wallWriteFailed = false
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
    var sessionReadError: String?
    var lastSessionsModToken: String?

    init(
        manifest: RouteManifest? = nil,
        sessionManager: LiveSessionManager = LiveSessionManager(),
        daemonBridge: (any AppDaemonBridgeProtocol)? = nil,
        captureOutputDirectory: URL? = nil,
        userDefaults: UserDefaults = FaberEnvironment.defaultUserDefaults
    ) {
        let initialManifest = manifest ?? RouteManifest(
            version: RouteManifest.currentVersion,
            app: "No Project Open",
            deepLinkScheme: "faber",
            routes: [],
            flows: []
        )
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

        if LiveWallPolicy.launch(explicit: manifest != nil) == .fallback {
            self.syncFromSharedStateIfAvailable(force: true)
            if LiveWallPolicy.launch(synced: self.repoURL != nil) == .fallback {
                self.restoreLastOpenedRepositoryIfAvailable()
            }
            if LiveWallPolicy.launch(restored: self.repoURL != nil) == .fallback {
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
        let clamped = LiveWallPolicy.clamp(activeFlowStepIndex, count: flow.steps.count)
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
        return manifest.routes.isEmpty ? "No Project Open" : manifest.app
    }

    var hasHTTPWebURL: Bool {
        LiveWallPolicy.http(resolvedDeepLink(for: .web))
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
        LiveWallPolicy.setting(remoteHost)
    }

    var effectiveWebBaseURL: String? {
        RouteManifest.normalizedWebBaseURL(webBaseURL)
    }

    var effectiveBundleId: String? {
        LiveWallPolicy.setting(targetBundleId)
    }

    // MARK: - Route & Flow Stepping

    func selectRoute(_ routeId: String) {
        guard LiveWallPolicy.pick(flow: false, found: manifest.route(id: routeId) != nil) == .route else { return }
        selectedRouteId = routeId
        webNavigationError = nil
        persistStudioWallState()
    }

    func selectFlow(_ flowId: String) {
        let flow = manifest.flow(id: flowId)
        let pick = LiveWallPolicy.pick(flow: true, found: flow != nil, hasStep: flow?.steps.first != nil)
        guard pick != .ignore else { return }
        selectedFlowId = flowId
        activeFlowStepIndex = 0
        isShowingFlowAfterState = false
        if pick == .flow, let firstStep = flow?.steps.first {
            selectedRouteId = firstStep.fromRoute
        }
        persistStudioWallState()
    }

    private func nextStep(forward: Bool) -> (index: Int, after: Bool)? {
        LiveWallPolicy.move(index: activeFlowStepIndex, count: selectedFlow?.steps.count ?? 0,
                              after: isShowingFlowAfterState, forward: forward)
    }

    private func move(forward: Bool) {
        guard let flow = selectedFlow, let next = nextStep(forward: forward) else { return }
        activeFlowStepIndex = next.index
        isShowingFlowAfterState = next.after
        let step = flow.steps[next.index]
        selectedRouteId = isShowingFlowAfterState ? step.toRoute : step.fromRoute
        persistStudioWallState()
    }

    func stepFlowForward() { move(forward: true) }
    func stepFlowBackward() { move(forward: false) }
    var canStepFlowBackward: Bool { nextStep(forward: false) != nil }
    var canStepFlowForward: Bool { nextStep(forward: true) != nil }

    // MARK: - Platform Selection, Deep Links & Capabilities

    func togglePlatform(_ platform: LivePlatform) {
        switch LiveWallPolicy.toggle(selected: selectedPlatforms.contains(platform), count: selectedPlatforms.count) {
        case .none: return
        case .add: selectedPlatforms.insert(platform)
        case .remove: selectedPlatforms.remove(platform)
        }
        persistStudioWallState()
    }

    func resolvedDeepLink(for platform: LivePlatform) -> String {
        let base = LiveWallPolicy.base(platform.faberPlatform, custom: effectiveWebBaseURL,
            session: RouteManifest.normalizedWebBaseURL(activeSessions[.web]?.metadata["baseURL"]),
            fallback: manifest.effectiveDefaultWebBaseURL)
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
        switch LiveWallPolicy.navigation(error, current: platformErrors[.web], previous: previousNavError, loading: isLoading) {
        case .keep: break
        case .report:
            platformErrors[.web] = error
            if let error { recordStudioError(platform: .web, action: "navigate", message: error) }
        case .clear:
            platformErrors[.web] = nil
            clearStudioPlatformError(.web, actionMessage: "Web surface loaded")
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
        LiveWallPolicy.missing(platform: cap.platform.faberPlatform, implemented: cap.implemented,
                               available: cap.available, host: cap.host)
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
        switch LiveWallPolicy.bundle(platform.faberPlatform, custom: effectiveBundleId != nil) {
        case .custom: return effectiveBundleId
        case .manifest: return manifest.defaultBundleID(for: platform)
        case .none: return nil
        }
    }

    func capabilityStatusLabel(for cap: LiveCapabilityStatus) -> String {
        capabilityLabel(cap, compact: false)
    }

    func capabilityPillLabel(for cap: LiveCapabilityStatus?, platform: LivePlatform) -> String {
        guard let cap else { return "Tier \(platform.tier)" }
        return capabilityLabel(cap, compact: true)
    }

    private func capabilityLabel(_ cap: LiveCapabilityStatus, compact: Bool) -> String {
        let (status, host) = LiveWallPolicy.capability(platform: cap.platform.faberPlatform,
            implemented: cap.implemented, available: cap.available, empty: cap.devices.isEmpty, host: cap.host)
        let suffix = host.map { compact ? " · \($0)" : " (\($0))" } ?? ""
        switch status {
        case .stub: return compact ? "Tier \(cap.tier) Stub" : "Phase 3"
        case .ready: return "Ready" + suffix
        case .noDevice:
            return compact ? "Ready · No Device" + suffix
                : host.map { "Ready (no device · \($0))" } ?? "Ready (no device)"
        case .offline: return "Offline" + suffix
        case .missing: return "Not Configured"
        case .unavailable: return compact ? "Implemented" : "Installed: No"
        }
    }

    // MARK: - Daemon FBM1 Media Stream Sync (Replaces JSON Polling)

    /// Subscribes to `faberd` binary `FBM1` frame stream via `AppDaemonBridgeProtocol` without JSON file polling.
    func consumeDaemonFrames(from client: AppDaemonBridgeProtocol, sessionPlatformMap: [String: LivePlatform]) async {
        let generation = wallProjectGeneration
        client.startMediaStreamListener()
        for await frame in client.mediaFrames {
            if Task.isCancelled { break }
            guard generation == wallProjectGeneration else { break }
            guard let matched = sessionPlatformMap.first(where: {
                MediaFrameHeader.sessionHash($0.key) == frame.header.sessionHash
            }) else { continue }
            let previous = decodedDaemonFrames[matched.value]
            let newer = WorkbenchWorkflow.accept(frame.header, held: false, minimum: 0,
                displayed: previous?.header.generation ?? 0, sequence: previous?.header.seq ?? 0)
            if LiveWallPolicy.incoming(current: generation == wallProjectGeneration,
                                       same: previous?.sessionId == matched.key, newer: newer),
               let decoded = DecodedMediaFrame.decode(from: frame, sessionId: matched.key) {
                decodedDaemonFrames[matched.value] = decoded
            }
        }
    }
}
