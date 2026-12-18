#if !FABER_APP_STORE
import FaberDaemonCore
#endif
import FaberConformance
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

struct InspectCommand: Equatable, Sendable {
    var target: String
    var interactive: Bool
    var som: Bool
    var logs: Bool
    var after: UInt64?
    var depth: UInt?
    var limit: Int
    var json: Bool
}

struct ActCommand: Equatable, Sendable {
    var target: String
    var op: String
    var ref: String?
    var element: String?
    var norm: String?
    var xy: String?
    var endXY: String?
    var delta: String?
    var text: String?
    var key: String?
    var durationMs: UInt?
    var snapshot: String?
    var epoch: UInt64?
    var actionId: String?
    var expectRoute: String?
    var thenInspect: Bool
    var timeoutMs: UInt
    var json: Bool
}

struct MatrixCommand: Equatable, Sendable {
    var manifest: String?
    var scenarios: [String]
    var targets: [String]
    var json: Bool
}

struct HIGAuditCommand: Equatable, Sendable {
    var targetPath: String?
    var targetId: String? = nil
    var manifestPath: String? = nil
    var geometryJSON: String? = nil
    var bundlePath: String? = nil
    var imagePath: String? = nil
    var includeInferred = false
    var platform: String
    var staticAudit: Bool
    var liveAudit: Bool
    var rubric: Bool
    var strict: Bool
    var changedOnly: Bool
    var baseline: String?
    var json: Bool
}

enum TargetVerb: Equatable, Sendable {
    case list(json: Bool)
    case up(id: String, url: String, width: Int, height: Int, platform: String, manifest: String? = nil,
            device: String? = nil, posture: String? = nil, bundleId: String? = nil, json: Bool)
    case down(id: String, json: Bool)
    case set(id: String, theme: String?, route: String? = nil, posture: String? = nil, json: Bool)
    case snapshot(id: String, json: Bool)
    case lifecycle(op: String, id: String, json: Bool)
    case activity(id: String, background: Bool, priority: Int, json: Bool)
    case provision(platform: String, name: String?, channel: String, fromLan: String?, dryRun: Bool, json: Bool)
    case importImage(platform: String, path: String, name: String?, sha256: String? = nil, dryRun: Bool = false, json: Bool)
}

enum AppVerb: Equatable, Sendable {
    case run(op: String, target: String?, manifest: String?, route: String?, url: String?, json: Bool)
}

enum HIGVerb: Equatable, Sendable {
    case list(platform: String?, limit: Int? = nil, offset: Int? = nil, compact: Bool = true, json: Bool)
    case rule(id: String, platform: String?, json: Bool)
    case crosswalk(pattern: String, json: Bool)
    case search(query: String, platform: String?, limit: Int? = nil, offset: Int? = nil, compact: Bool = true, json: Bool)
}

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

enum DaemonVerb: Equatable, Sendable {
    case status(json: Bool)
}

enum OrthogonalHelp {
    static func text(for subcommand: String?) -> String? {
        switch subcommand?.lowercased() {
        case "doctor":
            return """
            Usage: faber doctor [--platform all|<p>] [--deep] [--fix] [--json]

            Verify runtime fingerprints and disposable canaries. --deep bypasses cached proof.
            --fix also creates local artifact storage. Missing evidence exits 3, incompatibility exits 5.
            """
        case "target":
            return """
            Usage:
              faber target list [--json]
              faber target up --id <target> --url <url> [--width <px>] [--height <px>] [--platform web] [--json]
              faber target up --id <target> --platform macos|linux|windows [--device <vm>] [--json]
              faber target up --id <target> --platform ios|android|harmony [--device <id>] [--bundle-id <app>] [--posture phone|tablet|folded|half-open|unfolded] [--manifest <faber.yaml>] [--json]
              faber target down --id <target> [--json]
              faber target set --id <target> [--theme light|dark] [--route <id>] [--posture <state>] [--json]
              faber target snapshot --id <target> [--json]
              faber target restore|suspend|resume --id <target> [--json]
              faber target provision <web|linux|macos|windows|ios|android|harmony> [--name <id>] [--channel stable] [--from-lan <host>] [--dry-run] [--json]
              faber target import <windows|ios|android|harmony> <path> [--name <id>] [--sha256 <digest>] [--dry-run] [--json]

              faber target set --id <target> --background|--foreground [--priority <integer>] [--json]

            Web targets share one browser and isolated contexts.
            Native targets use faberd. For Android, use avd:<name> or emulator-<port>.
            Android and HarmonyOS foldables support folded, half-open, and unfolded.
            VM checkpoints require a daemon session. Only idle background guests can be evicted.
            Lower priority numbers are evicted first under critical memory pressure.
            Mobile provisioning uses the pinned Simulator, ARM64 AVD or HarmonyOS NEXT emulator.
            Import accepts iOS runtime DMGs, Android image ZIPs/directories and signed DevEco packages.
            Omit the path for HarmonyOS to resume a local scan. Supply a published SHA-256 for image ZIPs.
            A mobile runtime is registered only after a successful disposable canary.
            Windows acquisition uses the local golden cache, Downloads, runners.json, then the official Microsoft catalog.
            """
        case "status":
            return """
            Usage: faber status [--json]

            Reports unified control-plane mode (daemon or local), daemon health when running,
            and active sessions/targets using one stable JSON schema.
            """
        case "app":
            return """
            Usage:
              faber app launch --target <id> (--url <url> | --manifest <faber.yaml>) [--json]
              faber app route --target <id> --route <path> [--url <url>] [--json]
              faber app kill --target <id> [--json]

            Launch, route, and kill drive the target runtime. Use 'faber build' for icon artifacts.
            """
        case "inspect":
            return """
            Usage: faber inspect --target <id> [--interactive] [--som] [--logs] [--after <seq>] [--depth <n>] [--limit <1-200>] [--json]

            Binds @e refs, a clean frame, an optional Set-of-Mark frame, and a redacted log cursor.
            """
        case "act":
            return """
            Usage: faber act --target <id> <tap|type|key|swipe|scroll|back|wait> [--ref @eN] [--element <name>] [--norm x,y] [--xy x,y] [--end x,y] [--delta x,y] [--text <s>] [--key <name>] [--duration-ms <n>] [--snapshot <pN>] [--epoch <n>] [--action-id <id>] [--expect-route <r>] [--then-inspect] [--timeout-ms <n>] [--json]

            --ref uses the current unexpired snapshot or the explicit --snapshot. Run inspect before using a ref.
            A stale ref exits 1 with STALE_REF and retry inspect. A lost reply exits 1 with OUTCOME_UNKNOWN and retry never.
            """
        case "matrix":
            return """
            Usage: faber matrix [--manifest <faber.yaml>] [--scenarios <csv>] [--targets <csv>] [--json]

            Opens one isolated web context per declared matrix cell and returns the observed snapshot.
            """
        case "hig":
            return """
            Usage:
              faber hig list [--platform <os>] [--limit <1-500>] [--offset <n>] [--compact|--full] [--json]
              faber hig rule <id> [--platform <os>] [--json]
              faber hig crosswalk <pattern> [--json]
              faber hig search <query> [--platform <os>] [--limit <1-500>] [--offset <n>] [--compact|--full] [--json]
              faber hig brief --platform <os> --surface <id>[,<id>] [--guidelines <dir>] [--stacks <dir>] [--json]
              faber hig learn --id <scar> --inbox <dir> [--platform <os>] [--tier assets|static] [--note <text>] [--rule-id <id>] [--bad <path>] [--good <path>] [--clean <path>] [--json]
              faber hig promote --id <scar> --inbox <dir> [--apply --rules <file>] [--json]

            List and search default to compact mode (--limit 50) to stay agent context-safe. Pass --full for complete rule records.
            """
        case "pins":
            return """
            Usage:
              faber pins list [--json]
              faber pins add --project <id> --session <id> --target <id> --screen <id> --nx <0..1> --ny <0..1> [--note <text>] [--json]
              faber pins verify --id <pin> --state still-failing|cleared|needs-a-look [--json]
              faber pins resolve --id <pin> [--sha <git>] [--json]
              faber pins export [--format agent-brief|json|markdown] [--json]
            """
        case "daemon":
            return """
            Usage:
              faber daemon status [--json]

            In daemon mode status reports resources, memory pressure, sessions and eviction errors.
            In local mode it checks for the control socket. Manage faberd lifecycle via launchctl (com.lixiaolai.faber.daemon).
            Set FABER_CONTROL_MODE=daemon to forward operate verbs over control.sock.
            """
        default:
            return nil
        }
    }
}

