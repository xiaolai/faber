import Foundation

/// Linux isolated VM backend powered by Lima (`limactl` / VZ or QEMU).
public struct LimaBackend: Sendable {
    public let executor: any RuntimeCommandExecutor
    public let vmRootDirectory: URL

    public init(executor: any RuntimeCommandExecutor, vmRootDirectory: URL) {
        self.executor = executor
        self.vmRootDirectory = vmRootDirectory
    }

    public func probeDefaultVM() -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let lima = prober.probeTool("limactl", versionArgs: ["--version"], host: nil)
        let all = lima.available ? discoverAll() : []
        let defaultName = PlatformCapabilityMetadata.descriptor(for: LivePlatform.linux).defaultVMName
        if let match = all.first(where: { $0.vmName == defaultName }) ?? all.first {
            return match
        }
        return LocalVMInfo(
            platform: .linux,
            vmName: defaultName,
            backend: PlatformVMBackend.lima.rawValue,
            hypervisorInstalled: lima.available,
            provisioned: false,
            state: lima.available ? "not-provisioned" : "missing-hypervisor",
            details: lima.available
                ? "Lima installed; '\(defaultName)' not created yet."
                : "Lima (limactl) not installed.",
            nextStep: lima.available
                ? "faber vm setup linux"
                : "brew install lima && faber vm setup linux"
        )
    }

    public func discoverAll() -> [LocalVMInfo] {
        let spec = RuntimeCommandSpec(
            executable: "limactl",
            arguments: ["list", "--format", "{{.Name}}\t{{.Status}}\t{{.Arch}}\t{{.CPUs}}\t{{.Memory}}\t{{.Disk}}"]
        )
        guard let out = try? executor.execute(spec), out.exitCode == 0 else {
            return []
        }
        var items: [LocalVMInfo] = []
        for rawLine in out.stdoutString.split(whereSeparator: \.isNewline) {
            let cols = rawLine.split(separator: "\t").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard cols.count >= 2, !cols[0].isEmpty else { continue }
            let name = cols[0]
            let state = cols[1].lowercased()
            let meta = cols.dropFirst(2).joined(separator: " · ")
            items.append(LocalVMInfo(
                platform: .linux,
                vmName: name,
                backend: PlatformVMBackend.lima.rawValue,
                hypervisorInstalled: true,
                provisioned: true,
                state: state,
                details: meta.isEmpty ? cols[1] : "\(cols[1]) · \(meta)",
                nextStep: state == "running" ? nil : "faber vm start linux --name \(name)"
            ))
        }
        return items
    }

    func inventoryGuest(name: String, requireBackend: Bool = false) throws -> VMInventoryGuest? {
        let unavailable = LiveRuntimeError.ioFailed("Cannot verify the VM inventory for '\(name)'.")
        struct Lima: Decodable { let name, status: String; let vmType: String?; let memory: UInt64? }
        let spec = RuntimeCommandSpec(executable: "limactl", arguments: ["list", "--json", name])
        var output = try? executor.execute(spec)
        let namedResult = output?.exitCode == 0
        // Named lookups return 1 for an absent guest. Only a successful
        // inventory can distinguish absence from a failed lookup.
        if output?.exitCode != 0 {
            output = try? executor.execute(.init(executable: "limactl", arguments: ["list", "--json"]))
        }
        if let output, output.exitCode == 0 {
            let rows = output.stdout.split(separator: 10)
            guard let guests = try? rows.map({ try JSONDecoder().decode(Lima.self, from: Data($0)) }) else {
                throw unavailable
            }
            let matches = guests.filter { $0.name == name }
            if namedResult && !guests.isEmpty && matches.isEmpty { throw unavailable }
            if let guest = matches.first {
                guard matches.count == 1, ["running", "stopped", "paused"].contains(guest.status.lowercased()),
                      guest.memory.map({ (1...1024 * ResourceGovernor.gib).contains($0) }) ?? true
                else { throw unavailable }
                return .init(state: guest.status.lowercased(), memoryBytes: guest.memory, vmType: guest.vmType)
            }
        }
        let fallback = discoverAll().first { $0.vmName == name }
        if requireBackend && (output?.exitCode != 0 || fallback != nil) { throw unavailable }
        return fallback.map { .init(state: $0.state, memoryBytes: nil, vmType: nil) }
    }

    func setup(
        vmName: String,
        image: String?,
        cpus: Int,
        memoryGiB: Int,
        diskGiB: Int,
        checkpointable: Bool,
        existing: VMInventoryGuest?,
        reservedRAM: UInt64,
        writeMetadata: (URL, String, LivePlatform, String, UInt64, [String: String]?) throws -> Void
    ) throws -> LocalVMSetupReceipt {
        let prober = ToolProber(executor: executor)
        guard prober.probeTool("limactl", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .linux,
                tool: "limactl",
                detail: "Install Lima (`brew install lima`) then run `faber vm setup linux`."
            )
        }

        let dir = FaberPaths.vmPlatformDirectory(.linux, vmRoot: vmRootDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let metaURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        if existing == nil {
            let templateRef = image?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTemplate: String = {
                if let templateRef, !templateRef.isEmpty {
                    return templateRef
                }
                if let bundledYAML = Self.resolveBundledLinuxTemplatePath() {
                    return bundledYAML
                }
                return "template://ubuntu"
            }()
            let createSpec = RuntimeCommandSpec(
                executable: "limactl",
                arguments: [
                    "create",
                    "--name=\(vmName)",
                    checkpointable ? "--vm-type=qemu" : "--vm-type=vz",
                    "--cpus=\(cpus)",
                    "--memory=\(memoryGiB)",
                    "--disk=\(diskGiB)",
                    "--tty=false",
                ] + (checkpointable ? ["--mount-type=reverse-sshfs"] : []) + [resolvedTemplate]
            )
            commands.append(createSpec.displayString)
            try executor.executeChecked(createSpec)
        }

        if existing == nil {
            let created = try inventoryGuest(name: vmName, requireBackend: checkpointable)
            if checkpointable && (created?.vmType != "qemu" || created?.memoryBytes == nil) {
                throw LiveRuntimeError.ioFailed("Lima did not confirm the requested QEMU guest and memory. Guest was not started.")
            }
            if let measured = created?.memoryBytes, measured != reservedRAM {
                throw LiveRuntimeError.ioFailed("Lima did not apply the requested RAM allocation. Guest was not started.")
            }
        }
        try writeMetadata(
            metaURL,
            vmName,
            .linux,
            PlatformVMBackend.lima.rawValue,
            reservedRAM,
            existing == nil ? ["cpus": String(cpus), "diskGiB": String(diskGiB)] : nil
        )

        let startSpec = try LinuxLiveAdapter(executor: executor).buildStartCommand(instance: vmName, host: nil)
        if existing?.state != "running" {
            commands.append(startSpec.displayString)
            try executor.executeChecked(startSpec)
        }

        return LocalVMSetupReceipt(
            ok: true,
            platform: .linux,
            vmName: vmName,
            backend: PlatformVMBackend.lima.rawValue,
            vmRootPath: vmRootDirectory.path,
            artifactPath: metaURL.path,
            state: "running",
            commands: commands,
            nextSteps: [
                "faber target up --id \(vmName) --platform linux --device \(vmName) --json",
                "faber live snapshot --platform linux --device \(vmName) --out /tmp/linux.png",
            ],
            detail: checkpointable
                ? "Verified QEMU-backed Lima guest '\(vmName)' for checkpoints."
                : "Provisioned isolated Linux VM '\(vmName)' via Lima."
        )
    }

    public func start(vmName: String) throws -> LocalVMActionReceipt {
        let linuxAdapter = LinuxLiveAdapter(executor: executor)
        let startSpec = try linuxAdapter.buildStartCommand(instance: vmName, host: nil)
        _ = try linuxAdapter.start(options: LiveStartOptions(device: vmName))
        return LocalVMActionReceipt(
            ok: true,
            action: "start",
            platform: .linux,
            vmName: vmName,
            backend: PlatformVMBackend.lima.rawValue,
            state: "running",
            commands: [startSpec.displayString],
            detail: "Started isolated Linux VM '\(vmName)' via Lima."
        )
    }

    public func stop(vmName: String) throws -> LocalVMActionReceipt {
        let stopSpec = try LinuxLiveAdapter(executor: executor).buildStopCommand(instance: vmName, host: nil)
        let out = try executor.execute(stopSpec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("stopped") {
            throw LiveRuntimeError.commandFailed(
                command: stopSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return LocalVMActionReceipt(
            ok: true,
            action: "stop",
            platform: .linux,
            vmName: vmName,
            backend: PlatformVMBackend.lima.rawValue,
            state: "stopped",
            commands: [stopSpec.displayString],
            detail: "Stopped isolated Linux VM '\(vmName)'."
        )
    }

    public static func resolveBundledLinuxTemplatePath() -> String? {
        FaberPaths.resolveBundledAssetPath(relative: "stacks/linux/faber-linux.yaml")
    }
}
