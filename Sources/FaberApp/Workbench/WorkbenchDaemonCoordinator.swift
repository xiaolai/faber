import FaberConformance
import FaberProtocol
import Foundation

// MARK: - Daemon Stream, In-Process Audits, Scenario Broadcast & Audit Orchestration

extension WorkbenchViewModel {
    static let appStoreLiveRuntimeGuidance =
        "Live VM streaming (tart, limactl, qemu, adb, playwright) requires the companion Faber CLI runtime outside Mac App Store App Sandbox. Use Static & Asset Audit, Review artifacts, Compare, Design Atlas, and App Icon right here."

    /// Runs an in-process Static Design-System Audit + Asset-Binary Audit (`FaberConformance.InProcessStaticAuditor`)
    /// directly inside the app process (zero subprocesses; works identically in App Store Sandbox and Direct builds).
    @discardableResult
    func runInProcessStaticAndAssetAudit(for targetId: String? = nil) async -> InProcessAuditResult? {
        guard let repoURL = projectURL else {
            lastStaticAuditSummary = "Open a project folder (⌘O) to run Static & Asset Audits."
            return nil
        }
        guard let target = targetId.flatMap({ targetState(id: $0) }) ?? focusedTarget else {
            return nil
        }

        isRunningStaticAudit = true
        defer { isRunningStaticAudit = false }

        let platform = target.platform
        let paths = manifest.targets[target.id]?.sourcePaths ?? []
        let desktop = target.desktop
        let id = target.id
        if desktop != nil && paths.isEmpty {
            lastStaticAuditSummary = "Declare sourcePaths for \(target.displayTitle) in the project manifest."
            return nil
        }
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let auditor = InProcessStaticAuditor()
                if let desktop {
                    return try auditor.auditClient(at: repoURL, id: id, desktop: desktop, paths: paths)
                }
                return try auditor.auditProject(at: repoURL, platform: platform)
            }.value
            guard projectURL == repoURL else { return nil }
            updateAuditReceipt(result.receipt, for: target.id)
            let scope = desktop == nil ? "" : " · Static checks only"
            lastStaticAuditSummary = "\(target.displayTitle) · \(result.sourceFilesScanned) source · \(result.assetFilesScanned) assets · \(result.receipt.findings.count) finding(s)\(scope)"
            return result
        } catch {
            let msg = "Static audit error: \(error.localizedDescription)"
            lastStaticAuditSummary = msg
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "workbench.staticAudit",
                platform: platform.rawValue,
                message: msg
            )
            return nil
        }
    }

    func connectAndSyncWithDaemon() async {
        if WorkbenchMode.isAppStoreBuild {
            daemonConnected = false
            daemonError = nil
            return
        }
        startMediaConsumerIfNeeded()
        let manifestURL = sessionManifestURL
        do {
            let sessions = try await daemonClient.listSessions(targetId: nil, platform: nil)
            guard sessionManifestURL == manifestURL else { return }
            applyDaemonSessions(sessions, preservingErrors: false)
            await refreshRuntimeCapabilities()

            for session in sessions where targetState(id: session.targetId)?.sessionId == session.session {
                if targetState(id: session.targetId)?.isAsleep == false {
                    await subscribePreview(targetId: session.targetId, session: session.session)
                }
            }

            if let focused = focusedTarget, let sid = focused.sessionId, focused.linuxRefreshError == nil, focused.mediaError == nil,
               sessions.contains(where: { $0.session == sid && $0.epoch == focused.epoch }) {
                await refreshInspectionAndAudit(targetId: focused.id, sessionId: sid, epoch: focused.epoch)
            }
            let project = manifest.project.id
            if let remotePins = try? await daemonClient.listPins(projectId: project),
               project == manifest.project.id, sessionManifestURL == manifestURL {
                pins.removeAll { $0.projectId == project && !unsyncedPinIDs.contains($0.pinId) }
                pins += remotePins.filter { $0.projectId == project && !unsyncedPinIDs.contains($0.pinId) }
            }
        } catch {
            daemonConnected = false
            daemonError = error.localizedDescription
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "workbench.daemon",
                rpcMethod: "session.list",
                message: error.localizedDescription
            )
        }
    }

    func refreshRuntimeCapabilities() async {
        guard let capabilities = try? await daemonClient.runtimeCapabilities() else {
            return
        }
        applyRuntimeCapabilities(capabilities)
    }

    private func applyRuntimeCapabilities(_ capabilities: [FaberPlatform: DaemonRuntimeCapability]) {
        for idx in targets.indices {
            if let capability = capabilities[targets[idx].platform] {
                // A platform probe cannot attest that either named guest is ready.
                if targets[idx].desktop != nil,
                   targets[idx].runtimeStatus != nil || capability.status == "VERIFIED" { continue }
                targets[idx].runtimeStatus = capability.status
                targets[idx].runtimeRemediation = capability.remediation
            }
        }
    }

    @discardableResult
    func refreshSessionsFromDaemon(preservingErrors: Bool = true) async -> Bool {
        do {
            let sessions = try await daemonClient.listSessions(targetId: nil, platform: nil)
            applyDaemonSessions(sessions, preservingErrors: preservingErrors)
            return true
        } catch {
            if !preservingErrors {
                daemonConnected = false
                daemonError = error.localizedDescription
                FaberErrorLog.log(
                    level: .error,
                    source: .app,
                    component: "workbench.daemon",
                    rpcMethod: "session.list",
                    message: error.localizedDescription
                )
            }
            return false
        }
    }

    private func matchesProject(_ session: DaemonSessionSummary, target: WorkbenchTargetState) -> Bool {
        guard session.resolvedPlatform == target.platform else { return false }
        if let desktop = target.desktop, session.device != desktop.defaultDevice { return false }
        if target.desktop == nil, LinuxDesktop.allCases.contains(where: { session.device == $0.defaultDevice }) { return false }
        // Older daemons lack the manifest path. Never guess a Linux profile by ID alone.
        guard let path = session.manifestPath, !path.isEmpty else {
            return target.desktop == nil || target.sessionId == session.session
        }
        guard let expected = sessionManifestURL else { return false }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            == expected.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func applyDaemonSessions(_ sessions: [DaemonSessionSummary], preservingErrors: Bool) {
        daemonConnected = true
        daemonError = nil

        var matchedTargetIds = Set<String>()
        for session in sessions {
            if let idx = targets.firstIndex(where: { $0.id == session.targetId }),
               matchesProject(session, target: targets[idx]) {
                let captureKind = session.resolvedCaptureKind
                let status = session.resolvedStatus.lowercased()
                matchedTargetIds.insert(targets[idx].id)
                // session.list can lag a completed target.set. Preserve the newer route,
                // viewport and epoch rather than using old coordinates on a current frame.
                if targets[idx].sessionId == session.session && targets[idx].epoch > session.epoch { continue }
                targets[idx].bindSession(session.session)
                if targets[idx].desktop != nil {
                    targets[idx].runtimeStatus = "VERIFIED"
                    targets[idx].runtimeRemediation = nil
                    if targets[idx].epoch < session.epoch { invalidateLinuxScene(at: idx, epoch: session.epoch) }
                    applyLinuxMetadata(session, at: idx)
                }
                targets[idx].epoch = session.epoch
                targets[idx].captureKind = captureKind
                targets[idx].isAsleep = (status == "asleep" || status == "paused")
                if let error = targets[idx].mediaError {
                    targets[idx].lastError = error
                    targets[idx].statusWord = .issues
                    continue
                }
                if targets[idx].linuxRefreshError != nil || (preservingErrors && targets[idx].lastError != nil) {
                    continue
                }
                if targets[idx].isAsleep {
                    targets[idx].statusWord = .asleep
                } else if captureKind == .sampledPreview {
                    targets[idx].statusWord = .sampled
                } else {
                    targets[idx].statusWord = .live
                }
            }
        }

        for idx in targets.indices where !matchedTargetIds.contains(targets[idx].id) {
            if targets[idx].isBusy { continue }
            targets[idx].bindSession(nil)
            targets[idx].isAsleep = false
            if preservingErrors && targets[idx].lastError != nil {
                continue
            }
            targets[idx].statusWord = .offline
        }
    }

    private func invalidateLinuxScene(at idx: Int, epoch: UInt64) {
        targets[idx].epoch = epoch
        targets[idx].latestObservation = nil
        targets[idx].contrastReport = nil
        targets[idx].auditReceipt = nil
        targets[idx].appliedRouteID = nil
        targets[idx].appliedAppearance = nil
        if targets[idx].id == focusedTargetId {
            hoveredNode = nil
            hoveredSiblingGapPt = nil
        }
        if pendingPinDraft?.targetId == targets[idx].id {
            pendingPinDraft = nil
            lastPinFeedback = "The preview changed. Place the pin again."
        }
    }

    private func applyLinuxMetadata(_ session: DaemonSessionSummary, at idx: Int) {
        if let route = session.routeId {
            // Before the first navigation the guest reports its demo scene, which can
            // have a different name from the manifest's route ID.
            targets[idx].appliedRouteID = manifest.routes[route]?.targets[session.targetId] != nil
                ? route : manifest.routes.keys.sorted().first {
                    manifest.routes[$0]?.targets[session.targetId]?.open == "demo:\(route)"
                }
        }
        if let theme = session.theme, ["system", "light", "dark"].contains(theme) {
            targets[idx].appliedAppearance = theme.capitalized
        }
        if let size = session.viewport, WorkbenchMetrics.supportsLinuxViewport(size) {
            targets[idx].viewport = size
        }
        if targets[idx].lastError == targets[idx].linuxRefreshError { targets[idx].lastError = nil }
        targets[idx].linuxRefreshError = session.linuxRefreshError
        if let error = session.linuxRefreshError {
            targets[idx].lastError = error
            targets[idx].statusWord = .issues
        }
    }

    private func subscribePreview(targetId: String, session: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == session }) else { return }
        let ticket = UUID()
        targets[idx].mediaTicket = ticket
        if targets[idx].lastError == targets[idx].mediaError { targets[idx].lastError = nil }
        if targets[idx].mediaError != nil && targets[idx].lastError == nil {
            targets[idx].statusWord = targets[idx].captureKind == .sampledPreview ? .sampled : .live
        }
        targets[idx].mediaError = nil
        let failed: @MainActor @Sendable (String) -> Void = { [weak self] message in
            guard let self, let i = self.targets.firstIndex(where: { $0.mediaTicket == ticket }),
                  self.targets[i].lifecycleOperation != .stopping, !self.targets[i].isAsleep else { return }
            self.targets[i].mediaError = message
            self.targets[i].lastError = message
            self.targets[i].statusWord = .issues
        }
        do {
            _ = try await daemonClient.subscribeMedia(session: session, codecPref: "jpeg", maxFps: 30,
                                                      disconnected: failed)
        } catch {
            failed("Media subscription failed: " + error.localizedDescription)
        }
    }

    func stopDaemonStreams() {
        for idx in targets.indices { targets[idx].mediaTicket = nil }
        mediaConsumerTask?.cancel()
        mediaConsumerTask = nil
        daemonClient.stopMediaStreamListener()
    }

    private func startMediaConsumerIfNeeded() {
        guard mediaConsumerTask == nil else { return }
        daemonClient.startMediaStreamListener()
        let client = daemonClient
        mediaConsumerTask = Task { @MainActor [weak self] in
            for await frame in client.mediaFrames {
                if Task.isCancelled { break }
                self?.ingestMediaFrame(frame)
            }
        }
    }

    func ingestMediaFrame(_ frame: MediaFrame) {
        guard let idx = targets.firstIndex(where: { target in
            guard let sid = target.sessionId else { return false }
            return MediaFrameHeader.sessionHash(sid) == frame.header.sessionHash
        }) else {
            return
        }
        let targetId = targets[idx].id
        // Holding live frame (`Space`) freezes the focused tile at its current frame.
        if isLiveFrameHeld && targetId == focusedTargetId {
            return
        }
        // A delayed packet from a retired generation must not replace a refreshed preview.
        if (targets[idx].desktop != nil && frame.header.generation < targets[idx].epoch)
            || frame.header.generation < targets[idx].frameGeneration
            || (frame.header.generation == targets[idx].frameGeneration && frame.header.seq <= targets[idx].frameSeq) {
            return
        }
        guard let decoded = DecodedMediaFrame.decode(from: frame, sessionId: targets[idx].sessionId) else {
            return
        }
        targets[idx].lastGoodFrame = decoded
        targets[idx].frameGeneration = frame.header.generation
        targets[idx].frameSeq = frame.header.seq
        targets[idx].captureKind = frame.header.captureKind
        targets[idx].isAsleep = false
        syncExternalLinuxFrameIfNeeded(at: idx)
        if !targets[idx].isApplying && targets[idx].lastError == nil {
            let isSampled = frame.header.captureKind == .sampledPreview || !targets[idx].unverifiedSettings.isEmpty
            targets[idx].statusWord = isSampled ? .sampled : .live
        }
    }

    /// A CLI command or the source watcher can advance the session without a local Apply.
    /// Claim this epoch synchronously so subsequent frames never repeat the RPCs.
    private func syncExternalLinuxFrameIfNeeded(at idx: Int) {
        guard targets[idx].desktop != nil, let sid = targets[idx].sessionId, !targets[idx].isApplying,
              targets[idx].frameGeneration > targets[idx].epoch else { return }
        let id = targets[idx].id
        let epoch = targets[idx].frameGeneration
        invalidateLinuxScene(at: idx, epoch: epoch)
        targets[idx].lastError = nil
        Task { @MainActor [weak self, daemonClient] in
            let sessions = try? await daemonClient.listSessions(targetId: id, platform: .linux)
            guard let self, let index = self.targets.firstIndex(where: { $0.id == id && $0.sessionId == sid }),
                  self.targets[index].epoch == epoch, !self.targets[index].isApplying else { return }
            guard let row = sessions?.first(where: { $0.session == sid && $0.targetId == id && $0.epoch == epoch }),
                  self.matchesProject(row, target: self.targets[index]) else {
                self.targets[index].lastError = "Could not match the refreshed Linux preview. Reconnect the target."
                self.targets[index].statusWord = .issues
                return
            }
            self.applyLinuxMetadata(row, at: index)
            guard row.linuxRefreshError == nil else { return }
            await self.refreshInspectionAndAudit(targetId: id, sessionId: sid, epoch: epoch)
        }
    }

    func refreshInspectionAndAudit(targetId: String, sessionId: String, epoch: UInt64) async {
        func stillCurrent() -> Bool {
            guard let target = targetState(id: targetId) else { return false }
            return target.sessionId == sessionId && target.epoch == epoch
        }
        do {
            let req = try InspectRequest(session: sessionId, epoch: epoch, interactive: false, som: false, timeoutMs: 5000)
            let obs = try await daemonClient.inspect(request: req)
            guard stillCurrent(), obs.session == sessionId, obs.epoch == epoch else { return }
            updateObservation(obs, for: targetId)
            let contrast = await Self.computeContrastReport(for: obs)
            guard stillCurrent() else { return }
            updateContrastReport(contrast, for: targetId)
            let receipt = try await daemonClient.runAudit(
                targetPath: nil,
                session: sessionId,
                snapshot: obs.snapshot,
                platform: obs.platform
            )
            guard stillCurrent() else { return }
            updateAuditReceipt(receipt, for: targetId)
        } catch {
            guard stillCurrent() else { return }
            await handlePostDispatchFailure(error, targetId: targetId, actionKind: "inspect")
        }
    }

    private nonisolated static func computeContrastReport(for observation: InspectObservation) async -> GraderContrastReport {
        guard observation.isGradable else {
            return GraderContrastReport(minTextRatio: nil, minUIRatio: nil, contrastStatus: "UNMEASURED", checkedColorPairs: 0)
        }
        return await Task.detached(priority: .utility) {
            let unmeasured = GraderContrastReport(minTextRatio: nil, minUIRatio: nil, contrastStatus: "UNMEASURED", checkedColorPairs: 0)
            do {
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("faber-inspect-\(UUID().uuidString).json")
                defer { try? FileManager.default.removeItem(at: tempURL) }
                let encoded = try JSONEncoder().encode(observation)
                try encoded.write(to: tempURL)
                let imgPath = observation.frame.clean.image
                let imgURL = FileManager.default.fileExists(atPath: imgPath) ? URL(fileURLWithPath: imgPath) : nil
                let receipt = try GraderBridge().gradeInspectObservation(
                    inspectJSONURL: tempURL,
                    imageURL: imgURL,
                    platform: observation.platform.specPlatformID.rawValue
                )
                return receipt.contrast ?? unmeasured
            } catch {
                return unmeasured
            }
        }.value
    }

    // MARK: - Scenario Broadcast & Applying State

    func targetIDsForScope() -> [String] {
        switch applyScope {
        case .thisPlatform:
            return focusedTarget.map { [$0.id] } ?? []
        case .visiblePeers:
            if activeLens == .compare {
                return compareTargetIds
            }
            return filteredTargetsForActiveClass.map(\.id)
        case .allTargets:
            return targets.map(\.id)
        }
    }

    /// Transitions target tiles into `.applying` while strictly preserving `lastGoodFrame`.
    func beginApplyingState(targetIds: [String]) {
        for id in targetIds {
            if let idx = targets.firstIndex(where: { $0.id == id }) {
                targets[idx].isApplying = true
                targets[idx].statusWord = .applying
                targets[idx].lastError = nil
            }
        }
    }

    func applyScenarioToScope() async {
        guard !isApplyingScenario else { return }
        let scopeIds = targetIDsForScope()
        let manifestURL = sessionManifestURL
        // Capture one request before the first await. Switching focus or receiving an
        // inspection from column A must not change what is sent to column B.
        let route = selectedScreenId
        guard !scopeIds.isEmpty, manifest.routes.isEmpty || orderedRouteIDs.contains(route) else {
            liveRuntimeGuidanceBanner = "Choose targets with a shared screen before applying this scenario."
            return
        }
        let appearance = selectedAppearance
        let fixture = selectedScenarioName.lowercased()
        let typeScale = selectedTypeScale.scaleMultiplier
        let locale = selectedLocale
        let sharedViewport = linuxPreviewScope.isEmpty ? nil : linuxViewport
        let scope = applyScope.wireValue
        isApplyingScenario = true
        beginApplyingState(targetIds: scopeIds)

        defer { isApplyingScenario = false }

        for id in scopeIds {
            guard sessionManifestURL == manifestURL else { return }
            guard let idx = targets.firstIndex(where: { $0.id == id }) else { continue }
            guard let sid = targets[idx].sessionId else {
                targets[idx].isApplying = false
                targets[idx].statusWord = targets[idx].isAsleep ? .asleep : (targets[idx].lastGoodFrame != nil ? .settled : .offline)
                continue
            }

            let preview = targets[idx].desktop != nil
            defer {
                if preview, let current = targets.firstIndex(where: { $0.id == id && $0.sessionId == sid }) {
                    syncExternalLinuxFrameIfNeeded(at: current)
                }
            }
            let viewport = preview ? sharedViewport ?? targets[idx].viewport : nil
            if let viewport {
                let problem: String?
                if manifest.routes[route]?.targets[id] == nil {
                    problem = "Choose a screen declared for this Linux client."
                } else if appearance == .increaseContrast {
                    problem = "Choose Light or Dark for this Linux preview."
                } else if !WorkbenchMetrics.supportsLinuxViewport(viewport) {
                    problem = "Choose a preview size from 320 × 240 to 1440 × 900."
                } else {
                    problem = nil
                }
                if let problem {
                    targets[idx].isApplying = false
                    targets[idx].statusWord = .issues
                    targets[idx].lastError = problem
                    continue
                }
            }
            do {
                let results = try await daemonClient.setTargetState(
                    session: sid,
                    routeId: route.isEmpty ? nil : route,
                    fixture: preview ? nil : fixture,
                    theme: appearance.themeParam,
                    contrast: preview ? nil : appearance.contrastParam,
                    textScale: preview ? nil : typeScale,
                    locale: preview ? nil : locale,
                    posture: postureForBroadcast(to: targets[idx]),
                    viewport: viewport,
                    scope: scope
                )
                guard targetState(id: id)?.sessionId == sid else { continue }
                targets[idx].isApplying = false
                guard let res = results[sid] else {
                    let msg = "Missing target.set result for session \(sid)"
                    targets[idx].lastError = msg
                    targets[idx].statusWord = .issues
                    FaberErrorLog.log(
                        level: .error,
                        source: .app,
                        component: "workbench.targetSet",
                        platform: targets[idx].platform.rawValue,
                        sessionId: sid,
                        rpcMethod: "target.set",
                        message: msg
                    )
                    await refreshSessionsFromDaemon(preservingErrors: true)
                    continue
                }
                if let newEpoch = res.epoch {
                    targets[idx].epoch = newEpoch
                }
                let unverified = res.unverifiedSettings ?? []
                targets[idx].unverifiedSettings = unverified

                if let err = res.error, !err.isEmpty {
                    targets[idx].lastError = err
                    targets[idx].statusWord = .issues
                    FaberErrorLog.log(
                        level: .error,
                        source: .app,
                        component: "workbench.targetSet",
                        platform: targets[idx].platform.rawValue,
                        sessionId: sid,
                        rpcMethod: "target.set",
                        message: err
                    )
                } else {
                    targets[idx].lastError = nil
                    if let viewport {
                        targets[idx].linuxRefreshError = nil
                        targets[idx].appliedRouteID = route
                        targets[idx].appliedAppearance = appearance.displayName
                        targets[idx].viewport = viewport
                        targets[idx].latestObservation = nil
                    }
                    let isSampled = targets[idx].captureKind == .sampledPreview
                        || res.status.lowercased() == "sampled"
                        || !unverified.isEmpty
                    targets[idx].statusWord = isSampled ? .sampled : .live
                    if !unverified.isEmpty {
                        recordLedgerEntry(
                            kind: "target.set",
                            verdict: "SAMPLED",
                            detail: "\(targets[idx].displayTitle): unverified \(unverified.joined(separator: ", "))"
                        )
                    }
                    if targets[idx].mediaError != nil {
                        await subscribePreview(targetId: id, session: sid)
                        guard let current = targetState(id: id), current.sessionId == sid, current.mediaError == nil else { continue }
                    }
                    await refreshInspectionAndAudit(targetId: id, sessionId: sid, epoch: targets[idx].epoch)
                }
            } catch {
                guard targetState(id: id)?.sessionId == sid else { continue }
                targets[idx].isApplying = false
                await handlePostDispatchFailure(error, targetId: id, actionKind: "target.set")
            }
        }
    }

    func wakeTarget(_ targetId: String) async {
        await startTarget(targetId)
    }

    func startTarget(_ targetId: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }),
              !targets[idx].isBusy else { return }
        if WorkbenchMode.isAppStoreBuild {
            liveRuntimeGuidanceBanner = Self.appStoreLiveRuntimeGuidance
            targets[idx].isApplying = false
            targets[idx].statusWord = .offline
            return
        }
        let target = targets[idx]
        let manifestURL = sessionManifestURL
        let viewport = linuxPreviewScope.contains(where: { $0.id == target.id }) ? linuxViewport : target.viewport
        if target.desktop != nil && !WorkbenchMetrics.supportsLinuxViewport(viewport) {
            targets[idx].lastError = "Choose a preview size from 320 × 240 to 1440 × 900."
            return
        }
        targets[idx].lifecycleOperation = .starting
        targets[idx].statusWord = .starting
        targets[idx].lastError = nil

        do {
            let summary = try await daemonClient.startSession(
                targetId: target.id,
                platform: target.platform,
                manifestPath: manifestURL?.path,
                posture: target.posture,
                viewport: viewport,
                baseURL: target.platform == .web ? manifest.targets[target.id]?.app : nil,
                bundleId: target.platform != .web && target.desktop == nil ? manifest.targets[target.id]?.app : nil,
                device: target.desktop?.defaultDevice
            )
            guard sessionManifestURL == manifestURL, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
            let captureKind = summary.resolvedCaptureKind
            targets[updatedIdx].bindSession(summary.session)
            if target.desktop != nil {
                targets[updatedIdx].runtimeStatus = "VERIFIED"
                targets[updatedIdx].runtimeRemediation = nil
                targets[updatedIdx].viewport = summary.viewport ?? viewport
                targets[updatedIdx].appliedRouteID = manifest.routes.keys.sorted().first {
                    manifest.routes[$0]?.targets[target.id]?.open == "demo:populated"
                }
                targets[updatedIdx].appliedAppearance = "System"
            }
            targets[updatedIdx].epoch = summary.epoch
            targets[updatedIdx].captureKind = captureKind
            targets[updatedIdx].isAsleep = false
            targets[updatedIdx].isApplying = false
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].unverifiedSettings = []
            targets[updatedIdx].statusWord = captureKind == .sampledPreview ? .sampled : .live
            await subscribePreview(targetId: summary.targetId, session: summary.session)
            guard targetState(id: target.id)?.mediaError == nil else { return }
            await refreshInspectionAndAudit(targetId: target.id, sessionId: summary.session, epoch: summary.epoch)
        } catch {
            guard sessionManifestURL == manifestURL, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
            targets[updatedIdx].isApplying = false
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].statusWord = .offline
            let surfacedError: String
            var surfacedRemediation: String?
            if let clientError = error as? DaemonClientError {
                if let remediation = clientError.remediationMessage {
                    targets[updatedIdx].runtimeRemediation = remediation
                    surfacedRemediation = remediation
                }
                if case .rpcError(let code, _, _) = clientError {
                    if code == -32005 {
                        targets[updatedIdx].runtimeStatus = "INCOMPATIBLE"
                    } else if code == -32003 && (target.desktop != nil || targets[updatedIdx].runtimeStatus == nil) {
                        targets[updatedIdx].runtimeStatus = "UNKNOWN"
                    }
                }
                surfacedError = clientError.localizedDescription
            } else {
                surfacedError = error.localizedDescription
            }
            targets[updatedIdx].lastError = surfacedError
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "workbench.session",
                platform: target.platform.rawValue,
                rpcMethod: "session.start",
                message: surfacedError,
                remediation: surfacedRemediation
            )
        }
    }

    func stopTarget(_ targetId: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }),
              let sid = targets[idx].sessionId,
              !targets[idx].isBusy else { return }
        targets[idx].lifecycleOperation = .stopping
        targets[idx].statusWord = .stopping
        targets[idx].lastError = nil

        do {
            _ = try await daemonClient.stopSession(session: sid)
            guard let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sid }) else { return }
            targets[updatedIdx].bindSession(nil)
            targets[updatedIdx].isAsleep = false
            targets[updatedIdx].isApplying = false
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].statusWord = .offline
        } catch {
            guard let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sid }) else { return }
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].lastError = error.localizedDescription
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "workbench.session",
                platform: targets[updatedIdx].platform.rawValue,
                sessionId: sid,
                rpcMethod: "session.stop",
                message: error.localizedDescription
            )
            await refreshSessionsFromDaemon(preservingErrors: true)
        }
    }

    func restartTarget(_ targetId: String) async {
        if targetState(id: targetId)?.sessionId != nil {
            await stopTarget(targetId)
        }
        await startTarget(targetId)
    }

    func provisionTarget(_ targetId: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }),
              !targets[idx].isBusy else { return }
        let target = targets[idx]
        let manifestURL = sessionManifestURL
        targets[idx].lifecycleOperation = .provisioning
        targets[idx].statusWord = .provisioning
        targets[idx].lastError = nil

        do {
            let receipt = try await daemonClient.provisionTarget(
                platform: target.platform, name: target.desktop?.defaultDevice, dryRun: false
            )
            if let desktop = target.desktop, receipt.name != desktop.defaultDevice {
                throw DaemonClientError.invalidResponse("Provisioning receipt belongs to a different Linux guest.")
            }
            await refreshRuntimeCapabilities()
            guard sessionManifestURL == manifestURL, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
            targets[updatedIdx].lifecycleOperation = nil
            if target.desktop != nil {
                targets[updatedIdx].runtimeStatus = receipt.ok ? "VERIFIED" : "UNKNOWN"
                targets[updatedIdx].runtimeRemediation = receipt.remediation
            }
            if let remediation = receipt.remediation, !remediation.isEmpty {
                targets[updatedIdx].runtimeRemediation = remediation
            }
            let detailText = receipt.remediation ?? receipt.status
            recordLedgerEntry(
                kind: "target.provision",
                verdict: receipt.ok ? "READY" : receipt.status.uppercased(),
                detail: "\(target.displayTitle): \(detailText)"
            )
            if receipt.ok {
                targets[updatedIdx].lastError = nil
                targets[updatedIdx].statusWord = targets[updatedIdx].sessionId != nil ? .live : .offline
            } else {
                let msg = receipt.remediation ?? "Provisioning \(target.displayTitle) failed (\(receipt.status))."
                targets[updatedIdx].lastError = msg
                targets[updatedIdx].statusWord = .offline
                FaberErrorLog.log(
                    level: .error,
                    source: .app,
                    component: "workbench.provision",
                    platform: target.platform.rawValue,
                    rpcMethod: "target.provision",
                    errorCode: receipt.status,
                    message: msg,
                    remediation: receipt.remediation
                )
            }
        } catch {
            guard sessionManifestURL == manifestURL, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].lastError = error.localizedDescription
            targets[updatedIdx].statusWord = .offline
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "workbench.provision",
                platform: target.platform.rawValue,
                rpcMethod: "target.provision",
                message: error.localizedDescription
            )
            recordLedgerEntry(
                kind: "target.provision",
                verdict: "ERROR",
                detail: "\(target.displayTitle): \(error.localizedDescription)"
            )
        }
    }

    func startAllReadyTargets() async {
        let readyIds = targets
            .filter { $0.sessionId == nil && !$0.isBusy && $0.runtimeStatus == "VERIFIED" }
            .map(\.id)
        for id in readyIds {
            await startTarget(id)
        }
    }

    func runMatrixFromDaemon() async {
        if WorkbenchMode.isAppStoreBuild {
            liveRuntimeGuidanceBanner = Self.appStoreLiveRuntimeGuidance
            return
        }
        guard let manifestPath = sessionManifestURL?.path else {
            return
        }
        do {
            let result = try await daemonClient.runMatrix(manifestPath: manifestPath, targets: nil, scenarios: nil, routes: nil)
            guard sessionManifestURL?.path == manifestPath else { return }
            // matrix.run is capture-only unless explicitly backed by formal A/B verification.
            let isCaptureOnly = result.captureOnly ?? (result.verificationVerdict?.uppercased() != "PASS" && result.verificationVerdict?.uppercased() != "FAIL")
            reviewCells = result.cells.enumerated().map { idx, cell in
                let target = targetState(id: cell.target)
                let platform = target?.platform ?? .web
                return Self.mapMatrixRunCell(
                    cell,
                    index: idx,
                    platform: platform,
                    screenTitle: screenDisplayTitle(for: cell.route),
                    captureOnly: isCaptureOnly,
                    findingTagProvider: { passed, plat in
                        self.findingTag(passed: passed, platform: plat)
                    }
                )
            }
            let summary = Self.summarizeMatrixRunVerdict(cells: reviewCells, captureOnly: isCaptureOnly)
            recordLedgerEntry(
                kind: "matrix.run",
                verdict: summary.verdict,
                detail: summary.detail,
                evidenceCells: reviewCells,
                captureOnly: isCaptureOnly
            )
        } catch {
            daemonError = error.localizedDescription
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "workbench.matrix",
                rpcMethod: "matrix.run",
                message: error.localizedDescription
            )
        }
    }

    /// Maps a daemon matrix cell into a `ReviewScenarioCell` while strictly separating
    /// capture status (`OBSERVED`/`SKIPPED`) from formal verification verdict (`PASS`/`FAIL`/`INCOMPARABLE`).
    /// Never defaults `cell.passed ?? true` and never produces `passed == true` for capture-only or incomplete cells.
    static func mapMatrixRunCell(
        _ cell: MatrixRunCell,
        index: Int,
        platform: FaberPlatform,
        screenTitle: String,
        captureOnly: Bool,
        findingTagProvider: ((Bool, FaberPlatform) -> ReviewFindingTag)? = nil
    ) -> ReviewScenarioCell {
        let captureStatus = (cell.captureStatus ?? cell.status)?.uppercased()
        let rawVerdict = cell.verificationVerdict?.uppercased()
        let hasBefore = ReviewEvidenceAvailability.isReadableImage(at: cell.beforePath)
        let hasAfter = ReviewEvidenceAvailability.isReadableImage(at: cell.afterPath)
        let missingReason = cell.missingProductReason ?? cell.error

        let inferredProduct = cell.browserProduct ?? Self.inferredBrowserProduct(for: cell.target)

        // Formal PASS requires: non-capture-only run, both A & B images present, no error/missing reason,
        // and explicit PASS verdict (or explicit `passed == true` when formal verdict is absent — never `?? true`).
        let formallyPassed: Bool
        let evidenceStatus: String
        let incomparableReason: String?

        if let missingReason, !missingReason.isEmpty {
            formallyPassed = false
            evidenceStatus = captureStatus == "SKIPPED" ? "skipped" : "incomparable"
            incomparableReason = missingReason
        } else if captureOnly || rawVerdict == "INCOMPARABLE" || !hasBefore || !hasAfter {
            formallyPassed = false
            if captureStatus == "SKIPPED" {
                evidenceStatus = "skipped"
            } else if captureOnly && hasAfter {
                evidenceStatus = "observed"
            } else {
                evidenceStatus = "incomparable"
            }
            if let explicit = cell.incomparableReason, !explicit.isEmpty {
                incomparableReason = explicit
            } else if captureOnly {
                incomparableReason = "Capture-only (OBSERVED): no Baseline (A) for formal verification."
            } else if !hasBefore && !hasAfter {
                incomparableReason = "Incomparable: Missing both Baseline (A) and Candidate (B) captures."
            } else if !hasBefore {
                incomparableReason = "Incomparable: Missing Baseline (A) capture."
            } else {
                incomparableReason = "Incomparable: Missing Candidate (B) capture."
            }
        } else if rawVerdict == "FAIL" {
            formallyPassed = false
            evidenceStatus = "fail"
            incomparableReason = nil
        } else if rawVerdict == "PASS" {
            formallyPassed = true
            evidenceStatus = "pass"
            incomparableReason = nil
        } else if cell.passed == true {
            formallyPassed = true
            evidenceStatus = "pass"
            incomparableReason = nil
        } else if cell.passed == false {
            formallyPassed = false
            evidenceStatus = "fail"
            incomparableReason = nil
        } else {
            // cell.passed == nil without formal PASS verdict MUST NEVER default to true!
            formallyPassed = false
            evidenceStatus = "incomparable"
            incomparableReason = "Incomparable: Missing formal verification verdict."
        }

        let tag: ReviewFindingTag
        if incomparableReason != nil {
            tag = .none
        } else if let provider = findingTagProvider {
            tag = provider(formallyPassed, platform)
        } else {
            tag = .none
        }

        return ReviewScenarioCell(
            id: cell.id ?? "matrix-\(index)",
            targetId: cell.target,
            platform: platform,
            screenId: cell.route,
            screenTitle: screenTitle,
            scenarioName: cell.scenario ?? "Typical",
            appearance: (cell.theme?.lowercased() == "dark") ? .dark : .light,
            beforeImagePath: cell.beforePath,
            afterImagePath: cell.afterPath,
            heatmapImagePath: cell.heatmapPath,
            passed: formallyPassed,
            ssim: cell.ssim,
            observation: nil,
            findingTag: tag,
            browserProduct: inferredProduct,
            browserVersion: cell.browserVersion,
            driverVersion: cell.driverVersion,
            evidenceStatus: evidenceStatus,
            incomparableReason: incomparableReason
        )
    }

    /// Summarizes ledger verdict and detail for a matrix run.
    /// Uses the shared `ReviewEvidenceAvailability` check so deleting/corrupting Baseline (A)
    /// or Candidate (B) on disk marks summary and ledger history INCOMPARABLE in lockstep with cards and detail.
    static func summarizeMatrixRunVerdict(
        cells: [ReviewScenarioCell],
        captureOnly: Bool
    ) -> (verdict: String, detail: String) {
        let states = cells.map { cell in
            ReviewEvidenceAvailability.evaluateCell(
                passed: cell.passed,
                evidenceStatus: cell.evidenceStatus,
                incomparableReason: cell.incomparableReason,
                beforeImagePath: cell.beforeImagePath,
                afterImagePath: cell.afterImagePath
            )
        }
        return ReviewEvidenceAvailability.summarizeVerdict(
            states: states,
            evidenceStatuses: cells.map(\.evidenceStatus),
            captureOnly: captureOnly
        )
    }

    private static func inferredBrowserProduct(for targetId: String) -> String? {
        switch targetId.lowercased() {
        case "web-safari", "safari": return "Safari"
        case "web-chrome", "chrome": return "Google Chrome"
        case "web-firefox", "firefox": return "Mozilla Firefox"
        default: return nil
        }
    }

    func forwardInteractiveTap(targetId: String, normalizedX: Double, normalizedY: Double) async {
        guard let target = targetState(id: targetId),
              let sessionId = target.sessionId,
              let snapshot = target.latestObservation?.snapshot else {
            return
        }
        do {
            let action = try ActRequest.Action(op: .tap, norm: [normalizedX, normalizedY])
            let req = try ActRequest(
                session: sessionId,
                epoch: target.epoch,
                snapshot: snapshot,
                actionId: UUID().uuidString,
                action: action,
                timeoutMs: 5000,
                thenInspect: true
            )
            let receipt = try await daemonClient.act(request: req)
            guard let idx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId && $0.epoch == target.epoch }) else { return }
            targets[idx].lastError = nil
            if let obs = receipt.observation {
                updateObservation(obs, for: targetId)
            }
        } catch {
            guard targetState(id: targetId)?.sessionId == sessionId else { return }
            await handlePostDispatchFailure(error, targetId: targetId, actionKind: "act")
        }
    }

    private func handlePostDispatchFailure(_ error: Error, targetId: String, actionKind: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }

        let agentFailure = (error as? AgentFailure) ?? (error as? DaemonClientError)?.agentFailureValue
        if let failure = agentFailure {
            targets[idx].lastError = "\(failure.code.rawValue): \(failure.message)"
            if failure.code == .outcomeUnknown {
                targets[idx].statusWord = .issues
            }
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "workbench.\(actionKind)",
                platform: targets[idx].platform.rawValue,
                sessionId: targets[idx].sessionId,
                rpcMethod: actionKind,
                errorCode: failure.code.rawValue,
                message: failure.message
            )
            recordLedgerEntry(
                kind: actionKind,
                verdict: failure.code.rawValue,
                detail: "\(targets[idx].displayTitle): \(failure.message)"
            )
            await refreshSessionsFromDaemon(preservingErrors: true)
            return
        }

        let isAmbiguous = (error as? DaemonClientError)?.isAmbiguousPostDispatchFailure == true || (error is POSIXError)
        targets[idx].lastError = error.localizedDescription
        targets[idx].statusWord = .issues
        FaberErrorLog.log(
            level: .error,
            source: .app,
            component: "workbench.\(actionKind)",
            platform: targets[idx].platform.rawValue,
            sessionId: targets[idx].sessionId,
            rpcMethod: actionKind,
            errorCode: isAmbiguous ? "OUTCOME_UNKNOWN" : nil,
            message: error.localizedDescription,
            remediation: (error as? DaemonClientError)?.remediationMessage
        )
        recordLedgerEntry(
            kind: actionKind,
            verdict: isAmbiguous ? "OUTCOME_UNKNOWN" : "ERROR",
            detail: "\(targets[idx].displayTitle): \(error.localizedDescription)"
        )
        if isAmbiguous {
            await refreshSessionsFromDaemon(preservingErrors: true)
        }
    }

    // MARK: - Observation, Contrast & Audit Updates

    func updateObservation(_ observation: InspectObservation, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].latestObservation = observation
        if let route = observation.routeObserved, manifest.routes[route] != nil {
            if targets[idx].desktop != nil {
                targets[idx].appliedRouteID = route
            } else if targetId == focusedTargetId {
                selectedScreenId = route
            }
        }
    }

    func updateAuditReceipt(_ receipt: FaberProtocol.AuditReceipt, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].auditReceipt = receipt
        if receipt.status == .fail {
            targets[idx].statusWord = .issues
        }
        recordLedgerEntry(
            kind: "audit.run",
            verdict: receipt.status.rawValue,
            detail: "\(targets[idx].displayTitle): \(receipt.findings.count) finding(s)"
        )
    }

    func updateContrastReport(_ report: GraderContrastReport, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].contrastReport = report
    }
}

