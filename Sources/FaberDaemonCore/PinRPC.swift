import CoreGraphics
import FaberCore
import FaberRust
import FaberProtocol
import FaberRuntime
import Foundation

extension DaemonRouter {
    private struct PinRequest: Decodable {
        let op: String
        let pinId, projectId, format, state, sha: String?
    }

    private struct PinSelection: Decodable {
        let session: String
        let snapshot: String?
        let epoch: UInt64?
        let targetId: String?
        let platform: FaberPlatform?
        let nx, ny: Double
        let node: InspectNode?
        let ref: String?
        let measuredRuleIds: [String]?
        let note: String?
    }

    func pins(_ value: JSONValue) throws -> JSONValue {
        let request = try value.decode(PinRequest.self)
        func load(_ id: String?) throws -> SQLiteLedger.StoredPin {
            guard let id, let stored = try ledger.storedPins(project: request.projectId, id: id, store: artifacts).first
            else { throw JSONRPCError.invalid("Unknown pin") }
            return stored
        }
        let id: String
        switch request.op {
        case "list":
            let records = try ledger.storedPins(project: request.projectId, id: request.pinId, store: artifacts)
            return .object(["pins": try JSONValue(encoding: records.map(\.record))])
        case "add", "candidates":
            let selection = try value.decode(PinSelection.self)
            let evidence = try captureForPin(selection.session)
            let observation = evidence.observation
            guard faber_pin_position_v1(selection.nx, selection.ny),
                  selection.epoch.map({ $0 == observation.epoch }) != false,
                  selection.snapshot.map({ $0 == observation.snapshot }) != false,
                  selection.targetId.map({ $0 == evidence.session.targetId }) != false,
                  selection.platform.map({ $0 == observation.platform }) != false else {
                throw JSONRPCError.invalid("Pin location or session identity does not match the capture.")
            }
            let candidates = WorkbenchWorkflow.pinSelection(in: observation, nx: selection.nx, ny: selection.ny).nodes
            if request.op == "candidates" {
                return .object(["candidates": try JSONValue(encoding: candidates), "snapshot": .string(observation.snapshot)])
            }
            struct Metadata: Decodable {
                let projectId, screenId: String
                let deviceClass: PinRecord.DeviceClass
                let scenario: PinRecord.Scenario
            }
            let metadata = try value.decode(Metadata.self)
            if let path = evidence.session.manifestPath {
                guard let manifest = try? FaberManifest.load(from: URL(fileURLWithPath: path)),
                      manifest.project.id == metadata.projectId,
                      manifest.routes[metadata.screenId]?.targets[evidence.session.targetId] != nil else {
                    throw JSONRPCError.invalid("Pin project or screen differs from the target manifest.")
                }
            }
            let node = candidates.first { $0.ref == (selection.ref ?? selection.node?.ref) }
            guard selection.node.map({ $0 == node }) != false, selection.ref == nil || node != nil else {
                throw JSONRPCError.invalid("Confirm a node from this capture or pin the area.")
            }
            let rules = Set(selection.measuredRuleIds ?? [])
            if !rules.isEmpty {
                guard let node, observation.isGradable,
                      try rules.isSubset(of: measuredRules(observation, for: node)) else {
                    throw JSONRPCError.invalid("The selected node has no matching measured finding.")
                }
            }
            let crop = try evidence.crop(node: node, x: selection.nx, y: selection.ny, store: artifacts)
            let context = try evidence.crop(node: nil, x: selection.nx, y: selection.ny, size: 256, store: artifacts)
            var desktopTitle: String?
            var scenario = metadata.scenario
            if evidence.session.platform == .linux, let sessions = runtime as? RuntimeSessions,
               !LinuxLiveAdapter.isBareMetalSSH(metadata: (try? sessions.nativeGuest(evidence.session))?.metadata ?? [:]),
               let preview = try LinuxPreview(path: evidence.session.manifestPath, targetId: evidence.session.targetId,
                                              device: evidence.session.device) {
                let proof = try preview.evidence(sessions.nativeGuest(evidence.session))
                guard metadata.deviceClass == .desktop, try preview.scene(metadata.screenId) == proof.scene,
                      proof.matchesCapture(observation.frame.clean.px, client: metadata.scenario.viewport) else {
                    throw JSONRPCError.invalid("The pin scene or viewport differs from the Linux preview.")
                }
                scenario = .init(name: scenario.name, appearance: proof.theme, type: "Unverified", locale: "Unverified",
                                 viewport: [proof.width, proof.height], posture: .desktop)
                desktopTitle = scenario.name
            }
            id = "pin-" + UUID().uuidString.lowercased()
            let pin = try PinRecord.assemble(id: id, project: metadata.projectId, session: selection.session,
                target: evidence.session.targetId, platform: observation.platform, device: metadata.deviceClass,
                screen: metadata.screenId, scenario: scenario, desktopTitle: desktopTitle,
                nx: selection.nx, ny: selection.ny, node: node, rules: rules.sorted(), note: selection.note,
                evidence: .init(node: artifacts.url(for: crop).path, context: artifacts.url(for: context).path, digest: crop))
            try ledger.insertPin(pin, source: observation, contextDigest: context)
        case "verify":
            let stored = try load(request.pinId)
            id = stored.record.pinId
            guard stored.record.status == .open else { throw JSONRPCError.invalid("Pin already resolved") }
            if let rawState = request.state?.trimmingCharacters(in: .whitespacesAndNewlines), !rawState.isEmpty {
                let parsed: PinRecord.Verification
                switch rawState.utf8.contains(0) ? 0 : faber_pin_option_v1(false, rawState) {
                case 1: parsed = .stillFailing
                case 2: parsed = .cleared
                case 3: parsed = .needsALook
                default: throw JSONRPCError.invalid("Unknown pin state '\(rawState)'. Expected still-failing, cleared, or needs-a-look.")
                }
                try ledger.setPinVerifyState(id, state: parsed)
            } else {
                try verify(stored)
            }
        case "resolve":
            id = try load(request.pinId).record.pinId
            try ledger.resolvePin(id, resolvedSha: request.sha)
        case "export":
            let format = request.format ?? "agent-brief"
            guard !format.utf8.contains(0), faber_pin_option_v1(true, format) != 0 else {
                throw JSONRPCError.invalid("Unknown export format '\(format)'. Expected agent-brief, json, or markdown.")
            }
            if let id = request.pinId {
                let stored = try load(id)
                switch format {
                case "json":
                    return .object(["ok": .bool(true), "format": .string("json"), "pin": try JSONValue(encoding: stored.record)])
                case "markdown":
                    let md = Self.markdown(stored.record)
                    return .object(["ok": .bool(true), "format": .string("markdown"), "pin": try JSONValue(encoding: stored.record), "text": .string(md)])
                default:
                    return .object(["pin": try JSONValue(encoding: stored.record), "brief": .string(try brief(stored))])
                }
            }
            let records = try ledger.storedPins(project: request.projectId, id: nil, store: artifacts)
            switch format {
            case "json":
                return .object(["ok": .bool(true), "format": .string("json"), "pins": try JSONValue(encoding: records.map(\.record))])
            case "markdown":
                let md = records.map { Self.markdown($0.record) }.joined(separator: "\n\n")
                return .object(["ok": .bool(true), "format": .string("markdown"), "pins": try JSONValue(encoding: records.map(\.record)), "text": .string(md)])
            default:
                return .object(["pins": try JSONValue(encoding: records.map(\.record)),
                                "brief": .string(try records.map(brief).joined(separator: "\n\n"))])
            }
        default: throw JSONRPCError.invalid("Unknown pin operation")
        }
        return .object(["pin": try JSONValue(encoding: load(id).record)])
    }

