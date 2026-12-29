import FaberDaemonCore
import FaberConformance
import FaberProtocol
import FaberRust
import FaberRuntime
import FaberSpecRegistry
import Foundation

enum TargetVerb: Equatable, Sendable {
    case overlay(ConsoleOperation, ConsoleOverlayRequest)
    case input(PreviewInputRequest)
    case smoke(id: String, manifest: String)
    case smokeMatrix(parity: Bool, faultMatrix: Bool, behavioralParity: Bool = false, observationsPath: String? = nil)
    case list(json: Bool)
    case up(id: String, url: String, width: Int, height: Int, platform: String, manifest: String? = nil,
            device: String? = nil, posture: String? = nil, bundleId: String? = nil, json: Bool)
    case down(id: String, json: Bool)
    case set(id: String, theme: String?, route: String? = nil, posture: String? = nil, viewport: [Int]? = nil, manifest: String? = nil, json: Bool)
    case snapshot(id: String, json: Bool)
    case lifecycle(op: String, id: String, json: Bool)
    case activity(id: String, background: Bool, priority: Int, json: Bool)
    case provision(platform: String, name: String?, channel: String, fromLan: String?, dryRun: Bool, json: Bool)
    case importImage(platform: String, path: String, name: String?, sha256: String? = nil, dryRun: Bool = false, json: Bool)
}

