#if DirectStudio && !FABER_APP_STORE
import FaberRuntime
import FaberProtocol
import Foundation

// MARK: - Repository Loading, Shared State Sync & Stale Error Reconciliation

extension LiveWallViewModel {
    /// Loads `contracts/faber.routes.json` from a repository directory (or directly from a `.json` file URL).
    func loadRepository(at url: URL) {
        loadRepositoryInternal(at: url, persistToSharedState: true, applyManifestDefaults: true, deliberate: true)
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
        applyManifestDefaults: Bool,
        deliberate: Bool = false
    ) -> Bool {
        let location = LiveWallPolicy.location(url)
        let manifestURL = location.source ?? RouteManifest.manifestURL(inRepo: location.root)
        do {
            let loaded = try RouteManifest.load(from: manifestURL)
            install(loaded, root: location.root, source: url.standardizedFileURL,
                    path: manifestURL.path, defaults: applyManifestDefaults)
            if persistToSharedState {
                persistStudioWallState(actionMessage: "Loaded repository '\(loaded.app)'", clearBannerError: true, deliberate: deliberate, restoring: !deliberate)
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

    private func install(_ loaded: RouteManifest, root: URL? = nil, source: URL? = nil,
                         path: String? = nil, defaults: Bool = false) {
        let plan = LiveWallPolicy.install(repository: source != nil, defaults: defaults,
                                          web: loaded.effectiveDefaultWebBaseURL,
                                          bundle: loaded.effectiveDefaultMacOSBundleID)
        wallProjectGeneration = UUID()
        manifest = loaded
        repoURL = root
        openedRouteManifest = path
        validationResult = RouteValidator.validate(loaded, manifestPath: path)
        repoLoadError = nil
        selectedRouteId = loaded.routes.first?.id ?? ""
        selectedFlowId = loaded.flows.first?.id
        activeFlowStepIndex = 0
        isShowingFlowAfterState = false
        if plan.remember {
            userDefaults.set(source?.path, forKey: Self.lastOpenedRepoDefaultsKey)
        } else {
            userDefaults.removeObject(forKey: Self.lastOpenedRepoDefaultsKey)
        }
        if let web = plan.web {
            webBaseURL = web
            webNavigationError = nil
        }
        if let bundle = plan.bundle { targetBundleId = bundle }
    }

    func loadSample() {
        install(.sampleStarter())
        persistStudioWallState(actionMessage: "Loaded Sample App starter", clearRepository: true, deliberate: true)
    }

    private var savedRepository: URL? {
        LiveWallPolicy.setting(userDefaults.string(forKey: Self.lastOpenedRepoDefaultsKey))
            .map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    func restoreLastOpenedRepositoryIfAvailable() {
        guard let savedURL = savedRepository else { return }
        let location = LiveWallPolicy.location(savedURL)
        let manifestURL = location.source ?? RouteManifest.manifestURL(inRepo: location.root)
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
        let wallChanged = LiveWallPolicy.sync(force: force, present: wallToken != nil, changed: wallToken != lastWallStateModToken)
        let sessionsChanged = LiveWallPolicy.sync(force: force, present: sessionsToken != nil, changed: sessionsToken != lastSessionsModToken)

        guard wallChanged || sessionsChanged else { return }

        if wallChanged {
            do {
                if let state = try sessionManager.liveWallStateStore.readIfPresent() {
                    guard applySharedWallState(state) else { return }
                    lastWallStateModToken = wallToken
                }
            } catch {
                lastSessionError = error.localizedDescription
                return
            }
        } else if wallToken == nil {
            lastWallStateModToken = nil
        }

        if sessionsChanged || sessionReadError != nil {
            _ = readSharedSessions(token: sessionsToken)
        }
    }

    @discardableResult
    func readSharedSessions(token: String?) -> Bool {
        let snapshot: [LiveSession]
        do {
            snapshot = try sessionManager.readActiveSessions()
        } catch {
            let message = error.localizedDescription
            let plan = LiveWallPolicy.sessionRead(error: message, previous: sessionReadError)
            lastSessionError = message
            if plan == .report, writeWallState({ state in
                state.recordError(platform: nil, source: "studio", action: "session.read",
                                  message: message, updateFrameError: false)
            }) != nil {
                sessionReadError = message
            }
            return false
        }
        if LiveWallPolicy.sessionRead(error: nil, previous: sessionReadError) == .recover {
            guard writeWallState({ state in
                if let banner = state.lastBannerError, banner.source == "studio",
                   banner.action == "session.read", banner.message == sessionReadError {
                    state.clearBannerErrorIfMatching(platform: nil)
                }
            }) != nil else { return false }
            if lastSessionError == sessionReadError { lastSessionError = nil }
            sessionReadError = nil
        }
        applyActiveSessions(snapshot)
        lastSessionsModToken = token
        return true
    }

    @discardableResult
    func applySharedWallState(_ state: LiveWallState) -> Bool {
        if let repoPath = LiveWallPolicy.setting(state.repoPath) {
            let incomingURL = URL(fileURLWithPath: repoPath).standardizedFileURL
            let declared = LiveWallPolicy.setting(state.manifestPath).map { URL(fileURLWithPath: $0).standardizedFileURL }
            let saved = savedRepository.map(LiveWallPolicy.location)
            let savedSource = saved?.root.path == incomingURL.path ? saved?.source : nil
            let fallback = RouteManifest.manifestURL(inRepo: incomingURL)
            let source: URL
            switch AdapterWorkflow.sourceChoice(bound: declared != nil,
                matches: declared.map { LiveWallPolicy.location($0).root.path == incomingURL.path } == true,
                saved: savedSource != nil, exists: savedSource.map { FileManager.default.fileExists(atPath: $0.path) } == true) {
            case .reject:
                repoLoadError = "The selected manifest does not belong to the shared repository."
                return false
            case .bound: source = declared ?? fallback
            case .saved: source = savedSource ?? fallback
            case .root: source = fallback
            }
            let changed = repoURL?.standardizedFileURL.path != incomingURL.path || source.path != openedRouteManifest
            var action = LiveWallPolicy.snapshot(changed: changed)
            if action == .load {
                let loaded = loadRepositoryInternal(at: source.path == fallback.path ? incomingURL : source,
                                                    persistToSharedState: false, applyManifestDefaults: true)
                action = LiveWallPolicy.snapshot(changed: changed, loaded: loaded)
            }
            // Keep the previous project's pins and leave the file token pending on failure.
            guard action == .apply else { return false }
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
        if let incomingBase = LiveWallPolicy.setting(state.webBaseURL) {
            if webBaseURL != incomingBase {
                webBaseURL = incomingBase
                webNavigationError = nil
            }
        }
        if let incomingBundle = LiveWallPolicy.setting(state.targetBundleId) {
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
            switch LiveWallPolicy.restore(error: frame.error, path: frame.path) {
            case .error: platformErrors[platform] = frame.error
            case .clearError: platformErrors.removeValue(forKey: platform)
            case .show:
                platformErrors.removeValue(forKey: platform)
                capturedFramePaths[platform] = frame.path
                capturedFrameTimestamps[platform] = Date()
            }
        }

        if let sharedPins = state.pinnedIssues {
            pinnedIssues = sharedPins
        }

        switch LiveWallPolicy.banner(structured: state.lastBannerError != nil,
            legacy: state.lastErrorMessage, action: state.lastActionMessage) {
        case .structured:
            if let error = state.lastBannerError {
                if error.source == "studio", error.action == "session.read" { sessionReadError = error.message }
                lastSessionError = error.platform.map { "[\($0.shortTitle)] \(error.message)" } ?? error.message
            }
        case .legacy: lastSessionError = state.lastErrorMessage
        case .feedback:
            lastSessionError = nil
            lastSessionFeedback = state.lastActionMessage
        case .clear: lastSessionError = nil
        }
        return true
    }

    func applyActiveSessions(_ sessions: [LiveSession]) {
        var syncedSessions: [LivePlatform: LiveSession] = [:]
        var syncedVMs: [LivePlatform: LiveSession] = [:]
        for session in sessions {
            syncedSessions[session.platform] = session
            selectedPlatforms.insert(session.platform)
            if LiveWallPolicy.attach(session.platform.faberPlatform) {
                syncedVMs[session.platform] = session
            }
            switch LiveWallPolicy.metadata(platform: session.platform.faberPlatform,
                web: effectiveWebBaseURL != nil, mac: effectiveBundleId != nil) {
            case .skip: break
            case .baseURL:
                if let base = RouteManifest.normalizedWebBaseURL(session.metadata["baseURL"]) {
                    webBaseURL = base
                }
            case .bundle:
                if let bundle = session.metadata["bundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !bundle.isEmpty { targetBundleId = bundle }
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

    @discardableResult
    func writeWallState(_ edit: (inout LiveWallState) throws -> Void, deliberate: Bool = false, restoring: Bool = false) -> LiveWallState? {
        do {
            let receipt = try sessionManager.liveWallStateStore.update { state in
                let sameManifest = state.manifestPath == nil || state.manifestPath == openedRouteManifest
                guard LiveWallPolicy.publish(deliberate: deliberate, repoPath: state.repoPath, current: restoring ? nil : repoURL),
                      deliberate || sameManifest else {
                    throw NSError(domain: "Faber.LiveWall", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "The shared project changed. Reload it before saving."
                    ])
                }
                try edit(&state)
            }
            wallWriteFailed = false
            // Only a successful read may acknowledge a token from another process.
            lastWallStateModToken = nil
            return receipt
        } catch {
            wallWriteFailed = true
            lastSessionError = "Could not save Live Wall state: \(error.localizedDescription)"
            return nil
        }
    }

    func persistStudioWallState(
        actionMessage: String? = nil,
        clearBannerError: Bool = false,
        clearRepository: Bool = false,
        deliberate: Bool = false,
        restoring: Bool = false
    ) {
        writeWallState({ state in
            state.manifestPath = openedRouteManifest
            if clearRepository {
                state.repoPath = nil
            } else if let repoPath = repoURL?.standardizedFileURL.path {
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
        }, deliberate: deliberate, restoring: restoring)
    }

    func recordStudioFrameSuccess(_ receipt: LiveCaptureReceipt, platform: LivePlatform) {
        writeWallState { state in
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
    }

    func clearStudioPlatformError(_ platform: LivePlatform, actionMessage: String? = nil) {
        writeWallState { state in
            state.clearPlatformError(platform, actionMessage: actionMessage)
        }
    }

    func recordStudioError(
        platform: LivePlatform?,
        action: String,
        message: String,
        updateFrameError: Bool = true
    ) {
        writeWallState { state in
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
        if LiveWallPolicy.clearError(cleared: clearedAny, remaining: !platformErrors.isEmpty, failed: wallWriteFailed) {
            lastSessionError = nil
        }
    }

    /// Reconciles local UI errors when the user changes `allowHostWindow` or `remoteHost`.
    func handleRunnerConfigChanged() {
        if let macErr = platformErrors[.macos],
           LiveWallPolicy.runnerError(macErr) {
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
        LiveWallPolicy.stale(errorMessage, missing: isNotConfigured(capability: capability),
                             available: capability.available, mac: capability.platform == .macos,
                             allow: allowHostWindow, host: capability.host)
    }
}
#endif
