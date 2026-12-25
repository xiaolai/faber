import FaberRust
import FaberProtocol
import Foundation

/// Both setup paths must select the same image and profile. A named guest may
/// never fall through to the legacy Sway template with its host mounts.
enum LinuxDesktopTemplate {
    static let asset = "stacks/linux/faber-linux-desktop.yaml"

    static func profile(_ instance: String) -> LinuxDesktop? {
        guard !instance.utf8.contains(0) else { return nil }
        switch faber_provision_desktop_v1(instance, FaberRuntimeProfile.dev.vmNamePrefix) {
        case 1: return .gnome
        case 2: return .kde
        default: return nil
        }
    }

    static func validatedName(_ instance: String) throws -> String {
        let name = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        if FaberRuntimeProfile.current.isDev && name == LinuxLiveAdapter.defaultInstanceName {
            throw LiveRuntimeError.invalidInput("Faber Dev cannot use Stable's '\(name)' guest. Use '\(LocalVMManager.defaultVMName(for: .linux))' instead.")
        }
        if !FaberRuntimeProfile.current.isDev && name == "\(FaberRuntimeProfile.dev.vmNamePrefix)\(LinuxLiveAdapter.defaultInstanceName)" {
            throw LiveRuntimeError.invalidInput("The Linux preview guest '\(name)' belongs to Faber Dev.")
        }
        guard let desktop = profile(name) else { return name }
        if name.hasPrefix(FaberRuntimeProfile.dev.vmNamePrefix), !FaberRuntimeProfile.current.isDev {
            throw LiveRuntimeError.invalidInput("The Linux preview guest '\(name)' belongs to Faber Dev.")
        }
        return desktop.defaultDevice
    }

    /// Reserve room for both clients, including the governor's baseline and
    /// per-VM overhead. Admission still uses the actual inventory and governor.
    static func memoryGiB(ceilingBytes: UInt64 = ResourceGovernor.shared.ceilingBytes) -> Int {
        let baseline = ResourceGovernor.baselineBytes
        let overhead = ResourceGovernor.Reservation(platform: .linux, guestRAMBytes: 0).ramBytes
        return faber_provision_ram_v1(ceilingBytes, baseline, overhead)
    }