enum OrthogonalCommands {
    static func status(json: Bool) throws -> CLIOutput {
        if ControlRouter.mode() == "daemon" {
            let healthResult = try ControlRouter.callResult(method: "daemon.health", params: [:])
            guard healthResult.exitCode == 0 else {
                let text = String(decoding: healthResult.data, as: UTF8.self)
                return CLIOutput(stdout: text.hasSuffix("\n") ? text : text + "\n", stderr: "", exitCode: healthResult.exitCode)
            }
            let healthObj = (try? JSONSerialization.jsonObject(with: healthResult.data)) as? [String: Any] ?? [:]
            var sessionsArray: [Any] = []
            if let listResult = try? ControlRouter.callResult(method: "session.list", params: [:]),
               listResult.exitCode == 0,
               let listObj = (try? JSONSerialization.jsonObject(with: listResult.data)) as? [String: Any],
               let rawSessions = listObj["sessions"] as? [Any] {
                sessionsArray = rawSessions
            }
            let payload: [String: Any] = [
                "ok": true,
                "mode": "daemon",
                "version": (healthObj["version"] as? String) ?? CLIConstants.version,
                "transport": "daemon",
                "daemon": healthObj,
                "sessions": sessionsArray,
                "targets": sessionsArray,
            ]
            if json {
                let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
                return CLIOutput(stdout: String(decoding: encoded, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
            }
            return CLIOutput(stdout: "mode=daemon sessions=\(sessionsArray.count)\n", stderr: "", exitCode: 0)
        }
        let plane = try SharedWebControl.plane()
        let slots = try SyncBridge.wait { await plane.list() }
        let launches = try SyncBridge.wait { await plane.launches() }
        let transport = ProcessInfo.processInfo.environment["FABER_WEB_TRANSPORT"] ?? "memory"
        let rows = slots.map {
            TargetRow(id: $0.targetId, session: $0.session, url: $0.url, width: $0.width, height: $0.height, epoch: $0.latestEpoch, snapshot: $0.latestSnapshot, theme: $0.theme)
        }
        let encodedRows = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(rows))) as? [Any] ?? []
        let payload: [String: Any] = [
            "ok": true,
            "mode": "local",
            "version": CLIConstants.version,
            "transport": transport,
            "browserLaunches": launches,
            "daemon": NSNull(),
            "sessions": encodedRows,
            "targets": encodedRows,
        ]
        if json {
            let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            return CLIOutput(stdout: String(decoding: encoded, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
        }
        return CLIOutput(stdout: "mode=local transport=\(transport) targets=\(rows.count) launches=\(launches)\n", stderr: "", exitCode: 0)
    }

    static func doctor(platform: FaberPlatform?, deep: Bool, fix: Bool, json: Bool) throws -> CLIOutput {
        let params: [String: Any] = ["platform": platform?.rawValue ?? "all", "deep": deep, "fix": fix]
        if let result = try forward(method: "doctor", params: params, timeoutMs: 1_800_000) { return result }
        #if FABER_APP_STORE
        let receipt = CLIErrorReceipt.make(message: "Runtime canaries require the direct build.", exitCode: 3)
        return emit(receipt, exit: 3, json: json, plain: receipt.error.message)
        #else
        let paths = ProcessInfo.processInfo.environment["FABER_HOME"].flatMap {
            $0.isEmpty ? nil : DaemonPaths(rootURL: URL(fileURLWithPath: $0))
        } ?? .standard
        do {
            let receipt = try RuntimeDoctor(paths: paths).run(platform: platform, deep: deep, fix: fix)
            let lines = receipt.platforms.map { report in
                [report.platform.rawValue, report.status, report.remediation].compactMap { $0 }.joined(separator: " ")
            }
            return emit(receipt, exit: receipt.exitCode, json: json, plain: lines.joined(separator: "\n"))
        } catch { throw CLIError.infra("Cannot verify runtime capabilities. \(error.localizedDescription)") }
        #endif
    }

    static func target(_ verb: TargetVerb) throws -> CLIOutput {
        switch verb {
        case .list(let json):
            if ControlRouter.mode() == "daemon" {
                let (data, exit) = try ControlRouter.callResult(method: "session.list", params: [:])
                if exit != 0 {
                    let text = String(decoding: data, as: UTF8.self)
                    return CLIOutput(stdout: text.hasSuffix("\n") ? text : text + "\n", stderr: "", exitCode: exit)
                }
                let rawObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
                let sessions = rawObj["sessions"] as? [Any] ?? []
                let unified: [String: Any] = [
                    "ok": true,
                    "mode": "daemon",
                    "transport": "daemon",
                    "sessions": sessions,
                    "targets": sessions,
                ]
                if json {
                    let encoded = try JSONSerialization.data(withJSONObject: unified, options: [.sortedKeys])
                    return CLIOutput(stdout: String(decoding: encoded, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
                }
                return CLIOutput(stdout: "\(sessions.count) target(s), mode=daemon\n", stderr: "", exitCode: 0)
            }
            let plane = try SharedWebControl.plane()
            let slots = try SyncBridge.wait { await plane.list() }
            let launches = try SyncBridge.wait { await plane.launches() }
            let rows = slots.map {
                TargetRow(id: $0.targetId, session: $0.session, url: $0.url, width: $0.width, height: $0.height, epoch: $0.latestEpoch, snapshot: $0.latestSnapshot, theme: $0.theme)
            }
            let receipt = TargetListReceipt(
                ok: true,
                mode: "local",
                transport: ProcessInfo.processInfo.environment["FABER_WEB_TRANSPORT"] ?? "memory",
                browserLaunches: launches,
                sessions: rows,
                targets: rows
            )
            return emit(receipt, exit: 0, json: json, plain: "\(receipt.targets.count) target(s), launches=\(launches)")
        case .up(let id, let url, let width, let height, let platform, let manifestPath, let device, let posture, let bundleId, let json):
            #if !FABER_APP_STORE
            // Provisioning records and the LaunchAgent share the standard
            // store. A custom socket must never start an unrelated daemon.
            let env = ProcessInfo.processInfo.environment
            if TargetProvisioner.mobilePlatforms.contains(platform),
               env["FABER_CONTROL_MODE"] != "local", env["FABER_VM_ROOT"] == nil,
               ControlRouter.socketPath() == DaemonPaths.standard.controlURL.path,
               FileManager.default.fileExists(atPath: MobileTargetInstallation.defaultRoot
                .appending(path: "\(platform)/installation.json").path) {
                do { try FaberDaemonClient().ensureDaemonRunning() }
                catch { throw CLIError.infra("Cannot reach faberd. Install the matching direct build and retry.") }
            }
            #endif
            if ControlRouter.mode() == "daemon" {
                var params: [String: Any] = [
                    "targetId": id,
                    "platform": platform,
                    "viewport": [width, height],
                ]
                if platform == "web" { params["baseURL"] = url }
                if let device { params["device"] = device }
                if let posture { params["posture"] = posture }
                if let bundleId { params["bundleId"] = bundleId }
                if let resolvedManifest = resolvedManifestPathIfPresent(explicit: manifestPath) {
                    params["manifestPath"] = resolvedManifest
                }
                if let forwarded = try forward(method: "session.start", params: params, timeoutMs: 180_000) { return forwarded }
            }
            let parsed = try faberPlatform(platform)
            guard parsed == .web else { throw CLIError.infra("Native targets require FABER_CONTROL_MODE=daemon.") }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.up(targetId: id, url: url, width: width, height: height, platform: parsed) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "up \(id) epoch \(slot.latestEpoch ?? 0)")
        case .down(let id, let json):
            if ControlRouter.mode() == "daemon" {
                let resolved = try resolveDaemonSession(targetOrSession: id)
                if let forwarded = try forward(method: "session.stop", params: ["session": resolved.session]) { return forwarded }
            }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.down(targetId: id) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "down \(id)")
        case .set(let id, let theme, let route, let posture, let json):
            if ControlRouter.mode() == "daemon" {
                let resolved = try resolveDaemonSession(targetOrSession: id)
                var params: [String: Any] = ["session": resolved.session]
                if let theme, !theme.isEmpty { params["theme"] = theme }
                if let route, !route.isEmpty { params["routeId"] = route }
                if let posture, !posture.isEmpty { params["posture"] = posture }
                if let forwarded = try forward(method: "target.set", params: params, timeoutMs: 90_000) { return forwarded }
            }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.set(targetId: id, theme: theme) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "set \(id) theme=\(slot.theme)")
        case .snapshot(let id, let json):
            if ControlRouter.mode() == "daemon" {
                let resolved = try resolveDaemonSession(targetOrSession: id)
                if resolved.platform != "web", let result = try forward(
                    method: "target.snapshot", params: ["session": resolved.session], timeoutMs: 180_000
                ) { return result }
                let params: [String: Any] = [
                    "session": resolved.session,
                    "epoch": resolved.epoch,
                    "som": false,
                    "timeoutMs": 10_000,
                ]
                if let forwarded = try forward(method: "inspect", params: params, timeoutMs: 90_000) { return forwarded }
            }
            let plane = try SharedWebControl.plane()
            let observation = try SyncBridge.wait { try await plane.inspect(targetId: id, som: false, depth: nil, logs: nil, timeoutMs: 5_000) }
            let receipt = SnapshotReceipt(ok: true, target: id, snapshot: observation.snapshot, epoch: observation.epoch, image: observation.frame.clean.image, settle: observation.settle.rawValue, routeObserved: observation.routeObserved)
            return emit(receipt, exit: 0, json: json, plain: "\(observation.snapshot) \(observation.settle.rawValue)")
        case .lifecycle(let op, let id, _):
            guard ControlRouter.mode() == "daemon" else {
                throw CLIError.infra("VM checkpoints require FABER_CONTROL_MODE=daemon and a managed VM session.")
            }
            let session = try resolveDaemonSession(targetOrSession: id)
            let result = try ControlRouter.callResult(method: "target.\(op)", params: ["session": session.session], timeoutMs: 180_000)
            return CLIOutput(stdout: String(decoding: result.data, as: UTF8.self) + "\n", stderr: "", exitCode: result.exitCode)
        case .activity(let id, let background, let priority, _):
            guard ControlRouter.mode() == "daemon" else {
                throw CLIError.infra("Guest activity requires FABER_CONTROL_MODE=daemon.")
            }
            let session = try resolveDaemonSession(targetOrSession: id)
            let result = try ControlRouter.callResult(method: "target.activity",
                params: ["session": session.session, "background": background, "priority": priority])
            return CLIOutput(stdout: String(decoding: result.data, as: UTF8.self) + "\n", stderr: "", exitCode: result.exitCode)
        case .provision(let platform, let name, let channel, let fromLan, let dryRun, let json):
            let receipt = provisioner(platform).provision(
                platform: platform, name: name, channel: channel, fromLan: fromLan, execute: !dryRun
            )
            return emit(receipt, exit: Int32(receipt.exitCode), json: json, plain: provisionPlain(receipt))
        case .importImage(let platform, let path, let name, let sha256, let dryRun, let json):
            var selected = provisioner(platform)
            selected.mobile.expectedSHA256 = sha256
            let receipt = selected.importImage(platform: platform, path: path, name: name, execute: !dryRun)
            return emit(receipt, exit: Int32(receipt.exitCode), json: json, plain: provisionPlain(receipt))
        }
    }

    private static func provisioner(_ platform: String) -> TargetProvisioner {
        let mobile = TargetProvisioner.mobilePlatforms.contains(platform.lowercased())
        var result = TargetProvisioner(vmRoot: mobile ? MobileTargetInstallation.defaultRoot : nil)
        #if !FABER_APP_STORE
        let paths = ProcessInfo.processInfo.environment["FABER_HOME"].flatMap {
            $0.isEmpty ? nil : DaemonPaths(rootURL: URL(fileURLWithPath: $0))
        } ?? .standard
        result.mobile.verify = { candidate in
            guard let platform = FaberPlatform(rawValue: candidate.platform.rawValue) else {
                return (5, nil, "Unsupported mobile platform.")
            }
            let report = try RuntimeDoctor(paths: paths, mobileCandidate: candidate)
                .run(platform: platform, deep: true)
            return (Int(report.exitCode), report.platforms.first?.fingerprint, report.remediation.first)
        }
        result.mobile.progress = { message in FileHandle.standardError.write(Data((message + "\n").utf8)) }
        #endif
        return result
    }

    private static func provisionPlain(_ receipt: TargetProvisionReceipt) -> String {
        var lines = ["\(receipt.status) \(receipt.platform) source=\(receipt.source) exit=\(receipt.exitCode)"]
        for step in receipt.steps {
            let command = step.command.map { " \($0)" } ?? ""
            lines.append("  \(step.state) \(step.id): \(step.detail)\(command)")
        }
        if let remediation = receipt.remediation { lines.append(remediation) }
        return lines.joined(separator: "\n")
    }

    static func app(_ verb: AppVerb) throws -> CLIOutput {
        guard case .run(let op, let target, let manifestPath, let route, let url, let json) = verb else {
            throw CLIError.usage("incomplete app command")
        }
        if ControlRouter.mode() == "daemon" {
            switch op {
            case "launch":
                guard let target else { throw CLIError.usage("app launch requires --target") }
                let resolved = try resolveAppURL(manifestPath: manifestPath, target: target, explicit: url)
                let size = try viewport(manifestPath: manifestPath, target: target) ?? DevicePosture.desktop.defaultViewport
                var params: [String: Any] = [
                    "targetId": target,
                    "platform": "web",
                    "baseURL": resolved,
                    "viewport": [size.0, size.1],
                ]
                if let resolvedManifest = resolvedManifestPathIfPresent(explicit: manifestPath) {
                    params["manifestPath"] = resolvedManifest
                }
                if let forwarded = try forward(method: "session.start", params: params) { return forwarded }
            case "route":
                guard let target, let route else { throw CLIError.usage("app route requires --target and --route") }
                let resolved = try resolveDaemonSession(targetOrSession: target)
                if let forwarded = try forward(method: "target.set", params: ["session": resolved.session, "routeId": route]) { return forwarded }
            case "kill":
                guard let target else { throw CLIError.usage("app kill requires --target") }
                let resolved = try resolveDaemonSession(targetOrSession: target)
                if let forwarded = try forward(method: "session.stop", params: ["session": resolved.session]) { return forwarded }
            default:
                break
            }
        }
        switch op {
        case "launch":
            guard let target else { throw CLIError.usage("app launch requires --target") }
            let resolved = try resolveAppURL(manifestPath: manifestPath, target: target, explicit: url)
            let size = try viewport(manifestPath: manifestPath, target: target) ?? DevicePosture.desktop.defaultViewport
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.up(targetId: target, url: resolved, width: size.0, height: size.1, platform: .web) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "launch \(target)")
        case "route":
            guard let target, let route else { throw CLIError.usage("app route requires --target and --route") }
            let base = try resolveAppURL(manifestPath: manifestPath, target: target, explicit: url)
            let joined = WebControlPlane.join(app: base, open: route.hasPrefix("/") ? route : "/" + route)
            let size = try viewport(manifestPath: manifestPath, target: target) ?? DevicePosture.desktop.defaultViewport
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.up(targetId: target, url: joined, width: size.0, height: size.1, platform: .web) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "route \(target) \(joined)")
        case "kill":
            guard let target else { throw CLIError.usage("app kill requires --target") }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.down(targetId: target) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "kill \(target)")
        default:
            throw CLIError.usage("Unsupported app operation '\(op)'. Valid operations: launch, route, kill. Use 'faber build' for icon artifacts.")
        }
    }

    static func inspect(_ command: InspectCommand) throws -> CLIOutput {
        if ControlRouter.mode() == "daemon" {
            let resolved = try resolveDaemonSession(targetOrSession: command.target)
            var params: [String: Any] = [
                "session": resolved.session,
                "epoch": resolved.epoch,
                "interactive": command.interactive,
                "som": command.som,
                "timeoutMs": 10_000,
            ]
            if let depth = command.depth { params["depth"] = depth }
            if command.logs {
                var cursor: [String: Any] = ["limit": command.limit]
                if let after = command.after { cursor["after"] = after }
                params["logs"] = cursor
            }
            if let forwarded = try forward(method: "inspect", params: params, timeoutMs: 90_000) { return forwarded }
        }
        let cursor: InspectRequest.LogCursor? = command.logs ? InspectRequest.LogCursor(after: command.after, limit: command.limit) : nil
        let plane = try SharedWebControl.plane()
        let observation = try SyncBridge.wait {
            try await plane.inspect(targetId: command.target, som: command.som, depth: command.depth, logs: cursor, timeoutMs: 5_000, interactive: command.interactive)
        }
        return emit(observation, exit: 0, json: command.json, plain: "\(observation.snapshot) refs=\(observation.nodes.count) settle=\(observation.settle.rawValue)")
    }

    static func act(_ command: ActCommand) throws -> CLIOutput {
        let action = try makeAction(command)
        let actionId = command.actionId ?? UUID().uuidString
        if ControlRouter.mode() == "daemon" {
            let resolved = try resolveDaemonSession(targetOrSession: command.target)
            let epoch = command.epoch ?? resolved.epoch
            let snapshot: String
            if let explicit = command.snapshot {
                snapshot = explicit
            } else if let latest = resolved.snapshot, !latest.isEmpty, epoch == resolved.epoch {
                snapshot = latest
            } else if action.ref != nil || epoch != resolved.epoch {
                // A fresh inspection can assign the same ordinal to a different
                // element. Only the caller can authorize rebinding that ref.
                throw AgentFailure(code: .staleRef, message: "Inspect the target again before acting.", actionId: actionId)
            } else {
                let obsData = try ControlRouter.callResult(
                    method: "inspect",
                    params: ["session": resolved.session, "epoch": epoch, "timeoutMs": command.timeoutMs], timeoutMs: 90_000
                )
                guard obsData.exitCode == 0,
                      let decoded = try? JSONDecoder().decode(InspectObservation.self, from: obsData.data) else {
                    let line = String(decoding: obsData.data, as: UTF8.self)
                    return CLIOutput(stdout: line.hasSuffix("\n") ? line : line + "\n", stderr: "", exitCode: 1)
                }
                snapshot = decoded.snapshot
            }
            let actRequest = try ActRequest(
                session: resolved.session,
                epoch: epoch,
                snapshot: snapshot,
                actionId: actionId,
                action: action,
                expect: command.expectRoute.map { ActRequest.Expectation(route: $0) },
                timeoutMs: command.timeoutMs,
                thenInspect: command.thenInspect ? true : nil
            )
            let encoded = try JSONEncoder().encode(actRequest)
            guard let params = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
                throw CLIError.runtime("Unable to encode ActRequest.")
            }
            if let forwarded = try forward(method: "act", params: params, timeoutMs: Int(min(600_000, command.timeoutMs)) + 30_000) { return forwarded }
        }
        let plane = try SharedWebControl.plane()
        let request = try SyncBridge.wait {
            try await plane.prepareAct(
                targetId: command.target,
                snapshot: command.snapshot,
                epoch: command.epoch,
                actionId: actionId,
                action: action,
                expectRoute: command.expectRoute,
                timeoutMs: command.timeoutMs,
                thenInspect: command.thenInspect
            )
        }
        let receipt = try SyncBridge.wait { try await plane.act(request) }
        let exit: Int32 = receipt.effect == .failed ? 1 : 0
        return emit(receipt, exit: exit, json: command.json, plain: "\(receipt.actionId) \(receipt.effect.rawValue) \(receipt.settle.rawValue)")
    }

    static func matrix(_ command: MatrixCommand) throws -> CLIOutput {
        if ControlRouter.mode() == "daemon" {
            guard let manifestPath = resolvedManifestPathIfPresent(explicit: command.manifest) else {
                throw CLIError.usage("matrix in daemon mode requires --manifest or faber.yaml in the current directory")
            }
            var params: [String: Any] = ["manifestPath": manifestPath]
            if !command.scenarios.isEmpty { params["scenarios"] = command.scenarios }
            if !command.targets.isEmpty { params["targets"] = command.targets }
            if let forwarded = try forward(method: "matrix.run", params: params, timeoutMs: 120_000) { return forwarded }
        }
        let loaded = try manifest(at: command.manifest)
        let plane = try SharedWebControl.plane()
        let cells = try SyncBridge.wait { try await plane.runMatrix(manifest: loaded, onlyScenarios: command.scenarios, onlyTargets: command.targets) }
        let receipt = MatrixReceipt(ok: cells.allSatisfy(\.ok), cells: cells, count: cells.count)
        return emit(receipt, exit: receipt.ok ? 0 : 1, json: command.json, plain: "\(cells.count) cell(s)")
    }

    static func higAudit(_ command: HIGAuditCommand) throws -> CLIOutput {
        // Explicit evidence files belong to the caller, never substitute a daemon's latest frame.
        let suppliedEvidence = command.geometryJSON != nil || command.bundlePath != nil || command.imagePath != nil
        if ControlRouter.mode() == "daemon" && !suppliedEvidence {
            var resolvedStaticDir = command.targetPath.map { URL(fileURLWithPath: $0).path }
                ?? command.manifestPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
            if command.staticAudit && resolvedStaticDir == nil {
                if let explicitManifest = resolvedManifestPathIfPresent(explicit: command.manifestPath) {
                    resolvedStaticDir = URL(fileURLWithPath: explicitManifest).deletingLastPathComponent().path
                } else {
                    resolvedStaticDir = FileManager.default.currentDirectoryPath
                }
            }
            var params: [String: Any] = [
                "platform": command.platform,
                "static": command.staticAudit,
                "live": command.liveAudit,
                "rubric": command.rubric,
                "includeInferred": command.includeInferred,
                "strict": command.strict,
                "changedOnly": command.changedOnly,
            ]
            if let resolvedStaticDir { params["targetPath"] = resolvedStaticDir }
            if let baseline = command.baseline { params["baseline"] = URL(fileURLWithPath: baseline).path }
            if command.liveAudit || (command.rubric && command.targetId != nil) {
                let targetHint = command.targetId ?? command.platform
                if let resolved = try? resolveDaemonSession(targetOrSession: targetHint) {
                    params["session"] = resolved.session
                } else {
                    let all = try listDaemonSessions()
                    if command.targetId == nil, let matching = all.last(where: { $0.platform == command.platform }) {
                        params["session"] = matching.session
                    } else if let targetId = command.targetId, command.liveAudit {
                        throw CLIError.infra("No active daemon session found for target '\(targetId)'.")
                    }
                }
            }
            if let forwarded = try forward(method: "audit.run", params: params, timeoutMs: 60_000) { return forwarded }
        }

        var localInspectURL = command.geometryJSON.map { URL(fileURLWithPath: $0) }
        var localImageURL = command.imagePath.map { URL(fileURLWithPath: $0) }
        var tempInspectURL: URL?
        defer { if let tempInspectURL { try? FileManager.default.removeItem(at: tempInspectURL) } }

        if command.liveAudit || command.rubric, !suppliedEvidence, let targetId = command.targetId {
            do {
                let plane = try SharedWebControl.plane()
                let obs = try SyncBridge.wait {
                    try await plane.inspect(targetId: targetId, som: false, depth: nil, logs: nil, timeoutMs: 5_000)
                }
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-live-audit-\(UUID().uuidString).json")
                try JSONEncoder().encode(obs).write(to: tmp)
                tempInspectURL = tmp
                localInspectURL = tmp
                localImageURL = URL(fileURLWithPath: obs.frame.clean.image)
            } catch {
                // An optional rubric can still return its checklist without a capture.
                if command.liveAudit { throw error }
            }
        }

        let resolvedTargetPath: URL? = if let path = command.targetPath {
            URL(fileURLWithPath: path)
        } else if let manifest = command.manifestPath {
            URL(fileURLWithPath: manifest).deletingLastPathComponent()
        } else if command.staticAudit {
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        } else {
            nil
        }

        let bridge = UnifiedAuditBridge()
        let receipt = try bridge.run(options: UnifiedAuditOptions(
            targetPath: resolvedTargetPath,
            inspectJSONURL: localInspectURL,
            bundleDirectory: command.bundlePath.map { URL(fileURLWithPath: $0) },
            imageURL: localImageURL,
            platform: try specPlatform(command.platform),
            staticAudit: command.staticAudit,
            liveAudit: command.liveAudit,
            rubricAudit: command.rubric,
            strict: command.strict,
            includeInferred: command.includeInferred,
            changedOnly: command.changedOnly,
            baselineURL: command.baseline.map { URL(fileURLWithPath: $0) }
        ))
        let exit = Int32(receipt.exitCode)
        var lines = ["\(receipt.verdict.rawValue) exit \(receipt.exitCode)"]
        if let reason = receipt.reason { lines.append(reason) }
        if command.rubric {
            lines += receipt.findings.map { "\($0.ruleId) (\($0.confidence)) \($0.message)" }
            if case .object(let shelf) = receipt.rubric, case .string(let reason) = shelf["reason"] {
                lines.append(reason)
                if case .array(let criteria) = shelf["criteria"] {
                    for case .object(let item) in criteria {
                        if case .string(let prompt) = item["prompt"] { lines.append(prompt) }
                    }
                }
            }
        }
        return emit(receipt, exit: exit, json: command.json, plain: lines.joined(separator: "\n"))
    }

    static func hig(_ verb: HIGVerb) throws -> CLIOutput {
        let registry = GuidelinesRegistry()
        switch verb {
        case .list(let platform, let limit, let offset, let compact, let json):
            let resolvedOffset = max(0, offset ?? 0)
            let resolvedLimit = min(500, max(1, limit ?? 50))
            var params: [String: Any] = [
                "op": "list",
                "limit": resolvedLimit,
                "offset": resolvedOffset,
                "compact": compact,
            ]
            if let platform, !platform.isEmpty { params["platform"] = platform }
            if let forwarded = try forward(method: "hig.query", params: params) { return forwarded }
            let all = try registry.loadRules(platform: try platform.map { try specPlatform($0) })
            return emitPaginatedHIG(all, offset: resolvedOffset, limit: resolvedLimit, compact: compact, json: json, noun: "rule(s)")
        case .rule(let id, let platform, let json):
            var params: [String: Any] = ["op": "rule", "id": id]
            if let platform, !platform.isEmpty { params["platform"] = platform }
            if let forwarded = try forward(method: "hig.query", params: params) { return forwarded }
            guard let rule = try registry.rule(idOrAlias: id, platform: try platform.map { try specPlatform($0) }) else {
                let receipt = CLIErrorReceipt.make(
                    message: "Unknown guideline '\(id)'.",
                    exitCode: 2,
                    code: "NOT_FOUND",
                    hint: "Run 'faber hig search <query> --json' to discover valid guideline IDs.",
                    retryable: false
                )
                return emit(receipt, exit: 2, json: json, plain: receipt.error.message)
            }
            return emit(rule, exit: 0, json: json, plain: "\(rule.id) \(rule.title)")
        case .crosswalk(let pattern, let json):
            if let forwarded = try forward(method: "hig.query", params: ["op": "crosswalk", "pattern": pattern]) { return forwarded }
            guard let row = try registry.crosswalk(patternID: pattern) else {
                let receipt = CLIErrorReceipt.make(
                    message: "Unknown crosswalk pattern '\(pattern)'.",
                    exitCode: 2,
                    code: "NOT_FOUND",
                    hint: "Run 'faber hig list --json' to inspect available patterns.",
                    retryable: false
                )
                return emit(receipt, exit: 2, json: json, plain: receipt.error.message)
            }
            return emit(row, exit: 0, json: json, plain: "\(row.id) \(row.title)")
        case .search(let query, let platform, let limit, let offset, let compact, let json):
            let resolvedOffset = max(0, offset ?? 0)
            let resolvedLimit = min(500, max(1, limit ?? 50))
            var params: [String: Any] = [
                "op": "search",
                "query": query,
                "limit": resolvedLimit,
                "offset": resolvedOffset,
                "compact": compact,
            ]
            if let platform, !platform.isEmpty { params["platform"] = platform }
            if let forwarded = try forward(method: "hig.query", params: params) { return forwarded }
            let all = try registry.searchRules(query: query, platform: try platform.map { try specPlatform($0) })
            return emitPaginatedHIG(all, offset: resolvedOffset, limit: resolvedLimit, compact: compact, json: json, noun: "match(es)")
        }
    }

    private static func emitPaginatedHIG(
        _ all: [GuidelineRule],
        offset: Int,
        limit: Int,
        compact: Bool,
        json: Bool,
        noun: String
    ) -> CLIOutput {
        let sliced = offset < all.count ? Array(all[offset..<min(all.count, offset + limit)]) : []
        let truncated = offset + sliced.count < all.count
        if compact {
            let compactRules = sliced.map {
                CompactHIGRule(id: $0.id, platform: $0.platform, severity: $0.severity, title: $0.title)
            }
            let receipt = CompactHIGListReceipt(
                ok: true,
                mode: "local",
                total: all.count,
                count: compactRules.count,
                offset: offset,
                limit: limit,
                truncated: truncated,
                compact: true,
                rules: compactRules
            )
            return emit(receipt, exit: 0, json: json, plain: "\(compactRules.count)/\(all.count) \(noun)")
        }
        let receipt = HIGListReceipt(
            ok: true,
            mode: "local",
            total: all.count,
            count: sliced.count,
            offset: offset,
            limit: limit,
            truncated: truncated,
            compact: false,
            rules: sliced
        )
        return emit(receipt, exit: 0, json: json, plain: "\(sliced.count)/\(all.count) \(noun)")
    }

    static func pins(_ verb: PinsVerb) throws -> CLIOutput {
        switch verb {
        case .list(let json):
            if let forwarded = try forward(method: "pins.op", params: ["op": "list"]) { return forwarded }
            let pins = try PinStore.load()
            return emit(PinsReceipt(ok: true, pins: pins), exit: 0, json: json, plain: "\(pins.count) pin(s)")
        case .add(let add, let json):
            if ControlRouter.mode() == "daemon" {
                let targetOrSession = !add.session.isEmpty && add.session != "local" ? add.session : add.target
                let resolved = try resolveDaemonSession(targetOrSession: targetOrSession)
                let obsData = try ControlRouter.callResult(
                    method: "inspect",
                    params: ["session": resolved.session, "epoch": resolved.epoch, "timeoutMs": 5_000]
                )
                guard obsData.exitCode == 0,
                      let obs = try? JSONDecoder().decode(InspectObservation.self, from: obsData.data) else {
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
            var pins = try PinStore.load()
            pins.append(pin)
            try PinStore.save(pins)
            return emit(pin, exit: 0, json: json, plain: pin.pinId)
        case .verify(let id, let state, let json):
            var params: [String: Any] = ["op": "verify", "pinId": id]
            if let state, !state.isEmpty { params["state"] = state }
            if let forwarded = try forward(method: "pins.op", params: params) { return forwarded }
            let verification = try pinVerification(state ?? "needs-a-look")
            let pin = try PinStore.update(id: id) { try replacing($0, verify: verification, status: $0.status, resolvedAt: $0.resolvedAt, resolvedSha: $0.resolvedSha) }
            return emit(pin, exit: 0, json: json, plain: "\(pin.pinId) \(verification.rawValue)")
        case .resolve(let id, let sha, let json):
            var params: [String: Any] = ["op": "resolve", "pinId": id]
            if let sha, !sha.isEmpty { params["sha"] = sha }
            if let forwarded = try forward(method: "pins.op", params: params) { return forwarded }
            let pin = try PinStore.update(id: id) {
                try replacing($0, verify: $0.verifyState, status: .resolved, resolvedAt: isoNow(), resolvedSha: sha)
            }
            return emit(pin, exit: 0, json: json, plain: "resolved \(pin.pinId)")
        case .export(let format, let json):
            guard ["agent-brief", "json", "markdown"].contains(format) else {
                throw CLIError.usage("Unknown pins format '\(format)'. Valid formats: agent-brief, json, markdown.")
            }
            if let forwarded = try forward(method: "pins.op", params: ["op": "export", "format": format]) { return forwarded }
            let pins = try PinStore.load()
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

    static func daemon(_ verb: DaemonVerb) throws -> CLIOutput {
        switch verb {
        case .status(let json):
            if let forwarded = try forward(method: "daemon.health", params: [:]) { return forwarded }
            let path = ControlRouter.socketPath()
            let exists = FileManager.default.fileExists(atPath: path)
            let receipt = DaemonReceipt(ok: exists, socket: path, mode: ControlRouter.mode(), detail: exists ? "control socket is present" : "control socket is absent")
            return emit(receipt, exit: exists ? 0 : 3, json: json, plain: receipt.detail)
        }
    }
}

// MARK: - Parsing

extension CLIParser {
    static func parseDoctor(_ args: [String]) throws -> CLICommand {
        var platform: FaberPlatform?
        var deep = false
        var fix = false
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1 }
            else if arg == "--fix" { fix = true; i += 1 }
            else if arg == "--deep" { deep = true; i += 1 }
            else if let (flag, inline) = splitFlag(arg), flag == "--platform" {
                let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                platform = raw == "all" ? nil : try faberPlatform(raw)
            }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "doctor") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'doctor'.") }
        }
        return .doctor(platform: platform, deep: deep, fix: fix, json: json)
    }

    static func parseTarget(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else {
            throw CLIError.usage("Usage: faber target list|up|down|set|snapshot|restore|suspend|resume|provision|import")
        }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "target") }
        if verb == "provision" { return try parseTargetProvision(Array(args.dropFirst())) }
        if verb == "import" { return try parseTargetImport(Array(args.dropFirst())) }
        var background: Bool?
        var priority: Int?
        var device: String?
        var bundleId: String?
        var id: String?
        var url: String?
        var width: Int?
        var height: Int?
        var platform = "web"
        var theme: String?
        var route: String?
        var posture: String?
        var manifestPath: String?
        var json = false
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "target") }
            guard let (flag, inline) = splitFlag(arg) else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'target'.")
            }
            switch flag {
            case "--device" where verb == "up":
                device = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--bundle-id" where verb == "up":
                let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                guard let value = try? RuntimeInputSanitizer.validateBundleIdentifier(raw) else {
                    throw CLIError.usage("Expected an application identifier for --bundle-id.")
                }
                bundleId = value
            case "--background", "--foreground":
                guard background == nil, inline == nil else { throw CLIError.usage("Choose one activity state.") }
                background = flag == "--background"
                i += 1
            case "--priority":
                if inline == nil, i + 1 < args.count, let signed = Int(args[i + 1]) {
                    priority = signed
                    i += 2
                } else {
                    priority = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                }
            case "--id", "--target": id = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--url": url = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--width": width = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            case "--height": height = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            case "--platform": platform = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--theme": theme = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--route": route = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--posture" where verb == "up" || verb == "set":
                let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                posture = try parsePosture(raw).rawValue
            case "--manifest": manifestPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            default: throw CLIError.usage("Unknown option '\(flag)' for 'target'.")
            }
        }
        if background != nil || priority != nil {
            guard verb == "set", let id, let background, theme == nil, route == nil, posture == nil else {
                throw CLIError.usage("Use target set --id <target> --background|--foreground [--priority <n>].")
            }
            return .target(.activity(id: id, background: background, priority: priority ?? 0, json: json))
        }
        switch verb {
        case "list": return .target(.list(json: json))
        case "up":
            guard let id else { throw CLIError.usage("target up requires --id") }
            var resolvedURL = url
            var resolvedWidth = width
            var resolvedHeight = height
            var resolvedPlatform = platform
            if resolvedURL == nil || resolvedWidth == nil || resolvedHeight == nil,
               let loaded = try? manifest(at: manifestPath),
               let target = loaded.targets[id] {
                if resolvedURL == nil { resolvedURL = target.app }
                if resolvedWidth == nil, target.viewport?.count == 2 { resolvedWidth = target.viewport?[0] }
                if resolvedHeight == nil, target.viewport?.count == 2 { resolvedHeight = target.viewport?[1] }
                resolvedPlatform = target.platform.rawValue
                posture = posture ?? target.posture?.rawValue
            }
            if resolvedPlatform != "web" { _ = try faberPlatform(resolvedPlatform); resolvedURL = resolvedURL ?? "" }
            if resolvedPlatform == "web", bundleId != nil { throw CLIError.usage("--bundle-id requires a native platform.") }
            let defaultSize = posture.flatMap(DevicePosture.init(rawValue:))?.defaultViewport ?? DevicePosture.desktop.defaultViewport
            guard let finalURL = resolvedURL else { throw CLIError.usage("target up requires --id and --url") }
            return .target(.up(
                id: id,
                url: finalURL,
                width: resolvedWidth ?? defaultSize.width,
                height: resolvedHeight ?? defaultSize.height,
                platform: resolvedPlatform,
                manifest: manifestPath,
                device: device,
                posture: posture,
                bundleId: bundleId,
                json: json
            ))
        case "down":
            guard let id else { throw CLIError.usage("target down requires --id") }
            return .target(.down(id: id, json: json))
        case "set":
            guard let id else { throw CLIError.usage("target set requires --id") }
            return .target(.set(id: id, theme: theme, route: route, posture: posture, json: json))
        case "snapshot":
            guard let id else { throw CLIError.usage("target snapshot requires --id") }
            return .target(.snapshot(id: id, json: json))
        case "restore", "suspend", "resume":
            guard let id else { throw CLIError.usage("target \(verb) requires --id") }
            return .target(.lifecycle(op: verb, id: id, json: json))
        default:
            throw CLIError.usage("Unknown target verb '\(verb)'.")
        }
    }

    static func parseTargetProvision(_ args: [String]) throws -> CLICommand {
        guard let platform = args.first, !platform.hasPrefix("-") else {
            throw CLIError.usage("Usage: faber target provision <web|linux|macos|windows|ios|android|harmony> [--name <id>] [--channel stable] [--from-lan <host>] [--dry-run] [--json]")
        }
        var name: String?
        var channel = "stable"
        var fromLan: String?
        var dryRun = false
        var json = false
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--dry-run" { dryRun = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "target") }
            guard let (flag, inline) = splitFlag(arg) else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'target provision'.")
            }
            switch flag {
            case "--name": name = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--channel": channel = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--from-lan": fromLan = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            default: throw CLIError.usage("Unknown option '\(flag)' for 'target provision'.")
            }
        }
        return .target(.provision(platform: platform, name: name, channel: channel, fromLan: fromLan, dryRun: dryRun, json: json))
    }

    static func parseTargetImport(_ args: [String]) throws -> CLICommand {
        guard let platform = args.first, ["windows", "ios", "android", "harmony"].contains(platform) else {
            throw CLIError.usage("Usage: faber target import <windows|ios|android|harmony> <path> [--name <id>] [--sha256 <digest>] [--dry-run] [--json]")
        }
        let path = args.count > 1 && !args[1].hasPrefix("-") ? args[1] : ""
        guard !path.isEmpty || platform == "harmony" else { throw CLIError.usage("Specify the runtime image path.") }
        var name: String?
        var sha256: String?
        var dryRun = false
        var json = false
        var i = path.isEmpty ? 1 : 2
        while i < args.count {
            let arg = args[i]
            if arg == "--dry-run" { dryRun = true; i += 1; continue }
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "target") }
            guard let (flag, inline) = splitFlag(arg) else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'target import'.")
            }
            switch flag {
            case "--sha256" where platform != "windows":
                sha256 = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--name": name = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            default: throw CLIError.usage("Unknown option '\(flag)' for 'target import'.")
            }
        }
        return .target(.importImage(platform: platform, path: path, name: name, sha256: sha256, dryRun: dryRun, json: json))
    }

    static func parseStatus(_ args: [String]) throws -> CLICommand {
        var json = false
        for arg in args {
            if arg == "--json" { json = true }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "status") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'status'.") }
        }
        return .status(json: json)
    }

    static func parseApp(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber app launch|kill|route") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "app") }
        var target: String?
        var manifest: String?
        var route: String?
        var url: String?
        var json = false
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "app") }
            guard let (flag, inline) = splitFlag(arg) else { throw CLIError.usage("Unexpected argument '\(arg)' for 'app'.") }
            switch flag {
            case "--target": target = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--manifest": manifest = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--route": route = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--url": url = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            default: throw CLIError.usage("Unknown option '\(flag)' for 'app'.")
            }
        }
        guard ["launch", "kill", "route"].contains(verb) else {
            throw CLIError.usage("Unsupported app verb '\(verb)'. Valid verbs: launch, kill, route. Use 'faber build' for icon artifacts.")
        }
        return .app(.run(op: verb, target: target, manifest: manifest, route: route, url: url, json: json))
    }

    static func parseInspect(_ args: [String]) throws -> CLICommand {
        var target: String?
        var interactive = false
        var som = false
        var logs = false
        var after: UInt64?
        var depth: UInt?
        var limit = 50
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--interactive" { interactive = true; i += 1; continue }
            if arg == "--som" { som = true; i += 1; continue }
            if arg == "--logs" { logs = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "inspect") }
            guard let (flag, inline) = splitFlag(arg) else { throw CLIError.usage("Unexpected argument '\(arg)' for 'inspect'.") }
            switch flag {
            case "--target": target = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--after": after = try uint64Value(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            case "--depth": depth = try uintValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            case "--limit": limit = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            default: throw CLIError.usage("Unknown option '\(flag)' for 'inspect'.")
            }
        }
        guard let target else { throw CLIError.usage("inspect requires --target") }
        guard (1...200).contains(limit) else { throw CLIError.usage("inspect --limit must be 1...200") }
        return .inspect(InspectCommand(target: target, interactive: interactive, som: som, logs: logs, after: after, depth: depth, limit: limit, json: json))
    }

    static func parseAct(_ args: [String]) throws -> CLICommand {
        var target: String?
        var op: String?
        var ref: String?
        var element: String?
        var norm: String?
        var xy: String?
        var endXY: String?
        var delta: String?
        var text: String?
        var key: String?
        var durationMs: UInt?
        var snapshot: String?
        var epoch: UInt64?
        var actionId: String?
        var expectRoute: String?
        var thenInspect = false
        var timeoutMs: UInt = 5_000
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--then-inspect" { thenInspect = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "act") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--target": target = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--ref": ref = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--element": element = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--norm": norm = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--xy": xy = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--end": endXY = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--delta": delta = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--text": text = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--key": key = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--duration-ms": durationMs = try uintValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                case "--snapshot": snapshot = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--epoch": epoch = try uint64Value(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                case "--action-id": actionId = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--expect-route": expectRoute = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--timeout-ms": timeoutMs = try uintValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                default: throw CLIError.usage("Unknown option '\(flag)' for 'act'.")
                }
            } else if op == nil {
                op = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'act'.")
            }
        }
        guard let target, let op else { throw CLIError.usage("act requires --target and an operation") }
        guard timeoutMs > 0 else { throw CLIError.usage("act --timeout-ms must be positive") }
        return .act(ActCommand(target: target, op: op, ref: ref, element: element, norm: norm, xy: xy, endXY: endXY, delta: delta, text: text, key: key, durationMs: durationMs, snapshot: snapshot, epoch: epoch, actionId: actionId, expectRoute: expectRoute, thenInspect: thenInspect, timeoutMs: timeoutMs, json: json))
    }

    static func parseMatrix(_ args: [String]) throws -> CLICommand {
        var manifest: String?
        var scenarios: [String] = []
        var targets: [String] = []
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "matrix") }
            guard let (flag, inline) = splitFlag(arg) else { throw CLIError.usage("Unexpected argument '\(arg)' for 'matrix'.") }
            switch flag {
            case "--manifest": manifest = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--scenarios":
                scenarios = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "--targets":
                targets = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            default: throw CLIError.usage("Unknown option '\(flag)' for 'matrix'.")
            }
        }
        return .matrix(MatrixCommand(manifest: manifest, scenarios: scenarios, targets: targets, json: json))
    }

    static func parseHIGAudit(_ args: [String]) throws -> CLICommand {
        var targetPath: String?
        var targetId: String?
        var manifestPath: String?
        var geometryJSON: String?
        var bundlePath: String?
        var imagePath: String?
        var includeInferred = false
        var platform = "web"
        var staticAudit = false
        var liveAudit = false
        var rubric = false
        var strict = false
        var changedOnly = false
        var baseline: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--static" { staticAudit = true; i += 1; continue }
            if arg == "--live" { liveAudit = true; i += 1; continue }
            if arg == "--include-inferred" { includeInferred = true; i += 1; continue }
            if arg == "--rubric" { rubric = true; i += 1; continue }
            if arg == "--strict" { strict = true; i += 1; continue }
            if arg == "--changed-only" { changedOnly = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "audit") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform": platform = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--baseline": baseline = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--path": targetPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--manifest": manifestPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--bundle": bundlePath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--image": imagePath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--geometry-json", "--inspect-json": geometryJSON = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--target":
                    let val = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    if targetPath == nil && FileManager.default.fileExists(atPath: val) {
                        targetPath = val
                    } else {
                        targetId = val
                    }
                default: throw CLIError.usage("Unknown option '\(flag)' for orthogonal 'audit'.")
                }
            } else if targetPath == nil {
                targetPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for orthogonal 'audit'.")
            }
        }
        platform = platform == "harmonyos" ? "harmony" : platform
        _ = try faberPlatform(platform)
        if bundlePath != nil && (geometryJSON != nil || imagePath != nil) {
            throw CLIError.usage("Use either --bundle or a single observation with --inspect-json and --image.")
        }
        if !staticAudit && !liveAudit && !rubric {
            liveAudit = geometryJSON != nil || bundlePath != nil
            staticAudit = !liveAudit
        }
        return .higAudit(HIGAuditCommand(
            targetPath: targetPath,
            targetId: targetId,
            manifestPath: manifestPath,
            geometryJSON: geometryJSON,
            bundlePath: bundlePath,
            imagePath: imagePath,
            includeInferred: includeInferred,
            platform: platform,
            staticAudit: staticAudit,
            liveAudit: liveAudit,
            rubric: rubric,
            strict: strict,
            changedOnly: changedOnly,
            baseline: baseline,
            json: json
        ))
    }

    static func parseHIG(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber hig list|rule|crosswalk|search|brief|learn|promote") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "hig") }
        var platform: String?
        var limit: Int?
        var offset: Int?
        var compact = true
        var json = false
        var positional: [String] = []
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--compact" { compact = true; i += 1; continue }
            if arg == "--full" { compact = false; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "hig") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform": platform = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--limit":
                    let val = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    guard (1...500).contains(val) else { throw CLIError.usage("Option '--limit' must be in 1...500.") }
                    limit = val
                case "--offset":
                    let val = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    guard val >= 0 else { throw CLIError.usage("Option '--offset' must be >= 0.") }
                    offset = val
                default: throw CLIError.usage("Unknown option '\(flag)' for 'hig'.")
                }
            } else {
                positional.append(arg)
                i += 1
            }
        }
        if platform == "harmonyos" { platform = "harmony" }
        if let platform { _ = try faberPlatform(platform) }
        switch verb {
        case "list": return .hig(.list(platform: platform, limit: limit, offset: offset, compact: compact, json: json))
        case "rule":
            guard let id = positional.first else { throw CLIError.usage("hig rule requires an id") }
            return .hig(.rule(id: id, platform: platform, json: json))
        case "crosswalk":
            guard let pattern = positional.first else { throw CLIError.usage("hig crosswalk requires a pattern id") }
            return .hig(.crosswalk(pattern: pattern, json: json))
        case "search":
            guard let query = positional.first else { throw CLIError.usage("hig search requires a query") }
            return .hig(.search(query: query, platform: platform, limit: limit, offset: offset, compact: compact, json: json))
        default: throw CLIError.usage("Unknown hig verb '\(verb)'.")
        }
    }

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

    static func parseDaemon(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber daemon status [--json]") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "daemon") }
        var json = false
        for arg in args.dropFirst() {
            if arg == "--json" { json = true }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "daemon") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'daemon'.") }
        }
        switch verb {
        case "status": return .daemon(.status(json: json))
        case "start", "stop":
            throw CLIError.usage("faber daemon \(verb) is not supported. Manage faberd via launchctl (com.lixiaolai.faber.daemon) or run 'faber daemon status'.")
        default: throw CLIError.usage("Unknown daemon verb '\(verb)'. Valid verb: status.")
        }
    }

    private static func intValue(_ flag: String, _ raw: String) throws -> Int {
        guard let value = Int(raw) else { throw CLIError.usage("Option '\(flag)' expects an integer.") }
        return value
    }

    private static func uintValue(_ flag: String, _ raw: String) throws -> UInt {
        guard let value = UInt(raw) else { throw CLIError.usage("Option '\(flag)' expects an unsigned integer.") }
        return value
    }

    private static func uint64Value(_ flag: String, _ raw: String) throws -> UInt64 {
        guard let value = UInt64(raw) else { throw CLIError.usage("Option '\(flag)' expects an unsigned integer.") }
        return value
    }

    private static func doubleValue(_ flag: String, _ raw: String) throws -> Double {
        guard let value = Double(raw), value.isFinite else { throw CLIError.usage("Option '\(flag)' expects a number.") }
        return value
    }
}

