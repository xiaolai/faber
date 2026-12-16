#if !FABER_APP_STORE
import AppKit
import FaberRuntime
import Foundation
import Observation
#if canImport(Virtualization)
import Virtualization
#endif

/// Thin visual control-room view model over `FaberRuntime` (`RouteManifest` + `LiveSessionManager`).
/// Strictly honors Decision #221: zero duplicated business logic, pure JSON contract projection.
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
    var activeSessions: [LivePlatform: LiveSession] = [:]
    var attachedVMMetadata: [LivePlatform: LiveSession] = [:]
    var busyPlatforms: Set<LivePlatform> = []
    var lastSessionFeedback: String?
    var lastSessionError: String?
    var lastFlowReport: LiveFlowReport?
    var targetBundleId: String = ""
    var settleMs: Int = 500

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

    private let sessionManager: LiveSessionManager
    let captureOutputDirectory: URL

    init(
        manifest: RouteManifest = RouteManifest.gravitasStarter(),
        sessionManager: LiveSessionManager = LiveSessionManager(),
        captureOutputDirectory: URL? = nil
    ) {
        self.manifest = manifest
        self.validationResult = RouteValidator.validate(manifest)
        self.selectedRouteId = manifest.routes.first?.id ?? ""
        self.selectedFlowId = manifest.flows.first?.id
        self.sessionManager = sessionManager
        self.captureOutputDirectory = captureOutputDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".faber", isDirectory: true)
            .appendingPathComponent("live-wall-captures", isDirectory: true)

        let env = ProcessInfo.processInfo.environment
        if let rawAppearance = env["FABER_LAUNCH_APPEARANCE"]?.lowercased(),
           let parsedTheme = LiveTheme.parse(rawAppearance) {
            self.appearance = parsedTheme
        }
        if env["FABER_LAUNCH_DEMO_PIN"] == "1" {
            self.isPinModeEnabled = true
            if manifest.route(id: "chat-populated") != nil {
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
        let manifestURL: URL
        let resolvedRepoURL: URL
        if url.pathExtension.lowercased() == "json" {
            manifestURL = url
            resolvedRepoURL = url.deletingLastPathComponent().deletingLastPathComponent()
        } else {
            manifestURL = RouteManifest.manifestURL(inRepo: url)
            resolvedRepoURL = url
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
        } catch {
            self.repoLoadError = error.localizedDescription
        }
    }

    /// Loads the built-in 12-route / 4-flow Gravitas & Mochie starter manifest.
    func loadGravitasSample() {
        let sample = RouteManifest.gravitasStarter()
        self.manifest = sample
        self.repoURL = nil
        self.validationResult = RouteValidator.validate(sample)
        self.repoLoadError = nil
        self.selectedRouteId = sample.routes.first?.id ?? ""
        self.selectedFlowId = sample.flows.first?.id
        self.activeFlowStepIndex = 0
        self.isShowingFlowAfterState = false
    }

    // MARK: - Route & Flow Stepping

    func selectRoute(_ routeId: String) {
        guard manifest.route(id: routeId) != nil else { return }
        selectedRouteId = routeId
    }

    func selectFlow(_ flowId: String) {
        guard let flow = manifest.flow(id: flowId) else { return }
        selectedFlowId = flowId
        activeFlowStepIndex = 0
        isShowingFlowAfterState = false
        if let firstStep = flow.steps.first {
            selectedRouteId = firstStep.fromRoute
        }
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
    }

    func resolvedDeepLink(for platform: LivePlatform) -> String {
        guard let route = selectedRoute else { return "" }
        let trimmedBase = webBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String? = (platform == .web && !trimmedBase.isEmpty) ? trimmedBase : nil
        return manifest.resolveDeepLink(
            for: route,
            fixture: fixture.rawValue,
            theme: appearance,
            baseURL: base
        )
    }

    func capability(for platform: LivePlatform) -> LiveCapabilityStatus? {
        statusReport?.capabilities.first { $0.platform == platform }
    }

    /// Resolves the effective SSH host for `platform`:
    /// non-empty UI `remoteHost` overrides per-platform `runners.json` profiles (`"local"` forces local),
    /// while an empty `remoteHost` falls back to `sessionManager.runnerRegistry`.
    func resolvedHost(for platform: LivePlatform) -> String? {
        try? sessionManager.runnerRegistry.resolvedHost(for: platform, explicitHost: effectiveRemoteHost)
    }

    /// Formats the capability status label shown in the right-hand `Live Capabilities` inspector.
    func capabilityStatusLabel(for cap: LiveCapabilityStatus) -> String {
        guard cap.implemented else { return "Phase 3" }
        let remoteTarget = (!cap.host.isEmpty && cap.host != "local") ? cap.host : nil
        if cap.available {
            return remoteTarget.map { "Ready (\($0))" } ?? "Ready"
        }
        return remoteTarget.map { "Offline (\($0))" } ?? "Installed: No"
    }

    /// Formats the compact capability badge label shown on each platform surface card.
    func capabilityPillLabel(for cap: LiveCapabilityStatus?, platform: LivePlatform) -> String {
        guard let cap else { return "Tier \(platform.tier)" }
        if cap.implemented && cap.available {
            let remoteTarget = (!cap.host.isEmpty && cap.host != "local") ? cap.host : nil
            return remoteTarget.map { "Ready · \($0)" } ?? "Ready"
        }
        if cap.implemented {
            return "Implemented"
        }
        return "Tier \(cap.tier) Stub"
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

    /// Starts a live session for `platform` via `LiveSessionManager` off `@MainActor`.
    @discardableResult
    func startSession(for platform: LivePlatform, device: String? = nil) async -> LiveSession? {
        let manager = self.sessionManager
        let options = LiveStartOptions(
            device: device,
            posture: posture.devicePosture,
            host: effectiveRemoteHost,
            baseURL: effectiveWebBaseURL,
            bundleId: effectiveBundleId
        )

        busyPlatforms.insert(platform)
        lastSessionError = nil
        defer { busyPlatforms.remove(platform) }

        let result: Result<LiveSession, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.start(platform: platform, options: options) }
        }.value

        switch result {
        case .success(let session):
            activeSessions[platform] = session
            if platform == .macos || platform == .linux {
                attachedVMMetadata[platform] = session
            }
            lastSessionFeedback = "Started \(platform.shortTitle) session (\(session.sessionId))"
            return session
        case .failure(let error):
            lastSessionError = "[\(platform.shortTitle)] \(error.localizedDescription)"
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
        defer { busyPlatforms.remove(platform) }

        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.stop(platform: platform, sessionId: existingId, host: host) }
        }.value

        switch result {
        case .success(let receipt):
            activeSessions.removeValue(forKey: platform)
            attachedVMMetadata.removeValue(forKey: platform)
            #if canImport(Virtualization)
            attachedVirtualMachines.removeValue(forKey: platform)
            #endif
            lastSessionFeedback = receipt.detail
            return receipt
        case .failure(let error):
            lastSessionError = "[\(platform.shortTitle)] \(error.localizedDescription)"
            return nil
        }
    }

    /// Navigates `platform` to `routeId` (or `selectedRoute`) via `LiveSessionManager` off `@MainActor`.
    @discardableResult
    func navigate(to routeId: String? = nil, platform: LivePlatform) async -> LiveActionReceipt? {
        guard let targetRouteId = routeId ?? selectedRoute?.id, !targetRouteId.isEmpty else {
            lastSessionError = "No route selected to navigate."
            return nil
        }
        let manager = self.sessionManager
        let currentManifest = self.manifest
        let currentTheme = self.appearance
        let currentFixture = self.fixture.rawValue
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device

        busyPlatforms.insert(platform)
        lastSessionError = nil
        defer { busyPlatforms.remove(platform) }

        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try manager.navigate(
                    manifest: currentManifest,
                    routeId: targetRouteId,
                    platform: platform,
                    theme: currentTheme,
                    fixture: currentFixture,
                    host: host,
                    device: device
                )
            }
        }.value

        switch result {
        case .success(let receipt):
            selectedRouteId = targetRouteId
            lastSessionFeedback = receipt.detail
            return receipt
        case .failure(let error):
            lastSessionError = "[\(platform.shortTitle)] \(error.localizedDescription)"
            return nil
        }
    }

    /// Captures a live PNG snapshot for `platform` off `@MainActor` and updates `capturedFramePaths[platform]`.
    @discardableResult
    func captureSnapshot(for platform: LivePlatform) async -> LiveCaptureReceipt? {
        let manager = self.sessionManager
        let routeSlug = RuntimeInputSanitizer.sanitizeFilenameComponent(selectedRoute?.id ?? "snapshot")
        let fileName = "\(platform.rawValue)-\(routeSlug)-\(appearance.rawValue)-\(UUID().uuidString.prefix(8).lowercased()).png"
        let outURL = captureOutputDirectory.appendingPathComponent(fileName, isDirectory: false)
        let currentTheme = self.appearance
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device
        let bundleId = effectiveBundleId

        busyPlatforms.insert(platform)
        lastSessionError = nil
        defer { busyPlatforms.remove(platform) }

        let result: Result<LiveCaptureReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try manager.snapshot(
                    platform: platform,
                    outputPath: outURL.path,
                    theme: currentTheme,
                    waylandDisplay: nil,
                    host: host,
                    device: device,
                    bundleId: bundleId
                )
            }
        }.value

        switch result {
        case .success(let receipt):
            capturedFramePaths[platform] = receipt.outputPath
            lastSessionFeedback = "Captured \(platform.shortTitle) frame (\(receipt.bytes) bytes)"
            return receipt
        case .failure(let error):
            lastSessionError = "[\(platform.shortTitle)] \(error.localizedDescription)"
            return nil
        }
    }

    /// Executes a declarative route flow on `platform` off `@MainActor` and updates `capturedFramePaths[platform]`.
    @discardableResult
    func runFlow(flowId: String? = nil, platform: LivePlatform) async -> LiveFlowReport? {
        guard let targetFlowId = flowId ?? selectedFlowId, !targetFlowId.isEmpty else {
            lastSessionError = "No flow selected to run."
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
        let bundleId = effectiveBundleId
        let currentSettleMs = settleMs

        busyPlatforms.insert(platform)
        lastSessionError = nil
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
                    settleMs: currentSettleMs
                )
            }
        }.value

        switch result {
        case .success(let report):
            lastFlowReport = report
            if let lastShot = report.steps.compactMap(\.screenshotPath).last {
                capturedFramePaths[platform] = lastShot
            }
            if report.ok {
                lastSessionFeedback = "Flow '\(report.flowId)' passed on \(platform.shortTitle) (\(report.steps.count) step(s))"
            } else {
                lastSessionError = report.errors.first ?? "Flow '\(report.flowId)' failed on \(platform.shortTitle)."
            }
            return report
        case .failure(let error):
            lastSessionError = "[\(platform.shortTitle)] \(error.localizedDescription)"
            return nil
        }
    }

    // MARK: - Private Runtime Sync Helpers

    private var effectiveRemoteHost: String? {
        let trimmed = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var effectiveWebBaseURL: String? {
        let trimmed = webBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var effectiveBundleId: String? {
        let trimmed = targetBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func applyStatusReport(_ report: LiveStatusReport) {
        statusReport = report
        var syncedSessions: [LivePlatform: LiveSession] = [:]
        var syncedVMs: [LivePlatform: LiveSession] = [:]
        for session in report.activeSessions {
            syncedSessions[session.platform] = session
            if session.platform == .macos || session.platform == .linux {
                syncedVMs[session.platform] = session
            }
        }
        activeSessions = syncedSessions
        attachedVMMetadata = syncedVMs
        #if canImport(Virtualization)
        // Prune any detached VZVirtualMachine references whose platform no longer has an active session.
        for platform in Array(attachedVirtualMachines.keys) where syncedVMs[platform] == nil {
            attachedVirtualMachines.removeValue(forKey: platform)
        }
        #endif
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
        return issue
    }

    func updatePinnedIssueNote(id: UUID, note: String) {
        guard let idx = pinnedIssues.firstIndex(where: { $0.id == id }) else { return }
        pinnedIssues[idx].note = note
    }

    func removePinnedIssue(id: UUID) {
        pinnedIssues.removeAll { $0.id == id }
    }

    func clearPinnedIssues() {
        pinnedIssues.removeAll()
        lastExportFeedback = nil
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
