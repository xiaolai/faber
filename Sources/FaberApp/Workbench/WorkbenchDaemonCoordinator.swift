#if DirectStudio && !FABER_APP_STORE
import FaberConformance
import FaberDaemonCore
import FaberProtocol
import Foundation

// MARK: - Daemon Stream, Scenario Broadcast & Audit Orchestration

extension WorkbenchViewModel {
    func connectAndSyncWithDaemon() async {
        startMediaConsumerIfNeeded()
        do {
            let sessions = try await daemonClient.listSessions(targetId: nil, platform: nil)
            applyDaemonSessions(sessions, preservingErrors: false)

            for session in sessions where targets.contains(where: { $0.id == session.targetId }) {
                _ = try? await daemonClient.subscribeMedia(session: session.session, codecPref: "jpeg", maxFps: 30)
            }

            if let focused = focusedTarget, let sid = focused.sessionId {
                await refreshInspectionAndAudit(targetId: focused.id, sessionId: sid, epoch: focused.epoch)
            }
            if let remotePins = try? await daemonClient.listPins(projectId: manifest.project.id), !remotePins.isEmpty {
                pins = remotePins
            }
        } catch {
            daemonConnected = false
            daemonError = error.localizedDescription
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
            }
            return false
        }
    }

    private func applyDaemonSessions(_ sessions: [DaemonSessionSummary], preservingErrors: Bool) {
        daemonConnected = true
        daemonError = nil

        var matchedTargetIds = Set<String>()
        for session in sessions {
            if let idx = targets.firstIndex(where: { $0.id == session.targetId }) {
                let captureKind = session.resolvedCaptureKind
                let status = session.resolvedStatus.lowercased()
                matchedTargetIds.insert(targets[idx].id)
                targets[idx].sessionId = session.session
                targets[idx].epoch = session.epoch
                targets[idx].captureKind = captureKind
                targets[idx].isAsleep = (status == "asleep" || status == "paused")
                if preservingErrors && targets[idx].lastError != nil {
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
            targets[idx].sessionId = nil
            targets[idx].isAsleep = false
            if preservingErrors && targets[idx].lastError != nil {
                continue
            }
            targets[idx].statusWord = .offline
        }
    }

    func stopDaemonStreams() {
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
        // Drop stale out-of-order frames within the same generation.
        if frame.header.generation == targets[idx].frameGeneration && frame.header.seq <= targets[idx].frameSeq {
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
        if !targets[idx].isApplying && targets[idx].lastError == nil {
            let isSampled = frame.header.captureKind == .sampledPreview || !targets[idx].unverifiedSettings.isEmpty
            targets[idx].statusWord = isSampled ? .sampled : .live
        }
    }

    func refreshInspectionAndAudit(targetId: String, sessionId: String, epoch: UInt64) async {
        do {
            let req = try InspectRequest(session: sessionId, epoch: epoch, interactive: false, som: false, timeoutMs: 5000)
            let obs = try await daemonClient.inspect(request: req)
            updateObservation(obs, for: targetId)
            let contrast = await Self.computeContrastReport(for: obs)
            updateContrastReport(contrast, for: targetId)
            let receipt = try await daemonClient.runAudit(
                targetPath: nil,
                session: sessionId,
                snapshot: obs.snapshot,
                platform: obs.platform
            )
            updateAuditReceipt(receipt, for: targetId)
        } catch {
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
        isApplyingScenario = true
        for id in targetIds {
            if let idx = targets.firstIndex(where: { $0.id == id }) {
                targets[idx].isApplying = true
                targets[idx].statusWord = .applying
                targets[idx].lastError = nil
            }
        }
    }

    func applyScenarioToScope() async {
        let scopeIds = targetIDsForScope()
        beginApplyingState(targetIds: scopeIds)

        defer { isApplyingScenario = false }

        for id in scopeIds {
            guard let idx = targets.firstIndex(where: { $0.id == id }) else { continue }
            guard let sid = targets[idx].sessionId else {
                targets[idx].isApplying = false
                targets[idx].statusWord = targets[idx].isAsleep ? .asleep : (targets[idx].lastGoodFrame != nil ? .settled : .offline)
                continue
            }

            do {
                let results = try await daemonClient.setTargetState(
                    session: sid,
                    routeId: selectedScreenId.isEmpty ? nil : selectedScreenId,
                    fixture: selectedScenarioName.lowercased(),
                    theme: selectedAppearance.themeParam,
                    contrast: selectedAppearance.contrastParam,
                    textScale: selectedTypeScale.scaleMultiplier,
                    locale: selectedLocale,
                    posture: postureForBroadcast(to: targets[idx]),
                    scope: applyScope.wireValue
                )
                targets[idx].isApplying = false
                guard let res = results[sid] else {
                    targets[idx].lastError = "Missing target.set result for session \(sid)"
                    targets[idx].statusWord = .issues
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
                } else {
                    targets[idx].lastError = nil
                    let isSampled = targets[idx].captureKind == .sampledPreview
                        || res.status.lowercased() == "sampled"
                        || !unverified.isEmpty
                    targets[idx].statusWord = isSampled ? .sampled : .live
                    if !unverified.isEmpty {
                        recordLedgerEntry(
                            kind: "target.set",
                            verdict: "SAMPLED",
                            detail: "\(targets[idx].platform.displayTitle): unverified \(unverified.joined(separator: ", "))"
                        )
                    }
                    await refreshInspectionAndAudit(targetId: id, sessionId: sid, epoch: targets[idx].epoch)
                }
            } catch {
                targets[idx].isApplying = false
                await handlePostDispatchFailure(error, targetId: id, actionKind: "target.set")
            }
        }
    }

    func wakeTarget(_ targetId: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        let target = targets[idx]
        targets[idx].isApplying = true
        targets[idx].statusWord = .applying
        targets[idx].lastError = nil

        do {
            let summary = try await daemonClient.startSession(
                targetId: target.id,
                platform: target.platform,
                manifestPath: projectURL?.appendingPathComponent(FaberManifest.defaultRelativePath).path,
                posture: target.posture,
                viewport: target.viewport,
                baseURL: target.platform == .web ? manifest.targets[target.id]?.app : nil,
                bundleId: target.platform != .web ? manifest.targets[target.id]?.app : nil
            )
            let captureKind = summary.resolvedCaptureKind
            targets[idx].sessionId = summary.session
            targets[idx].epoch = summary.epoch
            targets[idx].captureKind = captureKind
            targets[idx].isAsleep = false
            targets[idx].isApplying = false
            targets[idx].unverifiedSettings = []
            targets[idx].statusWord = captureKind == .sampledPreview ? .sampled : .live
            _ = try? await daemonClient.subscribeMedia(session: summary.session, codecPref: "jpeg", maxFps: 30)
            await refreshInspectionAndAudit(targetId: target.id, sessionId: summary.session, epoch: summary.epoch)
        } catch {
            targets[idx].isApplying = false
            targets[idx].lastError = error.localizedDescription
            targets[idx].statusWord = .offline
        }
    }

    func runMatrixFromDaemon() async {
        guard let manifestPath = projectURL?.appendingPathComponent(FaberManifest.defaultRelativePath).path else {
            return
        }
        do {
            let result = try await daemonClient.runMatrix(manifestPath: manifestPath, targets: nil, scenarios: nil, routes: nil)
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
                detail: summary.detail
            )
        } catch {
            daemonError = error.localizedDescription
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
        let hasBefore = !(cell.beforePath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasAfter = !(cell.afterPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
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
    /// Empty sets and capture-only runs NEVER produce a `"PASS"` verdict.
    static func summarizeMatrixRunVerdict(
        cells: [ReviewScenarioCell],
        captureOnly: Bool
    ) -> (verdict: String, detail: String) {
        guard !cells.isEmpty else {
            return ("INCOMPARABLE", "0 cells — empty matrix cannot pass")
        }
        if captureOnly {
            let observedCount = cells.filter { $0.evidenceStatus == "observed" }.count
            let skippedCount = cells.count - observedCount
            let verdict = skippedCount == 0 ? "OBSERVED" : "INCOMPLETE"
            return (verdict, "\(observedCount)/\(cells.count) cells observed (capture-only, unverified)")
        }
        let failCount = cells.filter { $0.evidenceStatus == "fail" }.count
        let passCount = cells.filter { $0.passed && $0.incomparableReason == nil }.count
        let incompleteCount = cells.count - failCount - passCount
        if failCount > 0 {
            return ("FAIL", "\(passCount)/\(cells.count) passed, \(failCount) failed, \(incompleteCount) incomplete")
        }
        if incompleteCount > 0 {
            return ("INCOMPARABLE", "\(passCount)/\(cells.count) passed, \(incompleteCount) incomparable/incomplete")
        }
        return ("PASS", "\(passCount)/\(cells.count) cells formally verified")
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
            if let idx = targets.firstIndex(where: { $0.id == targetId }) {
                targets[idx].lastError = nil
            }
            if let obs = receipt.observation {
                updateObservation(obs, for: targetId)
            }
        } catch {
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
            recordLedgerEntry(
                kind: actionKind,
                verdict: failure.code.rawValue,
                detail: "\(targets[idx].platform.displayTitle): \(failure.message)"
            )
            await refreshSessionsFromDaemon(preservingErrors: true)
            return
        }

        let isAmbiguous = (error as? DaemonClientError)?.isAmbiguousPostDispatchFailure == true || (error is POSIXError)
        targets[idx].lastError = error.localizedDescription
        targets[idx].statusWord = .issues
        recordLedgerEntry(
            kind: actionKind,
            verdict: isAmbiguous ? "OUTCOME_UNKNOWN" : "ERROR",
            detail: "\(targets[idx].platform.displayTitle): \(error.localizedDescription)"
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
            selectedScreenId = route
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
            detail: "\(targets[idx].platform.displayTitle): \(receipt.findings.count) finding(s)"
        )
    }

    func updateContrastReport(_ report: GraderContrastReport, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].contrastReport = report
    }
}
#endif