// MARK: - Support

private enum SyncBridge {
    static func wait<T: Sendable>(_ work: @Sendable @escaping () async throws -> T) throws -> T {
        let box = LockedResult<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.set(.success(try await work())) }
            catch { box.set(.failure(error)) }
            semaphore.signal()
        }
        semaphore.wait()
        return try box.get()
    }
}

private final class LockedResult<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?
    func set(_ result: Result<T, Error>) {
        lock.lock()
        value = result
        lock.unlock()
    }
    func get() throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard let value else { throw CLIError.runtime("control plane returned no result") }
        return try value.get()
    }
}

private struct DaemonSessionInfo: Decodable {
    let session: String
    let targetId: String
    let platform: String
    let epoch: UInt64
    let snapshot: String?
}

private func listDaemonSessions() throws -> [DaemonSessionInfo] {
    struct ListEnvelope: Decodable { let sessions: [DaemonSessionInfo] }
    let res = try ControlRouter.callResult(method: "session.list", params: [:])
    guard res.exitCode == 0, let decoded = try? JSONDecoder().decode(ListEnvelope.self, from: res.data) else {
        return []
    }
    return decoded.sessions
}

private func resolveDaemonSession(targetOrSession: String) throws -> DaemonSessionInfo {
    let sessions = try listDaemonSessions()
    if let exact = sessions.last(where: { $0.session == targetOrSession }) {
        return exact
    }
    let matches = sessions.filter { $0.targetId == targetOrSession }
    if matches.count > 1 { throw CLIError.usage("Multiple sessions match this target. Pass the session id.") }
    if let byTarget = matches.first { return byTarget }
    throw CLIError.infra("No active daemon session found for target '\(targetOrSession)'.")
}

