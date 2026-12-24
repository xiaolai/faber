import FaberRust
import FaberProtocol
import Foundation

/// Shared lightweight inventory record returned by hypervisor backends.
struct VMInventoryGuest: Sendable {
    let state: String
    let memoryBytes: UInt64?
    let vmType: String?
}

/// macOS isolated VM backend powered by Tart (`Virtualization.framework`).
public struct TartBackend: Sendable {
    public let executor: any RuntimeCommandExecutor
    public let vmRootDirectory: URL

    public init(executor: any RuntimeCommandExecutor, vmRootDirectory: URL) {
        self.executor = executor
        self.vmRootDirectory = vmRootDirectory
    }

    public func probeDefaultVM(vzAvailable: Bool? = nil) -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let vzOK = vzAvailable ?? prober.probeVirtualizationFramework(host: nil).available
        let tart = prober.probeTool("tart", versionArgs: ["--version"], host: nil)
        let all = tart.available ? discoverAll() : []
        let defaultName = PlatformCapabilityMetadata.descriptor(for: LivePlatform.macos).defaultVMName
        if let match = all.first(where: { $0.vmName == defaultName }) ?? all.first {
            return match
        }
        return LocalVMInfo(
            platform: .macos,
            vmName: defaultName,
            backend: PlatformVMBackend.tart.rawValue,
            hypervisorInstalled: tart.available && vzOK,
            provisioned: false,
            state: tart.available ? "not-provisioned" : "missing-hypervisor",
            details: tart.available
                ? "Tart installed; '\(defaultName)' not cloned yet."
                : "Virtualization.framework \(vzOK ? "present" : "unavailable"); Tart not installed.",
            nextStep: tart.available
                ? FaberRemediation.command(for: .macos)
                : "brew install cirruslabs/cli/tart && \(FaberRemediation.command(for: .macos))"
        )
    }

    public func discoverAll() -> [LocalVMInfo] {
        let spec = RuntimeCommandSpec(executable: "tart", arguments: ["list"])
        guard let out = try? executor.execute(spec), out.exitCode == 0 else {
            return []
        }
        var items: [LocalVMInfo] = []
        for rawLine in out.stdoutString.split(whereSeparator: \.isNewline) {
            guard let encoded = faber_provision_tart_v1(String(rawLine)) else { continue }
            let fields = String(cString: encoded).split(separator: "\t")
            faber_provision_release_v1(encoded)
            guard fields.count == 2 else { continue }
            let (name, state) = (String(fields[0]), String(fields[1]))
            items.append(LocalVMInfo(
                platform: .macos,
                vmName: name,
                backend: PlatformVMBackend.tart.rawValue,
                hypervisorInstalled: true,
                provisioned: true,
                state: state,
                details: rawLine.trimmingCharacters(in: .whitespacesAndNewlines),
                nextStep: state == "running" ? nil : "faber vm start macos --name \(name)"
            ))
        }
        return items
    }

    func inventoryGuest(name: String) throws -> VMInventoryGuest? {
        let unavailable = LiveRuntimeError.ioFailed("Cannot verify the VM inventory for '\(name)'.")
        struct Tart: Decodable { let Memory: UInt64; let State: String? }
        let spec = RuntimeCommandSpec(executable: "tart", arguments: ["get", name, "--format", "json"])
        if let output = try? executor.execute(spec), output.exitCode == 0, !output.stdout.isEmpty {
            guard let guest = try? JSONDecoder().decode(Tart.self, from: output.stdout),
                  (1...1_048_576).contains(guest.Memory) else { throw unavailable }
            return .init(state: guest.State?.lowercased() ?? "unknown", memoryBytes: guest.Memory << 20, vmType: "tart")
        }
        return discoverAll().first { $0.vmName == name }.map {
            .init(state: $0.state, memoryBytes: nil, vmType: "tart")
        }
    }

    func setup(
        vmName: String,
        image: String?,
        cpus: Int,
        memoryGiB: Int,
        existing: VMInventoryGuest?,
        reservedRAM: UInt64,
        writeMetadata: (URL, String, LivePlatform, String, UInt64, [String: String]?) throws -> Void
    ) throws -> LocalVMSetupReceipt {
        let prober = ToolProber(executor: executor)
        guard prober.probeTool("tart", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .macos,
                tool: "tart",
                detail: "Install Tart (`brew install cirruslabs/cli/tart`) and provision '\(vmName)' with `tart clone \(LocalVMManager.defaultMacOSImage) \(vmName)`."
            )
        }

        let dir = FaberPaths.vmPlatformDirectory(.macos, vmRoot: vmRootDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let metaURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        let sourceImage = image?.trimmingCharacters(in: .whitespacesAndNewlines)
        let choice = faber_provision_vm_template_v1(existing != nil, false, sourceImage?.isEmpty == false)
        if choice != 0 {
            let resolvedImage = choice == 3 ? (sourceImage ?? LocalVMManager.defaultMacOSImage) : LocalVMManager.defaultMacOSImage
            let cloneSpec = RuntimeCommandSpec(
                executable: "tart",
                arguments: ["clone", resolvedImage, vmName],
                environment: ["TART_NO_AUTO_PRUNE": "1"]
            )
            commands.append(cloneSpec.displayString)
            try executor.executeChecked(cloneSpec)

            let memMB = memoryGiB * 1024
            let setSpec = RuntimeCommandSpec(
                executable: "tart",
                arguments: ["set", vmName, "--cpu", "\(cpus)", "--memory", "\(memMB)", "--display", LocalVMManager.defaultMacOSDisplay]
            )
            commands.append(setSpec.displayString)
            try executor.executeChecked(setSpec)
            let measured = try inventoryGuest(name: vmName)?.memoryBytes
            if faber_provision_guest_setup_v1(false, false, measured != nil, measured == reservedRAM) == 2 {
                throw LiveRuntimeError.ioFailed("Tart did not apply the requested RAM allocation.")
            }
        }

        try writeMetadata(
            metaURL,
            vmName,
            .macos,
            PlatformVMBackend.tart.rawValue,
            reservedRAM,
            existing == nil ? ["cpus": String(cpus)] : nil
        )

        return LocalVMSetupReceipt(
            ok: true,
            platform: .macos,
            vmName: vmName,
            backend: PlatformVMBackend.tart.rawValue,
            vmRootPath: vmRootDirectory.path,
            artifactPath: metaURL.path,
            state: "provisioned",
            commands: commands,
            nextSteps: ["faber vm start macos --name \(vmName)"],
            detail: "Provisioned isolated macOS VM '\(vmName)' via Tart."
        )
    }

    public func start(vmName: String) throws -> LocalVMActionReceipt {
        let macAdapter = MacOSLiveAdapter(executor: executor)
        _ = try macAdapter.start(options: LiveStartOptions(device: vmName))
        return LocalVMActionReceipt(
            ok: true,
            action: "start",
            platform: .macos,
            vmName: vmName,
            backend: PlatformVMBackend.tart.rawValue,
            state: "running",
            commands: ["tart run --no-graphics --suspendable \(vmName)"],
            detail: "Started isolated macOS VM '\(vmName)'."
        )
    }

    public func stop(vmName: String) throws -> LocalVMActionReceipt {
        let prober = ToolProber(executor: executor)
        guard prober.probeTool("tart", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .macos,
                tool: "tart",
                detail: "Tart is not installed; no local macOS VM to stop."
            )
        }
        let stopSpec = try MacOSLiveAdapter(executor: executor).buildStopCommand(vmName: vmName, host: nil)
        let out = try executor.execute(stopSpec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("not running") {
            throw LiveRuntimeError.commandFailed(
                command: stopSpec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return LocalVMActionReceipt(
            ok: true,
            action: "stop",
            platform: .macos,
            vmName: vmName,
            backend: PlatformVMBackend.tart.rawValue,
            state: "stopped",
            commands: [stopSpec.displayString],
            detail: "Stopped isolated macOS VM '\(vmName)'."
        )
    }
}
