import CryptoKit
import Darwin
import Foundation

// MARK: - Local VM Inventory & Lifecycle Models (Decision #254)

/// Inventory record for a single local isolated VM (`macos`, `linux`, `windows`).
public struct LocalVMInfo: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let vmName: String
    public let backend: String
    public let hypervisorInstalled: Bool
    public let provisioned: Bool
    public let state: String
    public let hostIsolation: String
    public let details: String?
    public let nextStep: String?

    public init(
        platform: LivePlatform,
        vmName: String,
        backend: String,
        hypervisorInstalled: Bool,
        provisioned: Bool,
        state: String,
        hostIsolation: String = "isolated-vm",
        details: String? = nil,
        nextStep: String? = nil
    ) {
        self.platform = platform
        self.vmName = vmName
        self.backend = backend
        self.hypervisorInstalled = hypervisorInstalled
        self.provisioned = provisioned
        self.state = state
        self.hostIsolation = hostIsolation
        self.details = details
        self.nextStep = nextStep
    }
}

/// Machine-readable report returned by `faber vm status [--json]`.
public struct LocalVMStatusReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let timestamp: String
    public let hostArch: String
    public let hypervisorAvailable: Bool
    public let vmRootPath: String
    public let vms: [LocalVMInfo]

    public init(
        ok: Bool = true,
        timestamp: String = ISO8601DateFormatter().string(from: Date()),
        hostArch: String,
        hypervisorAvailable: Bool,
        vmRootPath: String,
        vms: [LocalVMInfo]
    ) {
        self.ok = ok
        self.timestamp = timestamp
        self.hostArch = hostArch
        self.hypervisorAvailable = hypervisorAvailable
        self.vmRootPath = vmRootPath
        self.vms = vms
    }
}

/// Machine-readable report returned by `faber vm list [--json]`.
public struct LocalVMListReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let vmRootPath: String
    public let vms: [LocalVMInfo]

    public init(ok: Bool = true, vmRootPath: String, vms: [LocalVMInfo]) {
        self.ok = ok
        self.vmRootPath = vmRootPath
        self.vms = vms
    }
}

/// Persisted declarative configuration for a local QEMU+HVF Windows 11 ARM64 VM under `~/.faber/vms/windows/`.
public struct LocalWindowsVMConfig: Codable, Equatable, Hashable, Sendable {
    public let vmName: String
    public let diskImagePath: String
    public let isoPath: String?
    public let firmwarePath: String?
    public let cpus: Int
    public let memoryMiB: Int
    public let sshPort: Int
    public let arch: String
    public let accelerator: String

    public init(
        vmName: String = "faber-windows",
        diskImagePath: String,
        isoPath: String? = nil,
        firmwarePath: String? = nil,
        cpus: Int = 4,
        memoryMiB: Int = 8192,
        sshPort: Int = 2222,
        arch: String = "aarch64",
        accelerator: String = "hvf"
    ) {
        self.vmName = vmName
        self.diskImagePath = diskImagePath
        self.isoPath = isoPath
        self.firmwarePath = firmwarePath
        self.cpus = cpus
        self.memoryMiB = memoryMiB
        self.sshPort = sshPort
        self.arch = arch
        self.accelerator = accelerator
    }
}

/// Machine-readable receipt returned by `faber vm setup <macos|linux|windows> [--json]`.
public struct LocalVMSetupReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let platform: LivePlatform
    public let vmName: String
    public let backend: String
    public let vmRootPath: String
    public let artifactPath: String?
    public let state: String
    public let commands: [String]
    public let nextSteps: [String]
    public let detail: String
    public let isoResolution: WindowsISOResolution?

    public init(
        ok: Bool = true,
        platform: LivePlatform,
        vmName: String,
        backend: String,
        vmRootPath: String,
        artifactPath: String? = nil,
        state: String,
        commands: [String] = [],
        nextSteps: [String] = [],
        detail: String,
        isoResolution: WindowsISOResolution? = nil
    ) {
        self.ok = ok
        self.platform = platform
        self.vmName = vmName
        self.backend = backend
        self.vmRootPath = vmRootPath
        self.artifactPath = artifactPath
        self.state = state
        self.commands = commands
        self.nextSteps = nextSteps
        self.detail = detail
        self.isoResolution = isoResolution
    }
}

/// Machine-readable receipt returned by `faber vm start|stop <platform> [--json]`.
public struct LocalVMActionReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let action: String
    public let platform: LivePlatform
    public let vmName: String
    public let backend: String
    public let state: String
    public let commands: [String]
    public let detail: String

    public init(
        ok: Bool = true,
        action: String,
        platform: LivePlatform,
        vmName: String,
        backend: String,
        state: String,
        commands: [String] = [],
        detail: String
    ) {
        self.ok = ok
        self.action = action
        self.platform = platform
        self.vmName = vmName
        self.backend = backend
        self.state = state
        self.commands = commands
        self.detail = detail
    }
}

// Re-check the file's identity as well as its contents before escalation or
// cleanup. A new guest may replace the old file while shutdown is in progress.
private enum QEMUPIDFile: Equatable {
    case missing, invalid
    case guest(pid_t, dev_t, ino_t)

    static func read(_ url: URL) -> Self {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return errno == ENOENT ? .missing : .invalid }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), (1...32).contains(info.st_size) else { return .invalid }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size))
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard count == bytes.count, let pid = pid_t(text), pid > 1, pid != getpid() else { return .invalid }
        return .guest(pid, info.st_dev, info.st_ino)
    }
}

// Only ESRCH from signal 0 proves the PID no longer exists. The seam keeps
// escalation and PID-reuse tests deterministic without signalling real processes.
protocol QEMUProcessControl: Sendable {
    func signal(_ pid: pid_t, _ value: Int32) -> Int32
    func owns(_ pid: pid_t, pidFile: URL) -> Bool
    func quit(_ pid: pid_t, socketURL: URL) -> Bool
    func pause()
}