private func resolvedManifestPathIfPresent(explicit: String?) -> String? {
    if let explicit, !explicit.isEmpty {
        return URL(fileURLWithPath: explicit).standardizedFileURL.path
    }
    let cwdManifest = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(FaberManifest.defaultRelativePath)
    if FileManager.default.fileExists(atPath: cwdManifest.path) {
        return cwdManifest.path
    }
    return nil
}

private func forward(method: String, params: [String: Any], timeoutMs: Int = 30_000) throws -> CLIOutput? {
    guard ControlRouter.mode() == "daemon" else { return nil }
    let (data, exit) = try ControlRouter.callResult(method: method, params: params, timeoutMs: timeoutMs)
    let text = String(decoding: data, as: UTF8.self)
    let line = text.hasSuffix("\n") ? text : text + "\n"
    return CLIOutput(stdout: line, stderr: "", exitCode: exit)
}

private func emit<T: Encodable>(_ value: T, exit: Int32, json: Bool, plain: String) -> CLIOutput {
    if json {
        let text = (try? CLIRunner.encodeJSON(value)) ?? "{}"
        return CLIOutput(stdout: text + "\n", stderr: "", exitCode: exit)
    }
    return CLIOutput(stdout: plain + "\n", stderr: "", exitCode: exit)
}