private extension InProcessStaticAuditor {
    /// Use the same scoped source checks as the CLI. Only scan assets under the
    /// directories validated by auditLinuxDesktop, never the sibling client's tree.
    func auditClient(at root: URL, id: String, desktop: LinuxDesktop, paths: [String]) throws -> InProcessAuditResult {
        let source = try auditLinuxDesktop(at: root, targetId: id, desktop: desktop, sourcePaths: paths, strict: false)
        let checks = try source.findings.map {
            try AuditFinding(ruleId: $0.ruleId, tier: .static, severity: .init(rawValue: $0.severity) ?? .info,
                             confidence: .init(rawValue: $0.confidence) ?? .advisory, message: $0.message,
                             path: $0.path, line: $0.line, nativeFix: $0.nativeFix)
        }
        var assets: [AuditFinding] = []
        var count = 0
        for path in Set(paths).sorted() {
            let result = try auditAssetBinaries(at: root.appendingPathComponent(path), platform: .linux)
            count += result.filesScanned
            assets += try result.findings.map { finding in
                try AuditFinding(ruleId: finding.ruleId, tier: finding.tier, severity: finding.severity,
                                 confidence: finding.confidence, message: finding.message,
                                 path: finding.path.map { "\(path)/\($0)" }, nativeFix: finding.nativeFix)
            }
        }
        let skip = source.verdict == .reviewRequired && !assets.contains(where: \.isBlocking) ? source.reason : nil
        let receipt = try FaberProtocol.AuditReceipt(platform: .linux, findings: checks + assets, skipReason: skip)
        return InProcessAuditResult(receipt: receipt, sourceFilesScanned: source.summary.filesScanned, assetFilesScanned: count,
                                    staticFindingCount: checks.count, assetFindingCount: assets.count)
    }
}
