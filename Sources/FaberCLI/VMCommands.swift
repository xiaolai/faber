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
    static func run(_ subcommand: VMSubcommand, vmManager: LocalVMManager = LocalVMManager()) throws -> CLIOutput {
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
            if !resolveOnly { try vmManager.accountForRunningGuests(excluding: platform, name: guestName) }
            let receipt = try vmManager.setup(
                platform: platform,
                name: guestName,
                image: image,
                cpus: cpus ?? 4,
                memoryGiB: memoryGiB ?? (platform == .linux ? 4 : 8),
                diskGiB: diskGiB ?? 64,
                resolveOnly: resolveOnly,
                fetchISO: platform == .windows && image == nil && !noFetch && !resolveOnly,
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
            try vmManager.accountForRunningGuests(excluding: platform, name: name)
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
