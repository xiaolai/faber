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
        target.appliedRouteID ?? (selectedScreenId.isEmpty ? orderedRouteIDs.first ?? "default" : selectedScreenId)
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
        let cleanedNote = draft.note
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil

        let measuredRules = WorkbenchWorkflow.pinRuleIDs(node: chosenNode, audit: target.auditReceipt)

        let scenario = PinRecord.Scenario(
            name: target.desktop == nil ? selectedScenarioName : screenDisplayTitle(for: draft.screenID),
            appearance: target.appliedAppearance ?? selectedAppearance.displayName,
            type: target.desktop == nil ? selectedTypeScale.displayName : "Unverified",
            locale: target.desktop == nil ? selectedLocale : "Unverified",
            viewport: target.viewport,
            posture: disclosesPosture(for: target) ? selectedPosture : target.posture
        )

        let pinID = "pin-\(UUID().uuidString.prefix(8).lowercased())"
        let screen = draft.screenID
        func quoted(_ argument: String) -> String {
            "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let client = quoted(target.id)
        let cli = FaberRuntimeProfile.current.cliName
        var reproduce = "\(cli) target set --id \(client) --route \(quoted(screen))"
        if target.desktop != nil, scenario.viewport.count == 2 {
            let theme = scenario.appearance.lowercased()
            if ["system", "dark", "light"].contains(theme) { reproduce += " --theme \(theme)" }
            reproduce += " --width \(scenario.viewport[0]) --height \(scenario.viewport[1])"
        }
        reproduce += " --json && \(cli) inspect --target \(client) --json && \(cli) audit --live --target \(client) --json"

        do {
            let record = try PinRecord(
                pinId: pinID,
                projectId: manifest.project.id,
                session: target.sessionId ?? "offline-\(target.id)",
                targetId: target.id,
                platform: target.platform,
                deviceClass: target.deviceClass.pinDeviceClass,
                screenId: screen,
                scenario: scenario,
                nx: draft.nx,
                ny: draft.ny,
                node: chosenNode,
                measuredRuleIds: measuredRules,
                note: finalNote,
                nodeCrop: "~/\(FaberRuntimeProfile.current.dataDirName)/pins/\(pinID)/node.png",
                contextCrop: "~/\(FaberRuntimeProfile.current.dataDirName)/pins/\(pinID)/context-256.png",
                reproduce: reproduce,
                status: .open,
                createdAt: ISO8601DateFormatter().string(from: Date())
            )
            pins.insert(record, at: 0)
            unsyncedPinIDs.insert(record.pinId)
            selectedPinId = record.pinId
            pendingPinDraft = nil
            isPinModeEnabled = false
            lastPinFeedback = "Confirmed pin on \(chosenNode?.ref ?? "Area / Human Taste")"

            if daemonConnected, let sid = target.sessionId {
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
                        guard WorkbenchWorkflow.acceptPinReply(
                            current: context == self.projectContext,
                            identity: daemonPin.projectId == record.projectId && daemonPin.targetId == record.targetId
                                && daemonPin.session == sid && daemonPin.screenId == record.screenId,
                            pending: self.unsyncedPinIDs.contains(localID), present: index != nil
                        ), let index else { return }
                        self.unsyncedPinIDs.remove(localID)
                        self.pins[index] = daemonPin
                        if self.selectedPinId == localID {
                            self.selectedPinId = daemonPin.pinId
                        }
                    } catch {
                        guard context == self.projectContext, self.pins.contains(record) else { return }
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
        let old = pins[idx]
        guard let updated = try? PinRecord(
            pinId: old.pinId,
            projectId: old.projectId,
            session: old.session,
            targetId: old.targetId,
            platform: old.platform,
            deviceClass: old.deviceClass,
            screenId: old.screenId,
            scenario: old.scenario,
            nx: old.nx,
            ny: old.ny,
            node: old.node,
            measuredRuleIds: old.measuredRuleIds,
            note: old.note,
            nodeCrop: old.nodeCrop,
            contextCrop: old.contextCrop,
            reproduce: old.reproduce,
            beforeSha256: old.beforeSha256,
            afterSha256: afterSha,
            verifyState: verifyState,
            status: old.status,
            createdAt: old.createdAt,
            resolvedAt: old.resolvedAt,
            resolvedSha: old.resolvedSha
        ) else { return }
        pins[idx] = updated
    }

    /// Re-runs pin verification. A connected daemon wins. Otherwise the latest observation decides the inline badge.
    func reverifyPin(id: String) async {
        guard let original = pins.first(where: { $0.pinId == id }) else { return }
        let context = projectContext
        if daemonConnected, let updated = try? await daemonClient.verifyPin(pinId: id) {
            let index = pins.firstIndex(where: { $0.pinId == id })
            guard WorkbenchWorkflow.acceptPinReply(
                current: context == projectContext,
                identity: updated.pinId == id && updated.projectId == original.projectId && updated.targetId == original.targetId,
                pending: index.map { pins[$0] == original } ?? false, present: index != nil
            ), let index else { return }
            pins[index] = updated
            lastPinFeedback = updated.verifyState.map(PinVerifyBadge.title) ?? "Re-verified"
            await refreshSessionsFromDaemon(preservingErrors: true)
            guard projectContext == context else { return }
            if let refreshed = targetState(id: updated.targetId), let sid = refreshed.sessionId {
                await refreshInspectionAndAudit(targetId: refreshed.id, sessionId: sid, epoch: refreshed.epoch)
            }
            return
        }
        guard context == projectContext, pins.contains(original) else { return }
        let state = localPinVerification(id: id)
        let after = pins.first(where: { $0.pinId == id })?.afterSha256
        setPinVerification(id: id, verifyState: state, afterSha: after)
        lastPinFeedback = PinVerifyBadge.title(state)
    }

    /// Only human confirmation resolves a pin (`status = .resolved`).
    func resolvePin(id: String) {
        guard let idx = pins.firstIndex(where: { $0.pinId == id }) else { return }
        let old = pins[idx]
        guard let updated = try? PinRecord(
            pinId: old.pinId,
            projectId: old.projectId,
            session: old.session,
            targetId: old.targetId,
            platform: old.platform,
            deviceClass: old.deviceClass,
            screenId: old.screenId,
            scenario: old.scenario,
            nx: old.nx,
            ny: old.ny,
            node: old.node,
            measuredRuleIds: old.measuredRuleIds,
            note: old.note,
            nodeCrop: old.nodeCrop,
            contextCrop: old.contextCrop,
            reproduce: old.reproduce,
            beforeSha256: old.beforeSha256,
            afterSha256: old.afterSha256,
            verifyState: old.verifyState,
            status: .resolved,
            createdAt: old.createdAt,
            resolvedAt: ISO8601DateFormatter().string(from: Date()),
            resolvedSha: old.afterSha256
        ) else { return }
        pins[idx] = updated
        unsyncedPinIDs.insert(id)
        if daemonConnected {
            let client = daemonClient
            let context = projectContext
            Task { @MainActor [weak self] in
                guard let synced = try? await client.resolvePin(pinId: id), let self else { return }
                let index = self.pins.firstIndex(of: updated)
                guard WorkbenchWorkflow.acceptPinReply(
                    current: context == self.projectContext,
                    identity: synced.pinId == id && synced.projectId == updated.projectId && synced.status == .resolved,
                    pending: self.unsyncedPinIDs.contains(id), present: index != nil
                ), let index else { return }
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