    private func captureForPin(_ id: String) throws -> PinEvidence {
        guard let session = try ledger.sessions().first(where: { $0.session == id }),
              let ref = try ledger.latestSnapshot(session: id),
              let hashes = try ledger.snapshotHashes(session: id, snapshot: ref),
              let tree = hashes.tree, let clean = hashes.clean,
              let observation = try? JSONDecoder().decode(InspectObservation.self, from: artifacts.read(tree)),
              let bytes = try? artifacts.read(clean), let image = try? RasterImageCodec.cgImage(from: bytes),
              faber_capture_identity_v1(observation.session == id, observation.snapshot == ref, observation.epoch == session.epoch,
                  observation.platform == session.platform, [image.width, image.height] == observation.frame.clean.px) else {
            throw JSONRPCError.offline("Inspect the target to obtain a current, intact capture.")
        }
        return PinEvidence(session: session, observation: observation, image: image)
    }

    private func measuredRules(_ observation: InspectObservation, for node: InspectNode) throws -> Set<String> {
        let receipt = try analysis("audit.run", value: .object([
            "live": .bool(true), "session": .string(observation.session), "snapshot": .string(observation.snapshot)
        ])).decode(AuditReceipt.self)
        guard receipt.status != .skipped else { throw JSONRPCError.offline("Live measurements unavailable.") }
        return Set(WorkbenchWorkflow.pinRuleIDs(node: node, audit: receipt))
    }