private struct LocalQEMUProcessControl: QEMUProcessControl {
    let executor: any RuntimeCommandExecutor

    func signal(_ pid: pid_t, _ value: Int32) -> Int32 {
        #if FABER_APP_STORE
        return EPERM
        #else
        return kill(pid, value) == 0 ? 0 : errno
        #endif
    }

    func pause() { Thread.sleep(forTimeInterval: 0.1) }

    func owns(_ pid: pid_t, pidFile: URL) -> Bool {
        #if FABER_APP_STORE
        return false
        #else
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0,
              String(decoding: path.prefix(Int(length)), as: UTF8.self).hasSuffix("/qemu-system-aarch64")
        else { return false }
        // A stale pid file may point at a different guest using the same QEMU binary.
        let spec = RuntimeCommandSpec(executable: "/bin/ps", arguments: ["-ww", "-p", String(pid), "-o", "command="])
        guard let out = try? executor.execute(spec), out.exitCode == 0 else { return false }
        let command = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return (command + " ").contains(" -pidfile " + pidFile.path + " ")
        #endif
    }

    func quit(_ pid: pid_t, socketURL: URL) -> Bool {
        #if FABER_APP_STORE
        return false
        #else
        // A legacy QEMU may have no monitor. Never let a stalled monitor block
        // the bounded signal path, or send a quit request to a different peer.
        var address = sockaddr_un()
        let bytes = Array(socketURL.path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { return false }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        var peer = pid_t()
        var length = socklen_t(MemoryLayout.size(ofValue: peer))
        guard connected == 0, getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &length) == 0, peer == pid else {
            return false
        }
        let request = Data("{\"execute\":\"qmp_capabilities\"}\r\n{\"execute\":\"quit\"}\r\n".utf8)
        return request.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) == $0.count }
        #endif
    }
}

// MARK: - LocalVMManager

/// Orchestrates local-first isolated VMs on the current Mac across `macos` (`tart` / VZ),
/// `linux` (`limactl` / VZ), and `windows` (QEMU+HVF / UTM) per Decision #254.
public struct LocalVMManager: Sendable {
    public static let supportedPlatforms: [LivePlatform] = [.macos, .linux, .windows]
    public static let defaultMacOSImage = "ghcr.io/cirruslabs/macos-sequoia-base:latest"

    public let executor: any RuntimeCommandExecutor
    public let vmRootDirectory: URL
    public let windowsISOResolver: WindowsISOResolver
    var qemu: any QEMUProcessControl

    public static var defaultVMRootDirectory: URL {
        if let env = ProcessInfo.processInfo.environment["FABER_VM_ROOT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".faber", isDirectory: true)
            .appendingPathComponent("vms", isDirectory: true)
    }

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        vmRootDirectory: URL? = nil,
        windowsISOResolver: WindowsISOResolver = WindowsISOResolver()
    ) {
        self.executor = executor
        self.vmRootDirectory = (vmRootDirectory ?? Self.defaultVMRootDirectory).standardizedFileURL
        self.windowsISOResolver = windowsISOResolver
        self.qemu = LocalQEMUProcessControl(executor: executor)
    }

    public static func defaultVMName(for platform: LivePlatform) -> String {
        switch platform {
        case .macos: return MacOSLiveAdapter.defaultVMName
        case .linux: return LinuxLiveAdapter.defaultInstanceName
        case .windows: return "faber-windows"
        default: return "faber-\(platform.rawValue)"
        }
    }

    public static func validateVMPlatform(_ platform: LivePlatform) throws -> LivePlatform {
        guard supportedPlatforms.contains(platform) else {
            throw LiveRuntimeError.invalidInput(
                "VM lifecycle currently targets desktop platforms: macos, linux, windows (got '\(platform.rawValue)')."
            )
        }
        return platform
    }

    // MARK: - Status & Inventory

    public func status() -> LocalVMStatusReport {
        let prober = ToolProber(executor: executor)
        let vz = prober.probeVirtualizationFramework(host: nil)
        let vms = [
            probeMacOSDefaultVM(vzAvailable: vz.available),
            probeLinuxDefaultVM(),
            probeWindowsDefaultVM(hvAvailable: vz.available),
        ]
        #if arch(arm64)
        let hostArch = "arm64"
        #else
        let hostArch = "x86_64"
        #endif
        return LocalVMStatusReport(
            ok: true,
            hostArch: hostArch,
            hypervisorAvailable: vz.available,
            vmRootPath: vmRootDirectory.path,
            vms: vms
        )
    }

    public func list() -> LocalVMListReport {
        let prober = ToolProber(executor: executor)
        let vz = prober.probeVirtualizationFramework(host: nil)
        var discovered: [LocalVMInfo] = []

        let macDiscovered = discoverAllTartVMs()
        if macDiscovered.isEmpty {
            discovered.append(probeMacOSDefaultVM(vzAvailable: vz.available))
        } else {
            discovered.append(contentsOf: macDiscovered)
        }

        let linuxDiscovered = discoverAllLimaVMs()
        if linuxDiscovered.isEmpty {
            discovered.append(probeLinuxDefaultVM())
        } else {
            discovered.append(contentsOf: linuxDiscovered)
        }

        let winDiscovered = discoverAllWindowsVMs(hvAvailable: vz.available)
        if winDiscovered.isEmpty {
            discovered.append(probeWindowsDefaultVM(hvAvailable: vz.available))
        } else {
            discovered.append(contentsOf: winDiscovered)
        }

        return LocalVMListReport(
            ok: true,
            vmRootPath: vmRootDirectory.path,
            vms: discovered
        )
    }

    // MARK: - Setup / Start / Stop

