import FaberRust
import CryptoKit
import Darwin
import Foundation

// Re-check the file's identity as well as its contents before escalation or
// cleanup. A new guest may replace the old file while shutdown is in progress.
enum QEMUPIDFile: Equatable {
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

struct LocalQEMUProcessControl: QEMUProcessControl {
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

/// Windows 11 ARM64 isolated VM backend powered by QEMU+HVF.
public struct QEMUBackend: Sendable {
    public let executor: any RuntimeCommandExecutor
    public let vmRootDirectory: URL
    public let windowsISOResolver: WindowsISOResolver
    let qemu: any QEMUProcessControl

    init(
        executor: any RuntimeCommandExecutor, vmRootDirectory: URL,
        windowsISOResolver: WindowsISOResolver, qemu: any QEMUProcessControl
    ) {
        self.executor = executor
        self.vmRootDirectory = vmRootDirectory
        self.windowsISOResolver = windowsISOResolver
        self.qemu = qemu
    }

    public func setup(
        vmName: String, isoPath: String?, cpus: Int, memoryGiB: Int, diskGiB: Int,
        resolveOnly: Bool = false, fetchISO: Bool = false
    ) throws -> LocalVMSetupReceipt {
        let cleanedOverrideISO: String? = isoPath?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty == false ? URL(fileURLWithPath: isoPath!).standardizedFileURL.path : nil

        let route = faber_provision_vm_iso_v1(resolveOnly, cleanedOverrideISO != nil, fetchISO)
        if route == 1 || route == 2 {
            if route == 1, let cleanedOverrideISO {
                guard FileManager.default.fileExists(atPath: cleanedOverrideISO) else {
                    throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO not found at '\(cleanedOverrideISO)'.")
                }
                return LocalVMSetupReceipt(
                    ok: true, platform: .windows, vmName: vmName, backend: PlatformVMBackend.qemuHVF.rawValue,
                    vmRootPath: vmRootDirectory.path, artifactPath: cleanedOverrideISO, state: "dry-run",
                    commands: [], nextSteps: ["faber vm setup windows --iso \(cleanedOverrideISO)"],
                    detail: "Dry-run verified local Windows 11 ARM64 ISO at '\(cleanedOverrideISO)'."
                )
            }
            let resolution = try windowsISOResolver.resolveOfficialARM64ISO()
            let sizeText = resolution.contentLength.map { String(format: "%.2f GiB", Double($0) / 1_073_741_824.0) } ?? "unknown size"
            return LocalVMSetupReceipt(
                ok: true, platform: .windows, vmName: vmName, backend: PlatformVMBackend.qemuHVF.rawValue,
                vmRootPath: vmRootDirectory.path, artifactPath: nil, state: "resolved", commands: [],
                nextSteps: ["faber vm setup windows", "faber vm setup windows --iso /path/to/Win11_ARM64.iso"],
                detail: "Resolved official Microsoft \(resolution.edition) ISO '\(resolution.fileName)' (\(sizeText), HTTP \(resolution.httpStatus)).",
                isoResolution: resolution
            )
        }

        let prober = ToolProber(executor: executor)
        let qemuProbe = prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil)
        let qemuImg = prober.probeTool("qemu-img", versionArgs: ["--version"], host: nil)
        let qualification = faber_provision_vm_qualification_v1(qemuProbe.available, false,
                                                               cleanedOverrideISO != nil, false)
        guard qualification != 0 else {
            throw LiveRuntimeError.missingTool(
                platform: .windows,
                tool: "qemu-system-aarch64",
                detail: "Install QEMU (`brew install qemu swtpm`) on an HVF-capable Mac for local Windows 11 ARM64 VMs."
            )
        }

