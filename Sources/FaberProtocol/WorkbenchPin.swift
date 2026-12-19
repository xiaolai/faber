import FaberRust

extension WorkbenchWorkflow {
    package struct PinSelection {
        package let nodes: [InspectNode]
        package let gap: Double?
        package let nx: Double
        package let ny: Double
    }

    /// IDs are local to a single call. Zero denotes an absent reference.
    package static func pinSelection(in observation: InspectObservation?, nx: Double, ny: Double) -> PinSelection {
        let nodes = observation?.nodes ?? []
        var ids: [String: UInt64] = [:]
        func id(_ string: String?) -> UInt64 {
            guard let string else { return 0 }
            if let existing = ids[string] { return existing }
            let key = UInt64(ids.count + 1)
            ids[string] = key
            return key
        }
        func rect(_ value: AgentRect) -> FaberPinRect {
            FaberPinRect(x: value.x, y: value.y, width: value.width, height: value.height)
        }
        let records = nodes.map { node in
            FaberPinNode(bounds: rect(node.bounds), hit: node.hit.map(rect) ?? FaberPinRect(),
                         reference: id(node.ref), parent: id(node.parentRef), row: id(node.rowGroup),
                         interactive: node.interactive, has_hit: node.hit != nil, hidden: node.visible == false)
        }
        let width = Double(observation?.frame.clean.px[0] ?? 0)
        let height = Double(observation?.frame.clean.px[1] ?? 0)
        let m = observation?.frame.toPx ?? [1,0,0,1,0,0]
        let transform = FaberPinTransform(values: (m[0],m[1],m[2],m[3],m[4],m[5]))
        let result = records.withUnsafeBufferPointer {
            faber_pin_select_v1($0.baseAddress, $0.count, nx, ny, width, height, transform)
        }
        let indices = [result.indices.0, result.indices.1, result.indices.2]
        return PinSelection(nodes: indices.prefix(result.count).map { nodes[$0] },
                            gap: result.gap < 0 ? nil : result.gap, nx: result.nx, ny: result.ny)
    }

    package static func pinRuleIDs(node: InspectNode?, audit: AuditReceipt?) -> [String] {
        guard let ref = node?.ref, let audit else { return [] }
        return audit.findings.compactMap {
            faber_pin_finding_v1($0.confidence == .measured, $0.ref == ref, $0.mutedReason != nil, $0.tier == .runtime) ? $0.ruleId : nil
        }
    }
}
