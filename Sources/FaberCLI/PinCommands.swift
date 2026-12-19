#if !FABER_APP_STORE
import FaberDaemonCore
#endif
import FaberConformance
import FaberProtocol
import FaberRust
import FaberRuntime
import FaberSpecRegistry
import Foundation

struct PinsAdd: Equatable, Sendable {
    var project: String
    var session: String
    var target: String
    var platform: String
    var device: String
    var screen: String
    var nx: Double
    var ny: Double
    var note: String?
    var role: String?
    var name: String?
    var viewport: [Int]
}

enum PinsVerb: Equatable, Sendable {
    case list(json: Bool)
    case add(PinsAdd, json: Bool)
    case verify(id: String, state: String?, json: Bool)
    case resolve(id: String, sha: String?, json: Bool)
    case export(format: String, json: Bool)
}

extension OrthogonalCommands {
    static func pins(_ verb: PinsVerb) throws -> CLIOutput {
        switch verb {
        case .list(let json):
            if let forwarded = try forward(method: "pins.op", params: ["op": "list"]) { return forwarded }
            let pins = try PinRecordStore.load()
            return emit(PinsReceipt(ok: true, pins: pins), exit: 0, json: json, plain: "\(pins.count) pin(s)")
        case .add(let add, let json):
            if FaberDaemonClient.controlMode() == "daemon" {
                let targetOrSession = !add.session.isEmpty && add.session != "local" ? add.session : add.target
                let resolved = try resolveDaemonSession(targetOrSession: targetOrSession)
                let obsData = try daemonCallResult(
                    method: "inspect",
                    params: ["session": resolved.session, "epoch": resolved.epoch, "timeoutMs": 5_000]
                )
                guard obsData.exitCode == 0,
                      let obs = try? JSONDecoder().decode(InspectObservation.self, from: obsData.data),
                      faber_capture_identity_v1(obs.session == resolved.session, !obs.snapshot.isEmpty,
                          obs.epoch == resolved.epoch, obs.platform.rawValue == resolved.platform, true) else {
                    let line = String(decoding: obsData.data, as: UTF8.self)
                    return CLIOutput(stdout: line.hasSuffix("\n") ? line : line + "\n", stderr: "", exitCode: 1)
                }
                var params: [String: Any] = [
                    "op": "add",
                    "session": resolved.session,
                    "snapshot": obs.snapshot,
                    "epoch": obs.epoch,
                    "targetId": add.target,
                    "platform": add.platform,
                    "nx": add.nx,
                    "ny": add.ny,
                    "projectId": add.project,
                    "screenId": add.screen,
                    "deviceClass": add.device == "phone" ? "phone" : "desktop",
                    "scenario": [
                        "name": "Typical",
                        "appearance": "light",
                        "type": "default",
                        "locale": "en-US",
                        "viewport": add.viewport,
                    ],
                ]
                if let note = add.note { params["note"] = note }
                if let forwarded = try forward(method: "pins.op", params: params) { return forwarded }
            }
            let pin = try makePin(add)
            var pins = try PinRecordStore.load()
            pins.append(pin)
            try PinRecordStore.save(pins)
            return emit(pin, exit: 0, json: json, plain: pin.pinId)
        case .verify(let id, let state, let json):
            var params: [String: Any] = ["op": "verify", "pinId": id]
            if let state, !state.isEmpty { params["state"] = state }
            if let forwarded = try forward(method: "pins.op", params: params) { return forwarded }
            let verification = try pinVerification(state ?? "needs-a-look")
            guard let pin = try PinRecordStore.update(id: id, { try replacing($0, verify: verification, status: $0.status, resolvedAt: $0.resolvedAt, resolvedSha: $0.resolvedSha) }) else { throw CLIError.usage("unknown pin \(id)") }
            return emit(pin, exit: 0, json: json, plain: "\(pin.pinId) \(verification.rawValue)")
        case .resolve(let id, let sha, let json):
            var params: [String: Any] = ["op": "resolve", "pinId": id]
            if let sha, !sha.isEmpty { params["sha"] = sha }
            if let forwarded = try forward(method: "pins.op", params: params) { return forwarded }
            guard let pin = try PinRecordStore.update(id: id, {
                try replacing($0, verify: $0.verifyState, status: .resolved, resolvedAt: isoNow(), resolvedSha: sha)
            }) else { throw CLIError.usage("unknown pin \(id)") }
            return emit(pin, exit: 0, json: json, plain: "resolved \(pin.pinId)")
        case .export(let format, let json):
            guard !format.utf8.contains(0), faber_pin_option_v1(true, format) != 0 else {
                throw CLIError.usage("Unknown pins format '\(format)'. Valid formats: agent-brief, json, markdown.")
            }
            if let forwarded = try forward(method: "pins.op", params: ["op": "export", "format": format]) { return forwarded }
            let pins = try PinRecordStore.load()
            switch format {
            case "json":
                return emit(PinsReceipt(ok: true, pins: pins), exit: 0, json: true, plain: "")
            case "markdown":
                let text = pins.map(markdownPin).joined(separator: "\n\n")
                if json { return emit(ExportReceipt(ok: true, format: format, text: text), exit: 0, json: true, plain: text) }
                return CLIOutput(stdout: text + (text.isEmpty ? "" : "\n"), stderr: "", exitCode: 0)
            case "agent-brief":
                let text = pins.map(agentBrief).joined(separator: "\n\n")
                if json { return emit(ExportReceipt(ok: true, format: format, text: text), exit: 0, json: true, plain: text) }
                return CLIOutput(stdout: text + (text.isEmpty ? "" : "\n"), stderr: "", exitCode: 0)
            default:
                throw CLIError.usage("unknown pins format \(format)")
            }
        }
    }
}