    public func setup(
        platform rawPlatform: LivePlatform,
        name: String? = nil,
        image: String? = nil,
        cpus: Int = 4,
        memoryGiB: Int = 8,
        diskGiB: Int = 64,
        resolveOnly: Bool = false,
        fetchISO: Bool = false
    ) throws -> LocalVMSetupReceipt {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let vmName = try name.map(RuntimeInputSanitizer.validateDeviceIdentifier)
            ?? Self.defaultVMName(for: platform)
        let cleanCPUs = max(1, min(16, cpus))
        let cleanMemGiB = max(2, min(64, memoryGiB))
        let cleanDiskGiB = max(16, min(512, diskGiB))

        switch platform {
        case .macos:
            return try setupMacOS(
                vmName: vmName,
                image: image,
                cpus: cleanCPUs,
                memoryGiB: cleanMemGiB
            )
        case .linux:
            return try setupLinux(
                vmName: vmName,
                image: image,
                cpus: cleanCPUs,
                memoryGiB: cleanMemGiB,
                diskGiB: cleanDiskGiB
            )
        case .windows:
            return try setupWindows(
                vmName: vmName,
                isoPath: image,
                cpus: cleanCPUs,
                memoryGiB: cleanMemGiB,
                diskGiB: cleanDiskGiB,
                resolveOnly: resolveOnly,
                fetchISO: fetchISO
            )
        default:
            throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
        }
    }

    public func start(platform rawPlatform: LivePlatform, name: String? = nil) throws -> LocalVMActionReceipt {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let vmName = try name.map(RuntimeInputSanitizer.validateDeviceIdentifier)
            ?? Self.defaultVMName(for: platform)

        switch platform {
        case .macos:
            let macAdapter = MacOSLiveAdapter(executor: executor)
            _ = try macAdapter.start(options: LiveStartOptions(device: vmName))
            return LocalVMActionReceipt(
                ok: true,
                action: "start",
                platform: .macos,
                vmName: vmName,
                backend: "tart",
                state: "running",
                commands: ["tart run --no-graphics \(vmName)"],
                detail: "Started isolated macOS VM '\(vmName)'."
            )
        case .linux:
            let linuxAdapter = LinuxLiveAdapter(executor: executor)
            let startSpec = try linuxAdapter.buildStartCommand(instance: vmName, host: nil)
            _ = try linuxAdapter.start(options: LiveStartOptions(device: vmName))
            return LocalVMActionReceipt(
                ok: true,
                action: "start",
                platform: .linux,
                vmName: vmName,
                backend: "lima",
                state: "running",
                commands: [startSpec.displayString],
                detail: "Started isolated Linux VM '\(vmName)' via Lima."
            )
        case .windows:
            return try startWindowsVM(vmName: vmName)
        default:
            throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
        }
    }