private func slotReceipt(_ slot: WebTargetSlot, ok: Bool) -> TargetRowReceipt {
    TargetRowReceipt(ok: ok, id: slot.targetId, session: slot.session, url: slot.url, width: slot.width, height: slot.height, epoch: slot.latestEpoch, snapshot: slot.latestSnapshot, theme: slot.theme)
}

private func faberPlatform(_ raw: String) throws -> FaberPlatform {
    guard let platform = FaberPlatform(rawValue: raw) else {
        throw CLIError.usage("Unknown platform '\(raw)'.")
    }
    return platform
}

private func specPlatform(_ raw: String) throws -> PlatformID {
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normalized == "harmony" { return .harmonyos }
    guard let parsed = PlatformID(rawValue: normalized) else {
        let valid = PlatformID.allCases.map(\.rawValue).joined(separator: ", ")
        throw CLIError.usage("Unknown platform '\(raw)'. Valid platforms: \(valid).")
    }
    return parsed
}

private func manifest(at path: String?) throws -> FaberManifest {
    if let path, !path.isEmpty {
        return try FaberManifest.load(from: URL(fileURLWithPath: path))
    }
    return try FaberManifest.load(fromRepo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
}

private func resolveAppURL(manifestPath: String?, target: String, explicit: String?) throws -> String {
    if let explicit, !explicit.isEmpty { return explicit }
    let loaded = try manifest(at: manifestPath)
    guard let app = loaded.targets[target]?.app, !app.isEmpty else {
        throw CLIError.usage("app command needs --url or a manifest target app")
    }
    return app
}

private func viewport(manifestPath: String?, target: String) throws -> (Int, Int)? {
    guard manifestPath != nil || FileManager.default.fileExists(atPath: FileManager.default.currentDirectoryPath + "/faber.yaml") else {
        return nil
    }
    let loaded = try? manifest(at: manifestPath)
    guard let size = loaded?.targets[target]?.viewport, size.count == 2 else { return nil }
    return (size[0], size[1])
}

private func describedCommands(_ manifest: FaberManifest, op: String, target: String?) -> [String] {
    guard let target, let item = manifest.targets[target] else { return [] }
    switch op {
    case "build": return item.build?.argv ?? []
    case "install": return item.install?.argv ?? []
    case "seed": return manifest.fixtures.values.compactMap { $0[target]?.seed?.argv }.first ?? []
    default: return []
    }
}

private func makeAction(_ command: ActCommand) throws -> ActRequest.Action {
    guard let op = ActRequest.Action.Operation(rawValue: command.op) else {
        throw CLIError.usage("Unknown act operation '\(command.op)'.")
    }
    return try ActRequest.Action(
        op: op,
        ref: command.ref,
        target: command.element,
        norm: try pair(command.norm, name: "--norm"),
        xy: try pair(command.xy, name: "--xy"),
        endXY: try pair(command.endXY, name: "--end"),
        delta: try pair(command.delta, name: "--delta"),
        text: command.text,
        key: command.key,
        durationMs: command.durationMs
    )
}

private func pair(_ raw: String?, name: String) throws -> [Double]? {
    guard let raw else { return nil }
    let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else {
        throw CLIError.usage("\(name) expects x,y")
    }
    return [x, y]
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
    try PinRecord(
        pinId: pin.pinId, projectId: pin.projectId, session: pin.session, targetId: pin.targetId,
        platform: pin.platform, deviceClass: pin.deviceClass, screenId: pin.screenId, scenario: pin.scenario,
        nx: pin.nx, ny: pin.ny, node: pin.node, measuredRuleIds: pin.measuredRuleIds, note: pin.note,
        nodeCrop: pin.nodeCrop, contextCrop: pin.contextCrop, reproduce: pin.reproduce,
        beforeSha256: pin.beforeSha256, afterSha256: pin.afterSha256, verifyState: verify,
        status: status, createdAt: pin.createdAt, resolvedAt: resolvedAt, resolvedSha: resolvedSha
    )
}

private func pinVerification(_ raw: String) throws -> PinRecord.Verification {
    switch raw {
    case "still-failing", "stillFailing": return .stillFailing
    case "cleared": return .cleared
    case "needs-a-look", "needsALook": return .needsALook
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

private func isoNow() -> String {
    ISO8601DateFormatter().string(from: Date())
}

private enum PinStore {
    static func fileURL() -> URL {
        if let raw = ProcessInfo.processInfo.environment["FABER_PINS_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faber/pins.json")
    }

    static func load() throws -> [PinRecord] {
        let url = fileURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([PinRecord].self, from: Data(contentsOf: url))
    }

    static func save(_ pins: [PinRecord]) throws {
        let url = fileURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try CLIRunner.encodeJSONData(pins).write(to: url)
    }

    static func update(id: String, _ body: (PinRecord) throws -> PinRecord) throws -> PinRecord {
        var pins = try load()
        guard let index = pins.firstIndex(where: { $0.pinId == id }) else {
            throw CLIError.usage("unknown pin \(id)")
        }
        let updated = try body(pins[index])
        pins[index] = updated
        try save(pins)
        return updated
    }
}

private struct TargetListReceipt: Codable {
    var ok: Bool
    var mode: String
    var transport: String
    var browserLaunches: Int
    var sessions: [TargetRow]
    var targets: [TargetRow]
}

private struct TargetRow: Codable {
    var id: String
    var session: String
    var url: String
    var width: Int
    var height: Int
    var epoch: UInt64?
    var snapshot: String?
    var theme: String
}

private struct TargetRowReceipt: Codable {
    var ok: Bool
    var id: String
    var session: String
    var url: String
    var width: Int
    var height: Int
    var epoch: UInt64?
    var snapshot: String?
    var theme: String
}

private struct SnapshotReceipt: Codable {
    var ok: Bool
    var target: String
    var snapshot: String
    var epoch: UInt64
    var image: String
    var settle: String
    var routeObserved: String?
}

private struct InfraReceipt: Codable {
    var ok: Bool
    var error: String
    var exitCode: Int
}

private struct AppCommandReceipt: Codable {
    var ok: Bool
    var op: String
    var executed: Bool
    var commands: [String]
    var exitCode: Int
    var detail: String
}

private struct MatrixReceipt: Codable {
    var ok: Bool
    var cells: [MatrixCellReceipt]
    var count: Int
}

private struct CompactHIGRule: Codable {
    var id: String
    var platform: String
    var severity: String
    var title: String
}

private struct CompactHIGListReceipt: Codable {
    var ok: Bool
    var mode: String
    var total: Int
    var count: Int
    var offset: Int
    var limit: Int
    var truncated: Bool
    var compact: Bool
    var rules: [CompactHIGRule]
}

private struct HIGListReceipt: Codable {
    var ok: Bool
    var mode: String
    var total: Int
    var count: Int
    var offset: Int
    var limit: Int
    var truncated: Bool
    var compact: Bool
    var rules: [GuidelineRule]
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

private struct DaemonReceipt: Codable {
    var ok: Bool
    var socket: String
    var mode: String
    var detail: String
}