        let dir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let diskURL = dir.appendingPathComponent("\(vmName).qcow2", isDirectory: false)
        let configURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        var cleanedISO = cleanedOverrideISO
        var isoResolution: WindowsISOResolution?
        if let cleanedISO, !FileManager.default.fileExists(atPath: cleanedISO) {
            throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO not found at '\(cleanedISO)'.")
        }
        let existingDisk = FileManager.default.fileExists(atPath: diskURL.path)
        let previous = FileManager.default.fileExists(atPath: configURL.path)
            ? try LocalWindowsVMConfig.load(name: vmName, root: vmRootDirectory) : nil
        guard previous?.attachOnlyPID == nil, previous == nil || previous?.vmName == vmName else {
            throw LiveRuntimeError.invalidInput("An external or mismatched VM cannot be reprovisioned.")
        }
        guard existingDisk || qemuImg.available else {
            throw LiveRuntimeError.missingTool(platform: .windows, tool: "qemu-img",
                detail: "Install QEMU before creating a Windows disk.")
        }
        // The private directory is created before qemu-img and the registration
        // is committed last. An interrupted setup must never become a legacy VM.
        let state = dir.appendingPathComponent(vmName + ".hardware")
        let variables = state.appendingPathComponent("vars.fd")
        let privateState = FileManager.default.fileExists(atPath: state.path)
        guard privateState == (previous?.secureHardware == true),
              !privateState || (existingDisk && FileManager.default.isReadableFile(atPath: variables.path)),
              previous == nil || existingDisk else {
            throw LiveRuntimeError.ioFailed(
                "Incomplete Windows guest '\(vmName)'. Keep the disk and hardware directory together. " +
                "Restore the matching registration, disk and hardware from backup, or use --name with a new guest name."
            )
        }
        let code = dir.appendingPathComponent("AAVMF_CODE.ms.fd")
        let template = dir.appendingPathComponent("AAVMF_VARS.ms.fd")
        let fresh = !existingDisk
        let secure = fresh || previous?.secureHardware == true
        if fresh {
            guard [code, template].allSatisfy({ url in
                let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0 && FileManager.default.isReadableFile(atPath: url.path)
            }) else {
                throw LiveRuntimeError.ioFailed("Before creating Windows 11, place trusted Secure Boot firmware AAVMF_CODE.ms.fd and AAVMF_VARS.ms.fd in \(dir.path) and retry setup.")
            }
            guard prober.probeTool("swtpm", versionArgs: []).available else {
                throw LiveRuntimeError.missingTool(platform: .windows, tool: "swtpm",
                    detail: "Windows 11 needs a private TPM 2.0. Run brew install swtpm and retry setup.")
            }
        }
        if route == 4 {
            let resolved = try windowsISOResolver.resolveOfficialARM64ISO()
            isoResolution = resolved
            let downloadedURL = try windowsISOResolver.downloadISO(resolved, into: dir)
            cleanedISO = downloadedURL.path
            commands.append("curl -fSL -C - -o \(downloadedURL.path) \(resolved.downloadURL)")
        } else if cleanedISO == nil, let cachedISO = findCachedWindowsISO(in: dir) {
            cleanedISO = cachedISO
        }

        if fresh {
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try Data(contentsOf: template).write(to: variables, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: variables.path)
            let imgSpec = RuntimeCommandSpec(executable: "qemu-img", arguments: ["create", "-f", "qcow2", diskURL.path, "\(diskGiB)G"])
            commands.append(imgSpec.displayString)
            try executor.executeChecked(imgSpec)
        }

        var config = LocalWindowsVMConfig(
            vmName: vmName, diskImagePath: diskURL.path, isoPath: cleanedISO,
            usbInstaller: fresh ? true : previous?.usbInstaller,
            firmwarePath: fresh ? code.path : previous?.firmwarePath ?? findAArch64UEFIFirmware(),
            cpus: cpus, memoryMiB: memoryGiB * 1024, sshPort: previous?.sshPort ?? 2222,
            sshUser: previous?.sshUser
        )
        config.secureHardware = secure
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(config).write(to: configURL, options: .atomic)

        if let autounattendSrc = FaberPaths.resolveBundledAssetPath(relative: "stacks/windows/Autounattend.xml") {
            let unattendDest = dir.appendingPathComponent("Autounattend.xml", isDirectory: false)
            _ = try? FileManager.default.removeItem(at: unattendDest)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: autounattendSrc), to: unattendDest)
        }