    /// Reuse the same package and service definitions on older, mount-free
    /// Ubuntu guests. The host never interprets a guest provisioning script.
    static let upgrade = #"""
    import pathlib, subprocess, sys, yaml
    marker = pathlib.Path("/etc/faber-desktop")
    if marker.read_text().strip() != sys.argv[1]:
        raise SystemExit("Unexpected Linux guest profile.")
    if subprocess.run(["systemctl", "--user", "is-active", "--quiet",
                       "faber-mochie-" + sys.argv[1] + ".service"]).returncode == 0:
        raise SystemExit("Stop the active Mochie preview before upgrading the guest.")
    steps = yaml.safe_load(sys.argv[2])["provision"]
    if [step["mode"] for step in steps] != ["system", "user"]:
        raise SystemExit("Unexpected Linux guest provision steps.")
    for step in steps:
        prefix = ["sudo", "-n"] if step["mode"] == "system" else []
        subprocess.run(prefix + ["/bin/bash", "-c", step["script"]], check=True)
    """#

    static func render(_ desktop: LinuxDesktop, from url: URL, memoryGiB: Int) throws -> String {
        let template = try String(contentsOf: url, encoding: .utf8)
        if let missing = faber_provision_missing_v1(template, desktop.rawValue) {
            defer { faber_provision_release_v1(missing) }
            throw LiveRuntimeError.ioFailed("Update the Linux desktop template at \(url.path). Missing \(String(cString: missing)).")
        }
        guard !template.utf8.contains(0), let yaml = faber_provision_render_v1(template, desktop.rawValue, memoryGiB) else {
            throw LiveRuntimeError.ioFailed("Invalid isolated Linux desktop template.")
        }
        defer { faber_provision_release_v1(yaml) }
        return String(cString: yaml)
    }
}

/// Linux isolated VM backend powered by Lima (`limactl` / VZ or QEMU).
public struct LimaBackend: Sendable {
    public let executor: any RuntimeCommandExecutor
    public let vmRootDirectory: URL
    package var desktopTemplate: URL?

    public init(executor: any RuntimeCommandExecutor, vmRootDirectory: URL) {
        self.executor = executor
        self.vmRootDirectory = vmRootDirectory
    }

    public func probeDefaultVM() -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let lima = prober.probeTool("limactl", versionArgs: ["--version"], host: nil)
        let all = lima.available ? discoverAll() : []
        let defaultName = PlatformCapabilityMetadata.descriptor(for: LivePlatform.linux).defaultVMName
        if let match = all.first(where: { $0.vmName == defaultName })
            ?? all.first(where: { LinuxDesktopTemplate.profile($0.vmName) == nil }) {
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
                ? FaberRemediation.command(for: .linux)
                : "brew install lima && \(FaberRemediation.command(for: .linux))"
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

    static func decodeInventoryGuests<T: Decodable>(_ data: Data, as: T.Type = T.self) -> [T]? {
        guard !data.isEmpty else { return [] }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let decoder = JSONDecoder()
        if let single = try? decoder.decode(T.self, from: data) {
            return [single]
        }
        if let array = try? decoder.decode([T].self, from: data) {
            return array
        }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return [] }
        var guests: [T] = []
        for line in lines {
            guard let guest = try? decoder.decode(T.self, from: Data(line.utf8)) else {
                return nil
            }
            guests.append(guest)
        }
        return guests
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
            guard let guests = Self.decodeInventoryGuests(output.stdout, as: Lima.self) else {
                throw unavailable
            }
            let matches = guests.filter { $0.name == name }
            if namedResult && !guests.isEmpty && matches.isEmpty { throw unavailable }
            if let guest = matches.first {
                guard faber_provision_guest_memory_v1(
                    matches.count, ["running", "stopped", "paused"].contains(guest.status.lowercased()),
                    guest.memory != nil, guest.memory ?? 0
                )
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
                detail: "Install Lima (`brew install lima`) then run `\(FaberRemediation.command(for: .linux, name: vmName))`."
            )
        }

        let dir = FaberPaths.vmPlatformDirectory(.linux, vmRoot: vmRootDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let metaURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        let desktop = LinuxDesktopTemplate.profile(vmName)
        let templateRef = image?.trimmingCharacters(in: .whitespacesAndNewlines)
        let choice = faber_provision_vm_template_v1(existing != nil, desktop != nil, templateRef?.isEmpty == false)
        if choice != 0 {
            let resolvedTemplate: String = try {
                if let desktop {
                    guard choice == 2 else {
                        throw LiveRuntimeError.invalidInput("Managed Linux desktop names require the Faber template. Use a different name with --image.")
                    }
                    guard let source = desktopTemplate?.path ?? FaberPaths.resolveBundledAssetPath(relative: LinuxDesktopTemplate.asset) else {
                        throw LiveRuntimeError.ioFailed("Cannot find \(LinuxDesktopTemplate.asset).")
                    }
                    let yaml = try LinuxDesktopTemplate.render(desktop, from: URL(fileURLWithPath: source), memoryGiB: memoryGiB)
                    let path = dir.appendingPathComponent("\(vmName).yaml")
                    try yaml.write(to: path, atomically: true, encoding: .utf8)
                    return path.path
                }
                if choice == 3, let templateRef {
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
                    (checkpointable || desktop != nil) ? "--vm-type=qemu" : "--vm-type=vz",
                    "--cpus=\(cpus)",
                    "--memory=\(memoryGiB)",
                    "--disk=\(diskGiB)",
                    "--tty=false",
                ] + (checkpointable ? ["--mount-type=reverse-sshfs"] : []) + [resolvedTemplate]
            )
            commands.append(createSpec.displayString)
            try executor.executeChecked(createSpec)
        }

        if let existing {
            if checkpointable || desktop != nil {
                let verified = existing.vmType != nil
                    ? existing
                    : try inventoryGuest(name: vmName, requireBackend: true)
                guard verified?.vmType == "qemu" else {
                    throw LiveRuntimeError.ioFailed(
                        desktop != nil
                            ? "Existing Linux desktop guest '\(vmName)' is not verified as QEMU. Recreate it with Faber for QEMU + HVF."
                            : "Existing Lima guest '\(vmName)' is not verified as QEMU."
                    )
                }
            }
        } else {
            let created = try inventoryGuest(name: vmName, requireBackend: checkpointable || desktop != nil)
            let check = faber_provision_guest_setup_v1(checkpointable || desktop != nil, created?.vmType == "qemu",
                                                        created?.memoryBytes != nil, created?.memoryBytes == reservedRAM)
            if check == 1 {
                throw LiveRuntimeError.ioFailed("Lima did not confirm the requested QEMU guest and memory. Guest was not started.")
            }
            if check == 2 {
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
        if faber_provision_vm_can_start_v1(existing != nil, existing?.state == "running", existing?.state == "paused") {
            commands.append(startSpec.displayString)
            try executor.executeChecked(startSpec)
        }

        if let desktop {
            try LinuxLiveAdapter(executor: executor).verifyDesktopGuest(desktop: desktop, instance: vmName)
            if existing != nil {
                let shell = ["shell", "--workdir=/tmp", vmName, "--"]
                let probe = RuntimeCommandSpec(executable: "limactl", arguments: shell + [
                    "sh", "-c", "test -f /etc/faber-native-shell && test -f ~/.config/systemd/user/faber-shell.service"
                ])
                let status = try executor.execute(probe)
                if status.exitCode == 1 {
                    guard let source = desktopTemplate?.path ?? FaberPaths.resolveBundledAssetPath(relative: LinuxDesktopTemplate.asset) else {
                        throw LiveRuntimeError.ioFailed("Cannot find \(LinuxDesktopTemplate.asset).")
                    }
                    let yaml = try LinuxDesktopTemplate.render(desktop, from: URL(fileURLWithPath: source), memoryGiB: memoryGiB)
                    guard yaml.contains("/etc/faber-native-shell") else {
                        throw LiveRuntimeError.ioFailed("Update the installed Linux desktop template before upgrading this guest.")
                    }
                    let command = RuntimeCommandSpec(executable: "limactl", arguments: shell + [
                        "/usr/bin/python3", "-I", "-c", LinuxDesktopTemplate.upgrade, desktop.rawValue, yaml
                    ])
                    let result = try executor.execute(command)
                    guard result.exitCode == 0 else {
                        throw LiveRuntimeError.ioFailed("Could not upgrade \(vmName). Stop active previews and check guest package access and faber-shell.service.")
                    }
                    commands.append("limactl shell \(vmName) (upgrade native desktop)")
                } else if status.exitCode != 0 {
                    throw LiveRuntimeError.ioFailed("Could not inspect the Linux desktop services in \(vmName).")
                }
            }
        }

        let cli = FaberRuntimeProfile.current.cliName
        return LocalVMSetupReceipt(
            ok: true,
            platform: .linux,
            vmName: vmName,
            backend: PlatformVMBackend.lima.rawValue,
            vmRootPath: vmRootDirectory.path,
            artifactPath: metaURL.path,
            state: "running",
            commands: commands,
            nextSteps: desktop.map { profile in
                let target = "linux-\(profile.rawValue)"
                return [
                    "\(cli) target up --id \(target) --manifest faber.yaml --json",
                    "\(cli) inspect --target \(target) --json",
                ]
            } ?? [
                "\(cli) target up --id \(vmName) --platform linux --device \(vmName) --json",
                "\(cli) live snapshot --platform linux --device \(vmName) --out /tmp/linux.png",
            ],
            detail: checkpointable
                ? "Verified QEMU-backed Lima guest '\(vmName)' for checkpoints."
                : "Provisioned isolated Linux VM '\(vmName)' via Lima."
        )
    }

    public func start(vmName rawName: String) throws -> LocalVMActionReceipt {
        let vmName = try LinuxDesktopTemplate.validatedName(rawName)
        if LinuxDesktopTemplate.profile(vmName) != nil {
            let existing = try inventoryGuest(name: vmName, requireBackend: true)
            guard existing?.vmType == "qemu" else {
                throw LiveRuntimeError.ioFailed("Managed Linux desktop '\(vmName)' requires a QEMU guest. Recreate it with Faber for QEMU + HVF.")
            }
        }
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

    public func stop(vmName rawName: String) throws -> LocalVMActionReceipt {
        let vmName = try LinuxDesktopTemplate.validatedName(rawName)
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
