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

    // MARK: - Runtime Capabilities & Frame Captures

    var statusReport: LiveStatusReport?
    var isRefreshingStatus: Bool = false
    var statusError: String?
    var capturedFramePaths: [LivePlatform: String] = [:]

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

    init(
        manifest: RouteManifest = RouteManifest.gravitasStarter(),
        sessionManager: LiveSessionManager = LiveSessionManager()
    ) {
        self.manifest = manifest
        self.validationResult = RouteValidator.validate(manifest)
        self.selectedRouteId = manifest.routes.first?.id ?? ""
        self.selectedFlowId = manifest.flows.first?.id
        self.sessionManager = sessionManager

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

    // MARK: - Live Status Refresh

    func refreshCapabilities() {
        let host = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveHost: String? = host.isEmpty ? nil : host
        let manager = self.sessionManager
        isRefreshingStatus = true
        statusError = nil

        Task.detached(priority: .userInitiated) {
            let result: Result<LiveStatusReport, Error> = Result {
                try manager.status(host: effectiveHost)
            }
            await MainActor.run {
                self.isRefreshingStatus = false
                switch result {
                case .success(let report):
                    self.statusReport = report
                case .failure(let error):
                    self.statusError = error.localizedDescription
                }
            }
        }
    }

    /// Synchronous capability refresh helper primarily for deterministic unit tests.
    func refreshCapabilitiesSynchronously() {
        let host = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveHost: String? = host.isEmpty ? nil : host
        do {
            self.statusReport = try sessionManager.status(host: effectiveHost)
            self.statusError = nil
        } catch {
            self.statusError = error.localizedDescription
        }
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