        let nextSteps: [String]
        let detail: String
        if cleanedISO == nil {
            nextSteps = [
                "Run 'faber vm setup windows' to auto-fetch the official Microsoft Windows 11 ARM64 ISO, or pass --iso /path/to/Win11_ARM64.iso",
            ]
            detail = "Initialized local QEMU+HVF Windows 11 ARM64 workspace at '\(dir.path)'; run 'faber vm setup windows' to auto-fetch the official Microsoft Windows 11 ARM64 ISO or pass '--iso'."
        } else {
            nextSteps = config.usbInstaller == true ? [
                "Place a trusted VirtIO ISO with signed ARM64 storage and network drivers at \(dir.appendingPathComponent("virtio-win.iso").path).",
                secure ? "Keep this VM’s private TPM and firmware state with its disk."
                    : "This legacy profile lacks TPM and Secure Boot. Supply AAVMF_CODE.ms.fd and AAVMF_VARS.ms.fd in the Windows VM directory before provisioning a fresh guest.",
                "faber vm start windows"
            ] : ["faber vm start windows"]
            detail = "Configured local QEMU+HVF Windows 11 ARM64 VM '\(vmName)' with disk '\(diskURL.path)' and ISO '\(cleanedISO!)'."
        }

        return LocalVMSetupReceipt(
            ok: true, platform: .windows, vmName: vmName, backend: PlatformVMBackend.qemuHVF.rawValue,
            vmRootPath: vmRootDirectory.path, artifactPath: configURL.path, state: "provisioned",
            commands: commands, nextSteps: nextSteps, detail: detail, isoResolution: isoResolution
        )
    }

    public func start(vmName: String, checkpoint: String? = nil) throws -> LocalVMActionReceipt {
        let prober = ToolProber(executor: executor)
        let winDir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        let cfgURL = winDir.appendingPathComponent("\(vmName).json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: cfgURL.path),
              let cfgData = try? Data(contentsOf: cfgURL),
              let cfg = try? JSONDecoder().decode(LocalWindowsVMConfig.self, from: cfgData) else {
            throw LiveRuntimeError.invalidInput(
                "No local Windows 11 ARM64 VM '\(vmName)' provisioned — run 'faber vm setup windows --image <Win11_ARM64.iso>' (or configure optional SSH host in ~/.config/faber/runners.json)."
            )
        }
        _ = try cfg.toolsEndpoint()
        guard cfg.attachOnlyPID == nil else {
            throw LiveRuntimeError.invalidInput("Start this attach-only VM with its external launcher.")
        }
        guard prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .windows, tool: "qemu-system-aarch64",
                detail: "Install QEMU (`brew install qemu swtpm`)."
            )
        }
        guard FileManager.default.fileExists(atPath: cfg.diskImagePath) else {
            throw LiveRuntimeError.ioFailed("Missing QEMU disk image at '\(cfg.diskImagePath)'; re-run 'faber vm setup windows'.")
        }

        guard cfg.vmName == vmName else { throw LiveRuntimeError.invalidInput("Windows VM name mismatch.") }
        let pidURL = winDir.appendingPathComponent("\(vmName).pid", isDirectory: false)
        switch QEMUPIDFile.read(pidURL) {
        case .missing: break
        case let .guest(pid, _, _) where qemu.signal(pid, 0) == ESRCH: break
        default:
            throw LiveRuntimeError.invalidInput("Windows VM is already running or its PID cannot be verified.")
        }
        let monitor = try monitorPath(for: pidURL)
        let state = winDir.appendingPathComponent(vmName + ".hardware")
        let variables = state.appendingPathComponent("vars.fd")
        func existing(_ path: String?) -> String {
            guard let path, FileManager.default.fileExists(atPath: path) else { return "" }
            return path
        }
        let secure = cfg.secureHardware == true
        guard !secure || (!existing(variables.path).isEmpty && (!diskHasGuestData(at: cfg.diskImagePath)
             || !existing(state.appendingPathComponent("tpm2-00.permall").path).isEmpty)) else {
            throw LiveRuntimeError.ioFailed("Missing private Windows firmware or TPM state. Restore the guest hardware state.")
        }
        let drivers = winDir.appendingPathComponent("virtio-win.iso")
        let info = try? drivers.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let driverPath = info?.isRegularFile == true && info?.isSymbolicLink == false ? drivers.path : ""
        let fields = [cfg.arch, cfg.accelerator, String(cfg.cpus), String(cfg.memoryMiB), String(cfg.sshPort),
                      cfg.diskImagePath, existing(cfg.firmwarePath), secure ? variables.path : "",
                      existing(cfg.isoPath), driverPath, cfg.usbInstaller == true ? "usb" : "legacy",
                      pidURL.path, monitor.path, checkpoint ?? ""]
        guard !fields.contains(where: { $0.contains("\n") }) else { throw LiveRuntimeError.invalidInput("Invalid guest field.") }
        let input = Array(fields.joined(separator: "\n").utf8)
        var output = [UInt8](repeating: 0, count: 65536)
        let hvf = prober.probeVirtualizationFramework().available
        let count = faber_windows_qemu_v1(input, input.count, hvf, &output, output.count)
        guard count > 0 else {
            throw LiveRuntimeError.invalidInput("Windows requires ARM64 QEMU, HVF, isolated displays and matching firmware. TPM checkpoints are unsupported.")
        }
        let args = String(decoding: output.prefix(count), as: UTF8.self).components(separatedBy: "\n")
        let spec = RuntimeCommandSpec(executable: "qemu-system-aarch64", arguments: args)
        let tpm = secure ? try launchTPM(state: state, monitor: monitor, prober: prober) : nil
        do { try executor.executeChecked(spec) }
        catch {
            if let tpm, tpm.isRunning { tpm.terminate() }
            throw error
        }
        return LocalVMActionReceipt(
            ok: true, action: "start", platform: .windows, vmName: vmName,
            backend: PlatformVMBackend.qemuHVF.rawValue, state: "running",
            commands: [spec.displayString],
            detail: "Started local QEMU+HVF Windows 11 ARM64 VM '\(vmName)' (forwarded SSH 127.0.0.1:\(cfg.sshPort))."
        )
    }

    private func launchTPM(state: URL, monitor: URL, prober: ToolProber) throws -> Process {
        #if FABER_APP_STORE
        throw LiveRuntimeError.invalidInput("A local TPM requires the direct build.")
        #else
        let url = monitor.deletingPathExtension().appendingPathExtension("tpm")
        guard !state.path.contains(","), !FileManager.default.fileExists(atPath: url.path),
              let binary = prober.probeTool("swtpm", versionArgs: []).path else {
            throw LiveRuntimeError.ioFailed("Windows requires swtpm, an unused private socket and a comma-free TPM path.")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: binary)
        task.arguments = ["socket", "--tpm2", "--tpmstate", "dir=" + state.path,
                          "--ctrl", "type=unixio,path=" + url.path + ",mode=0600,terminate", "--terminate"]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        for _ in 0..<200 {
            if !task.isRunning { break }
            if FileManager.default.fileExists(atPath: url.path) { return task }
            Thread.sleep(forTimeInterval: 0.025)
        }
        if task.isRunning { task.terminate() }
        throw LiveRuntimeError.ioFailed("The private TPM socket did not become ready.")
        #endif
    }

    // Foundation can strip /private from Darwin temporary paths. Only use
    // the alternate spelling if the same PID file and QEMU argv agree.
    private func launchFile(_ file: URL, pid: pid_t) -> URL? {
        if qemu.owns(pid, pidFile: file) { return file }
        let prefix = "/private"
        let path = file.path
        let short = path.hasPrefix(prefix + "/") ? String(path.dropFirst(prefix.count)) : path
        guard short.hasPrefix("/tmp/") || short.hasPrefix("/var/") else { return nil }
        let alternate = URL(fileURLWithPath: short == path ? prefix + short : short, isDirectory: false)
        let identity = QEMUPIDFile.read(file)
        guard case .guest(pid, _, _) = identity, identity == QEMUPIDFile.read(alternate),
              qemu.owns(pid, pidFile: alternate) else { return nil }
        return alternate
    }

    public func qmpSocket(for pidFile: URL) throws -> URL {
        if case let .guest(pid, _, _) = QEMUPIDFile.read(pidFile),
           let launch = launchFile(pidFile, pid: pid) {
            return try monitorPath(for: launch)
        }
        return try monitorPath(for: pidFile)
    }

    private func monitorPath(for pidFile: URL) throws -> URL {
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

    public func stop(vmName: String) throws -> LocalVMActionReceipt {
        return try stopQEMU(vmName: vmName, expectedPID: nil)
    }

    public func windowsGuest(forwardedHost: String) throws -> (name: String, pid: pid_t) {
        let endpoint = try SSHConnectionSpec.parse(forwardedHost)
        let unknown = LiveRuntimeError.ioFailed("Cannot verify the Windows guest serving the forwarded endpoint.")
        guard inet_addr(endpoint.host) == INADDR_LOOPBACK.bigEndian, let port = endpoint.port else { throw unknown }
        let spec = RuntimeCommandSpec(
            executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-a", "-iTCP@\(endpoint.host):\(port)", "-sTCP:LISTEN", "-Fp"]
        )
        let result = try executor.execute(spec)
        let owners = result.stdoutString.split(whereSeparator: \.isNewline).filter { $0.first == "p" }
        guard result.exitCode == 0, owners.count == 1, let pid = pid_t(owners[0].dropFirst()),
              pid > 1, pid != getpid(), qemu.signal(pid, 0) == 0 else { throw unknown }
        let dir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        // Directory enumeration may resolve an alias differently than start().
        // Reconstruct the exact pidfile argument used by this backend.
        let matches = files.filter { file in
            let original = dir.appendingPathComponent(file.lastPathComponent, isDirectory: false)
            guard original.pathExtension == "pid", case .guest(pid, _, _) = QEMUPIDFile.read(original) else { return false }
            return launchFile(original, pid: pid) != nil
        }
        guard matches.count == 1, let file = matches.first else { throw unknown }
        return (try RuntimeInputSanitizer.validateDeviceIdentifier(file.deletingPathExtension().lastPathComponent), pid)
    }

    func stopQEMU(vmName: String, expectedPID: pid_t?) throws -> LocalVMActionReceipt {
        let pidURL = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
            .appendingPathComponent("\(vmName).pid", isDirectory: false)
        var commands: [String] = []
        func receipt(_ ok: Bool, _ detail: String) -> LocalVMActionReceipt {
            LocalVMActionReceipt(
                ok: ok, action: "stop", platform: .windows, vmName: vmName,
                backend: PlatformVMBackend.qemuHVF.rawValue, state: ok ? "stopped" : "unknown",
                commands: commands, detail: detail
            )
        }
        do {
            guard try !LocalWindowsVMConfig.isAttachOnly(name: vmName, root: vmRootDirectory) else {
                return receipt(false, "The external launcher owns shutdown of this attach-only VM.")
            }
        } catch {
            return receipt(false, "Cannot verify Windows VM configuration. No signals sent.")
        }
        let original = QEMUPIDFile.read(pidURL)
        guard case let .guest(pid, _, _) = original else {
            return receipt(false, "Missing or invalid PID for '\(vmName)'. Cannot verify shutdown.")
        }
        guard expectedPID == nil || expectedPID == pid else {
            return receipt(false, "The registered session no longer owns this guest. No signals sent.")
        }
        func verifiedExit() -> LocalVMActionReceipt {
            let current = QEMUPIDFile.read(pidURL)
            let cleanup = faber_provision_pid_cleanup_v1(current == .missing, current == original)
            if cleanup != 1 {
                guard cleanup == 2 else { return receipt(false, "PID changed during shutdown of '\(vmName)'.") }
                guard unlink(pidURL.path) == 0 || errno == ENOENT else {
                    return receipt(false, "Verified exit of PID \(pid), but could not remove its PID file.")
                }
            }
            return receipt(true, "Verified exit of local QEMU Windows VM '\(vmName)' (pid \(pid)).")
        }

        for signal in [SIGTERM, SIGKILL] {
            let probe = qemu.signal(pid, 0)
            let owned = probe == 0 && launchFile(pidURL, pid: pid) != nil
            let action = faber_provision_vm_signal_v1(probe == ESRCH, probe == 0, owned,
                                                       owned && QEMUPIDFile.read(pidURL) == original)
            if action == 1 { return verifiedExit() }
            guard action == 2 else {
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
            let polls = signal == SIGTERM ? QualifiedDesktopDrivers.sigtermPolls : QualifiedDesktopDrivers.sigkillPolls
            for _ in 0..<polls {
                qemu.pause()
                let state = qemu.signal(pid, 0)
                if state == ESRCH { return verifiedExit() }
                guard state == 0 else { return receipt(false, "Cannot verify exit of PID \(pid) (errno \(state)).") }
            }
        }
        return receipt(false, "QEMU PID \(pid) is still alive after SIGKILL. Retained the PID file.")
    }

    public func probeDefaultVM(hvAvailable: Bool? = nil, name: String? = nil) -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let hvOK = hvAvailable ?? prober.probeVirtualizationFramework(host: nil).available
        let qemuProbe = prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil)
        let hypervisorReady = qemuProbe.available && hvOK
        let defaultName = name ?? LocalVMManager.defaultVMName(for: .windows)
        let all = discoverAll(hvAvailable: hvOK)
        if let match = all.first(where: { $0.vmName == defaultName }) {
            return match
        }
        let winDir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        let cachedISO = findCachedWindowsISO(in: winDir)
        let isoNote = cachedISO.map { " Cached ISO: \(URL(fileURLWithPath: $0).lastPathComponent)." } ?? " Official Microsoft Windows 11 ARM64 ISO auto-fetch ready."
        return LocalVMInfo(
            platform: .windows, vmName: defaultName,
            backend: PlatformVMBackend.qemuHVF.rawValue,
            hypervisorInstalled: hypervisorReady, provisioned: false,
            state: hypervisorReady ? "not-provisioned" : "missing-hypervisor",
            details: hypervisorReady
                ? "QEMU+HVF installed; local Windows 11 ARM64 VM image not provisioned yet.\(isoNote)"
                : "QEMU or HVF unavailable.\(isoNote)",
            nextStep: hypervisorReady ? "faber vm setup windows" : "brew install qemu && faber vm setup windows"
        )
    }

    public func discoverUTMVMs() -> [LocalVMInfo] {
        let spec = RuntimeCommandSpec(executable: "utmctl", arguments: ["list"])
        guard let out = try? executor.execute(spec), out.exitCode == 0 else { return [] }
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
                platform: .windows, vmName: vmName, backend: "utm", hypervisorInstalled: true,
                provisioned: true, state: state, details: "UTM VM (\(cols[1]))",
                nextStep: state == "running" ? nil : "faber vm start windows --name \(vmName)"
            ))
        }
        return items
    }

    public func discoverAll(hvAvailable: Bool) -> [LocalVMInfo] {
        var items = [LocalVMInfo]()
        let qemuAvailable = ToolProber(executor: executor).probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil).available
        let winDir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        guard let files = try? FileManager.default.contentsOfDirectory(at: winDir, includingPropertiesForKeys: nil) else {
            return items
        }
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let cfg = try? JSONDecoder().decode(LocalWindowsVMConfig.self, from: data) else { continue }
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
                case 0: state = (cfg.attachOnlyPID == nil || cfg.attachOnlyPID == pid) && launchFile(pidURL, pid: pid) != nil ? "running" : "unknown"
                default: state = "unknown"
                }
            }
            let isoSummary = cfg.isoPath.map { ", iso=\(URL(fileURLWithPath: $0).lastPathComponent)" } ?? ""
            items.append(LocalVMInfo(
                platform: .windows, vmName: cfg.vmName, backend: cfg.accelerator == "hvf" ? PlatformVMBackend.qemuHVF.rawValue : "qemu-external",
                hypervisorInstalled: qemuAvailable && hvAvailable && cfg.accelerator == "hvf", provisioned: provisioned, state: state,
                details: "QEMU accelerator=\(cfg.accelerator), disk=\(cfg.diskImagePath), sshPort=\(cfg.sshPort)\(isoSummary)",
                nextStep: state != offline ? nil : (cfg.attachOnlyPID != nil ? "Use the external launcher and update attachOnlyPID."
                    : provisioned ? "faber vm start windows --name \(cfg.vmName)" : "faber vm setup windows")
            ))
        }
        return items
    }

    private func findCachedWindowsISO(in windowsDirectory: URL) -> String? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: windowsDirectory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        ) else { return nil }
        return files.filter {
            $0.pathExtension.lowercased() == "iso" &&
                !["virtio-win.iso", "faber-unattend.iso"].contains($0.lastPathComponent.lowercased())
        }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.first?.path
    }

    private func diskHasGuestData(at path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else { return false }
        return size > 50_000_000
    }

    private func findAArch64UEFIFirmware() -> String? {
        ["/opt/homebrew/share/qemu/edk2-aarch64-code.fd", "/usr/local/share/qemu/edk2-aarch64-code.fd"]
            .first { FileManager.default.fileExists(atPath: $0) }
    }
}
