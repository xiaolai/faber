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
        let candidates = hitTestNodes(in: obs, normalizedX: nx, normalizedY: ny)
        guard let primary = candidates.first else {
            hoveredNode = nil
            hoveredSiblingGapPt = nil
            return
        }
        hoveredNode = primary
        hoveredSiblingGapPt = Self.computeNearestSiblingGap(for: primary, in: obs.nodes)
    }

    private func pinScreen(for target: WorkbenchTargetState) -> String {
        target.appliedRouteID ?? (selectedScreenId.isEmpty ? orderedRouteIDs.first ?? "default" : selectedScreenId)
    }

    func visiblePins(for target: WorkbenchTargetState) -> [PinRecord] {
        guard !target.needsPreviewScene else { return [] }
        let screen = pinScreen(for: target)
        return projectPins.filter { pin in
            guard pin.targetId == target.id, pin.platform == target.platform, pin.screenId == screen else { return false }
            guard target.desktop != nil else { return true }
            return pin.scenario.viewport == target.viewport
                && (target.appliedAppearance == nil || pin.scenario.appearance == target.appliedAppearance)
        }
    }

    @discardableResult
    func beginSmartPin(targetId: String, normalizedX: Double, normalizedY: Double) -> PendingPinDraft? {
        guard let target = targetState(id: targetId), !target.isApplying, !target.needsPreviewScene else { return nil }
        let candidates: [InspectNode]
        if let obs = target.latestObservation {
            candidates = Array(hitTestNodes(in: obs, normalizedX: normalizedX, normalizedY: normalizedY).prefix(WorkbenchMetrics.pinMaxCandidates))
        } else {
            candidates = []
        }
        let draft = PendingPinDraft(
            targetId: targetId,
            sessionId: target.sessionId,
            epoch: target.epoch,
            screenID: pinScreen(for: target),
            nx: min(max(normalizedX, 0), 1),
            ny: min(max(normalizedY, 0), 1),
            candidateNodes: candidates,
            selectedNodeIndex: candidates.isEmpty ? nil : 0,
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
        guard draft.sessionId == target.sessionId, draft.epoch == target.epoch,
              !target.isApplying, !target.needsPreviewScene, draft.screenID == pinScreen(for: target) else {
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

        let measuredRules: [String]
        if let chosenNode, let ref = chosenNode.ref, let findings = target.auditReceipt?.findings {
            measuredRules = findings
                .filter { $0.confidence == .measured && $0.ref == ref && $0.mutedReason == nil }
                .map(\.ruleId)
        } else {
            measuredRules = []
        }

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
                        self.unsyncedPinIDs.remove(localID)
                        if let idx = self.pins.firstIndex(where: { $0.pinId == localID }) {
                            self.pins[idx] = daemonPin
                        } else {
                            self.replacePin(daemonPin)
                        }
                        if self.selectedPinId == localID {
                            self.selectedPinId = daemonPin.pinId
                        }
                    } catch {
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
        guard pins.contains(where: { $0.pinId == id }) else { return }
        if daemonConnected, let updated = try? await daemonClient.verifyPin(pinId: id) {
            replacePin(updated)
            lastPinFeedback = updated.verifyState.map(PinVerifyBadge.title) ?? "Re-verified"
            await refreshSessionsFromDaemon(preservingErrors: true)
            if let refreshed = targetState(id: updated.targetId), let sid = refreshed.sessionId {
                await refreshInspectionAndAudit(targetId: refreshed.id, sessionId: sid, epoch: refreshed.epoch)
            }
            return
        }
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
            Task { @MainActor [weak self] in
                if let synced = try? await client.resolvePin(pinId: id) {
                    self?.unsyncedPinIDs.remove(id)
                    self?.replacePin(synced)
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

    private func replacePin(_ record: PinRecord) {
        if let index = pins.firstIndex(where: { $0.pinId == record.pinId }) {
            pins[index] = record
        } else {
            pins.insert(record, at: 0)
        }
    }

    private func localPinVerification(id: String) -> PinRecord.Verification {
        guard let pin = pins.first(where: { $0.pinId == id }),
              let target = targetState(id: pin.targetId),
              let observation = target.latestObservation,
              let node = pin.node,
              let nativeID = node.nativeId,
              !nativeID.isEmpty,
              !pin.measuredRuleIds.isEmpty else {
            return .needsALook
        }
        let matches = observation.nodes.filter { $0.nativeId == nativeID && $0.role == node.role }
        guard matches.count == 1, let current = matches.first, let receipt = target.auditReceipt else {
            return .needsALook
        }
        let stillFailing = receipt.findings.contains { finding in
            finding.ref == current.ref
                && pin.measuredRuleIds.contains(finding.ruleId)
                && finding.confidence == .measured
                && finding.mutedReason == nil
        }
        return stillFailing ? .stillFailing : .cleared
    }

    private func hitTestNodes(in obs: InspectObservation, normalizedX: Double, normalizedY: Double) -> [InspectNode] {
        let width = obs.viewport?.width ?? Double(obs.frame.clean.px[0])
        let height = obs.viewport?.height ?? Double(obs.frame.clean.px[1])
        let px = normalizedX * width
        let py = normalizedY * height

        return obs.nodes
            .filter { node in
                let b = node.hit ?? node.bounds
                return px >= b.x && px <= (b.x + b.width) && py >= b.y && py <= (b.y + b.height)
            }
            .sorted { lhs, rhs in
                let lArea = lhs.bounds.width * lhs.bounds.height
                let rArea = rhs.bounds.width * rhs.bounds.height
                if abs(lArea - rArea) > 0.5 {
                    return lArea < rArea
                }
                return lhs.interactive && !rhs.interactive
            }
    }

    private static func computeNearestSiblingGap(for node: InspectNode, in nodes: [InspectNode]) -> Double? {
        let siblings = nodes.filter { other in
            other.ref != node.ref && ((node.parentRef != nil && other.parentRef == node.parentRef) || (node.rowGroup != nil && other.rowGroup == node.rowGroup))
        }
        guard !siblings.isEmpty else { return nil }
        var bestGap: Double?
        for sib in siblings {
            let dx = max(0, max(sib.bounds.x - (node.bounds.x + node.bounds.width), node.bounds.x - (sib.bounds.x + sib.bounds.width)))
            let dy = max(0, max(sib.bounds.y - (node.bounds.y + node.bounds.height), node.bounds.y - (sib.bounds.y + sib.bounds.height)))
            let dist = (dx > 0 && dy > 0) ? hypot(dx, dy) : max(dx, dy)
            if bestGap == nil || dist < bestGap! {
                bestGap = dist
            }
        }
        return bestGap
    }
}