    private func verify(_ stored: SQLiteLedger.StoredPin) throws {
        let pin = stored.record
        let before = try JSONDecoder().decode(InspectObservation.self, from: artifacts.read(stored.sourceTree))
        let latest = try ledger.latestSnapshot(session: pin.session)
        let active = try ledger.sessions().first(where: { $0.session == pin.session })
        if faber_pin_refresh_v1(active != nil, latest != nil, latest == before.snapshot, active?.epoch == before.epoch),
           let current = active {
            let request = try InspectRequest(session: pin.session, epoch: current.epoch, timeoutMs: 10_000)
            _ = try handle("inspect", JSONValue(encoding: request))
        }
        let evidence = try captureForPin(pin.session)
        let after = evidence.observation
        guard before.epoch != after.epoch || before.snapshot != after.snapshot else {
            throw JSONRPCError.offline("Inspect again before verifying a pin.")
        }
        // Element refs are ephemeral. Only a unique, stable native identity in
        // a comparable view can turn a measured issue into a verified result.
        let node = pin.matchingNode(in: after)
        let route = before.routeObserved?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            && before.routeObserved == after.routeObserved
        let frame = before.frame.clean.px == after.frame.clean.px && before.frame.toPx == after.frame.toPx
        let dip = before.frame.unit == .dip && after.frame.unit == .dip
        let comparable = before.platform == .windows && after.platform == .windows
            && before.inputMode != nil && before.inputMode == after.inputMode
            && pin.matchingNode(in: before) == pin.node && node?.visible == true
        // A fallback pointer finding cannot establish failure. Other measured
        // rules remain independent, while clearance still requires every rule.
        let measurable = pin.measurableRules(comparable: comparable, dip: dip)
        let eligible = faber_pin_gate_v1(node != nil, node?.visible != false, node?.enabled == true,
                                         after.isGradable, !measurable.isEmpty, route, frame)
        var failed = false
        var complete = false
        if eligible, let node {
            let failures = try measuredRules(after, for: node)
            failed = !failures.isDisjoint(with: measurable)
            complete = pin.measuredRuleIds.allSatisfy { rule in
                // Absence from the findings alone may indicate a skipped check.
                if rule == PinRecord.windowsHit {
                    let mode: UInt8 = switch after.inputMode {
                    case .pointer: 1
                    case .touch: 2
                    case nil: 0
                    }
                    return faber_windows_pin_v1(mode, comparable, dip,
                        node.interactive, node.isInline == true, node.hit?.width ?? 0, node.hit?.height ?? 0)
                }
                let hit = node.hit ?? node.bounds
                return !rule.utf8.contains(0) && faber_pin_measure_v1(rule, after.frame.unit == .csspx,
                    node.interactive, hit.width, hit.height, !node.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        let state = PinRecord.verdict(eligible: eligible, failed: failed, complete: complete)
        let crop = try evidence.crop(node: node, x: pin.nx, y: pin.ny, store: artifacts)
        try ledger.verifyPin(pin, against: after, crop: crop, state: state)
    }

    private static func markdown(_ pin: PinRecord) -> String {
        "- \(pin.pinId) \(pin.platform.rawValue) \(pin.screenId) \(pin.status.rawValue) \(pin.note ?? "")"
            .trimmingCharacters(in: .whitespaces)
    }

    private func brief(_ stored: SQLiteLedger.StoredPin) throws -> String {
        let pin = stored.record
        let scenario = pin.scenario
        var freshRef = ""
        if let ref = pin.node?.ref, let snapshot = try ledger.latestSnapshot(session: pin.session),
           try ledger.snapshotTreeSHA256(session: pin.session, snapshot: snapshot) == stored.sourceTree {
            freshRef = ref + " "
        }
        let selection = pin.node.map {
            "\(freshRef)\($0.role) \($0.name), nativeId=\($0.nativeId ?? "none"), bounds=\($0.bounds)"
        } ?? "Area (\(pin.nx), \(pin.ny))"
        return """
        Faber pin \(pin.pinId)
        \(pin.projectId) / \(pin.targetId) / \(pin.platform.rawValue) / \(pin.deviceClass.rawValue)
        \(pin.screenId) / \(scenario.name) / \(scenario.appearance) / \(scenario.type) / \(scenario.locale)
        \(scenario.viewport[0])×\(scenario.viewport[1]) \(scenario.posture?.rawValue ?? "")
        \(selection)
        \(pin.measuredRuleIds.isEmpty ? "human taste" : pin.measuredRuleIds.joined(separator: ", "))
        \(pin.note ?? "")
        Selection crop  \(pin.nodeCrop)
        Context crop  \(pin.contextCrop)
        \(pin.scope)
        \(pin.reproduce)
        """
    }
}

private struct PinEvidence {
    let session: SQLiteLedger.Session
    let observation: InspectObservation
    let image: CGImage

    private func pixels(_ rect: AgentRect) -> CGRect {
        let m = observation.frame.toPx
        let transform = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
        return CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height).applying(transform)
    }

    func crop(node: InspectNode?, x: Double, y: Double, size: Int = 64, store: ArtifactStore) throws -> String {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let w = Double(min(image.width, size)), h = Double(min(image.height, size))
        let area = CGRect(x: min(max(0, x * bounds.width - w / 2), bounds.width - w).rounded(),
                          y: min(max(0, y * bounds.height - h / 2), bounds.height - h).rounded(), width: w, height: h)
        let rect = node.map { pixels($0.bounds).integral.intersection(bounds) } ?? area
        guard !rect.isEmpty, let crop = image.cropping(to: rect) else {
            throw JSONRPCError.invalid("Selection has no visible pixels.")
        }
        return try store.put(RasterImageCodec.pngData(from: crop))
    }
}