    public func stop(platform rawPlatform: LivePlatform, name: String? = nil) throws -> LocalVMActionReceipt {
        let platform = try Self.validateVMPlatform(rawPlatform)
        let vmName = try name.map(RuntimeInputSanitizer.validateDeviceIdentifier)
            ?? Self.defaultVMName(for: platform)

        switch platform {
        case .macos:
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
                backend: "tart",
                state: "stopped",
                commands: [stopSpec.displayString],
                detail: "Stopped isolated macOS VM '\(vmName)'."
            )
        case .linux:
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
                backend: "lima",
                state: "stopped",
                commands: [stopSpec.displayString],
                detail: "Stopped isolated Linux VM '\(vmName)'."
            )
        case .windows:
            return try stopWindowsVM(vmName: vmName)
        default:
            throw LiveRuntimeError.invalidInput("Unsupported VM platform '\(platform.rawValue)'.")
        }
    }

    // MARK: - Private Provisioning Helpers

    private func setupMacOS(
        vmName: String,
        image: String?,
        cpus: Int,
        memoryGiB: Int
    ) throws -> LocalVMSetupReceipt {
        let prober = ToolProber(executor: executor)
        guard prober.probeTool("tart", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .macos,
                tool: "tart",
                detail: "Install Tart (`brew install cirruslabs/cli/tart`) and provision '\(vmName)' with `tart clone \(Self.defaultMacOSImage) \(vmName)`."
            )
        }

        let dir = vmRootDirectory.appendingPathComponent("macos", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let metaURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        let existing = discoverAllTartVMs()
        if !existing.contains(where: { $0.vmName == vmName }) {
            let sourceImage = image?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedImage = (sourceImage?.isEmpty == false) ? sourceImage! : Self.defaultMacOSImage
            let cloneSpec = RuntimeCommandSpec(executable: "tart", arguments: ["clone", resolvedImage, vmName])
            commands.append(cloneSpec.displayString)
            try executor.executeChecked(cloneSpec)

            let memMB = memoryGiB * 1024
            let setSpec = RuntimeCommandSpec(
                executable: "tart",
                arguments: ["set", vmName, "--cpu", "\(cpus)", "--memory", "\(memMB)"]
            )
            commands.append(setSpec.displayString)
            _ = try? executor.execute(setSpec)
        }

        let metaPayload: [String: String] = [
            "platform": "macos",
            "vmName": vmName,
            "backend": "tart",
            "cpus": "\(cpus)",
            "memoryGiB": "\(memoryGiB)",
        ]
        if let encoded = try? JSONSerialization.data(withJSONObject: metaPayload, options: [.prettyPrinted, .sortedKeys]) {
            try? encoded.write(to: metaURL, options: .atomic)
        }

        return LocalVMSetupReceipt(
            ok: true,
            platform: .macos,
            vmName: vmName,
            backend: "tart",
            vmRootPath: vmRootDirectory.path,
            artifactPath: metaURL.path,
            state: "provisioned",
            commands: commands,
            nextSteps: ["faber vm start macos"],
            detail: "Provisioned isolated macOS VM '\(vmName)' via Tart."
        )
    }

    private func setupLinux(
        vmName: String,
        image: String?,
        cpus: Int,
        memoryGiB: Int,
        diskGiB: Int
    ) throws -> LocalVMSetupReceipt {
        let prober = ToolProber(executor: executor)
        guard prober.probeTool("limactl", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .linux,
                tool: "limactl",
                detail: "Install Lima (`brew install lima`) then run `faber vm setup linux`."
            )
        }

        let dir = vmRootDirectory.appendingPathComponent("linux", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let metaURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        let existing = discoverAllLimaVMs().first(where: { $0.vmName == vmName })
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
                    "--vm-type=vz",
                    "--cpus=\(cpus)",
                    "--memory=\(memoryGiB)",
                    "--disk=\(diskGiB)",
                    "--tty=false",
                    resolvedTemplate,
                ]
            )
            commands.append(createSpec.displayString)
            try executor.executeChecked(createSpec)
        }

        let startSpec = try LinuxLiveAdapter(executor: executor).buildStartCommand(instance: vmName, host: nil)
        if existing?.state != "running" {
            commands.append(startSpec.displayString)
            try executor.executeChecked(startSpec)
        }

        let metaPayload: [String: String] = [
            "platform": "linux",
            "vmName": vmName,
            "backend": "lima",
            "cpus": "\(cpus)",
            "memoryGiB": "\(memoryGiB)",
            "diskGiB": "\(diskGiB)",
        ]
        if let encoded = try? JSONSerialization.data(withJSONObject: metaPayload, options: [.prettyPrinted, .sortedKeys]) {
            try? encoded.write(to: metaURL, options: .atomic)
        }

        return LocalVMSetupReceipt(
            ok: true,
            platform: .linux,
            vmName: vmName,
            backend: "lima",
            vmRootPath: vmRootDirectory.path,
            artifactPath: metaURL.path,
            state: "running",
            commands: commands,
            nextSteps: ["faber live snapshot --platform linux --out /tmp/linux.png"],
            detail: "Provisioned and verified isolated Linux VM '\(vmName)' via Lima (VZ)."
        )
    }

    private func setupWindows(
        vmName: String,
        isoPath: String?,
        cpus: Int,
        memoryGiB: Int,
        diskGiB: Int,
        resolveOnly: Bool = false,
        fetchISO: Bool = false
    ) throws -> LocalVMSetupReceipt {
        let cleanedOverrideISO: String? = isoPath?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false ? URL(fileURLWithPath: isoPath!).standardizedFileURL.path : nil

        if resolveOnly {
            if let cleanedOverrideISO {
                guard FileManager.default.fileExists(atPath: cleanedOverrideISO) else {
                    throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO not found at '\(cleanedOverrideISO)'.")
                }
                return LocalVMSetupReceipt(
                    ok: true,
                    platform: .windows,
                    vmName: vmName,
                    backend: "qemu-hvf",
                    vmRootPath: vmRootDirectory.path,
                    artifactPath: cleanedOverrideISO,
                    state: "dry-run",
                    commands: [],
                    nextSteps: ["faber vm setup windows --iso \(cleanedOverrideISO)"],
                    detail: "Dry-run verified local Windows 11 ARM64 ISO at '\(cleanedOverrideISO)'."
                )
            }
            let resolution = try windowsISOResolver.resolveOfficialARM64ISO()
            let sizeText = resolution.contentLength.map {
                String(format: "%.2f GiB", Double($0) / 1_073_741_824.0)
            } ?? "unknown size"
            return LocalVMSetupReceipt(
                ok: true,
                platform: .windows,
                vmName: vmName,
                backend: "qemu-hvf",
                vmRootPath: vmRootDirectory.path,
                artifactPath: nil,
                state: "resolved",
                commands: [],
                nextSteps: [
                    "faber vm setup windows",
                    "faber vm setup windows --iso /path/to/Win11_ARM64.iso",
                ],
                detail: "Resolved official Microsoft \(resolution.edition) ISO '\(resolution.fileName)' (\(sizeText), HTTP \(resolution.httpStatus)).",
                isoResolution: resolution
            )
        }

        let prober = ToolProber(executor: executor)
        let qemu = prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil)
        let qemuImg = prober.probeTool("qemu-img", versionArgs: ["--version"], host: nil)
        let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)

        guard qemu.available || utm.available else {
            throw LiveRuntimeError.missingTool(
                platform: .windows,
                tool: "qemu-system-aarch64",
                detail: "Install QEMU + HVF (`brew install qemu`) or UTM (`brew install --cask utm`) for local Windows 11 ARM64 VMs."
            )
        }

        let dir = vmRootDirectory.appendingPathComponent("windows", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let diskURL = dir.appendingPathComponent("\(vmName).qcow2", isDirectory: false)
        let configURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        if utm.available, discoverUTMVMs().contains(where: { $0.vmName == vmName }) {
            return LocalVMSetupReceipt(
                ok: true,
                platform: .windows,
                vmName: vmName,
                backend: "utm",
                vmRootPath: vmRootDirectory.path,
                artifactPath: configURL.path,
                state: "provisioned",
                commands: commands,
                nextSteps: ["faber vm start windows"],
                detail: "Detected existing UTM Windows 11 ARM64 VM '\(vmName)'."
            )
        }

        var cleanedISO = cleanedOverrideISO
        var isoResolution: WindowsISOResolution?

        if let cleanedISO, !FileManager.default.fileExists(atPath: cleanedISO) {
            throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO not found at '\(cleanedISO)'.")
        }

        if cleanedISO == nil && fetchISO {
            let resolved = try windowsISOResolver.resolveOfficialARM64ISO()
            isoResolution = resolved
            let downloadedURL = try windowsISOResolver.downloadISO(resolved, into: dir)
            cleanedISO = downloadedURL.path
            commands.append("curl -fSL -C - -o \(downloadedURL.path) \(resolved.downloadURL)")
        } else if cleanedISO == nil, let cachedISO = findCachedWindowsISO(in: dir) {
            cleanedISO = cachedISO
        }

        if qemuImg.available, !FileManager.default.fileExists(atPath: diskURL.path) {
            let imgSpec = RuntimeCommandSpec(
                executable: "qemu-img",
                arguments: ["create", "-f", "qcow2", diskURL.path, "\(diskGiB)G"]
            )
            commands.append(imgSpec.displayString)
            try executor.executeChecked(imgSpec)
        }

        let firmware = findAArch64UEFIFirmware()
        let config = LocalWindowsVMConfig(
            vmName: vmName,
            diskImagePath: diskURL.path,
            isoPath: cleanedISO,
            firmwarePath: firmware,
            cpus: cpus,
            memoryMiB: memoryGiB * 1024,
            sshPort: 2222
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let cfgData = try encoder.encode(config)
        try cfgData.write(to: configURL, options: .atomic)

        if let autounattendSrc = Self.resolveBundledAssetPath(relative: "stacks/windows/Autounattend.xml") {
            let unattendDest = dir.appendingPathComponent("Autounattend.xml", isDirectory: false)
            _ = try? FileManager.default.removeItem(at: unattendDest)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: autounattendSrc), to: unattendDest)
        }

        var nextSteps: [String] = []
        let detail: String
        if cleanedISO == nil {
            nextSteps.append("Run 'faber vm setup windows' to auto-fetch the official Microsoft Windows 11 ARM64 ISO, or pass --iso /path/to/Win11_ARM64.iso")
            nextSteps.append("Or create VM '\(vmName)' in UTM and install OpenSSH + faber-win-agent.ps1")
            detail = "Initialized local QEMU+HVF Windows 11 ARM64 workspace at '\(dir.path)'; run 'faber vm setup windows' to auto-fetch the official Microsoft Windows 11 ARM64 ISO or pass '--iso'."
        } else {
            nextSteps.append("faber vm start windows")
            detail = "Configured local QEMU+HVF Windows 11 ARM64 VM '\(vmName)' with disk '\(diskURL.path)' and ISO '\(cleanedISO!)'."
        }

        return LocalVMSetupReceipt(
            ok: true,
            platform: .windows,
            vmName: vmName,
            backend: "qemu-hvf",
            vmRootPath: vmRootDirectory.path,
            artifactPath: configURL.path,
            state: "provisioned",
            commands: commands,
            nextSteps: nextSteps,
            detail: detail,
            isoResolution: isoResolution
        )
    }

    private func startWindowsVM(vmName: String) throws -> LocalVMActionReceipt {
        let prober = ToolProber(executor: executor)
        let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)
        if utm.available, discoverUTMVMs().contains(where: { $0.vmName == vmName }) {
            let startSpec = RuntimeCommandSpec(executable: "utmctl", arguments: ["start", vmName])
            try executor.executeChecked(startSpec)
            return LocalVMActionReceipt(
                ok: true,
                action: "start",
                platform: .windows,
                vmName: vmName,
                backend: "utm",
                state: "running",
                commands: [startSpec.displayString],
                detail: "Started local UTM Windows 11 ARM64 VM '\(vmName)'."
            )
        }

        let cfgURL = vmRootDirectory
            .appendingPathComponent("windows", isDirectory: true)
            .appendingPathComponent("\(vmName).json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: cfgURL.path),
              let cfgData = try? Data(contentsOf: cfgURL),
              let cfg = try? JSONDecoder().decode(LocalWindowsVMConfig.self, from: cfgData) else {
            throw LiveRuntimeError.invalidInput(
                "No local Windows 11 ARM64 VM '\(vmName)' provisioned — run 'faber vm setup windows --image <Win11_ARM64.iso>' (or configure optional SSH host in ~/.config/faber/runners.json)."
            )
        }

        guard prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .windows,
                tool: "qemu-system-aarch64",
                detail: "Install QEMU (`brew install qemu`) or UTM (`brew install --cask utm`)."
            )
        }

        guard FileManager.default.fileExists(atPath: cfg.diskImagePath) else {
            throw LiveRuntimeError.ioFailed("Missing QEMU disk image at '\(cfg.diskImagePath)'; re-run 'faber vm setup windows'.")
        }

        var args: [String] = [
            "-M", "virt",
            "-accel", cfg.accelerator,
            "-cpu", "host",
            "-smp", "\(cfg.cpus)",
            "-m", "\(cfg.memoryMiB)",
            "-device", "qemu-xhci",
            "-device", "usb-kbd",
            "-device", "usb-tablet",
            "-device", "ramfb",
            "-drive", "if=virtio,file=\(cfg.diskImagePath),format=qcow2",
            "-netdev", "user,id=net0,hostfwd=tcp:127.0.0.1:\(cfg.sshPort)-:22",
            "-device", "virtio-net-pci,netdev=net0",
            "-display", "none",
            "-daemonize",
        ]
        if let fw = cfg.firmwarePath, FileManager.default.fileExists(atPath: fw) {
            args.insert(contentsOf: ["-bios", fw], at: 0)
        }
        if let iso = cfg.isoPath, FileManager.default.fileExists(atPath: iso) {
            args.append(contentsOf: ["-cdrom", iso])
        }
        let pidURL = vmRootDirectory
            .appendingPathComponent("windows", isDirectory: true)
            .appendingPathComponent("\(vmName).pid", isDirectory: false)
        let monitor = try qmpSocket(for: pidURL)
        args.append(contentsOf: ["-pidfile", pidURL.path, "-qmp", "unix:\(monitor.path),server=on,wait=off"])

        let spec = RuntimeCommandSpec(executable: "qemu-system-aarch64", arguments: args)
        try executor.executeChecked(spec)
        return LocalVMActionReceipt(
            ok: true,
            action: "start",
            platform: .windows,
            vmName: vmName,
            backend: "qemu-hvf",
            state: "running",
            commands: [spec.displayString],
            detail: "Started local QEMU+HVF Windows 11 ARM64 VM '\(vmName)' (forwarded SSH 127.0.0.1:\(cfg.sshPort))."
        )
    }

    func qmpSocket(for pidFile: URL) throws -> URL {
        // The daemon and CLI can have different TMPDIR overrides. Use the same
        // private Darwin directory and a fixed-length name for long VM roots.
        var bytes = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &bytes, bytes.count)
        guard count > 1, count <= bytes.count else {
            throw LiveRuntimeError.ioFailed("Cannot resolve the QEMU monitor directory.")
        }
        let path = String(decoding: bytes.prefix(count - 1), as: UTF8.self)
        let digest = SHA256.hash(data: Data(pidFile.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("faber-\(digest).qmp")
        guard url.path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            throw LiveRuntimeError.ioFailed("QEMU monitor path exceeds the system socket limit.")
        }
        return url
    }

    private func stopWindowsVM(vmName: String) throws -> LocalVMActionReceipt {
        let prober = ToolProber(executor: executor)
        let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)
        if utm.available, discoverUTMVMs().contains(where: { $0.vmName == vmName }) {
            let stopSpec = RuntimeCommandSpec(executable: "utmctl", arguments: ["stop", vmName])
            try executor.executeChecked(stopSpec)
            let statusSpec = RuntimeCommandSpec(executable: "utmctl", arguments: ["status", vmName])
            let status = try executor.executeChecked(statusSpec)
            let stopped = status.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "stopped"
            return LocalVMActionReceipt(
                ok: stopped, action: "stop", platform: .windows, vmName: vmName, backend: "utm",
                state: stopped ? "stopped" : "unknown", commands: [stopSpec.displayString, statusSpec.displayString],
                detail: stopped ? "Stopped local UTM Windows VM '\(vmName)'." : "UTM did not confirm shutdown of '\(vmName)'."
            )
        }

        return try stopQEMU(vmName: vmName, expectedPID: nil)
    }

    /// The adapter's requested device and the default inventory row need not
    /// identify the guest serving its SSH connection. Only claim a managed
    /// QEMU guest when its actual listener and owned pidfile agree.
    package func windowsGuest(forwardedHost: String) throws -> (name: String, pid: pid_t) {
        let endpoint = try SSHConnectionSpec.parse(forwardedHost)
        let unknown = LiveRuntimeError.ioFailed("Cannot verify the Windows guest serving the forwarded endpoint.")
        guard inet_addr(endpoint.host) == INADDR_LOOPBACK.bigEndian, let port = endpoint.port else { throw unknown }
        let spec = RuntimeCommandSpec(executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-a", "-iTCP@\(endpoint.host):\(port)", "-sTCP:LISTEN", "-Fp"])
        let result = try executor.execute(spec)
        let owners = result.stdoutString.split(whereSeparator: \.isNewline).filter { $0.first == "p" }
        guard result.exitCode == 0, owners.count == 1, let pid = pid_t(owners[0].dropFirst()),
              pid > 1, pid != getpid(), qemu.signal(pid, 0) == 0 else { throw unknown }
        let dir = vmRootDirectory.appendingPathComponent("windows")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let matches = files.filter { file in
            guard file.pathExtension == "pid", case .guest(pid, _, _) = QEMUPIDFile.read(file) else { return false }
            return qemu.owns(pid, pidFile: file)
        }
        guard matches.count == 1, let file = matches.first else { throw unknown }
        return (try RuntimeInputSanitizer.validateDeviceIdentifier(file.deletingPathExtension().lastPathComponent), pid)
    }

    /// A daemon session selected a specific QEMU process. Never rediscover
    /// its backend by name, which could select a different guest in UTM.
    package func stopWindowsQEMU(vmName: String, expectedPID: pid_t) throws -> LocalVMActionReceipt {
        try stopQEMU(vmName: RuntimeInputSanitizer.validateDeviceIdentifier(vmName), expectedPID: expectedPID)
    }

    private func stopQEMU(vmName: String, expectedPID: pid_t?) throws -> LocalVMActionReceipt {
        let pidURL = vmRootDirectory.appendingPathComponent("windows/\(vmName).pid")
        var commands: [String] = []
        func receipt(_ ok: Bool, _ detail: String) -> LocalVMActionReceipt {
            LocalVMActionReceipt(ok: ok, action: "stop", platform: .windows, vmName: vmName, backend: "qemu-hvf",
                                 state: ok ? "stopped" : "unknown", commands: commands, detail: detail)
        }
        let original = QEMUPIDFile.read(pidURL)
        guard case let .guest(pid, _, _) = original else {
            return receipt(false, "Missing or invalid PID for '\(vmName)'. Cannot verify shutdown.")
        }
        guard expectedPID == nil || expectedPID == pid else {
            return receipt(false, "The registered session no longer owns this guest. No signals sent.")
        }
        func verifiedExit() -> LocalVMActionReceipt {
            // QEMU may unlink its own file. Never remove a new guest's PID.
            let current = QEMUPIDFile.read(pidURL)
            if current != .missing {
                guard current == original else {
                    return receipt(false, "PID changed during shutdown of '\(vmName)'.")
                }
                guard unlink(pidURL.path) == 0 || errno == ENOENT else {
                    return receipt(false, "Verified exit of PID \(pid), but could not remove its PID file.")
                }
            }
            return receipt(true, "Verified exit of local QEMU Windows VM '\(vmName)' (pid \(pid)).")
        }

        for signal in [SIGTERM, SIGKILL] {
            let probe = qemu.signal(pid, 0)
            if probe == ESRCH { return verifiedExit() }
            guard probe == 0, qemu.owns(pid, pidFile: pidURL), QEMUPIDFile.read(pidURL) == original else {
                if qemu.signal(pid, 0) == ESRCH { return verifiedExit() }
                return receipt(false, "Cannot verify that PID \(pid) belongs to '\(vmName)'. No further signals sent.")
            }
            commands.append("kill -\(signal == SIGTERM ? "TERM" : "KILL") \(pid)")
            let error = qemu.signal(pid, signal)
            if error != 0 {
                if qemu.signal(pid, 0) == ESRCH { return verifiedExit() }
                return receipt(false, "Failed to signal PID \(pid) (errno \(error)). Shutdown unverified.")
            }
            if signal == SIGTERM, let monitor = try? qmpSocket(for: pidURL), qemu.quit(pid, socketURL: monitor) {
                commands.append("QMP quit")
            }
            // Up to five seconds of grace, then one second for a forced exit.
            let polls = signal == SIGTERM
                ? QualifiedDesktopDrivers.sigtermPolls
                : QualifiedDesktopDrivers.sigkillPolls
            for _ in 0..<polls {
                qemu.pause()
                let state = qemu.signal(pid, 0)
                if state == ESRCH { return verifiedExit() }
                guard state == 0 else {
                    return receipt(false, "Cannot verify exit of PID \(pid) (errno \(state)).")
                }
            }
        }
        return receipt(false, "QEMU PID \(pid) is still alive after SIGKILL. Retained the PID file.")
    }

    // MARK: - Discovery & Probe Helpers

    public func probeMacOSDefaultVM(vzAvailable: Bool? = nil) -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let vzOK = vzAvailable ?? prober.probeVirtualizationFramework(host: nil).available
        let tart = prober.probeTool("tart", versionArgs: ["--version"], host: nil)
        let all = tart.available ? discoverAllTartVMs() : []
        if let match = all.first(where: { $0.vmName == MacOSLiveAdapter.defaultVMName }) ?? all.first {
            return match
        }
        return LocalVMInfo(
            platform: .macos,
            vmName: MacOSLiveAdapter.defaultVMName,
            backend: "tart",
            hypervisorInstalled: tart.available && vzOK,
            provisioned: false,
            state: tart.available ? "not-provisioned" : "missing-hypervisor",
            details: tart.available
                ? "Tart installed; '\(MacOSLiveAdapter.defaultVMName)' not cloned yet."
                : "Virtualization.framework \(vzOK ? "present" : "unavailable"); Tart not installed.",
            nextStep: tart.available
                ? "faber vm setup macos"
                : "brew install cirruslabs/cli/tart && faber vm setup macos"
        )
    }

    public func probeLinuxDefaultVM() -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let lima = prober.probeTool("limactl", versionArgs: ["--version"], host: nil)
        let all = lima.available ? discoverAllLimaVMs() : []
        if let match = all.first(where: { $0.vmName == LinuxLiveAdapter.defaultInstanceName }) ?? all.first {
            return match
        }
        return LocalVMInfo(
            platform: .linux,
            vmName: LinuxLiveAdapter.defaultInstanceName,
            backend: "lima",
            hypervisorInstalled: lima.available,
            provisioned: false,
            state: lima.available ? "not-provisioned" : "missing-hypervisor",
            details: lima.available
                ? "Lima installed; '\(LinuxLiveAdapter.defaultInstanceName)' not created yet."
                : "Lima (limactl) not installed.",
            nextStep: lima.available
                ? "faber vm setup linux"
                : "brew install lima && faber vm setup linux"
        )
    }

    public func probeWindowsDefaultVM(hvAvailable: Bool? = nil) -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let hvOK = hvAvailable ?? prober.probeVirtualizationFramework(host: nil).available
        let qemu = prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil)
        let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)
        let hypervisorReady = (qemu.available && hvOK) || utm.available
        let all = discoverAllWindowsVMs(hvAvailable: hvOK)
        if let match = all.first(where: { $0.vmName == "faber-windows" }) ?? all.first {
            return match
        }
        let winDir = vmRootDirectory.appendingPathComponent("windows", isDirectory: true)
        let cachedISO = findCachedWindowsISO(in: winDir)
        let isoNote = cachedISO.map { " Cached ISO: \(URL(fileURLWithPath: $0).lastPathComponent)." } ?? " Official Microsoft Windows 11 ARM64 ISO auto-fetch ready."
        return LocalVMInfo(
            platform: .windows,
            vmName: "faber-windows",
            backend: utm.available && !qemu.available ? "utm" : "qemu-hvf",
            hypervisorInstalled: hypervisorReady,
            provisioned: false,
            state: hypervisorReady ? "not-provisioned" : "missing-hypervisor",
            details: qemu.available
                ? "QEMU+HVF installed; local Windows 11 ARM64 VM image not provisioned yet.\(isoNote)"
                : "QEMU/UTM not installed.\(isoNote)",
            nextStep: hypervisorReady
                ? "faber vm setup windows"
                : "brew install qemu && faber vm setup windows"
        )
    }

    private func discoverAllTartVMs() -> [LocalVMInfo] {
        let spec = RuntimeCommandSpec(executable: "tart", arguments: ["list"])
        guard let out = try? executor.execute(spec), out.exitCode == 0 else {
            return []
        }
        var items: [LocalVMInfo] = []
        for rawLine in out.stdoutString.split(whereSeparator: \.isNewline) {
            let cols = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard cols.count >= 2 else { continue }
            let name = (cols[0].lowercased() == "local" || cols[0].lowercased() == "oci") ? cols[1] : cols[0]
            let lowerLine = rawLine.lowercased()
            if name.lowercased() == "name" || name.lowercased() == "source" { continue }
            let state = lowerLine.contains("running") ? "running" : "stopped"
            items.append(LocalVMInfo(
                platform: .macos,
                vmName: name,
                backend: "tart",
                hypervisorInstalled: true,
                provisioned: true,
                state: state,
                details: rawLine.trimmingCharacters(in: .whitespacesAndNewlines),
                nextStep: state == "running" ? nil : "faber vm start macos --name \(name)"
            ))
        }
        return items
    }

    private func discoverAllLimaVMs() -> [LocalVMInfo] {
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
            let statusLower = cols[1].lowercased()
            let state = statusLower.contains("running") ? "running" : "stopped"
            let meta = cols.dropFirst(2).joined(separator: " · ")
            items.append(LocalVMInfo(
                platform: .linux,
                vmName: name,
                backend: "lima",
                hypervisorInstalled: true,
                provisioned: true,
                state: state,
                details: meta.isEmpty ? cols[1] : "\(cols[1]) · \(meta)",
                nextStep: state == "running" ? nil : "faber vm start linux --name \(name)"
            ))
        }
        return items
    }

    private func discoverUTMVMs() -> [LocalVMInfo] {
        let spec = RuntimeCommandSpec(executable: "utmctl", arguments: ["list"])
        guard let out = try? executor.execute(spec), out.exitCode == 0 else {
            return []
        }
        var items: [LocalVMInfo] = []
        for rawLine in out.stdoutString.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased().hasPrefix("uuid") { continue }
            let cols = trimmed.split(maxSplits: 2, whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard cols.count >= 3 else { continue }
            let statusWord = cols[1].lowercased()
            let vmName = cols[2].trimmingCharacters(in: .whitespacesAndNewlines)
            guard vmName.lowercased().contains("win") else { continue }
            let state = statusWord == "started" || statusWord == "running" ? "running" : "stopped"
            items.append(LocalVMInfo(
                platform: .windows,
                vmName: vmName,
                backend: "utm",
                hypervisorInstalled: true,
                provisioned: true,
                state: state,
                details: "UTM VM (\(cols[1]))",
                nextStep: state == "running" ? nil : "faber vm start windows --name \(vmName)"
            ))
        }
        return items
    }

    private func discoverAllWindowsVMs(hvAvailable: Bool) -> [LocalVMInfo] {
        var items = discoverUTMVMs()
        let prober = ToolProber(executor: executor)
        let qemuAvailable = prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil).available
        let winDir = vmRootDirectory.appendingPathComponent("windows", isDirectory: true)
        if let files = try? FileManager.default.contentsOfDirectory(at: winDir, includingPropertiesForKeys: nil) {
            for url in files where url.pathExtension == "json" {
                guard let data = try? Data(contentsOf: url),
                      let cfg = try? JSONDecoder().decode(LocalWindowsVMConfig.self, from: data) else {
                    continue
                }
                let diskExists = FileManager.default.fileExists(atPath: cfg.diskImagePath)
                let pidURL = winDir.appendingPathComponent("\(cfg.vmName).pid", isDirectory: false)
                let provisioned = diskExists && (cfg.isoPath != nil || diskHasGuestData(at: cfg.diskImagePath))
                let offline = provisioned ? "stopped" : "not-provisioned"
                let state: String
                switch QEMUPIDFile.read(pidURL) {
                case .missing: state = offline
                case .invalid: state = "unknown"
                case let .guest(pid, _, _):
                    switch qemu.signal(pid, 0) {
                    case ESRCH: state = offline
                    case 0: state = qemu.owns(pid, pidFile: pidURL) ? "running" : "unknown"
                    default: state = "unknown"
                    }
                }
                let isoSummary = cfg.isoPath.map { ", iso=\(URL(fileURLWithPath: $0).lastPathComponent)" } ?? ""
                items.append(LocalVMInfo(
                    platform: .windows,
                    vmName: cfg.vmName,
                    backend: "qemu-hvf",
                    hypervisorInstalled: qemuAvailable && hvAvailable,
                    provisioned: provisioned,
                    state: state,
                    details: "QEMU disk=\(cfg.diskImagePath), sshPort=\(cfg.sshPort)\(isoSummary)",
                    nextStep: state != offline ? nil : (provisioned
                        ? "faber vm start windows --name \(cfg.vmName)"
                        : "faber vm setup windows")
                ))
            }
        }
        return items
    }

    private func findCachedWindowsISO(in windowsDirectory: URL) -> String? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: windowsDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return files
            .filter { $0.pathExtension.lowercased() == "iso" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .first?.path
    }

    private func diskHasGuestData(at path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return false
        }
        // Empty sparse qcow2 header is < 1MB; installed Windows 11 qcow2 is multi-GB.
        return size > 50_000_000
    }

    private func findAArch64UEFIFirmware() -> String? {
        let candidates = [
            "/opt/homebrew/share/qemu/edk2-aarch64-code.fd",
            "/usr/local/share/qemu/edk2-aarch64-code.fd",
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    public static func resolveBundledLinuxTemplatePath() -> String? {
        resolveBundledAssetPath(relative: "stacks/linux/faber-linux.yaml")
    }

    private static func resolveBundledAssetPath(relative: String) -> String? {
        let fm = FileManager.default
        var roots: [URL] = []
        if let res = Bundle.main.resourceURL {
            roots.append(res)
        }
        if let execURL = Bundle.main.executableURL {
            let dir = execURL.deletingLastPathComponent()
            roots.append(dir.appendingPathComponent("Resources", isDirectory: true))
            roots.append(dir.deletingLastPathComponent().appendingPathComponent("Resources", isDirectory: true))
            roots.append(dir.deletingLastPathComponent().appendingPathComponent("share/faber", isDirectory: true))
        }
        roots.append(
            fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/share/faber", isDirectory: true)
        )
        var walk = URL(fileURLWithPath: fm.currentDirectoryPath)
        for _ in 0..<6 {
            roots.append(walk)
            let parent = walk.deletingLastPathComponent()
            if parent.path == walk.path { break }
            walk = parent
        }
        for root in roots {
            let candidate = root.appendingPathComponent(relative, isDirectory: false)
            if fm.fileExists(atPath: candidate.path) {
                return candidate.path
            }
        }
        return nil
    }
}
