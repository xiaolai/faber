import FaberRust
import FaberDaemonCore
import FaberRuntime
import Foundation

// MARK: - Subcommand AST

enum VMSubcommand: Equatable, Sendable {
    case status(json: Bool)
    case list(json: Bool)
    case setup(
        platform: LivePlatform,
        name: String?,
        image: String?,
        cpus: Int?,
        memoryGiB: Int?,
        diskGiB: Int?,
        resolveOnly: Bool,
        noFetch: Bool,
        checkpointable: Bool = false,
        json: Bool
    )
    case start(platform: LivePlatform, name: String?, json: Bool)
    case stop(platform: LivePlatform, name: String?, json: Bool)
    case helpers(VMHelpersSubcommand)
}

enum VMHelpersSubcommand: Equatable, Sendable {
    case status(platform: WarmGuestPlatform?, json: Bool)
    case ping(
        platform: WarmGuestPlatform,
        socketPath: String?,
        host: String?,
        port: UInt16?,
        device: String?,
        timeoutMs: Int,
        json: Bool
    )
    case drain(platform: WarmGuestPlatform?, json: Bool)
}

// MARK: - VM Command Handlers

enum VMCommands {
    static func run(_ subcommand: VMSubcommand, vmManager providedVMManager: LocalVMManager? = nil) throws -> CLIOutput {
        let operation: (start: Bool, setup: Bool, resolve: Bool)
        switch subcommand {
        case .start: operation = (true, false, false)
        case .setup(_, _, _, _, _, _, let resolveOnly, _, _, _): operation = (false, true, resolveOnly)
        case .status, .list, .stop, .helpers: operation = (false, false, false)
        }
        let reserve = faber_cmd_vm_v1(operation.start, operation.setup, operation.resolve)
        let vmManager: LocalVMManager
        if let providedVMManager {
            vmManager = providedVMManager
        } else {
            let coordinator: (any VMReservationCoordinator)?
            if reserve {
                coordinator = try GuestScheduler.sharedPersistentScheduler(
                    volumeURL: LocalVMManager.defaultVMRootDirectory
                )
            } else {
                coordinator = try? GuestScheduler.sharedPersistentScheduler(
                    volumeURL: LocalVMManager.defaultVMRootDirectory
                )
            }
            vmManager = LocalVMManager(reservationCoordinator: coordinator)
        }
        switch subcommand {
        case .status(let json):
            let report = vmManager.status()
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
            }
            var lines: [String] = [
                "Faber Local VMs (arch=\(report.hostArch), hypervisor=\(report.hypervisorAvailable ? "ready" : "unavailable"), root=\(report.vmRootPath))",
            ]
            for vm in report.vms {
                let next = vm.nextStep.map { " -> next: \($0)" } ?? ""
                lines.append("  [\(vm.platform.rawValue)] \(vm.vmName) (\(vm.backend)): \(vm.state) (provisioned=\(vm.provisioned ? "yes" : "no"), isolation=\(vm.hostIsolation))\(next)")
                if let details = vm.details, !details.isEmpty {
                    lines.append("      \(details)")
                }
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)

        case .list(let json):
            let report = vmManager.list()
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
            }
            var lines: [String] = [
                "Faber Managed & Discovered VMs (root=\(report.vmRootPath))",
            ]
            for vm in report.vms {
                lines.append("  [\(vm.platform.rawValue)] \(vm.vmName) (\(vm.backend)): \(vm.state) provisioned=\(vm.provisioned ? "yes" : "no")")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)

