import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation

enum MachinesVerb: Equatable, Sendable {
    case list(json: Bool)
    case discoverDevices(json: Bool)
    case use(
        platform: FaberPlatform,
        mode: MachineConnectionMode,
        host: String?,
        vmName: String?,
        machineId: String?,
        device: String?,
        deviceTransport: DeviceTransport?,
        linuxRemoteKind: LinuxRemoteKind?,
        webRemoteKind: WebRemoteKind?,
        json: Bool
    )
    case add(
        id: String,
        name: String?,
        kind: MachineKind,
        platforms: [FaberPlatform],
        host: String?,
        vmName: String?,
        deviceSerial: String?,
        deviceTransport: DeviceTransport?,
        linuxRemoteKind: LinuxRemoteKind?,
        webRemoteKind: WebRemoteKind?,
        imageRef: String?,
        virtioDriversPath: String?,
        vncPort: Int?,
        vncKeychainRef: String?,
        notes: String?,
        setActive: Bool,
        json: Bool
    )
    case remove(id: String, json: Bool)
    case test(target: String, json: Bool)
    case provision(
        platform: FaberPlatform,
        name: String?,
        imageRef: String?,
        virtioDriversPath: String?,
        goldenHost: String?,
        goldenPath: String?,
        goldenSHA256: String?,
        cpuCores: Int?,
        memoryGB: Int?,
        diskGB: Int?,
        autoPullFromLAN: Bool?,
        dryRun: Bool,
        execute: Bool,
        json: Bool
    )
    case path(json: Bool)
}

