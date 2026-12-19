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

    /// Refreshes active daemon sessions via `FaberDaemonCore` when a daemon bridge is attached.
    @discardableResult
    func syncSessionsFromDaemonBridge() async -> [DaemonSessionSummary] {
        guard let bridge = daemonBridge else { return [] }
        guard let summaries = try? await bridge.listSessions(targetId: nil, platform: nil) else {
            return []
        }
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
        let plan = LiveWallPolicy.session(platform.faberPlatform, missing: isPlatformNotConfigured(platform))
        guard plan.contains(.available) else {
            platformErrors.removeValue(forKey: platform)
            return nil
        }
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

        busyPlatforms.insert(platform)
        defer { busyPlatforms.remove(platform) }
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)

        let generation = wallProjectGeneration
        let result: Result<LiveSession, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.start(platform: platform, options: options, source: "studio") }
        }.value

        let effect = LiveWallPolicy.commit(current: generation == wallProjectGeneration,
                                           success: (try? result.get()) != nil, operation: .start)
        guard effect != .ignore else { return nil }
        switch result {
        case .success(let session):
            activeSessions[platform] = session
            if plan.contains(.attach) {
                attachedVMMetadata[platform] = session
            }
            if plan.contains(.web) {
                webNavigationError = nil
            }
            persistStudioWallState(actionMessage: "Started \(platform.shortTitle) session (\(session.sessionId))")

            if effect == .capture, let capReceipt = await performCapture(for: platform) {
                lastSessionFeedback = "Started \(platform.shortTitle) (\(session.sessionId)) & captured frame (\(capReceipt.bytes) bytes)"
            }
            return session
        case .failure(let error):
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

        let generation = wallProjectGeneration
        let result: Result<LiveActionReceipt, Error> = await Task.detached(priority: .userInitiated) {
            Result { try manager.stop(platform: platform, sessionId: existingId, host: host, source: "studio") }
        }.value

        guard LiveWallPolicy.commit(current: generation == wallProjectGeneration,
                                    success: (try? result.get()) != nil) != .ignore else { return nil }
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
        let plan = LiveWallPolicy.session(platform.faberPlatform, missing: isPlatformNotConfigured(platform))
        guard plan.contains(.available) else {
            platformErrors.removeValue(forKey: platform)
            return nil
        }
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

        busyPlatforms.insert(platform)
        defer { busyPlatforms.remove(platform) }
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)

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

        let effect = LiveWallPolicy.commit(current: generation == wallProjectGeneration,
                                           success: (try? result.get()) != nil, operation: .navigate)
        guard effect != .ignore else { return nil }
        switch result {
        case .success(let receipt):
            selectedRouteId = targetRouteId
            if plan.contains(.web) {
                webNavigationError = nil
            }
            lastSessionFeedback = receipt.detail
            applyActiveSessions(manager.loadActiveSessions())
            persistStudioWallState(actionMessage: receipt.detail)

            if effect == .capture, let capReceipt = await performCapture(for: platform) {
                lastSessionFeedback = "Navigated \(platform.shortTitle) -> '\(targetRouteId)' (\(capReceipt.bytes) bytes)"
            }
            return receipt
        case .failure(let error):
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
        let plan = LiveWallPolicy.session(platform.faberPlatform, missing: isPlatformNotConfigured(platform))
        guard plan.contains(.available) else {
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
        guard WorkbenchWorkflow.allows(.wallInput, busy: isPlatformBusy(platform), web: platform == .web, pin: isPinModeEnabled) else {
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

        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)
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

        let effect = LiveWallPolicy.commit(current: generation == wallProjectGeneration,
                                           success: (try? result.get()) != nil, operation: .input)
        guard effect != .ignore else { return nil }
        switch result {
        case .success(let receipt):
            if tapSettleNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: tapSettleNanoseconds)
            }
            guard generation == wallProjectGeneration else { return nil }
            if effect == .capture, await performCapture(for: platform) != nil {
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

    func performCapture(for platform: LivePlatform) async -> LiveCaptureReceipt? {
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

        guard LiveWallPolicy.commit(current: generation == wallProjectGeneration,
                                    success: (try? result.get()) != nil) != .ignore else { return nil }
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

        busyPlatforms.insert(platform)
        lastSessionError = nil
        platformErrors.removeValue(forKey: platform)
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

        guard LiveWallPolicy.commit(current: generation == wallProjectGeneration,
                                    success: (try? result.get()) != nil) != .ignore else { return nil }
        switch result {
        case .success(let report):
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
        let targets = orderedSelectedPlatforms.filter {
            LiveWallPolicy.session($0.faberPlatform, missing: isPlatformNotConfigured($0)).contains(.available)
        }
        let generation = wallProjectGeneration
        for platform in targets {
            guard generation == wallProjectGeneration else { return }
            _ = await runFlow(flowId: flowId, platform: platform)
        }
    }
}
#endif
