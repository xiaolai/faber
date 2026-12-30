import FaberPluginHostUI
import FaberCore
import FaberConformance
import FaberDaemonCore
import FaberProtocol
import FaberRust
import Foundation

// MARK: - Daemon Stream, In-Process Audits, Scenario Broadcast & Audit Orchestration

extension WorkbenchViewModel {
    /// Runs an in-process Static Design-System Audit + Asset-Binary Audit (`FaberConformance.InProcessStaticAuditor`)
    /// directly inside the app process with zero subprocesses.
    @discardableResult
    func runInProcessStaticAndAssetAudit(for targetId: String? = nil) async -> InProcessAuditResult? {
        guard let repoURL = projectURL else {
            lastStaticAuditSummary = "Open a project folder (⌘O) to run Static & Asset Audits."
            return nil
        }
        guard let target = targetId.map({ targetState(id: $0) }) ?? focusedTarget else {
            return nil
        }

        let context = projectContext
        isRunningStaticAudit = true
        defer { isRunningStaticAudit = false }

        let platform = target.platform
        let paths = manifest?.targets[target.id]?.sourcePaths ?? []
        let desktop = target.desktop
        let id = target.id
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try InProcessStaticAuditor().auditTarget(at: repoURL, platform: platform, id: id,
                                                        desktop: desktop, paths: paths)
            }.value
            guard context == projectContext, projectURL == repoURL else { return nil }
            updateAuditReceipt(result.receipt, for: target.id)
            let scope = desktop == nil ? "" : " · Static checks only"
            lastStaticAuditSummary = "\(target.displayTitle) · \(result.sourceFilesScanned) source · \(result.assetFilesScanned) assets · \(result.receipt.findings.count) finding(s)\(scope)"
            return result
        } catch {
            guard context == projectContext else { return nil }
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

    /// Fast idle launch health check (<10 ms local `daemon.health` RPC only; zero SSH/AI probes).
    /// Does not raise a false `daemonError` banner simply because `faberd` is not running yet.
    func checkLocalDaemonHealthIfIdle() async {
        do {
            _ = try await daemonClient.health()
            daemonConnected = true
        } catch {
            daemonConnected = false
        }
    }

    func connectAndSyncWithDaemon() async {
        let context = projectContext
        let ticket = UUID()
        syncTicket = ticket
        var stage = WorkbenchEffects.SyncStage.enter
        var sessions: [DaemonSessionSummary] = []
        var index = 0
        while true {
            let focus = index == sessions.count ? focusedTarget : nil
            let ready = focus.flatMap { target in
                sessions.first { $0.targetId == target.id && $0.session == target.sessionId && $0.epoch == target.epoch &&
                    target.autoInspection && target.linuxRefreshError == nil && target.mediaError == nil }
            }
            let current = context == projectContext && ticket == syncTicket
            switch WorkbenchEffects.next(stage, current: current, more: index < sessions.count, ready: ready != nil) {
            case .finish: return
            case .list:
                do {
                    sessions = try await daemonClient.listSessions(targetId: nil, platform: nil)
                    stage = .listed
                } catch {
                    guard context == projectContext, ticket == syncTicket else { return }
                    reportSessionListFailure(error)
                    return
                }
            case .capabilities:
                applyDaemonSessions(sessions, preservingErrors: false)
                await refreshRuntimeCapabilities(sync: ticket)
                stage = .visiting
            case .visit:
                let session = sessions[index]
                index += 1
                // Never auto-subscribe unverified or mismatched-manifest sessions.
                guard session.resolvedStatus.lowercased() != "unverified",
                      let target = targetState(id: session.targetId),
                      matchesProject(session, target: target),
                      WorkbenchWorkflow.subscribe(bound: target.sessionId == session.session, sleeping: target.isAsleep,
                                                  stopping: target.lifecycleOperation == .stopping) else { continue }
                await subscribePreview(targetId: session.targetId, session: session.session)
            case .inspect:
                guard let focus, let ready else { return }
                await refreshInspectionAndAudit(targetId: focus.id, sessionId: ready.session, epoch: ready.epoch)
                stage = .inspected
            case .pins:
                guard let manifest else { return }
                let project = manifest.project.id
                do {
                    let remote = try await daemonClient.listPins(projectId: project)
                    guard WorkbenchWorkflow.syncReply(current: context == projectContext,
                        ticket: ticket == syncTicket, failed: false) == .apply else { return }
                    pins = WorkbenchWorkflow.reconcilePins(local: pins, remote: remote, project: project,
                                                           pending: unsyncedPinIDs)
                } catch {
                    guard WorkbenchWorkflow.syncReply(current: context == projectContext,
                        ticket: ticket == syncTicket, failed: true) == .report else { return }
                    lastPinFeedback = error.localizedDescription
                    reportSyncFailure("pins.op", error)
                }
                stage = .finished
            }
        }
    }

    private func reportSessionListFailure(_ error: Error) {
        daemonConnected = false
        foreignProjectSessions = []
        capabilityTicket = UUID()
        applyRuntimeCapabilities([:])
        reportSyncFailure("session.list", error)
    }

    private func reportSyncFailure(_ method: String, _ error: Error) {
        daemonError = error.localizedDescription
        recordLedgerEntry(kind: method, verdict: "ERROR", detail: error.localizedDescription)
        logLocalUIErrorIfUnlogged(component: "workbench.daemon", rpcMethod: method, error: error)
    }

    /// Single-owner logging: skip errors already logged by `faberd` (`rpcError`/`agentFailure`)
    /// or `AppDaemonBridge` (`daemonUnavailable`/`invalidResponse`).
    private func logLocalUIErrorIfUnlogged(
        component: String,
        platform: String? = nil,
        sessionId: String? = nil,
        rpcMethod: String,
        errorCode: String? = nil,
        error: Error,
        remediation: String? = nil
    ) {
        if error is DaemonClientError || error is JSONRPCError || error is AgentFailure {
            return
        }
        FaberErrorLog.log(
            level: .error,
            source: .app,
            component: component,
            platform: platform,
            sessionId: sessionId,
            rpcMethod: rpcMethod,
            errorCode: errorCode,
            message: error.localizedDescription,
            remediation: remediation
        )
    }

    @discardableResult
    func refreshRuntimeCapabilities(sync: UUID? = nil) async -> Bool {
        let context = projectContext
        let ticket = UUID()
        let generation = sync ?? syncTicket
        capabilityTicket = ticket
        do {
            let capabilities = try await daemonClient.runtimeCapabilities()
            guard WorkbenchWorkflow.syncReply(current: context == projectContext,
                ticket: generation == syncTicket && ticket == capabilityTicket, failed: false) == .apply else { return false }
            applyRuntimeCapabilities(capabilities)
            return true
        } catch {
            guard WorkbenchWorkflow.syncReply(current: context == projectContext,
                ticket: generation == syncTicket && ticket == capabilityTicket, failed: true) == .report else { return false }
            applyRuntimeCapabilities([:])
            reportSyncFailure("runtime.capabilities", error)
            return false
        }
    }

    private func applyRuntimeCapabilities(_ capabilities: [FaberPlatform: DaemonRuntimeCapability]) {
        for idx in targets.indices {
            let probe = capabilities[targets[idx].platform]
            switch WorkbenchWorkflow.probeReadiness(probe, desktop: targets[idx].desktop != nil) {
            case .clear:
                targets[idx].runtimeStatus = "UNKNOWN"
                targets[idx].runtimeRemediation = probe?.remediation
            case .apply:
                targets[idx].runtimeStatus = probe?.status
                targets[idx].runtimeRemediation = probe?.remediation
            case .preserve:
                continue
            }
        }
        syncTargetRemoteFlags()
        syncHealthLiveContext()
    }

    @discardableResult
    func refreshSessionsFromDaemon(preservingErrors: Bool = true) async -> Bool {
        let context = projectContext
        do {
            let sessions = try await daemonClient.listSessions(targetId: nil, platform: nil)
            guard context == projectContext else { return false }
            applyDaemonSessions(sessions, preservingErrors: preservingErrors)
            // Keep non-focused and newly discovered running sessions subscribed so filmstrip
            // cards display live thumbnails without waiting for a manual reconnect.
            for session in sessions {
                guard context == projectContext else { return false }
                let statusLower = session.resolvedStatus.lowercased()
                guard statusLower != "unverified",
                      statusLower != "stopped",
                      statusLower != "suspended",
                      let target = targetState(id: session.targetId),
                      matchesProject(session, target: target),
                      pinInspections[target.id] == nil,
                      target.mediaTicket == nil,
                      target.mediaError == nil,
                      WorkbenchWorkflow.subscribe(
                        bound: target.sessionId == session.session,
                        sleeping: target.isAsleep,
                        stopping: target.lifecycleOperation == .stopping
                      ) else { continue }
                await subscribePreview(targetId: session.targetId, session: session.session)
            }
            return true
        } catch {
            switch WorkbenchWorkflow.syncReply(current: context == projectContext,
                failed: true, preserve: preservingErrors) {
            case .disconnect: reportSessionListFailure(error)
            case .report: reportSyncFailure("session.list", error)
            case .ignore, .apply: break
            }
            return false
        }
    }

    static func canonicalManifestURL(_ rawPath: String) -> URL {
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath()
        let ext = url.pathExtension.lowercased()
        if ext == "yaml" || ext == "yml" {
            return url
        }
        return (ProjectDocument(url).source ?? url.appendingPathComponent(FaberManifest.defaultRelativePath))
            .standardizedFileURL.resolvingSymlinksInPath()
    }

    static func sessionMatchesActiveManifest(
        _ sessionManifestPath: String?,
        expected: URL?,
        hasOpenManifest: Bool = true
    ) -> Bool {
        guard hasOpenManifest else { return false }
        guard let expected else {
            // In-memory manifest (no file URL on disk): reject any session bound to a real
            // manifest path, while permitting unscoped in-memory test sessions.
            return sessionManifestPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        }
        guard let raw = sessionManifestPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        return canonicalManifestURL(raw) == canonicalManifestURL(expected.path)
    }

    private func matchesProject(_ session: DaemonSessionSummary, target: WorkbenchTargetState) -> Bool {
        guard Self.sessionMatchesActiveManifest(
            session.manifestPath,
            expected: sessionManifestURL,
            hasOpenManifest: manifest != nil
        ) else {
            return false
        }
        let treatAsBareMetal = target.platform == .linux && (
            isBareMetalLinuxTarget(target)
                || session.transport == "ssh"
                || session.session.hasPrefix("linux-ssh-")
        )
        let canonicalPath = session.manifestPath.map { Self.canonicalManifestURL($0).path }
        let expectedCanonical = sessionManifestURL.map { Self.canonicalManifestURL($0.path) }
        return WorkbenchWorkflow.matches(
            platform: session.resolvedPlatform == target.platform,
            desktop: treatAsBareMetal ? nil : target.desktop,
            device: session.device,
            path: canonicalPath,
            expected: expectedCanonical,
            sameSession: target.sessionId == session.session
        )
    }

    private func applyDaemonSessions(_ sessions: [DaemonSessionSummary], preservingErrors: Bool) {
        daemonConnected = true
        daemonError = nil

        var matchedTargetIds = Set<String>()
        var foreign: [DaemonSessionSummary] = []
        for session in sessions {
            let statusLower = session.resolvedStatus.lowercased()
            let belongsToActiveProject = Self.sessionMatchesActiveManifest(
                session.manifestPath,
                expected: sessionManifestURL,
                hasOpenManifest: manifest != nil
            )
            if !belongsToActiveProject {
                if statusLower != "stopped" && sessionManifestURL != nil {
                    foreign.append(session)
                }
                continue
            }
            if let idx = targets.firstIndex(where: { $0.id == session.targetId }),
               matchesProject(session, target: targets[idx]) {
                let captureKind = session.resolvedCaptureKind
                let status = statusLower
                matchedTargetIds.insert(targets[idx].id)
                let action = WorkbenchWorkflow.binding(session, current: targets[idx].sessionId, busy: targets[idx].isBusy,
                    epoch: targets[idx].epoch, desktop: targets[idx].desktop != nil)
                guard action != .keep else {
                    applySessionForegroundState(session, at: idx)
                    if session.epoch >= targets[idx].epoch && (status == "suspended" || WorkbenchWorkflow.sceneState(session.session, status) == .asleep) {
                        targets[idx].isAsleep = true
                        targets[idx].statusWord = .asleep
                    } else if targets[idx].statusWord == .offline && !targets[idx].isAsleep && !targets[idx].isBusy {
                        applyFrameStatus(at: idx)
                    }
                    continue
                }
                targets[idx].bindSession(session.session)
                targets[idx].sessionDevice = session.device
                targets[idx].sessionTransport = session.transport
                targets[idx].sessionHost = session.host
                targets[idx].autoInspection = session.autoInspection ?? true
                if action == .desktop || action == .invalidate {
                    if action == .invalidate { invalidateLinuxScene(at: idx, epoch: session.epoch) }
                    applyLinuxMetadata(session, at: idx)
                }
                targets[idx].epoch = session.epoch
                targets[idx].captureKind = captureKind
                targets[idx].isAsleep = (status == "suspended" || WorkbenchWorkflow.sceneState(session.session, status) == .asleep)
                applySessionForegroundState(session, at: idx)
                if let mismatch = targets[idx].appMismatchMessage {
                    targets[idx].lastError = mismatch
                    targets[idx].statusWord = .issues
                } else if let launchError = targets[idx].launchError {
                    targets[idx].lastError = launchError
                    targets[idx].statusWord = .issues
                } else {
                    switch WorkbenchWorkflow.status(media: targets[idx].mediaError != nil,
                        refresh: targets[idx].linuxRefreshError != nil, preserve: preservingErrors, prior: targets[idx].lastError != nil,
                        asleep: targets[idx].isAsleep, sampled: captureKind == .sampledPreview,
                        extra: !targets[idx].unverifiedSettings.isEmpty) {
                    case .issues:
                        targets[idx].lastError = targets[idx].mediaError
                        targets[idx].statusWord = .issues
                    case .preserve:
                        if targets[idx].statusWord == .offline && !targets[idx].isAsleep {
                            targets[idx].statusWord = targets[idx].lastError != nil
                                ? .issues
                                : (captureKind == .sampledPreview ? .sampled : .live)
                        }
                    case .asleep: targets[idx].statusWord = .asleep
                    case .sampled, .live: applyFrameStatus(at: idx)
                    }
                }
            }
        }
        foreignProjectSessions = foreign

        for idx in targets.indices where !matchedTargetIds.contains(targets[idx].id) {
            let plan = faber_workbench_session_detach_v1(
                targets[idx].sessionId != nil, targets[idx].isBusy,
                preservingErrors, targets[idx].lastError != nil
            )
            guard plan.detach else { continue }
            if let oldSession = targets[idx].sessionId {
                closeSSHTunnel(forSession: oldSession)
            }
            targets[idx].bindSession(nil)
            if plan.clear_asleep { targets[idx].isAsleep = false }
            if plan.set_offline { targets[idx].statusWord = .offline }
        }
        syncTargetRemoteFlags()
        syncHealthLiveContext()
    }

    func stopForeignSession(_ sessionId: String) async {
        do {
            _ = try await daemonClient.stopSession(session: sessionId)
            foreignProjectSessions.removeAll { $0.session == sessionId }
        } catch {
            logLocalUIErrorIfUnlogged(
                component: "workbench.session",
                sessionId: sessionId,
                rpcMethod: "session.stop",
                error: error
            )
        }
        await refreshSessionsFromDaemon(preservingErrors: true)
    }

    func stopAllForeignSessions() async {
        let context = projectContext
        let ids = foreignProjectSessions.map(\.session)
        for id in ids {
            guard context == projectContext else { break }
            guard foreignProjectSessions.contains(where: { $0.session == id }) else {
                continue
            }
            await stopForeignSession(id)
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
            hover = nil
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
            if let manifest {
                targets[idx].appliedRouteID = WorkbenchWorkflow.scene(route, target: session.targetId, manifest: manifest)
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
        let restore = WorkbenchWorkflow.resubscribe(media: targets[idx].mediaError, last: targets[idx].lastError,
                                                     sampled: targets[idx].captureKind == .sampledPreview)
        if restore != .keep {
            targets[idx].lastError = nil
            applyFrameStatus(at: idx)
        }
        targets[idx].mediaError = nil
        let failed: @MainActor @Sendable (String) -> Void = { [weak self] message in
            guard let self, let i = self.targets.firstIndex(where: { $0.mediaTicket == ticket }),
                  WorkbenchWorkflow.subscribe(bound: self.targets[i].sessionId == session,
                      sleeping: self.targets[i].isAsleep, stopping: self.targets[i].lifecycleOperation == .stopping) else { return }
            self.targets[i].mediaError = message
            self.targets[i].lastError = message
            self.targets[i].statusWord = .issues
        }
        do {
            startMediaConsumerIfNeeded()
            _ = try await daemonClient.subscribeMedia(session: session, codecPref: "jpeg", maxFps: 30,
                                                      disconnected: failed)
        } catch {
            failed("Media subscription failed: " + error.localizedDescription)
        }
    }

    func stopDaemonStreams() {
        syncTicket = UUID()
        for idx in targets.indices { targets[idx].mediaTicket = nil }
        mediaConsumerTask?.cancel()
        mediaConsumerTask = nil
        daemonClient.stopMediaStreamListener()
        closeAllSSHTunnels()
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

    static func shouldAutoClearOnFreshFrame(
        error: String,
        mediaError: String?,
        linuxRefreshError: String?,
        appMismatchMessage: String?,
        launchError: String? = nil
    ) -> Bool {
        if let linuxRefreshError, error == linuxRefreshError { return false }
        if let appMismatchMessage, error == appMismatchMessage { return false }
        if let launchError, error == launchError { return false }
        let lower = error.lowercased()
        if lower.hasPrefix("expected ") && lower.contains("captured desktop shows") { return false }
        if let mediaError, error == mediaError { return true }
        if lower.contains("media frame capture failed")
            || lower.contains("media socket disconnected")
            || lower.contains("media subscription failed") {
            return true
        }
        if lower.contains("desktop guest command failed") || lower.contains("could not execute desktop guest") {
            return lower.contains("[capture]") || lower.contains("guest capture command")
        }
        return false
    }

    func ingestMediaFrame(_ frame: MediaFrame) {
        guard let idx = targets.firstIndex(where: { target in
            guard let sid = target.sessionId else { return false }
            return MediaFrameHeader.sessionHash(sid) == frame.header.sessionHash
        }) else {
            return
        }
        let targetId = targets[idx].id
        guard WorkbenchWorkflow.accept(frame.header, held: isLiveFrameHeld && targetId == focusedTargetId,
            minimum: targets[idx].desktop == nil ? 0 : targets[idx].epoch,
            displayed: targets[idx].frameGeneration, sequence: targets[idx].frameSeq) else { return }
        guard let decoded = DecodedMediaFrame.decode(from: frame, sessionId: targets[idx].sessionId) else {
            return
        }
        targets[idx].lastGoodFrame = decoded
        targets[idx].frameGeneration = frame.header.generation
        targets[idx].frameSeq = frame.header.seq
        targets[idx].captureKind = frame.header.captureKind
        targets[idx].isAsleep = false
        let previousMediaError = targets[idx].mediaError
        targets[idx].mediaError = nil
        if let currentError = targets[idx].lastError,
           Self.shouldAutoClearOnFreshFrame(
            error: currentError,
            mediaError: previousMediaError,
            linuxRefreshError: targets[idx].linuxRefreshError,
            appMismatchMessage: targets[idx].appMismatchMessage,
            launchError: targets[idx].launchError
           ) {
            targets[idx].lastError = nil
        }
        syncExternalLinuxFrameIfNeeded(at: idx)
        applyFrameStatus(at: idx)
    }

    private func applyFrameStatus(at index: Int) {
        let target = targets[index]
        switch WorkbenchWorkflow.frameStatus(applying: target.isApplying, error: target.lastError != nil,
            audit: target.auditReceipt, sampled: target.captureKind == .sampledPreview,
            unverified: !target.unverifiedSettings.isEmpty) {
        case .keep: break
        case .issues: targets[index].statusWord = .issues
        case .live: targets[index].statusWord = .live
        case .sampled: targets[index].statusWord = .sampled
        }
    }

    /// A CLI command or the source watcher can advance the session without a local Apply.
    /// Claim this epoch synchronously so subsequent frames never repeat the RPCs.
    private func syncExternalLinuxFrameIfNeeded(at idx: Int) {
        guard targets[idx].previewState.sync, let sid = targets[idx].sessionId else { return }
        let id = targets[idx].id
        let epoch = targets[idx].frameGeneration
        invalidateLinuxScene(at: idx, epoch: epoch)
        targets[idx].lastError = nil
        let context = projectContext
        Task { @MainActor [weak self, daemonClient] in
            let sessions: [DaemonSessionSummary]
            do {
                sessions = try await daemonClient.listSessions(targetId: id, platform: .linux)
            } catch {
                guard let self, let index = self.targets.firstIndex(where: { $0.id == id && $0.sessionId == sid }),
                      WorkbenchWorkflow.external(context: context == self.projectContext,
                        epoch: self.targets[index].epoch == epoch, applying: self.targets[index].isApplying,
                        matched: false, error: true) == .mismatch else { return }
                self.targets[index].lastError = error.localizedDescription
                self.targets[index].statusWord = .issues
                self.reportSyncFailure("session.list", error)
                return
            }
            guard let self, let index = self.targets.firstIndex(where: { $0.id == id && $0.sessionId == sid })
            else { return }
            let row = sessions.first(where: { $0.session == sid && $0.targetId == id && $0.epoch == epoch })
            let effect = WorkbenchWorkflow.external(context: context == self.projectContext,
                epoch: self.targets[index].epoch == epoch, applying: self.targets[index].isApplying,
                matched: row.map { self.matchesProject($0, target: self.targets[index]) } == true,
                error: row?.linuxRefreshError != nil)
            switch effect {
            case .ignore: return
            case .mismatch:
                self.targets[index].lastError = "Could not match the refreshed Linux preview. Reconnect the target."
                self.targets[index].statusWord = .issues
                return
            case .metadata, .inspect:
                guard let row else { return }
                self.applyLinuxMetadata(row, at: index)
            }
            guard effect == .inspect, self.targets[index].autoInspection else { return }
            await self.refreshInspectionAndAudit(targetId: id, sessionId: sid, epoch: epoch)
        }
    }

    func refreshInspectionAndAudit(targetId: String, sessionId: String, epoch: UInt64,
                                   pinTicket: UUID? = nil,
                                   onInspection: (() -> Void)? = nil) async {
        let context = projectContext
        let index = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId && $0.epoch == epoch })
        let ticketPlan = faber_workbench_inspection_ticket_v1(
            index != nil,
            index.map { targets[$0].isApplying } ?? false,
            pinTicket != nil,
            pinInspections[targetId] != nil
        )
        guard ticketPlan.allow, let index else { return }
        let backgroundTicket: UUID?
        if ticketPlan.mode == 1, let pinTicket {
            pinInspections[targetId] = pinTicket
            // Rotate the background inspection ticket so any in-flight background poll
            // on the same (sessionId, epoch) is immediately retired and cannot overwrite
            // post-pin observations or clear awaitingInputInspection prematurely.
            targets[index].inspectionTicket = UUID()
            backgroundTicket = nil
        } else {
            let ticket = UUID()
            targets[index].inspectionTicket = ticket
            backgroundTicket = ticket
        }
        defer {
            if ticketPlan.clear_pin_ticket_on_defer, let pinTicket, pinInspections[targetId] == pinTicket {
                pinInspections[targetId] = nil
                if let current = targets.firstIndex(where: { $0.id == targetId }) {
                    targets[current].awaitingInputInspection = false
                }
            }
            if ticketPlan.clear_background_awaiting_on_defer, let backgroundTicket,
               let current = targets.firstIndex(where: { $0.id == targetId && $0.inspectionTicket == backgroundTicket }) {
                targets[current].awaitingInputInspection = false
            }
        }
        await WorkbenchWorkflow.refresh(session: sessionId, epoch: epoch, current: {
            let target = targetState(id: targetId)
            let ticketMatches = if let pinTicket {
                pinInspections[targetId] == pinTicket
            } else {
                target?.inspectionTicket == backgroundTicket
            }
            return context == projectContext && target?.sessionId == sessionId && target?.epoch == epoch &&
                ticketMatches
        }, displayed: { targetState(id: targetId)?.latestObservation?.snapshot == $0.snapshot },
           inspect: { try await daemonClient.inspect(request: $0) },
           grade: { await GraderBridge.computeContrastReport(for: $0) },
           audit: { try await daemonClient.runAudit(targetPath: nil, session: sessionId,
                                                    snapshot: $0.snapshot, platform: $0.platform) },
           showObservation: { observation in
               guard let i = targets.firstIndex(where: { $0.id == targetId }) else { return }
               targets[i].awaitingInputInspection = false
               targets[i].auditReceipt = nil
               targets[i].contrastReport = nil
               updateObservation(observation, for: targetId)
               onInspection?()
           },
           showContrast: { updateContrastReport($0, for: targetId) },
           showAudit: { updateAuditReceipt($0, for: targetId) },
           report: { await handlePostDispatchFailure($0, targetId: targetId, actionKind: $1) })
    }

    // MARK: - Scenario Broadcast & Applying State

    private var requestedScope: WorkbenchWorkflow.RequestScope {
        switch applyScope {
        case .thisPlatform: .focus
        case .visiblePeers: .visible
        case .allTargets: .all
        }
    }

    func targetIDsForScope() -> [String] {
        requestedScope.targets(focused: focusedTarget?.id, comparing: activeLens == .compare,
            columns: compareTargetIds, peers: filteredTargetsForActiveClass.map(\.id), all: targets.map(\.id))
    }

    /// Transitions target tiles into `.applying` while strictly preserving `lastGoodFrame`.
    func beginApplyingState(targetIds: [String]) {
        for id in targetIds {
            if let idx = targets.firstIndex(where: { $0.id == id }) {
                if id == focusedTargetId { hover = nil }
                // The old epoch remains visible until target.set returns. Retire its pending inspection now.
                targets[idx].inspectionTicket = UUID()
                pinInspections[id] = nil
                targets[idx].awaitingInputInspection = false
                targets[idx].isApplying = true
                targets[idx].statusWord = .applying
                targets[idx].lastError = nil
            }
        }
    }

    func applyScenarioToScope() async {
        guard !isApplyingScenario else { return }
        let scopeIds = targetIDsForScope()
        let context = projectContext
        // Capture one request before the first await. Switching focus or receiving an
        // inspection from column A must not change what is sent to column B.
        let route = selectedScreenId
        guard let manifest,
              WorkbenchWorkflow.scenario(populated: !scopeIds.isEmpty, declared: !manifest.routes.isEmpty,
            bound: orderedRouteIDs.contains(route)) == .dispatch else {
            liveRuntimeGuidanceBanner = "Choose targets with a shared screen before applying this scenario."
            return
        }
        let appearance = selectedAppearance
        let selection = WorkbenchRequests.Selection(theme: appearance.themeParam, fixture: selectedScenarioName,
            contrast: appearance.contrastParam, locale: selectedLocale, textScale: selectedTypeScale.scaleMultiplier,
            posture: selectedPosture, scope: requestedScope)
        let sharedViewport = linuxPreviewScope.isEmpty ? nil : linuxViewport
        isApplyingScenario = true
        beginApplyingState(targetIds: scopeIds)

        defer { if context == projectContext { isApplyingScenario = false } }

        for id in scopeIds {
            guard context == projectContext else { return }
            guard let idx = targets.firstIndex(where: { $0.id == id }) else { continue }
            guard let sid = targets[idx].sessionId else {
                targets[idx].isApplying = false
                switch WorkbenchWorkflow.idle(asleep: targets[idx].isAsleep, frame: targets[idx].lastGoodFrame != nil,
                                              error: targets[idx].auditReceipt?.status == .fail) {
                case .offline: targets[idx].statusWord = .offline
                case .asleep: targets[idx].statusWord = .asleep
                case .settled: targets[idx].statusWord = .settled
                case .issues: targets[idx].statusWord = .issues
                }
                continue
            }

            let preview = targets[idx].desktop != nil
            defer {
                if context == projectContext, preview, let current = targets.firstIndex(where: { $0.id == id && $0.sessionId == sid }) {
                    syncExternalLinuxFrameIfNeeded(at: current)
                }
            }
            let change: WorkbenchWorkflow.ChangeRequest
            do {
                let requests = try WorkbenchRequests(manifest: manifest, id: id, path: context.url?.path,
                    viewport: sharedViewport ?? targets[idx].viewport, posture: targets[idx].posture)
                change = try requests.change(session: sid, route: route, selection: selection)
            } catch {
                targets[idx].isApplying = false
                targets[idx].statusWord = .issues
                targets[idx].lastError = error.localizedDescription
                continue
            }
            let viewport = change.viewport
            do {
                let results = try await daemonClient.setTargetState(
                    session: change.session, routeId: change.routeId, fixture: change.fixture, theme: change.theme,
                    contrast: change.contrast, textScale: change.textScale, locale: change.locale,
                    posture: change.posture, viewport: change.viewport, scope: change.scope
                )
                guard context == projectContext, let idx = targets.firstIndex(where: { $0.id == id && $0.sessionId == sid }) else { continue }
                targets[idx].isApplying = false
                let changeStatus = WorkbenchWorkflow.changeStatus(results[sid]?.status, error: results[sid]?.error)
                let decision = WorkbenchWorkflow.receipt(current: context == projectContext,
                    received: results[sid] != nil, failed: changeStatus == .failed,
                    media: targets[idx].mediaError != nil, epoch: targets[idx].epoch, incoming: results[sid]?.epoch)
                guard decision != .discard else {
                    applyFrameStatus(at: idx)
                    continue
                }
                guard decision != .missing, let res = results[sid] else {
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

                if decision == .failed {
                    let err = res.error.flatMap { $0.isEmpty ? nil : $0 }
                        ?? "Unconfirmed target.set status: \(res.status)"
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
                    let status = WorkbenchWorkflow.status(sampled: targets[idx].captureKind == .sampledPreview
                        || changeStatus == .sampled, extra: !unverified.isEmpty)
                    targets[idx].statusWord = status == .sampled ? .sampled : .live
                    if !unverified.isEmpty {
                        recordLedgerEntry(
                            kind: "target.set",
                            verdict: "SAMPLED",
                            detail: "\(targets[idx].displayTitle): unverified \(unverified.joined(separator: ", "))"
                        )
                    }
                    if decision == .resubscribe {
                        await subscribePreview(targetId: id, session: sid)
                        guard context == projectContext, let current = targetState(id: id), current.sessionId == sid, current.mediaError == nil else { continue }
                    }
                    guard context == projectContext, let current = targetState(id: id), current.sessionId == sid else { continue }
                    if current.autoInspection { await refreshInspectionAndAudit(targetId: id, sessionId: sid, epoch: current.epoch) }
                }
            } catch {
                guard context == projectContext, let idx = targets.firstIndex(where: { $0.id == id && $0.sessionId == sid }) else { continue }
                targets[idx].isApplying = false
                await handlePostDispatchFailure(error, targetId: id, actionKind: "target.set")
            }
        }
    }

    func wakeTarget(_ targetId: String) async {
        await startTarget(targetId)
    }

    private func attachPreview(_ id: String, session: String, epoch: UInt64) async {
        let context = projectContext
        await subscribePreview(targetId: id, session: session)
        let current = targetState(id: id)
        guard WorkbenchEffects.after(.subscribed, current: context == projectContext,
            valid: current?.sessionId == session && current?.epoch == epoch,
            ok: current?.mediaError == nil) == .inspect else { return }
        // Reconnect only after the core accepted this session's subscription.
        if !daemonConnected {
            daemonConnected = true
            daemonError = nil
            startMediaConsumerIfNeeded()
        }
        if current?.autoInspection == true {
            await refreshInspectionAndAudit(targetId: id, sessionId: session, epoch: epoch)
        }
    }

    /// Registers an external real-machine `tcp-rfb` session with `FaberDaemonService`,
    /// subscribes its `MediaHub` live frame stream, and focuses the tile in Workbench.
    @discardableResult
    func connectRealMachineRFB(
        host: String,
        port: Int,
        ephemeralPassword: String? = nil,
        sshTunnel: SSHPortTunnelLease? = nil,
        displayHost: String? = nil,
        displayPort: Int? = nil,
        sshTunnelHost: String? = nil,
        sshRemotePort: Int? = nil,
        sshPort: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false
    ) async throws -> String {
        let context = projectContext
        let summary = try await daemonClient.connectRealMachineRFB(
            host: host,
            port: port,
            manifestPath: sessionManifestURL?.path,
            ephemeralPassword: ephemeralPassword,
            sshTunnelHost: sshTunnelHost,
            sshRemotePort: sshRemotePort,
            sshPort: sshPort,
            proxyJump: proxyJump,
            allowHostWindow: allowHostWindow
        )
        guard context == projectContext else {
            sshTunnel?.close()
            _ = try? await daemonClient.stopSession(session: summary.session)
            throw CancellationError()
        }
        if let sshTunnel {
            registerSSHTunnel(sshTunnel, forSession: summary.session)
        }

        let captureKind = summary.resolvedCaptureKind
        let idx: Int
        if let existing = targets.firstIndex(where: { $0.id == summary.targetId }) {
            idx = existing
        } else {
            let newTarget = WorkbenchTargetState(
                id: summary.targetId,
                platform: summary.resolvedPlatform ?? .macos,
                deviceClass: .desktop,
                posture: .desktop,
                declaredFoldablePostures: [],
                viewport: summary.viewport ?? [1440, 900],
                sessionId: nil,
                epoch: summary.epoch,
                captureKind: captureKind,
                statusWord: captureKind == .sampledPreview ? .sampled : .live,
                isApplying: false,
                isAsleep: false,
                lastGoodFrame: nil,
                fallbackImagePath: nil,
                frameGeneration: 0,
                frameSeq: 0,
                latestObservation: nil,
                contrastReport: nil,
                auditReceipt: nil
            )
            targets.append(newTarget)
            idx = targets.count - 1
        }

        targets[idx].bindSession(summary.session)
        if let displayHost, let displayPort {
            let formatted = displayHost.contains(":") ? "[\(displayHost)]:\(displayPort)" : "\(displayHost):\(displayPort)"
            targets[idx].sessionDevice = formatted
            targets[idx].sessionHost = displayHost
        } else {
            targets[idx].sessionDevice = summary.device
            targets[idx].sessionHost = summary.host ?? host
        }
        targets[idx].sessionTransport = summary.transport ?? "tcp-rfb"
        targets[idx].autoInspection = summary.autoInspection ?? false
        if let size = summary.viewport, size.count == 2 {
            targets[idx].viewport = size
        }
        targets[idx].epoch = summary.epoch
        targets[idx].captureKind = captureKind
        targets[idx].isAsleep = false
        targets[idx].isApplying = false
        targets[idx].lifecycleOperation = nil
        targets[idx].lastError = nil
        targets[idx].mediaError = nil
        targets[idx].statusWord = captureKind == .sampledPreview ? .sampled : .live

        selectedDeviceClass = .desktop
        activeLens = .focus
        focusedTargetId = targets[idx].id

        startMediaConsumerIfNeeded()
        await attachPreview(targets[idx].id, session: summary.session, epoch: summary.epoch)
        return targets[idx].id
    }

    func startTarget(_ targetId: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }),
              WorkbenchWorkflow.allows(.start, busy: targets[idx].isBusy, session: targets[idx].sessionId != nil) else { return }
        let target = targets[idx]
        if target.isRunning, let session = target.sessionId {
            // Retry a lost subscription without requesting a second foreground lease.
            guard !target.isApplying, target.lastError != nil || target.mediaError != nil else { return }
            await attachPreview(targetId, session: session, epoch: target.epoch)
            return
        }
        let context = projectContext
        let viewport = linuxPreviewScope.contains(where: { $0.id == target.id }) ? linuxViewport : target.viewport
        guard let manifest, manifest.targets[target.id] != nil else {
            targets[idx].lastError = "Not configured in faber.yaml"
            return
        }
        let start: WorkbenchWorkflow.Start
        do {
            start = try WorkbenchRequests(manifest: manifest, id: target.id, path: context.url?.path,
                                          viewport: viewport, posture: target.posture).start
        } catch {
            targets[idx].lastError = error.localizedDescription
            return
        }
        targets[idx].lifecycleOperation = .starting
        targets[idx].statusWord = .starting
        targets[idx].lastError = nil

        do {
            let summary = try await daemonClient.startSession(
                targetId: start.targetId, platform: start.platform, manifestPath: start.manifestPath,
                posture: start.posture, viewport: start.viewport, baseURL: start.baseURL,
                bundleId: start.bundleId, device: start.device
            )
            guard context == projectContext, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
            let effect = WorkbenchEffects.after(.started,
                current: targets[updatedIdx].lifecycleOperation == .starting,
                valid: summary.targetId == targetId && matchesProject(summary, target: target),
                ok: WorkbenchWorkflow.sceneState(summary.session, summary.status) == .running)
            guard effect != .discard else { return }
            guard effect == .attach else {
                throw DaemonClientError.invalidResponse("Session start did not identify the requested target.")
            }
            let captureKind = summary.resolvedCaptureKind
            targets[updatedIdx].bindSession(summary.session)
            targets[updatedIdx].sessionDevice = summary.device
            targets[updatedIdx].sessionTransport = summary.transport
            targets[updatedIdx].sessionHost = summary.host
            targets[updatedIdx].autoInspection = summary.autoInspection ?? true
            if target.desktop != nil {
                targets[updatedIdx].viewport = summary.viewport ?? viewport
                targets[updatedIdx].appliedRouteID = WorkbenchWorkflow.scene(
                    summary.routeId ?? "populated", target: target.id, manifest: manifest)
                targets[updatedIdx].appliedAppearance = "System"
            }
            targets[updatedIdx].epoch = summary.epoch
            targets[updatedIdx].captureKind = captureKind
            targets[updatedIdx].isAsleep = false
            targets[updatedIdx].isApplying = false
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].unverifiedSettings = []
            targets[updatedIdx].statusWord = captureKind == .sampledPreview ? .sampled : .live
            applySessionForegroundState(summary, at: updatedIdx)
            await attachPreview(target.id, session: summary.session, epoch: summary.epoch)
        } catch {
            guard context == projectContext, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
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
                    if let status = WorkbenchEffects.failure(code: code, desktop: target.desktop != nil,
                                                            known: targets[updatedIdx].runtimeStatus != nil) {
                        targets[updatedIdx].runtimeStatus = status
                    }
                }
                surfacedError = clientError.localizedDescription
            } else {
                surfacedError = error.localizedDescription
            }
            targets[updatedIdx].lastError = surfacedError
            logLocalUIErrorIfUnlogged(
                component: "workbench.session",
                platform: target.platform.rawValue,
                rpcMethod: "session.start",
                error: error,
                remediation: surfacedRemediation
            )
        }
    }

    func stopTarget(_ targetId: String) async {
        await stopTarget(targetId, restart: false)
    }

    private func stopTarget(_ targetId: String, restart: Bool) async {
        let context = projectContext
        guard let idx = targets.firstIndex(where: { $0.id == targetId }),
              let sid = targets[idx].sessionId,
              WorkbenchWorkflow.allows(.stop, busy: targets[idx].isBusy, session: targets[idx].sessionId != nil) else { return }
        targets[idx].lifecycleOperation = .stopping
        targets[idx].statusWord = .stopping
        targets[idx].mediaTicket = nil
        targets[idx].lastError = nil

        do {
            let stopped = try await daemonClient.stopSession(session: sid)
            let effect = WorkbenchEffects.after(.stopped, current: projectContext == context,
                                                ok: stopped, restart: restart)
            guard effect != .discard else { return }
            if effect == .reconcile {
                throw DaemonClientError.invalidResponse("The daemon did not confirm the session stopped.")
            }
            guard let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sid }) else { return }
            closeSSHTunnel(forSession: sid)
            targets[updatedIdx].bindSession(nil)
            targets[updatedIdx].isAsleep = false
            targets[updatedIdx].isApplying = false
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].statusWord = .offline
            if effect == .restart { await startTarget(targetId) }
        } catch {
            guard projectContext == context, let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sid }) else { return }
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].lastError = error.localizedDescription
            targets[updatedIdx].statusWord = .issues
            logLocalUIErrorIfUnlogged(
                component: "workbench.session",
                platform: targets[updatedIdx].platform.rawValue,
                sessionId: sid,
                rpcMethod: "session.stop",
                error: error
            )
            await refreshSessionsFromDaemon(preservingErrors: true)
        }
    }

    func restartTarget(_ targetId: String) async {
        let target = targetState(id: targetId)
        switch WorkbenchWorkflow.restart(present: target != nil, busy: target?.isBusy == true,
                                         session: target?.sessionId != nil) {
        case .ignore: break
        case .stopFirst: await stopTarget(targetId, restart: true)
        case .start: await startTarget(targetId)
        }
    }

    func snapshotTarget(_ targetId: String) async {
        guard let target = targetState(id: targetId), let sessionId = target.sessionId, !target.isBusy else { return }
        do {
            let ok = try await daemonClient.snapshotTarget(session: sessionId)
            recordLedgerEntry(kind: "target.snapshot", verdict: ok ? "OK" : "FAIL", detail: target.displayTitle)
            if !ok {
                daemonError = "Snapshot failed for \(target.displayTitle)."
            }
        } catch {
            let msg = FaberErrorCatalog.describe(error).summary
            daemonError = msg
            recordLedgerEntry(kind: "target.snapshot", verdict: "ERROR", detail: "\(target.displayTitle): \(msg)")
        }
    }

    private func invalidateTargetAfterCheckpoint(at idx: Int) {
        let minNextEpoch = max(targets[idx].epoch, targets[idx].frameGeneration) + 1
        targets[idx].applyReset([.media, .observations, .settings])
        // Advance the minimum accepted epoch/generation so queued pre-checkpoint frames
        // can never repopulate lastGoodFrame after a failed or succeeded checkpoint transition.
        targets[idx].epoch = minNextEpoch
        targets[idx].frameGeneration = minNextEpoch
    }

    func restoreTarget(_ targetId: String) async {
        guard let initialIdx = targets.firstIndex(where: { $0.id == targetId }),
              let sessionId = targets[initialIdx].sessionId,
              !targets[initialIdx].isBusy else { return }
        let context = projectContext
        let title = targets[initialIdx].displayTitle
        do {
            let ok = try await daemonClient.restoreTarget(session: sessionId)
            guard context == projectContext,
                  let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId }) else { return }
            recordLedgerEntry(kind: "target.restore", verdict: ok ? "OK" : "FAIL", detail: title)
            invalidateTargetAfterCheckpoint(at: updatedIdx)
            syncHealthLiveContext()
            let refreshed = await refreshSessionsFromDaemon(preservingErrors: true)
            guard context == projectContext, refreshed else { return }
            if ok {
                if let live = targetState(id: targetId),
                   live.sessionId == sessionId,
                   !live.isAsleep,
                   live.mediaTicket == nil {
                    await subscribePreview(targetId: targetId, session: sessionId)
                }
            } else {
                daemonError = "Restore failed for \(title)."
            }
        } catch {
            guard context == projectContext else { return }
            if let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId }) {
                invalidateTargetAfterCheckpoint(at: updatedIdx)
                syncHealthLiveContext()
                _ = await refreshSessionsFromDaemon(preservingErrors: true)
                guard context == projectContext else { return }
            }
            let msg = FaberErrorCatalog.describe(error).summary
            daemonError = msg
            recordLedgerEntry(kind: "target.restore", verdict: "ERROR", detail: "\(title): \(msg)")
        }
    }

    func suspendTarget(_ targetId: String) async {
        guard let initialIdx = targets.firstIndex(where: { $0.id == targetId }),
              let sessionId = targets[initialIdx].sessionId,
              !targets[initialIdx].isBusy else { return }
        let context = projectContext
        let title = targets[initialIdx].displayTitle
        do {
            let ok = try await daemonClient.suspendTarget(session: sessionId)
            guard context == projectContext,
                  let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId }) else { return }
            if ok {
                targets[updatedIdx].mediaTicket = nil
                targets[updatedIdx].isAsleep = true
                targets[updatedIdx].statusWord = .asleep
                syncHealthLiveContext()
            } else {
                invalidateTargetAfterCheckpoint(at: updatedIdx)
                syncHealthLiveContext()
                _ = await refreshSessionsFromDaemon(preservingErrors: true)
                guard context == projectContext else { return }
                daemonError = "Suspend failed for \(title)."
            }
            recordLedgerEntry(kind: "target.suspend", verdict: ok ? "OK" : "FAIL", detail: title)
        } catch {
            guard context == projectContext else { return }
            if let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId }) {
                invalidateTargetAfterCheckpoint(at: updatedIdx)
                syncHealthLiveContext()
                _ = await refreshSessionsFromDaemon(preservingErrors: true)
                guard context == projectContext else { return }
            }
            let msg = FaberErrorCatalog.describe(error).summary
            daemonError = msg
            recordLedgerEntry(kind: "target.suspend", verdict: "ERROR", detail: "\(title): \(msg)")
        }
    }

    func resumeTarget(_ targetId: String) async {
        guard let initialIdx = targets.firstIndex(where: { $0.id == targetId }),
              let sessionId = targets[initialIdx].sessionId,
              !targets[initialIdx].isBusy else { return }
        let context = projectContext
        let title = targets[initialIdx].displayTitle
        do {
            let ok = try await daemonClient.resumeSession(session: sessionId)
            guard context == projectContext,
                  let updatedIdx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId }) else { return }
            if ok {
                targets[updatedIdx].isAsleep = false
                invalidateTargetAfterCheckpoint(at: updatedIdx)
                syncHealthLiveContext()
                _ = await refreshSessionsFromDaemon(preservingErrors: true)
                guard context == projectContext else { return }
                if let live = targetState(id: targetId),
                   live.sessionId == sessionId,
                   !live.isAsleep,
                   live.mediaTicket == nil {
                    await subscribePreview(targetId: targetId, session: sessionId)
                }
            } else {
                daemonError = "Resume failed for \(title)."
            }
            recordLedgerEntry(kind: "target.resume", verdict: ok ? "OK" : "FAIL", detail: title)
        } catch {
            guard context == projectContext else { return }
            let msg = FaberErrorCatalog.describe(error).summary
            daemonError = msg
            recordLedgerEntry(kind: "target.resume", verdict: "ERROR", detail: "\(title): \(msg)")
        }
    }

    func compareTwoPNGs(beforeURL: URL, afterURL: URL) async {
        let context = projectContext
        let capturedTargetId = focusedTarget?.id ?? "manual"
        let capturedPlatform = focusedTarget?.platform ?? .macos
        let capturedAppearance = selectedAppearance
        let beforeName = beforeURL.lastPathComponent
        let afterName = afterURL.lastPathComponent
        let screenId = beforeURL.deletingPathExtension().lastPathComponent
        do {
            // Snapshot both PNGs into an immutable per-diff directory so external file edits
            // cannot desync the displayed verdict/SSIM or corrupt a promoted baseline.
            let snapshotDir = FaberRuntimeProfile.current.dataDir
                .appendingPathComponent("manual-diffs/\(UUID().uuidString.lowercased())", isDirectory: true)
            try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
            let beforeCopy = snapshotDir.appendingPathComponent("before.png")
            let afterCopy = snapshotDir.appendingPathComponent("after.png")
            let beforeData: Data = try {
                let accessed = beforeURL.startAccessingSecurityScopedResource()
                defer { if accessed { beforeURL.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: beforeURL)
            }()
            let afterData: Data = try {
                let accessed = afterURL.startAccessingSecurityScopedResource()
                defer { if accessed { afterURL.stopAccessingSecurityScopedResource() } }
                return try Data(contentsOf: afterURL)
            }()
            try beforeData.write(to: beforeCopy, options: .atomic)
            try afterData.write(to: afterCopy, options: .atomic)

            let result = try await daemonClient.runDiff(beforePath: beforeCopy.path, afterPath: afterCopy.path)
            guard context == projectContext else { return }
            let cell = ReviewScenarioCell(
                id: "manual-diff-\(UUID().uuidString.prefix(8))",
                targetId: capturedTargetId,
                platform: capturedPlatform,
                screenId: screenId,
                screenTitle: "\(beforeName) vs \(afterName)",
                scenarioName: "Manual Diff",
                appearance: capturedAppearance,
                beforeImagePath: beforeCopy.path,
                afterImagePath: afterCopy.path,
                heatmapImagePath: result.heatmapPath,
                passed: result.passed,
                ssim: result.ssim,
                evidenceStatus: result.passed ? "PASS" : "FAIL"
            )
            reviewCells.insert(cell, at: 0)
            activeDiffState = DiffComparisonState(cell: cell)
            reviewKeepsDiffInline = true
            activeLens = .review
            reviewError = nil
            reviewStatusMessage = "Compared \(beforeName) vs \(afterName) (\(result.passed ? "PASS" : "DIFF"))."
            recordLedgerEntry(
                kind: "diff.run",
                verdict: result.passed ? "PASS" : "DIFF",
                detail: "\(beforeName) vs \(afterName)"
            )
        } catch {
            guard context == projectContext else { return }
            let msg = FaberErrorCatalog.describe(error).summary
            reviewStatusMessage = nil
            reviewError = "PNG diff failed: \(msg)"
            recordLedgerEntry(kind: "diff.run", verdict: "ERROR", detail: msg)
        }
    }

    func refreshDesignContractStatus() async {
        guard !isLoadingDesignStatus else { return }
        isLoadingDesignStatus = true
        designStatusError = nil
        defer { isLoadingDesignStatus = false }
        do {
            let describeReq = try DesignRequest(op: .describe)
            let describe = try await daemonClient.design(describeReq)
            designDescribeReceipt = describe
            if describe.status == "unsupported" {
                designStatusError = describe.message
                return
            }
            // Query strictly by projectId (never pass runtime focusedTarget.sessionId, which belongs
            // to a separate namespace from design_sessions and would hide active design leases).
            guard let projectId = manifest?.project.id, !projectId.isEmpty else {
                designStatusReceipt = nil
                designStatusError = nil
                return
            }
            let statusReq = try DesignRequest(
                op: .status,
                projectId: projectId
            )
            let status = try await daemonClient.design(statusReq)
            designStatusReceipt = status
            if status.status == "error" {
                designStatusError = status.message
            }
        } catch {
            designStatusError = FaberErrorCatalog.describe(error).summary
        }
    }

    func provisionTarget(_ targetId: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }),
              WorkbenchWorkflow.allows(.provision, busy: targets[idx].isBusy, session: targets[idx].sessionId != nil) else { return }
        let target = targets[idx]
        let context = projectContext
        targets[idx].lifecycleOperation = .provisioning
        targets[idx].statusWord = .provisioning
        targets[idx].lastError = nil

        do {
            let receipt = try await daemonClient.provisionTarget(
                platform: target.platform, name: target.desktop?.defaultDevice, dryRun: false
            )
            let readiness = WorkbenchWorkflow.namedReadiness(receipt, device: target.desktop?.defaultDevice,
                                                             platform: target.platform)
            let accepted = readiness.map { $0 == "VERIFIED" } ?? receipt.ok
            let next = WorkbenchEffects.after(.provisioned, current: context == projectContext,
                valid: receipt.platform == target.platform.rawValue &&
                    (target.desktop == nil || receipt.name == target.desktop?.defaultDevice), ok: accepted)
            guard next != .discard else { return }
            guard next == .probe else {
                throw DaemonClientError.invalidResponse("Provisioning receipt belongs to a different target.")
            }
            await refreshRuntimeCapabilities()
            guard context == projectContext, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
            let effect = WorkbenchEffects.after(.probed, current: targets[updatedIdx].lifecycleOperation == .provisioning,
                                                 ok: accepted, bound: targets[updatedIdx].sessionId != nil)
            guard effect != .discard else { return }
            targets[updatedIdx].lifecycleOperation = nil
            if let readiness {
                targets[updatedIdx].runtimeStatus = readiness
                targets[updatedIdx].runtimeRemediation = receipt.remediation
            }
            if let remediation = receipt.remediation, !remediation.isEmpty {
                targets[updatedIdx].runtimeRemediation = remediation
            }
            let detailText = receipt.remediation ?? receipt.status
            recordLedgerEntry(
                kind: "target.provision",
                verdict: accepted ? "READY" : receipt.status.uppercased(),
                detail: "\(target.displayTitle): \(detailText)"
            )
            if effect == .online || effect == .offline {
                targets[updatedIdx].lastError = nil
                targets[updatedIdx].statusWord = effect == .online ? .live : .offline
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
            guard context == projectContext, let updatedIdx = targets.firstIndex(where: { $0.id == targetId }) else { return }
            targets[updatedIdx].lifecycleOperation = nil
            targets[updatedIdx].lastError = error.localizedDescription
            targets[updatedIdx].statusWord = .offline
            logLocalUIErrorIfUnlogged(
                component: "workbench.provision",
                platform: target.platform.rawValue,
                rpcMethod: "target.provision",
                error: error
            )
            recordLedgerEntry(
                kind: "target.provision",
                verdict: "ERROR",
                detail: "\(target.displayTitle): \(error.localizedDescription)"
            )
        }
    }

    func startAllReadyTargets() async {
        let context = projectContext
        guard await refreshRuntimeCapabilities(), context == projectContext else { return }
        let readyIds = targets
            .filter {
                quarantinedPlatforms[$0.platform] == nil &&
                WorkbenchWorkflow.allows(
                    .startAll,
                    busy: $0.isBusy,
                    session: $0.sessionId != nil,
                    verified: HealthDoctorModel.isHealthyStatus($0.runtimeStatus)
                )
            }
            .map(\.id)
        for id in readyIds {
            guard context == projectContext else { return }
            guard let target = targetState(id: id),
                  quarantinedPlatforms[target.platform] == nil,
                  WorkbenchWorkflow.allows(
                    .startAll,
                    busy: target.isBusy,
                    session: target.sessionId != nil,
                    verified: HealthDoctorModel.isHealthyStatus(target.runtimeStatus)
                  ) else { continue }
            await startTarget(id)
        }
    }

    func runMatrixFromDaemon() async {
        let context = projectContext
        let path = context.url?.path
        let start = WorkbenchWorkflow.matrix(sandbox: false, path: path)
        guard start != .unavailable, let manifestPath = path else { return }
        do {
            let result = try await daemonClient.runMatrix(manifestPath: manifestPath, targets: nil, scenarios: nil, routes: nil)
            let decision = WorkbenchWorkflow.matrix(sandbox: false, path: manifestPath, current: context == projectContext,
                                                    capture: result.captureOnly, verdict: result.verificationVerdict)
            guard decision != .unavailable else { return }
            let isCaptureOnly = decision == .capture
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
            guard context == projectContext else { return }
            daemonError = error.localizedDescription
            logLocalUIErrorIfUnlogged(
                component: "workbench.matrix",
                rpcMethod: "matrix.run",
                error: error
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

        let assessment = ReviewEvidenceAvailability.assess(
            captureOnly: captureOnly, captureStatus: captureStatus, verdict: rawVerdict, legacy: cell.passed,
            before: hasBefore, after: hasAfter, missing: missingReason, reason: cell.incomparableReason
        )
        let formallyPassed = assessment.passed
        let evidenceStatus = assessment.status
        let incomparableReason = assessment.reason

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
        WorkbenchWorkflow.browser(targetId)
    }

    func forwardInspectedTap(targetId: String, normalizedX: Double, normalizedY: Double) async {
        let context = projectContext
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
            guard context == projectContext, let idx = targets.firstIndex(where: { $0.id == targetId && $0.sessionId == sessionId && $0.epoch == target.epoch }) else { return }
            let outcome = receipt.outcome(for: req)
            guard outcome != .failed else {
                throw DaemonClientError.invalidResponse("Action failed or receipt did not match. Inspect again before further input.")
            }
            targets[idx].lastError = nil
            recordLedgerEntry(kind: "act", verdict: receipt.effect.rawValue, detail: target.displayTitle)
            if let obs = receipt.observation {
                updateObservation(obs, for: targetId)
            }
        } catch {
            guard context == projectContext, let current = targetState(id: targetId),
                  current.sessionId == sessionId, current.epoch == target.epoch else { return }
            await handlePostDispatchFailure(error, targetId: targetId, actionKind: "act")
        }
    }

    func handlePostDispatchFailure(_ error: Error, targetId: String, actionKind: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }

        let agentFailure = (error as? AgentFailure) ?? (error as? DaemonClientError)?.agentFailureValue
        let outcome = WorkbenchWorkflow.outcome(remote: agentFailure != nil, transport: error is POSIXError,
            ambiguous: (error as? DaemonClientError)?.isAmbiguousPostDispatchFailure == true)
        let uncertain = outcome == .uncertain || agentFailure?.code == .outcomeUnknown
        let plan = WorkbenchWorkflow.failure(remote: outcome == .remote, uncertain: uncertain)
        let message = agentFailure?.message ?? error.localizedDescription
        let code = agentFailure?.code.rawValue ?? (uncertain ? "OUTCOME_UNKNOWN" : nil)
        targets[idx].lastError = agentFailure.map { "\($0.code.rawValue): \(message)" } ?? message
        if plan.issues { targets[idx].statusWord = .issues }
        logLocalUIErrorIfUnlogged(
            component: "workbench.\(actionKind)",
            platform: targets[idx].platform.rawValue,
            sessionId: targets[idx].sessionId,
            rpcMethod: actionKind,
            errorCode: code,
            error: error,
            remediation: (error as? DaemonClientError)?.remediationMessage
        )
        recordLedgerEntry(kind: actionKind, verdict: code ?? "ERROR",
                          detail: "\(targets[idx].displayTitle): \(message)")
        if plan.refresh { await refreshSessionsFromDaemon(preservingErrors: true) }
    }

    // MARK: - Observation, Contrast & Audit Updates

    private static let ignoredForegroundNames: Set<String> = [
        "desktop", "taskbar", "program manager", "explorer", "finder", "dock",
        "window server", "gnome shell", "plasmashell", "shell", "start", "search",
        "notification center", "system tray", "control center", "untitled",
    ]

    private static func cleanForegroundValue(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !ignoredForegroundNames.contains(trimmed.lowercased()) else {
            return nil
        }
        return trimmed
    }

    /// Detects when daemon-reported foreground app/window fields clearly belong to a different
    /// application than the target's declared `app` / `bundleId` (works even when `autoInspection == false`).
    static func detectDeclaredAppMismatch(
        declaredApp: String?,
        foregroundApp: String?,
        foregroundWindowTitle: String?,
        platform: FaberPlatform,
        hostLabel: String?
    ) -> String? {
        guard platform != .web,
              let raw = declaredApp?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let lowerRaw = raw.lowercased()
        if lowerRaw.hasPrefix("http://") || lowerRaw.hasPrefix("https://") || raw.hasPrefix("/") {
            return nil
        }
        let (displayName, tokens) = expectedAppIdentity(from: raw)
        guard !tokens.isEmpty else { return nil }

        let cleanApp = cleanForegroundValue(foregroundApp)
        let cleanTitle = cleanForegroundValue(foregroundWindowTitle)
        guard cleanApp != nil || cleanTitle != nil else { return nil }

        let combined = [cleanApp, cleanTitle].compactMap { $0 }.joined(separator: " ").lowercased()
        if tokens.contains(where: { combined.contains($0) }) {
            return nil
        }

        let observedName = cleanApp ?? cleanTitle!
        let host = hostLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostPhrase = (host?.isEmpty == false) ? host! : "target"
        return "Expected \(displayName) (\(raw)), but captured desktop shows \(observedName) — launch \(displayName) on \(hostPhrase)"
    }

    /// Detects when a desktop/mobile observation's foreground app/window (or root AX node) clearly
    /// belongs to a different application than the target's declared `app` / `bundleId`.
    static func detectDeclaredAppMismatch(
        declaredApp: String?,
        observation: InspectObservation,
        hostLabel: String?
    ) -> String? {
        guard observation.platform != .web,
              let raw = declaredApp?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let lowerRaw = raw.lowercased()
        if lowerRaw.hasPrefix("http://") || lowerRaw.hasPrefix("https://") || raw.hasPrefix("/") {
            return nil
        }
        let (displayName, tokens) = expectedAppIdentity(from: raw)
        guard !tokens.isEmpty else { return nil }

        let daemonApp = cleanForegroundValue(observation.foregroundApp)
        let daemonTitle = cleanForegroundValue(observation.foregroundWindowTitle)
        if daemonApp != nil || daemonTitle != nil {
            return detectDeclaredAppMismatch(
                declaredApp: raw,
                foregroundApp: daemonApp,
                foregroundWindowTitle: daemonTitle,
                platform: observation.platform,
                hostLabel: hostLabel
            )
        }

        let windowRoles: Set<String> = [
            "window", "axwindow", "application", "axapplication", "frame", "app", "dialog",
        ]

        // Inspect top-level/root app/window nodes first (fallback to root nodes if roles are missing).
        let rootNodes = observation.nodes.filter { $0.parentRef == nil }
        let candidates = (rootNodes.filter {
            let role = $0.role.lowercased().filter(\.isLetter)
            return windowRoles.contains(role)
        } + observation.nodes.filter {
            let role = $0.role.lowercased().filter(\.isLetter)
            return role == "application" || role == "axapplication"
        }).filter {
            cleanForegroundValue($0.name) != nil
        }
        guard !candidates.isEmpty else { return nil }

        let allObservedText = (candidates.map { "\($0.name) \($0.nativeId ?? "")" } + rootNodes.map(\.name))
            .joined(separator: " ")
            .lowercased()
        if tokens.contains(where: { allObservedText.contains($0) }) {
            return nil
        }

        let observedName = candidates[0].name.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = hostLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostPhrase = (host?.isEmpty == false) ? host! : "target"
        return "Expected \(displayName) (\(raw)), but captured desktop shows \(observedName) — launch \(displayName) on \(hostPhrase)"
    }

    private func applySessionForegroundState(_ session: DaemonSessionSummary, at idx: Int) {
        let targetId = targets[idx].id
        let expected = session.expectedApp ?? manifest?.targets[targetId]?.app
        if let expected, !expected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targets[idx].expectedApp = expected
        }
        if let fgApp = session.foregroundApp {
            targets[idx].foregroundApp = fgApp
        }
        if let fgTitle = session.foregroundWindowTitle {
            targets[idx].foregroundWindowTitle = fgTitle
        }
        let priorLaunchError = targets[idx].launchError
        let nextLaunchError = session.launchError?.trimmingCharacters(in: .whitespacesAndNewlines)
        targets[idx].launchError = (nextLaunchError?.isEmpty == false) ? nextLaunchError : nil
        if targets[idx].launchError == nil, let priorLaunchError, targets[idx].lastError == priorLaunchError {
            targets[idx].lastError = nil
            applyFrameStatus(at: idx)
        }

        let hasForegroundSignal = Self.cleanForegroundValue(session.foregroundApp) != nil
            || Self.cleanForegroundValue(session.foregroundWindowTitle) != nil
        if hasForegroundSignal {
            let hostLabel = session.host ?? targets[idx].sessionHost ?? session.device ?? targets[idx].sessionDevice
            if let mismatch = Self.detectDeclaredAppMismatch(
                declaredApp: expected,
                foregroundApp: session.foregroundApp,
                foregroundWindowTitle: session.foregroundWindowTitle,
                platform: targets[idx].platform,
                hostLabel: hostLabel
            ) {
                targets[idx].appMismatchMessage = mismatch
                targets[idx].lastError = mismatch
                targets[idx].statusWord = .issues
            } else if let priorMismatch = targets[idx].appMismatchMessage {
                targets[idx].appMismatchMessage = nil
                if targets[idx].lastError == priorMismatch {
                    targets[idx].lastError = nil
                }
                applyFrameStatus(at: idx)
            }
        }
        if targets[idx].appMismatchMessage == nil, let launchErr = targets[idx].launchError,
           targets[idx].linuxRefreshError == nil {
            targets[idx].lastError = launchErr
            targets[idx].statusWord = .issues
        }
    }

    private static func expectedAppIdentity(from declaredApp: String) -> (display: String, tokens: [String]) {
        let stopWords: Set<String> = [
            "com", "org", "io", "net", "pro", "dev", "app", "apps", "macos", "mac", "ios",
            "android", "windows", "win", "linux", "harmony", "harmonyos", "desktop", "client",
            "clients", "main", "bin", "dist", "build", "release", "debug", "exe", "dmg", "msi",
            "appimage", "lixiaolai",
        ]
        let lastComponent = URL(fileURLWithPath: declaredApp).lastPathComponent
        let withoutExt: String = {
            for ext in [".exe", ".app", ".dmg", ".msi", ".appimage"] {
                if lastComponent.lowercased().hasSuffix(ext) {
                    return String(lastComponent.dropLast(ext.count))
                }
            }
            return lastComponent
        }()
        let parts = withoutExt
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        let meaningful = parts.filter { $0.count >= 3 && !stopWords.contains($0.lowercased()) }
        let selected = meaningful.isEmpty ? parts.filter { $0.count >= 3 } : meaningful
        guard let first = selected.first else { return (withoutExt, []) }
        let display = first.prefix(1).uppercased() + first.dropFirst()
        return (display, Array(Set(selected.map { $0.lowercased() })))
    }

    func updateObservation(_ observation: InspectObservation, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].latestObservation = observation
        let declaredApp = observation.expectedApp ?? targets[idx].expectedApp ?? manifest?.targets[targetId]?.app
        if let expected = observation.expectedApp {
            targets[idx].expectedApp = expected
        }
        if let fgApp = observation.foregroundApp {
            targets[idx].foregroundApp = fgApp
        }
        if let fgTitle = observation.foregroundWindowTitle {
            targets[idx].foregroundWindowTitle = fgTitle
        }
        if let launchErr = observation.launchError {
            targets[idx].launchError = launchErr
        }
        let hostLabel = targets[idx].sessionHost ?? targets[idx].sessionDevice
        if let mismatch = Self.detectDeclaredAppMismatch(
            declaredApp: declaredApp,
            observation: observation,
            hostLabel: hostLabel
        ) {
            targets[idx].appMismatchMessage = mismatch
            targets[idx].lastError = mismatch
            targets[idx].statusWord = .issues
        } else if let priorMismatch = targets[idx].appMismatchMessage {
            targets[idx].appMismatchMessage = nil
            if targets[idx].lastError == priorMismatch {
                targets[idx].lastError = nil
            }
            if let launchErr = targets[idx].launchError, targets[idx].linuxRefreshError == nil {
                targets[idx].lastError = launchErr
                targets[idx].statusWord = .issues
            } else {
                applyFrameStatus(at: idx)
            }
        } else if let launchErr = observation.launchError, targets[idx].linuxRefreshError == nil {
            targets[idx].lastError = launchErr
            targets[idx].statusWord = .issues
        }
        if let manifest, let observed = observation.routeObserved,
           let route = WorkbenchWorkflow.scene(observed, target: targetId, manifest: manifest) {
            switch WorkbenchWorkflow.observed(route: true, desktop: targets[idx].desktop != nil,
                                              focused: targetId == focusedTargetId) {
            case .target: targets[idx].appliedRouteID = route
            case .focus: selectedScreenId = route
            case .ignore: break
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