        case .setup(let platform, let name, let image, let cpus, let memoryGiB, let diskGiB, let resolveOnly, let noFetch, let checkpointable, let json):
            let guestName = name ?? (checkpointable ? LocalVMManager.checkpointableLinuxName : nil)
            if reserve { try vmManager.accountForRunningGuests(excluding: platform, name: guestName) }
            let managed = LocalVMManager.isManagedLinuxDesktop(platform, name: guestName)
            let memory = faber_cmd_ram_v1(managed, platform == .linux)
            let fallbackRAM: Int? = memory == 0 ? nil : Int(memory)
            let receipt = try vmManager.setup(
                platform: platform,
                name: guestName,
                image: image,
                cpus: cpus ?? 4,
                memoryGiB: memoryGiB ?? fallbackRAM,
                diskGiB: diskGiB ?? 64,
                resolveOnly: resolveOnly,
                fetchISO: faber_cmd_iso_v1(platform == .windows, image != nil, noFetch, resolveOnly),
                checkpointable: checkpointable
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            var lines = ["\(receipt.detail) (backend=\(receipt.backend), state=\(receipt.state))"]
            if let iso = receipt.isoResolution {
                lines.append("  iso: \(iso.fileName)")
                lines.append("  url: \(iso.downloadURL)")
                if let length = iso.contentLength {
                    lines.append(String(format: "  size: %.2f GiB (%lld bytes)", Double(length) / 1_073_741_824.0, length))
                }
            }
            for step in receipt.nextSteps {
                lines.append("  next: \(step)")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .start(let platform, let name, let json):
            if reserve { try vmManager.accountForRunningGuests(excluding: platform, name: name) }
            let receipt = try vmManager.start(platform: platform, name: name)
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .stop(let platform, let name, let json):
            let receipt = try vmManager.stop(platform: platform, name: name)
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)

        case .helpers(let helpersSub):
            return try runHelpers(helpersSub)
        }
    }

    static func runHelpers(_ sub: VMHelpersSubcommand, registry: WarmGuestHelperRegistry = .shared) throws -> CLIOutput {
        switch sub {
        case .status(let platform, let json):
            let report = registry.report(platform: platform)
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: 0)
            }
            var lines = ["Faber Warm Guest Helpers (protocol=\(report.protocolVersion), isolation=\(report.isolationPolicy))"]
            for h in report.helpers {
                lines.append("  [\(h.platform.rawValue)] \(h.helperBinary) (\(h.mode)): available=\(h.available ? "yes" : "no") pooled=\(h.pooledConnections) hits=\(h.hits) misses=\(h.misses) reconnects=\(h.reconnects) fallbacks=\(h.fallbacks) errors=\(h.errors) outcomeUnknown=\(h.outcomeUnknownCount)")
                if let rem = h.remediation, !h.available {
                    lines.append("      next: \(rem)")
                }
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)

        case .drain(let platform, let json):
            let receipt = registry.drain(platform: platform)
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            let names = receipt.drainedPlatforms.map(\.rawValue).joined(separator: ",")
            return CLIOutput(stdout: "Drained warm guest helper pool(s) [\(names)]: closed \(receipt.closedConnections) connection(s).\n", stderr: "", exitCode: 0)

        case .ping(let platform, let socketPath, let host, let port, let device, let timeoutMs, let json):
            let timeout = max(0.05, Double(timeoutMs) / 1000.0)
            let receipt: WarmGuestPingReceipt
            switch platform {
            case .macos:
                let mode: MacOSGuestTransportMode
                if let socketPath, !socketPath.isEmpty {
                    mode = .unixSocket(path: socketPath)
                } else if let host, !host.isEmpty, host != "local" {
                    let guestSpec = RuntimeCommandSpec(executable: QualifiedDesktopDrivers.guestBinary, arguments: ["--serve", "--stdio"])
                    mode = .stdio(command: try SSHCommandBuilder.wrap(guestSpec, host: host))
                } else {
                    receipt = WarmGuestPingReceipt(
                        ok: false,
                        platform: .macos,
                        transport: "unix-socket",
                        latencyMs: 0,
                        errorCode: .hostIsolationRefused,
                        detail: "Refused unisolated local macOS guest ping without --socket <path> or --host <ssh>.",
                        remediation: WarmGuestPlatform.macos.setupRemediation
                    )
                    if json {
                        return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 1)
                    }
                    return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: 1)
                }
                receipt = MacOSGuestDaemonPool.shared.ping(mode: mode, timeout: timeout)

            case .windows:
                let endpoint: WindowsAgentEndpoint
                if let socketPath, !socketPath.isEmpty {
                    endpoint = .namedPipe(path: socketPath)
                } else if let port {
                    let resolvedHost = host ?? "127.0.0.1"
                    endpoint = .tcpLoopback(host: resolvedHost, port: port)
                } else if let host, !host.isEmpty, host != "local" {
                    let spec = try WindowsLiveAdapter().buildAgentCommand(args: ["serve", "--stdio"], host: host)
                    endpoint = .stdio(command: spec)
                } else {
                    receipt = WarmGuestPingReceipt(
                        ok: false,
                        platform: .windows,
                        transport: "named-pipe-or-loopback",
                        latencyMs: 0,
                        errorCode: .helperUnavailable,
                        detail: "Windows warm helper ping requires --socket <path>, loopback --port <n>, or --host <ssh>.",
                        remediation: WarmGuestPlatform.windows.setupRemediation
                    )
                    if json {
                        return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 1)
                    }
                    return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: 1)
                }
                receipt = WindowsAgentPipePool.shared.ping(endpoint: endpoint, timeout: timeout)

            case .android, .harmony:
                guard let device, !device.isEmpty else {
                    receipt = WarmGuestPingReceipt(
                        ok: false,
                        platform: platform,
                        transport: platform.defaultTransportMode,
                        latencyMs: 0,
                        errorCode: .invalidRequest,
                        detail: "\(platform.rawValue) multiplexed shell ping requires --device <serial-or-target>.",
                        remediation: platform.setupRemediation
                    )
                    if json {
                        return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 1)
                    }
                    return CLIOutput(stdout: "\(receipt.detail)\n", stderr: "", exitCode: 1)
                }
                let target = try MobileShellTarget(platform: platform, device: device, host: host)
                receipt = MobileShellPool.shared.ping(target: target, timeout: timeout)
            }
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
            }
            let suffix = receipt.remediation.map { " -> next: \($0)" } ?? ""
            return CLIOutput(stdout: "[\(receipt.platform.rawValue)] \(receipt.ok ? "pong" : "failed") (\(String(format: "%.1f", receipt.latencyMs)) ms): \(receipt.detail)\(suffix)\n", stderr: "", exitCode: receipt.ok ? 0 : 1)
        }
    }
}