extension CLIParser {
    static func parsePins(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber pins list|add|verify|resolve|export") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "pins") }
        var project = "local"
        var session = "s1"
        var target = "web"
        var platform = "web"
        var device = "desktop"
        var screen = "screen"
        var nx = 0.5
        var ny = 0.5
        var note: String?
        var role: String?
        var name: String?
        var id: String?
        var state: String?
        var sha: String?
        var format = "agent-brief"
        var json = false
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "pins") }
            guard let (flag, inline) = splitFlag(arg) else { throw CLIError.usage("Unexpected argument '\(arg)' for 'pins'.") }
            let value = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            switch flag {
            case "--project": project = value
            case "--session": session = value
            case "--target": target = value
            case "--platform": platform = value
            case "--device": device = value
            case "--screen": screen = value
            case "--nx": nx = try doubleValue(flag, value)
            case "--ny": ny = try doubleValue(flag, value)
            case "--note": note = value
            case "--role": role = value
            case "--name": name = value
            case "--id": id = value
            case "--state": state = value
            case "--sha": sha = value
            case "--format": format = value
            default: throw CLIError.usage("Unknown option '\(flag)' for 'pins'.")
            }
        }
        switch verb {
        case "list": return .pins(.list(json: json))
        case "add":
            let desktop = DevicePosture.desktop.defaultViewport
            return .pins(.add(PinsAdd(project: project, session: session, target: target, platform: platform, device: device, screen: screen, nx: nx, ny: ny, note: note, role: role, name: name, viewport: device == "phone" ? [390, 844] : [desktop.width, desktop.height]), json: json))
        case "verify":
            guard let id else { throw CLIError.usage("pins verify requires --id") }
            return .pins(.verify(id: id, state: state, json: json))
        case "resolve":
            guard let id else { throw CLIError.usage("pins resolve requires --id") }
            return .pins(.resolve(id: id, sha: sha, json: json))
        case "export":
            return .pins(.export(format: format, json: json))
        default: throw CLIError.usage("Unknown pins verb '\(verb)'.")
        }
    }
}