extension OrthogonalCommands {
    static func target(_ verb: TargetVerb) throws -> CLIOutput {
        switch verb {
        case .overlay(let op, let request):
            return try ConsoleCommand.dispatch(op, request) { method, params in
                try FaberDaemonClient.forEnvironment().call(method, params: params, autoLaunch: op == .history || op == .replay)
            }
        case .input(let request):
            return try PreviewInputCommand.dispatch(request) { method, params in
                try FaberDaemonClient.forEnvironment().call(method, params: params, autoLaunch: false)
            }
        case .smoke(let id, let path):
            return try WorkbenchSmoke.live.output(id: id, path: path)
        case .smokeMatrix(let parity, let faultMatrix, let behavioralParity, let observationsPath):
            return try SmokeFaultMatrix.output(parity: parity, faultMatrix: faultMatrix, behavioralParity: behavioralParity, observationsPath: observationsPath)
        case .list(let json):
            if FaberDaemonClient.controlMode() == "daemon" {
                let result = try daemonCallResult(method: "session.list", params: [:])
                let (data, exit) = (result.data, result.exitCode)
                if exit != 0 {
                    let text = String(decoding: data, as: UTF8.self)
                    return CLIOutput(stdout: text.hasSuffix("\n") ? text : text + "\n", stderr: "", exitCode: exit)
                }
                let sessions = try decodeSessionInventory(data).raw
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
                transport: WebControlPlane.webTransportMode(),
                browserLaunches: launches,
                sessions: rows,
                targets: rows
            )
            return emit(receipt, exit: 0, json: json, plain: "\(receipt.targets.count) target(s), launches=\(launches)")
        case .up(let id, let url, let width, let height, let platform, let manifestPath, let device, let posture, let bundleId, let json):
            // Provisioning records and the LaunchAgent share the standard
            // store. A custom socket must never start an unrelated daemon.
            let env = ProcessInfo.processInfo.environment
            let isBareMetalLinux = platform == "linux" &&
                MachinesRegistry.loadOrDefault().document.resolvedLinuxRemoteKind() == .bareMetalSSH
            if (TargetProvisioner.mobilePlatforms.contains(platform) ||
                isBareMetalLinux ||
                (platform == "linux" && LinuxDesktop.allCases.contains { $0.defaultDevice == device })),
               env["FABER_CONTROL_MODE"] != "local", env["FABER_VM_ROOT"] == nil,
               DaemonPaths.controlSocketPath() == DaemonPaths.standard.controlURL.path,
               platform == "linux" || FileManager.default.fileExists(atPath: MobileTargetInstallation.defaultRoot
                .appending(path: "\(platform)/installation.json").path) {
                do { try FaberDaemonClient().ensureDaemonRunning() }
                catch { throw CLIError.infra("Cannot reach faberd. Install the matching direct build and retry.") }
            }
            if FaberDaemonClient.controlMode() == "daemon" {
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
                if let forwarded = try forward(method: "session.start", params: params, timeoutMs: platform == "linux" ? 1_860_000 : 180_000) { return forwarded }
            }
            let parsed = try faberPlatform(platform)
            guard parsed == .web else { throw CLIError.infra("Native targets require FABER_CONTROL_MODE=daemon.") }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.up(targetId: id, url: url, width: width, height: height, platform: parsed) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "up \(id) epoch \(slot.latestEpoch ?? 0)")
        case .down(let id, let json):
            if FaberDaemonClient.controlMode() == "daemon" {
                let resolved = try resolveDaemonSession(targetOrSession: id)
                if let forwarded = try forward(method: "session.stop", params: ["session": resolved.session]) { return forwarded }
            }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.down(targetId: id) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "down \(id)")
        case .set(let id, let theme, let route, let posture, let viewport, let manifestPath, let json):
            let daemon = FaberDaemonClient.controlMode() == "daemon"
            let blank = [theme, route, posture].compactMap { $0 }.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            switch faber_cmd_target_edit_v1(
                daemon, theme != nil, route != nil || posture != nil || viewport != nil, blank
            ) {
            case 0: break
            case 2: throw CLIError.usage("Changing route, posture or viewport requires daemon mode.")
            default: throw CLIError.usage("Supply a nonempty theme, route, posture or viewport.")
            }
            if daemon {
                let resolved = try resolveDaemonSession(targetOrSession: id)
                var params: [String: Any] = ["session": resolved.session]
                if let viewport { params["viewport"] = viewport }
                if let theme, !theme.isEmpty { params["theme"] = theme }
                if let route, !route.isEmpty { params["routeId"] = route }
                if let posture, !posture.isEmpty { params["posture"] = posture }
                if let explicit = manifestPath?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                    params["manifestPath"] = URL(fileURLWithPath: explicit).standardizedFileURL.path
                }
                guard let forwarded = try forward(method: "target.set", params: params, timeoutMs: 90_000) else {
                    throw CLIError.infra("The daemon cannot apply this change.")
                }
                return forwarded
            }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.set(targetId: id, theme: theme) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "set \(id) theme=\(slot.theme)")
        case .snapshot(let id, let json):
            if FaberDaemonClient.controlMode() == "daemon" {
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
            guard FaberDaemonClient.controlMode() == "daemon" else {
                throw CLIError.infra("VM checkpoints require FABER_CONTROL_MODE=daemon and a managed VM session.")
            }
            let session = try resolveDaemonSession(targetOrSession: id)
            let result = try daemonCallResult(method: "target.\(op)", params: ["session": session.session], timeoutMs: 180_000)
            return CLIOutput(stdout: String(decoding: result.data, as: UTF8.self) + "\n", stderr: "", exitCode: result.exitCode)
        case .activity(let id, let background, let priority, _):
            guard FaberDaemonClient.controlMode() == "daemon" else {
                throw CLIError.infra("Guest activity requires FABER_CONTROL_MODE=daemon.")
            }
            let session = try resolveDaemonSession(targetOrSession: id)
            let result = try daemonCallResult(method: "target.activity",
                params: ["session": session.session, "background": background, "priority": priority])
            return CLIOutput(stdout: String(decoding: result.data, as: UTF8.self) + "\n", stderr: "", exitCode: result.exitCode)
        case .provision(let platform, let name, let channel, let fromLan, let dryRun, let json):
            if FaberDaemonClient.controlMode() == "daemon" {
                var params: [String: Any] = [
                    "platform": platform,
                    "channel": channel,
                    "dryRun": dryRun,
                ]
                if let name { params["name"] = name }
                if let fromLan { params["fromLan"] = fromLan }
                let rpcTimeoutMs = platform.lowercased() == "linux" ? 1_860_000 : 600_000
                let result = try daemonCallResult(method: "target.provision", params: params, timeoutMs: rpcTimeoutMs)
                if !json, let receipt = try? JSONDecoder().decode(TargetProvisionReceipt.self, from: result.data) {
                    return CLIOutput(stdout: provisionPlain(receipt) + "\n", stderr: "", exitCode: Int32(receipt.exitCode))
                }
                let text = String(decoding: result.data, as: UTF8.self)
                let line = text.hasSuffix("\n") ? text : text + "\n"
                return CLIOutput(stdout: line, stderr: "", exitCode: result.exitCode)
            }
            let receipt = try provisioner(platform, execute: !dryRun).provision(
                platform: platform, name: name, channel: channel, fromLan: fromLan, execute: !dryRun
            )
            return emit(receipt, exit: Int32(receipt.exitCode), json: json, plain: provisionPlain(receipt))
        case .importImage(let platform, let path, let name, let sha256, let dryRun, let json):
            var selected = try provisioner(platform, execute: false)
            selected.mobile.expectedSHA256 = sha256
            let receipt = selected.importImage(platform: platform, path: path, name: name, execute: !dryRun)
            return emit(receipt, exit: Int32(receipt.exitCode), json: json, plain: provisionPlain(receipt))
        }
    }

    private static func provisioner(_ platform: String, execute: Bool) throws -> TargetProvisioner {
        let mobile = TargetProvisioner.mobilePlatforms.contains(platform.lowercased())
        let paths = ProcessInfo.processInfo.environment["FABER_HOME"].flatMap {
            $0.isEmpty ? nil : DaemonPaths(rootURL: URL(fileURLWithPath: $0))
        } ?? .standard
        let coordinator: (any VMReservationCoordinator)? = (execute && platform.lowercased() == "linux")
            ? try GuestScheduler.sharedPersistentScheduler(paths: paths, volumeURL: LocalVMManager.defaultVMRootDirectory)
            : nil
        var result = TargetProvisioner(
            vmRoot: mobile ? MobileTargetInstallation.defaultRoot : nil,
            governor: .shared,
            reservationCoordinator: coordinator
        )
        result.mobile.verify = { candidate in
            guard let platform = FaberPlatform(rawValue: candidate.platform.rawValue) else {
                return (5, nil, "Unsupported mobile platform.")
            }
            let report = try RuntimeDoctor(paths: paths, mobileCandidate: candidate)
                .run(platform: platform, deep: true)
            return (Int(report.exitCode), report.platforms.first?.fingerprint, report.remediation.first)
        }
        result.mobile.progress = { message in FileHandle.standardError.write(Data((message + "\n").utf8)) }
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
}

