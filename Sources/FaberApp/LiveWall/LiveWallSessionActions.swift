#if DirectStudio && !FABER_APP_STORE
import CoreGraphics
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
#if canImport(Virtualization)
import Virtualization
#endif

// MARK: - Live Session, Status, Interactive Input, Capture & Flow Actions

extension LiveWallViewModel {
    private func begin(_ operation: LiveWallPolicy.Operation, on platform: LivePlatform) -> Bool {
        guard LiveWallPolicy.begin(operation, busy: busyPlatforms.contains(platform),
                                   missing: isPlatformNotConfigured(platform)) else { return false }
        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)
        return true
    }

    private func complete<T>(_ result: Result<T, Error>, operation: LiveWallPolicy.Operation,
                             platform: LivePlatform, generation: UUID, action: String,
                             validate: (T) -> (Bool, String)) -> (T, LiveWallPolicy.Effects)? {
        let valid: Bool
        let message: String
        switch result {
        case .success(let value): (valid, message) = validate(value)
        case .failure(let error): (valid, message) = (false, error.localizedDescription)
        }
        switch LiveWallPolicy.completion(operation, current: generation == wallProjectGeneration, valid: valid) {
        case .stale: return nil
        case .report:
            let error = message.isEmpty ? "The adapter did not confirm \(action)." : message
            platformErrors[platform] = error
            lastSessionError = "[\(platform.shortTitle)] \(error)"
            recordStudioError(platform: platform, action: action, message: error)
            return nil
        case .apply(let effects):
            guard case .success(let value) = result else { return nil }
            return (value, effects)
        }
    }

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
        guard LiveWallPolicy.attach(platform.faberPlatform) else { return }
        attachedVirtualMachines[platform] = vm
    }
    #endif

    struct Probe {
        let id = UUID()
        let project: UUID
        let host: String?
    }

    func beginProbe() -> Probe {
        let probe = Probe(project: wallProjectGeneration, host: effectiveRemoteHost)
        statusTicket = probe.id
        isRefreshingStatus = true
        return probe
    }

    func finishProbe(_ probe: Probe, report: LiveStatusReport?, error: String?) {
        let issue = error ?? report?.liveErrors.readError
        let action = LiveWallPolicy.refreshReply(ticket: probe.id == statusTicket,
            project: probe.project == wallProjectGeneration, host: probe.host == effectiveRemoteHost,
            failed: issue != nil || report == nil)
        guard action != .superseded else { return }
        isRefreshingStatus = false
        switch action {
        case .apply:
            guard let report else { return }
            statusError = nil
            applyStatusReport(report)
            syncFromSharedStateIfAvailable(force: false)
        case .report:
            statusError = issue ?? "The status probe returned no report."
            _ = readSharedSessions(token: sessionManager.sessionsModificationToken())
        case .discard, .superseded: break
        }
    }

    func refreshStatus() async {
        let probe = beginProbe()
        let manager = sessionManager
        do {
            let report = try await Task.detached(priority: .userInitiated) {
                try manager.status(host: probe.host)
            }.value
            finishProbe(probe, report: report, error: nil)
        } catch {
            finishProbe(probe, report: nil, error: error.localizedDescription)
        }
    }

    func refreshCapabilities() {
        Task {
            await refreshStatus()
        }
    }

    /// Synchronous capability refresh helper primarily for deterministic unit tests.
    func refreshCapabilitiesSynchronously() {
        let probe = beginProbe()
        do {
            finishProbe(probe, report: try sessionManager.status(host: probe.host), error: nil)
        } catch {
            finishProbe(probe, report: nil, error: error.localizedDescription)
        }
    }

    /// Refreshes active daemon sessions via `FaberDaemonCore` when a daemon bridge is attached.
    @discardableResult
    func syncSessionsFromDaemonBridge() async -> [DaemonSessionSummary] {
        guard let bridge = daemonBridge else { return [] }
        let probe = Probe(project: wallProjectGeneration, host: effectiveRemoteHost)
        listTicket = probe.id
        func reply(failed: Bool) -> LiveWallPolicy.RefreshReply {
            LiveWallPolicy.refreshReply(ticket: probe.id == listTicket, project: probe.project == wallProjectGeneration,
                                        host: probe.host == effectiveRemoteHost, failed: failed)
        }
        let summaries: [DaemonSessionSummary]
        do {
            summaries = try await bridge.listSessions(targetId: nil, platform: nil)
        } catch {
            guard reply(failed: true) == .report else { return [] }
            statusError = error.localizedDescription
            recordStudioError(platform: nil, action: "session.list", message: error.localizedDescription,
                              updateFrameError: false)
            return []
        }
        guard reply(failed: false) == .apply else { return [] }
        for summary in summaries {
            guard let platform = LivePlatform.parse(summary.platform) else { continue }
            selectedPlatforms.insert(platform)
        }
        return summaries
    }

    /// Starts a live session for `platform` via `LiveSessionManager` off `@MainActor`
    /// and automatically captures an initial PNG frame (surfacing capture errors inside the card).
    @discardableResult
    func startSession(for platform: LivePlatform, device: String? = nil) async -> LiveSession? {
        let plan = LiveWallPolicy.session(platform.faberPlatform)
        let manager = self.sessionManager
        let resolvedBaseURL: String? = plan.contains(.web)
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

        guard begin(.start, on: platform) else { return nil }
        defer { busyPlatforms.remove(platform) }

        let generation = wallProjectGeneration
        let result: Result<LiveSession, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.start(platform: platform, options: options, source: "studio") }
        }.value

        guard let (session, effects) = complete(result, operation: .start, platform: platform,
            generation: generation, action: "start", validate: {
            (LiveWallPolicy.receipt(ok: !$0.sessionId.isEmpty, same: $0.platform == platform), "Invalid session acknowledgement.")
        }), effects.contains(.bind) else { return nil }
        activeSessions[platform] = session
        if plan.contains(.attach) {
            attachedVMMetadata[platform] = session
        }
        if plan.contains(.web) {
            webNavigationError = nil
        }
        if effects.contains(.persist) {
            persistStudioWallState(actionMessage: "Started \(platform.shortTitle) session (\(session.sessionId))")
        }

        if LiveWallPolicy.proceed(current: generation == wallProjectGeneration, pending: effects.contains(.capture)), let capReceipt = await performCapture(for: platform) {
            lastSessionFeedback = "Started \(platform.shortTitle) (\(session.sessionId)) & captured frame (\(capReceipt.bytes) bytes)"
        }
        return session
    }

    /// Stops the active live session for `platform` via `LiveSessionManager` off `@MainActor`.
    @discardableResult
    func stopSession(for platform: LivePlatform) async -> LiveActionReceipt? {
        let manager = self.sessionManager
        let existingId = activeSessions[platform]?.sessionId
        let host = effectiveRemoteHost

        guard begin(.stop, on: platform) else { return nil }
        defer { busyPlatforms.remove(platform) }

        let generation = wallProjectGeneration
        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.stop(platform: platform, sessionId: existingId, host: host, source: "studio") }
        }.value

        guard let (receipt, effects) = complete(result, operation: .stop, platform: platform,
            generation: generation, action: "stop", validate: {
            (LiveWallPolicy.receipt(ok: $0.ok, same: $0.platform == platform), $0.detail)
        }), effects.contains(.detach) else { return nil }
        activeSessions.removeValue(forKey: platform)
        attachedVMMetadata.removeValue(forKey: platform)
        #if canImport(Virtualization)
        attachedVirtualMachines.removeValue(forKey: platform)
        #endif
        lastSessionFeedback = receipt.detail
        clearStudioPlatformError(platform, actionMessage: receipt.detail)
        return receipt
    }

    /// Navigates `platform` to `routeId` (or `selectedRoute`) via `LiveSessionManager` off `@MainActor`
    /// and automatically captures an updated live PNG frame.
    @discardableResult
    func navigate(to routeId: String? = nil, platform: LivePlatform) async -> LiveActionReceipt? {
        let plan = LiveWallPolicy.session(platform.faberPlatform)
        guard let targetRouteId = LiveWallPolicy.selection(routeId, fallback: selectedRoute?.id) else {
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
        let explicitBase = plan.contains(.web) ? effectiveWebBaseURL : nil
        let currentRepoPath = repoURL?.standardizedFileURL.path
        let hostWindowOptIn = allowHostWindow

        guard begin(.navigate, on: platform) else { return nil }
        defer { busyPlatforms.remove(platform) }

        let generation = wallProjectGeneration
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

        guard let (receipt, effects) = complete(result, operation: .navigate, platform: platform,
            generation: generation, action: "navigate", validate: {
            (LiveWallPolicy.receipt(ok: $0.ok, same: $0.platform == platform), $0.detail)
        }), effects.contains(.route) else { return nil }
        selectedRouteId = targetRouteId
        if plan.contains(.web) {
            webNavigationError = nil
        }
        lastSessionFeedback = receipt.detail
        guard readSharedSessions(token: manager.sessionsModificationToken()) else { return nil }
        if effects.contains(.persist) { persistStudioWallState(actionMessage: receipt.detail) }

        if LiveWallPolicy.proceed(current: generation == wallProjectGeneration, pending: effects.contains(.capture)), let capReceipt = await performCapture(for: platform) {
            lastSessionFeedback = "Navigated \(platform.shortTitle) -> '\(targetRouteId)' (\(capReceipt.bytes) bytes)"
        }
        return receipt
    }

    /// Captures a live PNG snapshot for `platform` off `@MainActor` and updates `capturedFramePaths[platform]`.
    @discardableResult
    func captureSnapshot(for platform: LivePlatform) async -> LiveCaptureReceipt? {
        guard begin(.capture, on: platform) else { return nil }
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
        guard LiveWallPolicy.begin(.input, busy: isPlatformBusy(platform), missing: isPlatformNotConfigured(platform)),
              WorkbenchWorkflow.allows(.wallInput, busy: isPlatformBusy(platform), web: platform == .web, pin: isPinModeEnabled) else {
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
        guard WorkbenchWorkflow.allows(.wallInput, busy: isPlatformBusy(platform), web: platform == .web) else { return nil }

        let manager = self.sessionManager
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device
        let hostWindowOptIn = allowHostWindow

        guard begin(.input, on: platform) else { return nil }
        defer {
            busyPlatforms.remove(platform)
            if let feedbackId, tapFeedbacks[platform]?.id == feedbackId {
                tapFeedbacks.removeValue(forKey: platform)
            }
        }

        let generation = wallProjectGeneration
        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                switch action {
                case .tap(let x?, let y?, let target) where LiveWallPolicy.directTap(
                    direct: target == nil, x: Int(exactly: x.rounded()) != nil, y: Int(exactly: y.rounded()) != nil):
                    return try manager.tap(
                        platform: platform,
                        x: Int(x.rounded()),
                        y: Int(y.rounded()),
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

        guard let (receipt, effects) = complete(result, operation: .input, platform: platform,
            generation: generation, action: action.actionName, validate: {
            (LiveWallPolicy.receipt(ok: $0.ok, same: $0.platform == platform), $0.detail)
        }), effects.contains(.settle) else { return nil }
        if tapSettleNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: tapSettleNanoseconds)
        }
        guard LiveWallPolicy.proceed(current: generation == wallProjectGeneration) else { return nil }
        if LiveWallPolicy.proceed(current: generation == wallProjectGeneration, pending: effects.contains(.capture)), await performCapture(for: platform) != nil {
            lastSessionFeedback = successMessage
        }
        return receipt
    }

    func performCapture(for platform: LivePlatform) async -> LiveCaptureReceipt? {
        let scene = (selectedRouteId, fixture, posture)
        let session = activeSessions[platform]?.sessionId
        let manager = self.sessionManager
        let routeSlug = RuntimeInputSanitizer.sanitizeFilenameComponent(selectedRoute?.id ?? "snapshot")
        let fileName = "\(platform.rawValue)-\(routeSlug)-\(appearance.rawValue)-\(UUID().uuidString.prefix(8).lowercased()).png"
        let outURL = captureOutputDirectory.appendingPathComponent(fileName, isDirectory: false)
        let currentTheme = self.appearance
        let host = effectiveRemoteHost
        let device = activeSessions[platform]?.device
        let bundleId = effectiveBundleId(for: platform)
        let captureURL: String? = LiveWallPolicy.session(platform.faberPlatform).contains(.captureURL)
            ? resolvedDeepLink(for: platform)
            : nil
        let currentRepoPath = repoURL?.standardizedFileURL.path
        let hostWindowOptIn = allowHostWindow

        let generation = wallProjectGeneration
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

        guard LiveWallPolicy.captureReply(project: generation == wallProjectGeneration,
            scene: scene == (selectedRouteId, fixture, posture) && appearance == currentTheme,
            runner: host == effectiveRemoteHost && hostWindowOptIn == allowHostWindow && bundleId == effectiveBundleId(for: platform),
            session: session == activeSessions[platform]?.sessionId) else { return nil }
        guard let (receipt, effects) = complete(result, operation: .capture, platform: platform,
            generation: generation, action: "capture", validate: {
            (LiveWallPolicy.receipt(ok: $0.ok, same: $0.platform == platform, bytes: $0.bytes, path: $0.outputPath),
             $0.note ?? "No frame was captured.")
        }), effects.contains(.frame) else { return nil }
        platformErrors.removeValue(forKey: platform)
        capturedFramePaths[platform] = receipt.outputPath
        capturedFrameTimestamps[platform] = Date()
        lastSessionFeedback = "Captured \(platform.shortTitle) frame (\(receipt.bytes) bytes)"
        recordStudioFrameSuccess(receipt, platform: platform)
        return receipt
    }

    /// Executes a declarative route flow on `platform` off `@MainActor` and updates `capturedFramePaths[platform]`.
    @discardableResult
    func runFlow(flowId: String? = nil, platform: LivePlatform) async -> LiveFlowReport? {
        guard let targetFlowId = LiveWallPolicy.selection(flowId, fallback: selectedFlowId) else {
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

        guard begin(.flow, on: platform) else { return nil }
        defer { busyPlatforms.remove(platform) }

        let generation = wallProjectGeneration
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

        guard let (report, effects) = complete(result, operation: .flow, platform: platform,
            generation: generation, action: "flow", validate: {
            (LiveWallPolicy.receipt(ok: $0.flowId == targetFlowId, same: $0.platform == platform),
             "Unexpected flow acknowledgement.")
        }), effects.contains(.flow) else { return nil }
        lastFlowReport = report
        let shot = report.steps.compactMap(\.screenshotPath).last
        let resultPlan = LiveWallPolicy.flow(ok: report.ok, shot: shot != nil, error: !report.errors.isEmpty)
        if resultPlan.contains(.frame), let lastShot = shot {
            capturedFramePaths[platform] = lastShot
            capturedFrameTimestamps[platform] = Date()
        }
        if resultPlan.contains(.passed) {
            platformErrors.removeValue(forKey: platform)
            lastSessionFeedback = "Flow '\(report.flowId)' passed on \(platform.shortTitle) (\(report.steps.count) step(s))"
            clearStudioPlatformError(platform, actionMessage: lastSessionFeedback)
        } else {
            let err = resultPlan.contains(.fallback) ? "Flow '\(report.flowId)' failed on \(platform.shortTitle)." : (report.errors.first ?? "")
            platformErrors[platform] = err
            lastSessionError = err
            recordStudioError(platform: platform, action: "flow", message: err)
        }
        return report
    }

    /// Executes the selected declarative flow across all configured active platforms in `orderedSelectedPlatforms`.
    func runFlowAcrossSelectedPlatforms(flowId: String? = nil) async {
        let targets = orderedSelectedPlatforms.filter {
            LiveWallPolicy.session($0.faberPlatform, missing: isPlatformNotConfigured($0)).contains(.available)
        }
        let generation = wallProjectGeneration
        for platform in targets {
            guard LiveWallPolicy.proceed(current: generation == wallProjectGeneration) else { return }
            _ = await runFlow(flowId: flowId, platform: platform)
        }
    }
}
#endif