extension OrthogonalCommands {
    static func machines(_ verb: MachinesVerb) throws -> CLIOutput {
        let configURL = MachinesRegistry.defaultConfigURL

        switch verb {
        case .path(let json):
            let report = MachinesPathReport(
                configPath: configURL.path,
                exists: FileManager.default.fileExists(atPath: configURL.path)
            )
            return emit(report, exit: 0, json: json, plain: report.configPath)

        case .list(let json):
            let registry: MachinesRegistry
            do {
                registry = try MachinesRegistry.load(from: configURL)
            } catch {
                throw CLIError.infra("Cannot load machines config: \(error.localizedDescription)")
            }
            let report = registry.listReport()
            return emit(report, exit: 0, json: json, plain: formatMachinesListPlain(report))

        case .discoverDevices(let json):
            let report = MachinesRegistry.discoverPhysicalDevices()
            let plain: String = {
                if report.devices.isEmpty {
                    let noteText = report.notes.isEmpty ? "" : " (\(report.notes.joined(separator: "; ")))"
                    return "No physical iOS, Android, or HarmonyOS devices detected\(noteText)."
                }
                return report.devices.map {
                    "  - [\($0.platform.rawValue)] \($0.name) serial=\($0.serial) transport=\($0.transport.rawValue) state=\($0.state)"
                }.joined(separator: "\n")
            }()
            return emit(report, exit: 0, json: json, plain: plain)

        case .use(let platform, let mode, let host, let vmName, let machineId, let device, let deviceTransport, let linuxRemoteKind, let webRemoteKind, let json):
            let updated: MachinesRegistry
            do {
                updated = try MachinesRegistry.usePlatformMode(
                    platform: platform,
                    mode: mode,
                    host: host,
                    vmName: vmName,
                    machineId: machineId,
                    device: device,
                    deviceTransport: deviceTransport,
                    linuxRemoteKind: linuxRemoteKind,
                    webRemoteKind: webRemoteKind,
                    at: configURL
                )
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let report = updated.listReport()
            let cfg = updated.document.platformConfig(for: platform)
            let machineText = cfg.selectedMachineId.map { " (machine=\($0))" } ?? ""
            return emit(
                report,
                exit: 0,
                json: json,
                plain: "Updated \(platform.rawValue) -> \(cfg.activeMode.rawValue)\(machineText) in \(report.configPath)"
            )

        case .add(let id, let name, let kind, let platforms, let host, let vmName, let deviceSerial, let deviceTransport, let linuxRemoteKind, let webRemoteKind, let imageRef, let virtioDriversPath, let vncPort, let vncKeychainRef, let notes, let setActive, let json):
            let entry = MachineEntry(
                id: id,
                name: name ?? id,
                kind: kind,
                platforms: platforms,
                host: host,
                transport: kind == .lanSSH ? "ssh" : deviceTransport?.rawValue,
                vmName: vmName,
                deviceSerial: deviceSerial,
                deviceTransport: deviceTransport,
                linuxRemoteKind: linuxRemoteKind,
                webRemoteKind: webRemoteKind,
                vncPort: vncPort,
                vncKeychainRef: vncKeychainRef,
                enabled: true,
                notes: notes
            )
            let updated: MachinesRegistry
            do {
                updated = try MachinesRegistry.addMachine(
                    entry,
                    setActiveForPlatforms: setActive,
                    imageRef: imageRef,
                    virtioDriversPath: virtioDriversPath,
                    at: configURL
                )
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let report = updated.listReport()
            return emit(
                report,
                exit: 0,
                json: json,
                plain: "Saved machine '\(id)' (\(kind.rawValue)) for \(platforms.map(\.rawValue).joined(separator: ",")) in \(report.configPath)"
            )

        case .remove(let id, let json):
            let updated: MachinesRegistry
            do {
                updated = try MachinesRegistry.removeMachine(id: id, at: configURL)
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let report = updated.listReport()
            return emit(report, exit: 0, json: json, plain: "Removed machine '\(id)' from \(report.configPath)")

        case .test(let target, let json):
            let report: MachinesTestReport
            do {
                report = try MachinesRegistry.testTarget(target, at: configURL)
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let exit: Int32 = report.ok ? 0 : 3
            return emit(report, exit: exit, json: json, plain: formatMachinesTestPlain(report))

        case .provision(let platform, let name, let imageRef, let virtioDriversPath, let goldenHost, let goldenPath, let goldenSHA256, let cpuCores, let memoryGB, let diskGB, let autoPullFromLAN, let dryRun, let execute, let json):
            let patch = MachineProvisionPatch(
                vmName: name,
                imageRef: imageRef,
                goldenCacheHost: goldenHost,
                goldenCachePath: goldenPath,
                goldenSHA256: goldenSHA256,
                virtioDriversPath: virtioDriversPath,
                cpuCores: cpuCores,
                memoryGB: memoryGB,
                diskGB: diskGB,
                autoPullFromLAN: autoPullFromLAN
            )
            let updated: MachinesRegistry
            do {
                updated = try MachinesRegistry.updateProvision(platform: platform, patch: patch, at: configURL)
            } catch {
                throw CLIError.usage(error.localizedDescription)
            }
            let pCfg = updated.document.platformConfig(for: platform)
            let effectiveExecute = execute && !dryRun
            let paths = ProcessInfo.processInfo.environment["FABER_HOME"].flatMap {
                $0.isEmpty ? nil : DaemonPaths(rootURL: URL(fileURLWithPath: $0))
            } ?? .standard
            let coordinator: (any VMReservationCoordinator)? = (effectiveExecute && platform == .linux)
                ? try GuestScheduler.sharedPersistentScheduler(paths: paths, volumeURL: LocalVMManager.defaultVMRootDirectory)
                : nil
            let provisioner = TargetProvisioner(
                runnersConfigURL: FaberEnvironment.current.runnersConfigURL,
                machinesConfigURL: configURL,
                governor: .shared,
                reservationCoordinator: coordinator
            )
            let receipt = provisioner.provision(
                platform: platform.rawValue,
                name: name ?? pCfg.provision.vmName,
                fromLan: goldenHost ?? pCfg.provision.goldenCacheHost,
                execute: effectiveExecute
            )
            if effectiveExecute {
                let now = ISO8601DateFormatter().string(from: Date())
                _ = try? MachinesRegistry.updateProvision(
                    platform: platform,
                    patch: MachineProvisionPatch(
                        lastProvisionedAt: receipt.exitCode == 0 ? now : nil,
                        lastVerifiedAt: now,
                        lastVerifiedStatus: receipt.status
                    ),
                    at: configURL
                )
            }
            return emit(receipt, exit: Int32(receipt.exitCode), json: json, plain: formatMachinesProvisionPlain(receipt, configPath: configURL.path))
        }
    }

    private static func formatMachinesListPlain(_ report: MachinesListReport) -> String {
        var lines: [String] = []
        let mig = report.migratedFrom.map { " (migrated from \($0))" } ?? ""
        lines.append("Faber Machines v\(report.schemaVersion) — \(report.configPath) [\(report.source)]\(mig)")
        lines.append("Platforms:")
        for platform in FaberPlatform.allCases {
            let cfg = report.platforms[platform.rawValue] ?? MachinePlatformConfig.defaultConfig(for: platform)
            let selected = cfg.selectedMachineId.map { " -> \($0)" } ?? ""
            let vm = cfg.provision.vmName.map { " (vm=\($0))" } ?? ""
            lines.append("  \(platform.rawValue): \(cfg.activeMode.rawValue)\(selected)\(vm)")
        }
        lines.append("Machines (\(report.machines.count)):")
        for m in report.machines {
            let host = m.host.map { " host=\($0)" } ?? ""
            let status = m.lastTestStatus.map { " status=\($0)" } ?? ""
            let helper = m.helperVersion.map { " helper=v\($0)" } ?? ""
            lines.append("  - \(m.id) [\(m.kind.rawValue)] platforms=\(m.platforms.map(\.rawValue).joined(separator: ","))\(host)\(helper)\(status)")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatMachinesTestPlain(_ report: MachinesTestReport) -> String {
        var lines: [String] = []
        lines.append("[\(report.ok ? "OK" : "FAIL")] \(report.target): \(report.status) — \(report.detail)")
        if let rem = report.remediation, !rem.isEmpty {
            lines.append("Remediation: \(rem)")
        }
        lines.append("Config: \(report.configPath)")
        return lines.joined(separator: "\n")
    }

    private static func formatMachinesProvisionPlain(_ receipt: TargetProvisionReceipt, configPath: String) -> String {
        var lines: [String] = []
        lines.append("[\(receipt.status.uppercased())] \(receipt.platform)/\(receipt.name) (source=\(receipt.source))")
        for step in receipt.steps {
            lines.append("  - [\(step.state)] \(step.id): \(step.detail)")
        }
        if let rem = receipt.remediation, !rem.isEmpty {
            lines.append("Remediation: \(rem)")
        }
        lines.append("Config: \(configPath)")
        return lines.joined(separator: "\n")
    }
}

extension CLIParser {
    static func parseMachines(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else {
            throw CLIError.usage("Usage: faber machines <list|discover-devices|use|add|remove|test|provision|path> [options] [--json]")
        }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "machines") }
        let rest = Array(args.dropFirst())
        var json = false
        var positional: [String] = []
        var modeRaw: String?
        var host: String?
        var vmName: String?
        var machineId: String?
        var device: String?
        var deviceSerial: String?
        var deviceTransportRaw: String?
        var linuxRemoteKindRaw: String?
        var webRemoteKindRaw: String?
        var id: String?
        var name: String?
        var kindRaw: String?
        var platforms: [FaberPlatform] = []
        var imageRef: String?
        var virtioDriversPath: String?
        var goldenHost: String?
        var goldenPath: String?
        var goldenSHA256: String?
        var cpuCores: Int?
        var memoryGB: Int?
        var diskGB: Int?
        var autoPullFromLAN: Bool?
        var vncPort: Int?
        var vncKeychainRef: String?
        var notes: String?
        var setActive = false
        var dryRun = false
        var execute = false

        var i = 0
        while i < rest.count {
            let arg = rest[i]
            if arg == "--json" { json = true; i += 1 }
            else if arg == "--dry-run" { dryRun = true; i += 1 }
            else if arg == "--execute" { execute = true; i += 1 }
            else if arg == "--set-active" { setActive = true; i += 1 }
            else if arg == "--auto-pull-from-lan" { autoPullFromLAN = true; i += 1 }
            else if arg == "--no-auto-pull-from-lan" { autoPullFromLAN = false; i += 1 }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "machines") }
            else if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--mode":
                    modeRaw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--host":
                    host = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--vm":
                    vmName = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--machine-id":
                    machineId = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--device":
                    device = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--serial":
                    deviceSerial = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--transport":
                    deviceTransportRaw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--linux-remote-kind":
                    linuxRemoteKindRaw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--web-remote-kind":
                    webRemoteKindRaw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--id":
                    id = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--name":
                    name = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--kind":
                    kindRaw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--platforms":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    let tokens = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    guard !tokens.isEmpty else {
                        throw CLIError.usage("Option '--platforms' requires at least one platform.")
                    }
                    platforms = try tokens.map { try faberPlatform($0) }
                case "--image":
                    imageRef = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--virtio":
                    virtioDriversPath = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--golden-host":
                    goldenHost = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--golden-path":
                    goldenPath = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--golden-sha256":
                    goldenSHA256 = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--cpus":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    guard let val = Int(raw), val >= 1 else { throw CLIError.usage("Invalid --cpus value '\(raw)'.") }
                    cpuCores = val
                case "--memory-gb":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    guard let val = Int(raw), val >= 1 else { throw CLIError.usage("Invalid --memory-gb value '\(raw)'.") }
                    memoryGB = val
                case "--disk-gb":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    guard let val = Int(raw), val >= 4 else { throw CLIError.usage("Invalid --disk-gb value '\(raw)'.") }
                    diskGB = val
                case "--vnc-port":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    vncPort = try parseSSHPort(raw)
                case "--vnc-keychain-ref":
                    vncKeychainRef = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--notes":
                    notes = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'machines \(verb)'.")
                }
            } else {
                positional.append(arg)
                i += 1
            }
        }

