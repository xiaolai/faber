import AppKit
import FaberProtocol
import FaberRust
import Foundation

// MARK: - Hover Measure & Confirm-First Smart Pin Loop

extension WorkbenchViewModel {
    func updateHover(normalizedX: Double?, normalizedY: Double?, for targetId: String) {
        guard focusedTargetId == targetId, let nx = normalizedX, let ny = normalizedY,
              let target = targetState(id: targetId), console(for: target)?.blocksInput != true,
              let obs = target.latestObservation else {
            if hover?.target == targetId { hover = nil }
            return
        }
        let selection = WorkbenchWorkflow.pinSelection(in: obs, nx: nx, ny: ny)
        hover = Hover(project: projectContext, revision: obs.revision, target: targetId,
                      session: target.sessionId, epoch: target.epoch, snapshot: obs.snapshot,
                      route: target.appliedRouteID, node: selection.nodes.first, gap: selection.gap)
    }

    private func pinScreen(for target: WorkbenchTargetState) -> String {
        WorkbenchWorkflow.pinScreen(applied: target.appliedRouteID, selected: selectedScreenId, first: orderedRouteIDs.first)
    }

    func visiblePins(for target: WorkbenchTargetState) -> [PinRecord] {
        let screen = pinScreen(for: target)
        return projectPins.filter {
            WorkbenchWorkflow.visible($0, sceneMissing: target.needsPreviewScene, target: target.id,
                platform: target.platform, screen: screen, desktop: target.desktop != nil, size: target.viewport,
                appearance: target.appliedAppearance)
        }
    }

    private func pinScenario(for target: WorkbenchTargetState) -> PinRecord.Scenario {
        PinRecord.Scenario(
            name: selectedScenarioName, appearance: selectedAppearance.displayName,
            type: selectedTypeScale.displayName, locale: selectedLocale, viewport: target.viewport,
            posture: disclosesPosture(for: target) ? selectedPosture : target.posture
        )
    }

    /// Acquire a fresh daemon snapshot on a live tap, even after a long idle period.
    /// A held frame must never be rebound to the current live scene.
    func placePin(targetId: String, normalizedX: Double, normalizedY: Double) async {
        let initialTarget = targetState(id: targetId)
        let entry = faber_workbench_pin_place_v1(
            initialTarget != nil,
            initialTarget.flatMap { console(for: $0)?.blocksInput } == true,
            pendingPinDraft != nil,
            daemonConnected,
            initialTarget?.sessionId != nil,
            isLiveFrameHeld,
            false
        )
        guard entry != 0, let target = initialTarget else { return }
        if entry == 1 {
            beginSmartPin(targetId: targetId, normalizedX: normalizedX, normalizedY: normalizedY)
            return
        }
        guard let session = target.sessionId else { return }
        let screen = pinScreen(for: target)
        let scenario = pinScenario(for: target)
        let context = projectContext
        await previewDispatch?.value
        guard faber_workbench_pin_place_v1(
            true, false, pendingPinDraft != nil, true, true, false, pinInspections[targetId] != nil
        ) == 2 else { return }
        let pinTicket = UUID()
        var placed = false
        defer {
            let current = targetState(id: targetId)
            let previewChanged = current?.mediaTicket != target.mediaTicket ||
                current?.epoch != target.epoch || current?.sessionId != session
            switch faber_workbench_pin_feedback_v1(
                placed, context == projectContext, focusedTargetId == targetId,
                isPinModeEnabled, pendingPinDraft != nil, previewChanged, current?.lastError != nil
            ) {
            case 1: lastPinFeedback = "The preview changed. Place the pin again."
            case 2: lastPinFeedback = current?.lastError
            case 3: lastPinFeedback = "Could not inspect this scene. Wait for the preview and retry."
            default: break
            }
        }
        guard context == projectContext, focusedTargetId == targetId, isPinModeEnabled,
              targetState(id: targetId)?.mediaTicket == target.mediaTicket else { return }
        await refreshInspectionAndAudit(targetId: targetId, sessionId: session, epoch: target.epoch, pinTicket: pinTicket) { [weak self] in
            guard let self, self.isPinModeEnabled, !self.isLiveFrameHeld, self.pendingPinDraft == nil,
                  self.focusedTargetId == targetId, let current = self.targetState(id: targetId),
                  current.mediaTicket == target.mediaTicket, self.pinScreen(for: current) == screen,
                  self.pinScenario(for: current) == scenario else { return }
            placed = self.beginSmartPin(targetId: targetId, normalizedX: normalizedX, normalizedY: normalizedY) != nil
        }
    }