// MARK: - VM CLI Parsing

extension CLIParser {
    static func parseVM(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "vm")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "vm")

        case "status":
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'vm status'.")
                }
            }
            return .vm(.status(json: json))

        case "list":
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'vm list'.")
                }
            }
            return .vm(.list(json: json))

        case "setup":
            var platform: LivePlatform?
            var name: String?
            var image: String?
            var cpus: Int?
            var memoryGiB: Int?
            var diskGiB: Int?
            var resolveOnly = false
            var noFetch = false
            var checkpointable = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--resolve-only" || arg == "--dry-run" {
                    resolveOnly = true
                    i += 1
                } else if arg == "--checkpointable" {
                    checkpointable = true
                    i += 1
                } else if arg == "--no-fetch" {
                    noFetch = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseLivePlatform(raw)
                    case "--name", "--device":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--image", "--iso":
                        image = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--cpus":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), faber_provision_capacity_v1(parsed, 2, 16, false).cpu == parsed else {
                            throw CLIError.usage("Invalid --cpus value '\(raw)': expected an integer in 1...16.")
                        }
                        cpus = parsed
                    case "--memory-gib":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), faber_provision_capacity_v1(1, parsed, 16, true).memory == parsed else {
                            throw CLIError.usage("Invalid --memory-gib value '\(raw)': expected 2...64 or 1 for managed Linux desktops.")
                        }
                        memoryGiB = parsed
                    case "--disk-gib":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), faber_provision_capacity_v1(1, 2, parsed, false).disk == parsed else {
                            throw CLIError.usage("Invalid --disk-gib value '\(raw)': expected an integer in 16...512.")
                        }
                        diskGiB = parsed
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'vm setup'.")
                    }
                } else if platform == nil {
                    platform = try parseLivePlatform(arg)
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'vm setup'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required platform argument for 'vm setup'.")
            }
            if TargetProvisioner.mobilePlatforms.contains(resolvedPlatform.rawValue) {
                guard faber_cmd_mobile_options_v1(
                    cpus != nil || memoryGiB != nil || diskGiB != nil, checkpointable, noFetch, image != nil
                ) else {
                    throw CLIError.usage("Mobile setup accepts --name, --image, --dry-run and --json.")
                }
                if let image {
                    return .target(.importImage(platform: resolvedPlatform.rawValue, path: image, name: name, dryRun: resolveOnly, json: json))
                }
                return .target(.provision(platform: resolvedPlatform.rawValue, name: name, channel: "stable", fromLan: nil,
                                          dryRun: resolveOnly, json: json))
            }
            if let memoryGiB,
               faber_provision_capacity_v1(
                   1, memoryGiB, 16, LocalVMManager.isManagedLinuxDesktop(resolvedPlatform, name: name)
               ).memory != memoryGiB {
                throw CLIError.usage("Invalid --memory-gib value '1': expected an integer in 2...64.")
            }
            _ = try LocalVMManager.validateVMPlatform(resolvedPlatform)
            guard faber_cmd_checkpoint_v1(checkpointable, resolvedPlatform == .linux) else {
                throw CLIError.usage("--checkpointable selects the QEMU backend for new Linux guests.")
            }
            return .vm(.setup(
                platform: resolvedPlatform,
                name: name,
                image: image,
                cpus: cpus,
                memoryGiB: memoryGiB,
                diskGiB: diskGiB,
                resolveOnly: resolveOnly,
                noFetch: noFetch,
                checkpointable: checkpointable,
                json: json
            ))

        case "start":
            var platform: LivePlatform?
            var name: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(raw))
                    case "--name", "--device":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'vm start'.")
                    }
                } else if platform == nil {
                    platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(arg))
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'vm start'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required <macos|linux|windows> argument for 'vm start'.")
            }
            return .vm(.start(platform: resolvedPlatform, name: name, json: json))

        case "stop":
            var platform: LivePlatform?
            var name: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(raw))
                    case "--name", "--device":
                        name = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'vm stop'.")
                    }
                } else if platform == nil {
                    platform = try LocalVMManager.validateVMPlatform(try parseLivePlatform(arg))
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'vm stop'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required <macos|linux|windows> argument for 'vm stop'.")
            }
            return .vm(.stop(platform: resolvedPlatform, name: name, json: json))

        case "helpers":
            return try parseVMHelpers(rest)

        default:
            throw CLIError.usage("Unknown 'vm' subcommand '\(sub)'. Valid subcommands: status, list, setup, start, stop, helpers.")
        }
    }

    private static func parseWarmGuestPlatform(_ raw: String) throws -> WarmGuestPlatform {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "harmonyos" { return .harmony }
        guard let parsed = WarmGuestPlatform(rawValue: normalized) else {
            throw CLIError.usage("Unknown warm helper platform '\(raw)'. Expected: macos, windows, android, harmony.")
        }
        return parsed
    }

    private static func parseVMHelpers(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .vm(.helpers(.status(platform: nil, json: false)))
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "vm")

        case "status":
            var platform: WarmGuestPlatform?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg), flag == "--platform" || flag == "-p" {
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    platform = try parseWarmGuestPlatform(raw)
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'vm helpers status'.")
                }
            }
            return .vm(.helpers(.status(platform: platform, json: json)))

        case "drain":
            var platform: WarmGuestPlatform?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg), flag == "--platform" || flag == "-p" {
                    let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    platform = try parseWarmGuestPlatform(raw)
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'vm helpers drain'.")
                }
            }
            return .vm(.helpers(.drain(platform: platform, json: json)))

        case "ping":
            var platform: WarmGuestPlatform?
            var socketPath: String?
            var host: String?
            var port: UInt16?
            var device: String?
            var timeoutMs = 5000
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "vm")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--platform", "-p":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        platform = try parseWarmGuestPlatform(raw)
                    case "--socket":
                        socketPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--host":
                        host = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--port":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = UInt16(raw), parsed > 0 else {
                            throw CLIError.usage("Invalid --port '\(raw)': expected 1...65535.")
                        }
                        port = parsed
                    case "--device":
                        device = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--timeout-ms":
                        let raw = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                        guard let parsed = Int(raw), (50...60_000).contains(parsed) else {
                            throw CLIError.usage("Invalid --timeout-ms '\(raw)': expected 50...60000.")
                        }
                        timeoutMs = parsed
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'vm helpers ping'.")
                    }
                } else if platform == nil {
                    platform = try parseWarmGuestPlatform(arg)
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'vm helpers ping'.")
                }
            }
            guard let resolvedPlatform = platform else {
                throw CLIError.usage("Missing required <macos|windows|android|harmony> argument for 'vm helpers ping'.")
            }
            return .vm(.helpers(.ping(
                platform: resolvedPlatform,
                socketPath: socketPath,
                host: host,
                port: port,
                device: device,
                timeoutMs: timeoutMs,
                json: json
            )))

        default:
            throw CLIError.usage("Unknown 'vm helpers' subcommand '\(sub)'. Valid subcommands: status, ping, drain.")
        }
    }

}