extension CLIParser {
    static func parseSmoke(_ args: [String]) throws -> CLICommand {
        try parseTarget(["smoke"] + args)
    }

    static func parseTarget(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else {
            throw CLIError.usage("Usage: faber target list|smoke|input|console.input|overlay.activate|overlay.status|overlay.dismiss|annotation.create|annotation.list|annotation.replay|up|down|set|snapshot|restore|suspend|resume|provision|import")
        }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "target") }
        if let op = ConsoleOperation(rawValue: verb) { return try ConsoleCommand.parse(op, Array(args.dropFirst())) }
        if verb == "input" || verb == "console.input" { return try PreviewInputCommand.parse(Array(args.dropFirst())) }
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
        var parity = false
        var faultMatrix = false
        var behavioralParity = false
        var observationsPath: String?
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--parity" && verb == "smoke" { parity = true; i += 1; continue }
            if arg == "--fault-matrix" && verb == "smoke" { faultMatrix = true; i += 1; continue }
            if arg == "--behavioral-parity" && verb == "smoke" { behavioralParity = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "target") }
            guard let (flag, inline) = splitFlag(arg) else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'target'.")
            }
            switch flag {
            case "--observations" where verb == "smoke":
                observationsPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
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
            case "--url" where verb != "set": url = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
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
            guard verb == "set", let id, let background,
                  faber_mcp_set_v1(width != nil, height != nil, true, theme != nil || route != nil || posture != nil) == 2 else {
                throw CLIError.usage("Use target set --id <target> --background|--foreground [--priority <n>].")
            }
            return .target(.activity(id: id, background: background, priority: priority ?? 0, json: json))
        }
        switch verb {
        case "smoke":
            if parity || faultMatrix || behavioralParity {
                guard id == nil, manifestPath == nil, url == nil, width == nil, height == nil, theme == nil, route == nil else {
                    throw CLIError.usage("Usage: faber smoke [--parity] [--fault-matrix] [--behavioral-parity] [--observations <file.json>] --json")
                }
                return .target(.smokeMatrix(parity: parity, faultMatrix: faultMatrix, behavioralParity: behavioralParity, observationsPath: observationsPath))
            }
            guard let id, let manifestPath, url == nil, width == nil, height == nil, theme == nil, route == nil else {
                throw CLIError.usage("Usage: faber target smoke --id <target> --manifest <faber.yaml> --json")
            }
            return .target(.smoke(id: id, manifest: manifestPath))
        case "list": return .target(.list(json: json))
        case "up":
            guard let id else { throw CLIError.usage("target up requires --id") }
            var resolvedURL = url
            var resolvedWidth = width
            var resolvedHeight = height
            var resolvedPlatform = platform
            let loaded = manifestPath != nil ? try manifest(at: manifestPath) : try? manifest(at: nil)
            let declared = loaded?.targets[id]
            let linuxMachinesDoc = declared?.platform == .linux ? MachinesRegistry.loadOrDefault().document : nil
            let isBareMetalSSHLinux = linuxMachinesDoc?.resolvedLinuxRemoteKind() == .bareMetalSSH
            let desktop = isBareMetalSSHLinux ? nil : declared?.desktop
            let plan = faber_cli_target_v1(desktop != nil,
                device == nil || device == desktop?.defaultDevice || device == desktop.map { "faber-linux-" + $0.rawValue },
                bundleId != nil, url != nil, posture == nil || posture == "desktop",
                resolvedURL == nil || resolvedWidth == nil || resolvedHeight == nil)
            if let target = declared, (plan != 3 || isBareMetalSSHLinux) {
                if let desktop {
                    guard plan == 2 else {
                        throw CLIError.usage("Use the manifest's desktop recipe and VM \(desktop.defaultDevice).")
                    }
                    device = desktop.defaultDevice
                    resolvedWidth = resolvedWidth ?? target.viewport?.first ?? 1120
                    resolvedHeight = resolvedHeight ?? target.viewport?.last ?? 740
                } else if isBareMetalSSHLinux, let remoteHost = linuxMachinesDoc?.resolvedSSHHost(for: .linux) {
                    let trimmedDevice = device?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isDefaultDesktopDevice = trimmedDevice.map {
                        LocalVMManager.isManagedLinuxDesktop(.linux, name: $0) ||
                        $0 == target.desktop?.defaultDevice ||
                        $0 == target.desktop.map { "faber-linux-" + $0.rawValue }
                    } ?? false
                    if trimmedDevice?.isEmpty != false || isDefaultDesktopDevice {
                        device = remoteHost
                    }
                }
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
            guard faber_mcp_set_v1(width != nil, height != nil, false, false) == 1 else { throw CLIError.usage("Supply both --width and --height.") }
            let viewport = [width, height].compactMap { $0 }
            return .target(.set(id: id, theme: theme, route: route, posture: posture,
                                viewport: viewport.isEmpty ? nil : viewport, manifest: manifestPath, json: json))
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
}

func resolveAppURL(manifestPath: String?, target: String, explicit: String?) throws -> String {
    if let explicit, !explicit.isEmpty { return explicit }
    let loaded = try manifest(at: manifestPath)
    guard let app = loaded.targets[target]?.app, !app.isEmpty else {
        throw CLIError.usage("app command needs --url or a manifest target app")
    }
    return app
}

func viewport(manifestPath: String?, target: String) throws -> (Int, Int)? {
    guard manifestPath != nil || FileManager.default.fileExists(atPath: FileManager.default.currentDirectoryPath + "/faber.yaml") else {
        return nil
    }
    let loaded = try? manifest(at: manifestPath)
    guard let size = loaded?.targets[target]?.viewport, size.count == 2 else { return nil }
    return (size[0], size[1])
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
