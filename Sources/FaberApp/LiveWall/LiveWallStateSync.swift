#if DirectStudio && !FABER_APP_STORE
import FaberRuntime
import Foundation

// MARK: - Repository Loading, Shared State Sync & Stale Error Reconciliation

extension LiveWallViewModel {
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
    func loadRepositoryInternal(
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

    func restoreLastOpenedRepositoryIfAvailable() {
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

    func applySharedWallState(_ state: LiveWallState) {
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

    func applyActiveSessions(_ sessions: [LiveSession]) {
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

    func persistStudioWallState(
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

    func recordStudioFrameSuccess(_ receipt: LiveCaptureReceipt, platform: LivePlatform) {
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

    func recordStudioFrameError(_ errorMessage: String, platform: LivePlatform) {
        recordStudioError(platform: platform, action: "capture", message: errorMessage, updateFrameError: true)
    }

    func clearStudioPlatformError(_ platform: LivePlatform, actionMessage: String? = nil) {
        _ = try? sessionManager.liveWallStateStore.update { state in
            state.clearPlatformError(platform, actionMessage: actionMessage)
        }
        lastWallStateModToken = sessionManager.liveWallStateStore.modificationToken()
        lastSessionsModToken = sessionManager.sessionsModificationToken()
    }

    func recordStudioError(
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

    func applyStatusReport(_ report: LiveStatusReport) {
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
}
#endif
