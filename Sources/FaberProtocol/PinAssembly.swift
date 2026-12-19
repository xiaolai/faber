import FaberRust

extension PinRecord {
    package struct Evidence {
        package let node, context, digest: String
        package init(node: String, context: String, digest: String) {
            self.node = node
            self.context = context
            self.digest = digest
        }
    }

    /// The daemon supplies authenticated artifact locations. Offline drafts use
    /// the profile-relative locations returned by the same Rust plan.
    package static func assemble(
        id: String, project: String, session: String?, target: String, platform: FaberPlatform,
        device: DeviceClass, screen: String, scenario: Scenario, desktopTitle: String?,
        appliedAppearance: String? = nil, nx: Double, ny: Double, node: InspectNode?,
        rules: [String], note: String?, evidence: Evidence? = nil, createdAt: String? = nil
    ) throws -> PinRecord {
        let profile = FaberRuntimeProfile.current
        let fields = [profile.cliName, profile.dataDirName, id, session ?? "", target, screen,
                      scenario.name, desktopTitle ?? "", scenario.type, scenario.locale,
                      scenario.appearance, appliedAppearance ?? "", note ?? ""]
        guard scenario.viewport.count == 2, !fields.contains(where: { $0.utf8.contains(0) }) else {
            throw AgentContractError.invalid("Invalid pin fields")
        }
        let width = UInt64(clamping: scenario.viewport[0])
        let height = UInt64(clamping: scenario.viewport[1])
        let output = try Array(fields.joined(separator: "\0").utf8).withUnsafeBufferPointer { input in
            let length = faber_pin_plan_v1(input.baseAddress, input.count, desktopTitle != nil, width, height, nil, 0)
            guard length > 0 else { throw AgentContractError.invalid("Invalid pin evidence") }
            var result = [UInt8](repeating: 0, count: length)
            guard faber_pin_plan_v1(input.baseAddress, input.count, desktopTitle != nil, width, height, &result, length) == length
            else { throw AgentContractError.invalid("Invalid pin plan size") }
            return result.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        }
        guard output.count == 9 else { throw AgentContractError.invalid("Invalid pin plan") }
        let resolved = Scenario(name: output[1], appearance: output[2], type: output[3], locale: output[4],
                                viewport: scenario.viewport, posture: scenario.posture)
        return try PinRecord(pinId: id, projectId: project, session: output[0], targetId: target,
            platform: platform, deviceClass: device, screenId: screen, scenario: resolved, nx: nx, ny: ny,
            node: node, measuredRuleIds: rules, note: evidence == nil ? (output[5].isEmpty ? nil : output[5]) : note,
            nodeCrop: evidence?.node ?? output[6], contextCrop: evidence?.context ?? output[7],
            reproduce: output[8], beforeSha256: evidence?.digest, createdAt: createdAt)
    }

    package enum Update {
        case verified(Verification, String?)
        case resolved(String)
    }

    package func applying(_ change: Update) throws -> PinRecord? {
        let human: Bool
        if case .resolved = change { human = true } else { human = false }
        let state: Verification?, after: String?, next: Status, date: String?, digest: String?
        switch (faber_pin_transition_v1(status == .resolved, human), change) {
        case (1, .verified(let value, let sha)):
            (state, after, next, date, digest) = (value, sha, status, resolvedAt, resolvedSha)
        case (2, .resolved(let timestamp)):
            (state, after, next, date, digest) = (verifyState, afterSha256, .resolved, timestamp, afterSha256)
        default: return nil
        }
        return try PinRecord(pinId: pinId, projectId: projectId, session: session, targetId: targetId,
            platform: platform, deviceClass: deviceClass, screenId: screenId, scenario: scenario,
            nx: nx, ny: ny, node: node, measuredRuleIds: measuredRuleIds, note: note,
            nodeCrop: nodeCrop, contextCrop: contextCrop, reproduce: reproduce,
            beforeSha256: beforeSha256, afterSha256: after, verifyState: state, status: next,
            createdAt: createdAt, resolvedAt: date, resolvedSha: digest)
    }
}