        let parsedTransport: DeviceTransport? = try {
            guard let deviceTransportRaw else { return nil }
            guard let parsed = DeviceTransport.parse(deviceTransportRaw) else {
                throw CLIError.usage("Invalid --transport '\(deviceTransportRaw)'. Valid: usb, wifi_adb, wifi_hdc, devicectl.")
            }
            return parsed
        }()
        let parsedLinuxRemoteKind: LinuxRemoteKind? = try {
            guard let linuxRemoteKindRaw else { return nil }
            guard let parsed = LinuxRemoteKind.parse(linuxRemoteKindRaw) else {
                throw CLIError.usage("Invalid --linux-remote-kind '\(linuxRemoteKindRaw)'. Valid: remote_lima, bare_metal_ssh.")
            }
            return parsed
        }()
        let parsedWebRemoteKind: WebRemoteKind? = try {
            guard let webRemoteKindRaw else { return nil }
            guard let parsed = WebRemoteKind.parse(webRemoteKindRaw) else {
                throw CLIError.usage("Invalid --web-remote-kind '\(webRemoteKindRaw)'. Valid: remote_url, remote_browser.")
            }
            return parsed
        }()

        switch verb {
        case "list":
            return .machines(.list(json: json))
        case "discover-devices":
            return .machines(.discoverDevices(json: json))
        case "path":
            return .machines(.path(json: json))
        case "use":
            guard let rawPlat = positional.first else {
                throw CLIError.usage("Usage: faber machines use <platform> --mode local_vm|lan_ssh|local_native|physical_device|host_window_opt_in [--host <alias>] [--vm <name>] [--machine-id <id>] [--serial <id>] [--transport usb|wifi_adb|wifi_hdc|devicectl] [--linux-remote-kind remote_lima|bare_metal_ssh] [--web-remote-kind remote_url|remote_browser] [--json]")
            }
            let platform = try faberPlatform(rawPlat)
            guard let modeRaw, let mode = MachineConnectionMode.parse(modeRaw) else {
                throw CLIError.usage("Option '--mode' is required (local_vm, lan_ssh, local_native, physical_device, host_window_opt_in).")
            }
            return .machines(.use(
                platform: platform,
                mode: mode,
                host: host,
                vmName: vmName,
                machineId: machineId,
                device: deviceSerial ?? device,
                deviceTransport: parsedTransport,
                linuxRemoteKind: parsedLinuxRemoteKind,
                webRemoteKind: parsedWebRemoteKind,
                json: json
            ))
        case "add":
            guard let id, !id.isEmpty else {
                throw CLIError.usage("Usage: faber machines add --id <id> --kind local_vm|lan_ssh|physical_device|local_simulator|local_browser --platforms <csv> [--host <alias>] [--vm <name>] [--serial <id>] [--transport usb|wifi_adb|wifi_hdc|devicectl] [--linux-remote-kind remote_lima|bare_metal_ssh] [--web-remote-kind remote_url|remote_browser] [--image <ref>] [--virtio <path>] [--notes <text>] [--set-active] [--json]")
            }
            guard let kindRaw, let kind = MachineKind.parse(kindRaw) else {
                throw CLIError.usage("Option '--kind' is required (local_vm, lan_ssh, local_simulator, local_browser, physical_device).")
            }
            guard !platforms.isEmpty else {
                throw CLIError.usage("Option '--platforms <csv>' is required.")
            }
            return .machines(.add(
                id: id,
                name: name,
                kind: kind,
                platforms: platforms,
                host: host,
                vmName: vmName,
                deviceSerial: deviceSerial ?? device,
                deviceTransport: parsedTransport,
                linuxRemoteKind: parsedLinuxRemoteKind,
                webRemoteKind: parsedWebRemoteKind,
                imageRef: imageRef,
                virtioDriversPath: virtioDriversPath,
                vncPort: vncPort,
                vncKeychainRef: vncKeychainRef,
                notes: notes,
                setActive: setActive,
                json: json
            ))
        case "remove":
            guard let targetID = positional.first ?? id, !targetID.isEmpty else {
                throw CLIError.usage("Usage: faber machines remove <id> [--json]")
            }
            return .machines(.remove(id: targetID, json: json))
        case "test":
            guard let target = positional.first ?? id, !target.isEmpty else {
                throw CLIError.usage("Usage: faber machines test <platform|id> [--json]")
            }
            return .machines(.test(target: target, json: json))
        case "provision":
            guard let rawPlat = positional.first else {
                throw CLIError.usage("Usage: faber machines provision <platform> [--image <ref>] [--virtio <path>] [--golden-host <alias>] [--dry-run] [--execute] [--json]")
            }
            let platform = try faberPlatform(rawPlat)
            return .machines(.provision(
                platform: platform,
                name: vmName ?? name,
                imageRef: imageRef,
                virtioDriversPath: virtioDriversPath,
                goldenHost: goldenHost,
                goldenPath: goldenPath,
                goldenSHA256: goldenSHA256,
                cpuCores: cpuCores,
                memoryGB: memoryGB,
                diskGB: diskGB,
                autoPullFromLAN: autoPullFromLAN,
                dryRun: dryRun,
                execute: execute,
                json: json
            ))
        default:
            throw CLIError.usage("Unknown machines verb '\(verb)'. Valid: list, discover-devices, use, add, remove, test, provision, path.")
        }
    }
}