    @discardableResult
    func beginSmartPin(targetId: String, normalizedX: Double, normalizedY: Double) -> PendingPinDraft? {
        guard let target = targetState(id: targetId), console(for: target)?.blocksInput != true, WorkbenchWorkflow.pinAllowed(
            applying: target.isApplying || target.awaitingInputInspection, missingScene: target.needsPreviewScene) else { return nil }
        let selection = WorkbenchWorkflow.pinSelection(in: target.latestObservation, nx: normalizedX, ny: normalizedY)
        let draft = PendingPinDraft(
            targetId: targetId,
            sessionId: target.sessionId,
            epoch: target.epoch,
            screenID: pinScreen(for: target),
            scenario: pinScenario(for: target),
            nx: selection.nx,
            ny: selection.ny,
            snapshot: target.latestObservation?.snapshot,
            candidateNodes: selection.nodes,
            selectedNodeIndex: selection.nodes.indices.first,
            note: ""
        )
        pendingPinDraft = draft
        return draft
    }

    @discardableResult
    func confirmPendingPin() -> PinRecord? {
        let draft = pendingPinDraft
        let target = draft.flatMap { targetState(id: $0.targetId) }
        if let target, console(for: target)?.blocksInput == true { return nil }
        let valid = target.map {
            WorkbenchWorkflow.pinAllowed(applying: $0.isApplying || $0.awaitingInputInspection, missingScene: $0.needsPreviewScene,
                session: draft?.sessionId == $0.sessionId, epoch: draft?.epoch == $0.epoch,
                screen: draft?.screenID == pinScreen(for: $0) && draft?.snapshot == $0.latestObservation?.snapshot)
        } ?? false
        let plan = WorkbenchWorkflow.confirm(draft: draft != nil, target: target != nil,
            valid: valid, sameScenario: draft?.scenario == target.map { pinScenario(for: $0) })
        if plan == .stale {
            pendingPinDraft = nil
            lastPinFeedback = "The preview changed. Place the pin again."
        }
        guard plan == .commit, let draft, let target, let manifest else { return nil }
        let chosenNode = draft.selectedNode
        let measuredRules = WorkbenchWorkflow.pinRuleIDs(node: chosenNode, audit: target.auditReceipt)
        let scenario = draft.scenario
        do {
            let record = try PinRecord.assemble(
                id: "pin-\(String(UUID().uuidString.prefix(8)).lowercased())",
                project: manifest.project.id, session: target.sessionId, target: target.id,
                platform: target.platform, device: target.deviceClass.pinDeviceClass,
                screen: draft.screenID, scenario: scenario,
                desktopTitle: target.desktop.map { _ in screenDisplayTitle(for: draft.screenID) },
                appliedAppearance: target.appliedAppearance,
                nx: draft.nx, ny: draft.ny, node: chosenNode, rules: measuredRules, note: draft.note,
                createdAt: ISO8601DateFormatter().string(from: Date())
            )
            guard let request = WorkbenchWorkflow.stage(record, connected: daemonConnected,
                session: target.sessionId != nil, pins: &pins, pending: &unsyncedPinIDs) else { return nil }
            selectedPinId = record.pinId
            pendingPinDraft = nil
            isPinModeEnabled = false
            lastPinFeedback = request == .add ? nil : "Pin saved locally."

            if request == .add, let sid = target.sessionId {
                let client = daemonClient
                let snapshot = draft.snapshot
                let epoch = target.epoch
                let localID = record.pinId
                let context = projectContext
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let daemonPin = try await client.addPin(
                            projectId: record.projectId,
                            session: sid,
                            targetId: record.targetId,
                            platform: record.platform,
                            deviceClass: record.deviceClass,
                            screenId: record.screenId,
                            scenario: record.scenario,
                            nx: record.nx,
                            ny: record.ny,
                            node: record.node,
                            snapshot: snapshot,
                            epoch: epoch,
                            measuredRuleIds: record.measuredRuleIds,
                            note: record.note
                        )
                        switch try WorkbenchWorkflow.acknowledgeAddition(daemonPin, original: record,
                            current: context == self.projectContext, session: sid, pins: &self.pins,
                            pending: &self.unsyncedPinIDs, selected: &self.selectedPinId) {
                        case .ignore: break
                        case .saved:
                            if self.selectedPinId == daemonPin.pinId { self.lastPinFeedback = "Pin saved." }
                        case .invalid:
                            self.lastPinFeedback = "The daemon returned a different pin. The edit is still local."
                        case .resolve(let updated): self.sendResolution(updated)
                        }
                    } catch {
                        guard WorkbenchWorkflow.acceptPinReply(current: context == self.projectContext,
                            identity: true, pending: self.unsyncedPinIDs.contains(localID),
                            present: self.pins.contains { $0.pinId == localID && $0.projectId == record.projectId }) else { return }
                        self.lastPinFeedback = "Pin is only local. " + error.localizedDescription
                        self.recordLedgerEntry(kind: "pins.op", verdict: "ERROR", detail: error.localizedDescription)
                    }
                }
            }
            return record
        } catch {
            lastPinFeedback = error.localizedDescription
            return nil
        }
    }

    func setPinVerification(id: String, verifyState: PinRecord.Verification, afterSha: String?) {
        guard let idx = pins.firstIndex(where: { $0.pinId == id }) else { return }
        guard let updated = try? pins[idx].applying(.verified(verifyState, afterSha)) else { return }
        pins[idx] = updated
    }

    /// Re-runs pin verification. A connected daemon wins. Otherwise the latest observation decides the inline badge.
    func reverifyPin(id: String) async {
        guard let original = pins.first(where: { $0.pinId == id }) else { return }
        let context = projectContext
        let requested = WorkbenchWorkflow.verifyRemote(connected: daemonConnected, pending: unsyncedPinIDs.contains(id))
        let reply: PinRecord?
        do {
            reply = requested ? try await daemonClient.verifyPin(pinId: id) : nil
        } catch {
            if WorkbenchWorkflow.acknowledge(current: context == projectContext, present: pins.contains(original),
                                             expected: requested, valid: false) == .report {
                lastPinFeedback = error.localizedDescription
            }
            return
        }
        let index = pins.firstIndex(of: original)
        switch WorkbenchWorkflow.verification(context: context == projectContext, unchanged: index != nil,
                                               reply: reply, original: original, requested: requested) {
        case .ignore: return
        case .report:
            lastPinFeedback = "The daemon did not verify this pin."
        case .local:
            let state = localPinVerification(id: id)
            setPinVerification(id: id, verifyState: state, afterSha: original.afterSha256)
            lastPinFeedback = PinVerifyBadge.title(state)
        case .remote:
            guard let updated = reply, let index else { return }
            pins[index] = updated
            lastPinFeedback = updated.verifyState.map(PinVerifyBadge.title) ?? "Re-verified"
            await refreshSessionsFromDaemon(preservingErrors: true)
            guard projectContext == context else { return }
            if let refreshed = targetState(id: updated.targetId), let sid = refreshed.sessionId {
                await refreshInspectionAndAudit(targetId: refreshed.id, sessionId: sid, epoch: refreshed.epoch)
            }
        }
    }

    /// Only human confirmation resolves a pin (`status = .resolved`).
    func resolvePin(id: String) {
        guard let idx = pins.firstIndex(where: { $0.pinId == id }) else { return }
        guard let updated = try? pins[idx].applying(.resolved(ISO8601DateFormatter().string(from: Date()))) else { return }
        let request = WorkbenchWorkflow.stage(updated, connected: daemonConnected, session: false,
                                              pins: &pins, pending: &unsyncedPinIDs)
        if request == .resolve { sendResolution(updated) }
    }

    private func sendResolution(_ updated: PinRecord) {
        let id = updated.pinId
        let client = daemonClient
        let context = projectContext
        Task { @MainActor [weak self] in
            let synced: PinRecord?
            var message = "The daemon did not confirm this resolution. The edit is still local."
            do {
                synced = try await client.resolvePin(pinId: id)
            } catch {
                synced = nil
                message = error.localizedDescription
            }
            guard let self else { return }
            let index = self.pins.firstIndex(of: updated)
            switch WorkbenchWorkflow.acknowledge(current: context == self.projectContext, present: index != nil,
                expected: self.unsyncedPinIDs.contains(id),
                valid: WorkbenchWorkflow.identity(original: updated, reply: synced, resolved: true)) {
            case .ignore: return
            case .report: self.lastPinFeedback = message
            case .apply:
                guard let index, let synced else { return }
                self.unsyncedPinIDs.remove(id)
                self.pins[index] = synced
            }
        }
    }

    func formatAgentBrief(for pin: PinRecord) -> String {
        let rulesLine = pin.measuredRuleIds.isEmpty ? "human taste" : pin.measuredRuleIds.joined(separator: ", ")
        let nodeDesc: String
        if let n = pin.node {
            nodeDesc = "\(n.ref ?? "@unindexed") \(n.role) \"\(n.name)\" nativeId=\(n.nativeId ?? "none") bounds=(\(Int(n.bounds.x)),\(Int(n.bounds.y)),\(Int(n.bounds.width)),\(Int(n.bounds.height)))"
        } else {
            nodeDesc = "Area / Human Taste at (\(String(format: "%.2f", pin.nx)), \(String(format: "%.2f", pin.ny)))"
        }
        return """
        # Faber Smart Pin Brief (\(pin.pinId))
        - Project: \(pin.projectId) · Target: \(pin.targetId) (\(pin.platform.rawValue) / \(pin.deviceClass.rawValue))
        - Screen: \(pin.screenId) · Scenario: \(pin.scenario.name) · \(pin.scenario.appearance) · \(pin.scenario.type) · \(pin.scenario.locale)
        - Viewport: \(pin.scenario.viewport[0])x\(pin.scenario.viewport[1])\(pin.scenario.posture.map { " · Posture: \($0.rawValue)" } ?? "")
        - Confirmed Target: \(nodeDesc)
        - Measured Findings: \(rulesLine)
        - Note: \(pin.note ?? "(none)")
        - Crops: node=\(pin.nodeCrop) | context=\(pin.contextCrop)
        - Scope Fence: \(pin.scope)
        - Reproduce: \(pin.reproduce)
        """
    }

    @discardableResult
    func copyAgentBrief(for pin: PinRecord) -> String {
        let brief = formatAgentBrief(for: pin)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(brief, forType: .string)
        lastPinFeedback = "Copied Agent Brief (\(pin.pinId))"
        return brief
    }

    // MARK: - Private Hit Testing & Verification Helpers

    private func localPinVerification(id: String) -> PinRecord.Verification {
        guard let pin = pins.first(where: { $0.pinId == id }),
              let target = targetState(id: pin.targetId) else { return .needsALook }
        return pin.cachedVerdict(observation: target.latestObservation, audit: target.auditReceipt)
    }
}
