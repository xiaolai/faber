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
}

// MARK: - VM Command Handlers

enum VMCommands {
    static func run(_ subcommand: VMSubcommand, vmManager providedVMManager: LocalVMManager? = nil) throws -> CLIOutput {
        let operation: (start: Bool, setup: Bool, resolve: Bool)
        switch subcommand {
        case .start: operation = (true, false, false)
        case .setup(_, _, _, _, _, _, let resolveOnly, _, _, _): operation = (false, true, resolveOnly)
        case .status, .list, .stop: operation = (false, false, false)
        }
        let reserve = faber_cmd_vm_v1(operation.start, operation.setup, operation.resolve)
        let vmManager: LocalVMManager
        if let providedVMManager {
            vmManager = providedVMManager
        } else {
            let coordinator: (any VMReservationCoordinator)?
            #if FABER_APP_STORE
            coordinator = nil
            #else
            if reserve {
                coordinator = try GuestScheduler.sharedPersistentScheduler(
                    volumeURL: LocalVMManager.defaultVMRootDirectory
                )
            } else {
                coordinator = try? GuestScheduler.sharedPersistentScheduler(
                    volumeURL: LocalVMManager.defaultVMRootDirectory
                )
            }
            #endif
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

        default:
            throw CLIError.usage("Unknown 'vm' subcommand '\(sub)'. Valid subcommands: status, list, setup, start, stop.")
        }
    }

}
