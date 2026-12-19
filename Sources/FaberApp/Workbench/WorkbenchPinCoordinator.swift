import AppKit
import FaberProtocol
import Foundation

// MARK: - Hover Measure & Confirm-First Smart Pin Loop

extension WorkbenchViewModel {
    func updateHover(normalizedX: Double?, normalizedY: Double?, for targetId: String) {
        guard let nx = normalizedX, let ny = normalizedY,
              let target = targetState(id: targetId),
              let obs = target.latestObservation else {
            hoveredNode = nil
            hoveredSiblingGapPt = nil
            return
        }
        let selection = WorkbenchWorkflow.pinSelection(in: obs, nx: nx, ny: ny)
        hoveredNode = selection.nodes.first
        hoveredSiblingGapPt = selection.gap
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

    @discardableResult
    func beginSmartPin(targetId: String, normalizedX: Double, normalizedY: Double) -> PendingPinDraft? {
        guard let target = targetState(id: targetId), WorkbenchWorkflow.pinAllowed(
            applying: target.isApplying, missingScene: target.needsPreviewScene) else { return nil }
        let selection = WorkbenchWorkflow.pinSelection(in: target.latestObservation, nx: normalizedX, ny: normalizedY)
        let draft = PendingPinDraft(
            targetId: targetId,
            sessionId: target.sessionId,
            epoch: target.epoch,
            screenID: pinScreen(for: target),
            nx: selection.nx,
            ny: selection.ny,
            candidateNodes: selection.nodes,
            selectedNodeIndex: selection.nodes.indices.first,
            note: ""
        )
        pendingPinDraft = draft
        return draft
    }

    @discardableResult
    func confirmPendingPin() -> PinRecord? {
        guard let draft = pendingPinDraft,
              let target = targetState(id: draft.targetId) else {
            return nil
        }
        guard WorkbenchWorkflow.pinAllowed(applying: target.isApplying, missingScene: target.needsPreviewScene,
            session: draft.sessionId == target.sessionId, epoch: draft.epoch == target.epoch,
            screen: draft.screenID == pinScreen(for: target)) else {
            pendingPinDraft = nil
            lastPinFeedback = "The preview changed. Place the pin again."
            return nil
        }
        let chosenNode = draft.selectedNode
        let measuredRules = WorkbenchWorkflow.pinRuleIDs(node: chosenNode, audit: target.auditReceipt)
        let scenario = PinRecord.Scenario(
            name: selectedScenarioName, appearance: selectedAppearance.displayName,
            type: selectedTypeScale.displayName, locale: selectedLocale, viewport: target.viewport,
            posture: disclosesPosture(for: target) ? selectedPosture : target.posture
        )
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
            pins.insert(record, at: 0)
            unsyncedPinIDs.insert(record.pinId)
            selectedPinId = record.pinId
            pendingPinDraft = nil
            isPinModeEnabled = false
            lastPinFeedback = "Confirmed pin on \(chosenNode?.ref ?? "Area / Human Taste")"

            if WorkbenchWorkflow.save(connected: daemonConnected, session: target.sessionId != nil, resolved: false) == .add,
               let sid = target.sessionId {
                let client = daemonClient
                let snapshot = target.latestObservation?.snapshot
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
                        let index = self.pins.firstIndex(of: record)
                        let effect = WorkbenchWorkflow.response(current: context == self.projectContext,
                            pending: self.unsyncedPinIDs.contains(localID), original: record, reply: daemonPin,
                            session: sid, present: index != nil, selected: self.selectedPinId == localID)
                        guard effect != .ignore, let index else {
                            if WorkbenchWorkflow.acknowledge(current: context == self.projectContext,
                               present: index != nil, expected: self.unsyncedPinIDs.contains(localID),
                               valid: false) == .report {
                                self.lastPinFeedback = "The daemon returned a different pin. The edit is still local."
                            }
                            return
                        }
                        self.unsyncedPinIDs.remove(localID)
                        self.pins[index] = daemonPin
                        if effect == .select {
                            self.selectedPinId = daemonPin.pinId
                        }
                    } catch {
                        guard WorkbenchWorkflow.acceptPinReply(current: context == self.projectContext,
                            identity: true, pending: self.unsyncedPinIDs.contains(localID),
                            present: self.pins.contains(record)) else { return }
                        self.lastPinFeedback = error.localizedDescription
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
        pins[idx] = updated
        unsyncedPinIDs.insert(id)
        if WorkbenchWorkflow.save(connected: daemonConnected, session: false, resolved: true) == .resolve {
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