private func makePin(_ add: PinsAdd) throws -> PinRecord {
    let platform = try faberPlatform(add.platform)
    let device: PinRecord.DeviceClass = add.device == "phone" ? .phone : .desktop
    var node: InspectNode?
    if let role = add.role, let name = add.name {
        node = InspectNode(role: role, name: name, bounds: try AgentRect(x: 0, y: 0, width: 44, height: 44), interactive: true, enabled: true)
    }
    let id = "pin-\(add.project)-\(add.screen)-\(UUID().uuidString.prefix(8))"
    return try PinRecord(
        pinId: id,
        projectId: add.project,
        session: add.session,
        targetId: add.target,
        platform: platform,
        deviceClass: device,
        screenId: add.screen,
        scenario: PinRecord.Scenario(name: "Typical", appearance: "light", type: "default", locale: "en-US", viewport: add.viewport),
        nx: add.nx,
        ny: add.ny,
        node: node,
        measuredRuleIds: [],
        note: add.note,
        nodeCrop: "pins/\(id)/node.png",
        contextCrop: "pins/\(id)/context.png",
        reproduce: "faber inspect --target \(add.target) --json",
        createdAt: isoNow()
    )
}

private func replacing(_ pin: PinRecord, verify: PinRecord.Verification?, status: PinRecord.Status, resolvedAt: String?, resolvedSha: String?) throws -> PinRecord {
    guard faber_pin_transition_v1(pin.status == .resolved, status == .resolved) != 0 else {
        throw CLIError.usage("Pin already resolved")
    }
    return try PinRecord(
        pinId: pin.pinId, projectId: pin.projectId, session: pin.session, targetId: pin.targetId,
        platform: pin.platform, deviceClass: pin.deviceClass, screenId: pin.screenId, scenario: pin.scenario,
        nx: pin.nx, ny: pin.ny, node: pin.node, measuredRuleIds: pin.measuredRuleIds, note: pin.note,
        nodeCrop: pin.nodeCrop, contextCrop: pin.contextCrop, reproduce: pin.reproduce,
        beforeSha256: pin.beforeSha256, afterSha256: pin.afterSha256, verifyState: verify,
        status: status, createdAt: pin.createdAt, resolvedAt: resolvedAt, resolvedSha: resolvedSha
    )
}

private func pinVerification(_ raw: String) throws -> PinRecord.Verification {
    switch raw.utf8.contains(0) ? 0 : faber_pin_option_v1(false, raw) {
    case 1: return .stillFailing
    case 2: return .cleared
    case 3: return .needsALook
    default: throw CLIError.usage("Unknown pin state '\(raw)'.")
    }
}

private func agentBrief(_ pin: PinRecord) -> String {
    let rules = pin.measuredRuleIds.isEmpty ? "human taste" : pin.measuredRuleIds.joined(separator: ", ")
    let node = pin.node.map { "\($0.role) \($0.name) \($0.ref ?? "")" } ?? "Area / Human Taste"
    return """
    Platform: \(pin.platform.rawValue)
    Device class: \(pin.deviceClass.rawValue)
    Screen: \(pin.screenId)
    Scenario: \(pin.scenario.name) \(pin.scenario.appearance) \(pin.scenario.type) \(pin.scenario.locale)
    Viewport: \(pin.scenario.viewport.map(String.init).joined(separator: "x"))
    Node: \(node)
    Measured rules: \(rules)
    Note: \(pin.note ?? "")
    Scope: \(pin.scope)
    Reproduce: \(pin.reproduce)
    """
}

private func markdownPin(_ pin: PinRecord) -> String {
    "- \(pin.pinId) \(pin.platform.rawValue) \(pin.screenId) \(pin.status.rawValue) \(pin.note ?? "")"
}

private struct PinsReceipt: Codable {
    var ok: Bool
    var pins: [PinRecord]
}

private struct ExportReceipt: Codable {
    var ok: Bool
    var format: String
    var text: String
}
