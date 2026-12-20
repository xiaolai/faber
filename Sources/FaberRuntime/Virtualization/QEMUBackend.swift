import FaberRust
import CryptoKit
import Darwin
import Foundation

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

/// Windows 11 ARM64 isolated VM backend powered by QEMU+HVF (with optional UTM detection).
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
        let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)

        let installed = utm.available && discoverUTMVMs().contains(where: { $0.vmName == vmName })
        let qualification = faber_provision_vm_qualification_v1(qemuProbe.available || utm.available, installed,
                                                               cleanedOverrideISO != nil, false)
        guard qualification != 0 else {
            throw LiveRuntimeError.missingTool(
                platform: .windows,
                tool: "qemu-system-aarch64",
                detail: "Install QEMU + HVF (`brew install qemu`) or UTM (`brew install --cask utm`) for local Windows 11 ARM64 VMs."
            )
        }

        let dir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let diskURL = dir.appendingPathComponent("\(vmName).qcow2", isDirectory: false)
        let configURL = dir.appendingPathComponent("\(vmName).json", isDirectory: false)
        var commands: [String] = []

        if qualification == 1 {
            return LocalVMSetupReceipt(
                ok: true, platform: .windows, vmName: vmName, backend: "utm",
                vmRootPath: vmRootDirectory.path, artifactPath: configURL.path, state: "provisioned",
                commands: commands, nextSteps: ["faber vm start windows"],
                detail: "Detected existing UTM Windows 11 ARM64 VM '\(vmName)'."
            )
        }

        var cleanedISO = cleanedOverrideISO
        var isoResolution: WindowsISOResolution?
        if let cleanedISO, !FileManager.default.fileExists(atPath: cleanedISO) {
            throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO not found at '\(cleanedISO)'.")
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

        let existingDisk = FileManager.default.fileExists(atPath: diskURL.path)
        let previous = (try? Data(contentsOf: configURL)).flatMap {
            try? JSONDecoder().decode(LocalWindowsVMConfig.self, from: $0)
        }
        if qemuImg.available, !existingDisk {
            let imgSpec = RuntimeCommandSpec(executable: "qemu-img", arguments: ["create", "-f", "qcow2", diskURL.path, "\(diskGiB)G"])
            commands.append(imgSpec.displayString)
            try executor.executeChecked(imgSpec)
        }

        let config = LocalWindowsVMConfig(
            vmName: vmName, diskImagePath: diskURL.path, isoPath: cleanedISO,
            usbInstaller: existingDisk || previous != nil ? previous?.usbInstaller : true,
            firmwarePath: findAArch64UEFIFirmware(), cpus: cpus, memoryMiB: memoryGiB * 1024, sshPort: 2222
        )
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
                "Or create VM '\(vmName)' in UTM and install OpenSSH + faber-win-agent.ps1",
            ]
            detail = "Initialized local QEMU+HVF Windows 11 ARM64 workspace at '\(dir.path)'; run 'faber vm setup windows' to auto-fetch the official Microsoft Windows 11 ARM64 ISO or pass '--iso'."
        } else {
            nextSteps = config.usbInstaller == true ? [
                "Place a trusted VirtIO ISO with signed ARM64 storage and network drivers at \(dir.appendingPathComponent("virtio-win.iso").path).",
                "Windows 11 requires TPM 2.0 and Secure Boot support. Verify guest firmware before installation.",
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
        let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)
        if checkpoint == nil, utm.available, discoverUTMVMs().contains(where: { $0.vmName == vmName }) {
            let startSpec = RuntimeCommandSpec(executable: "utmctl", arguments: ["start", vmName])
            try executor.executeChecked(startSpec)
            return LocalVMActionReceipt(
                ok: true, action: "start", platform: .windows, vmName: vmName, backend: "utm",
                state: "running", commands: [startSpec.displayString],
                detail: "Started local UTM Windows 11 ARM64 VM '\(vmName)'."
            )
        }

        let winDir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        let cfgURL = winDir.appendingPathComponent("\(vmName).json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: cfgURL.path),
              let cfgData = try? Data(contentsOf: cfgURL),
              let cfg = try? JSONDecoder().decode(LocalWindowsVMConfig.self, from: cfgData) else {
            throw LiveRuntimeError.invalidInput(
                "No local Windows 11 ARM64 VM '\(vmName)' provisioned — run 'faber vm setup windows --image <Win11_ARM64.iso>' (or configure optional SSH host in ~/.config/faber/runners.json)."
            )
        }
        guard cfg.attachOnlyPID == nil else {
            throw LiveRuntimeError.invalidInput("Start this attach-only VM with its external launcher.")
        }
        guard prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil).available else {
            throw LiveRuntimeError.missingTool(
                platform: .windows, tool: "qemu-system-aarch64",
                detail: "Install QEMU (`brew install qemu`) or UTM (`brew install --cask utm`)."
            )
        }
        guard FileManager.default.fileExists(atPath: cfg.diskImagePath) else {
            throw LiveRuntimeError.ioFailed("Missing QEMU disk image at '\(cfg.diskImagePath)'; re-run 'faber vm setup windows'.")
        }

        var args: [String] = [
            "-M", "virt", "-accel", cfg.accelerator, "-cpu", "host",
            "-smp", "\(cfg.cpus)", "-m", "\(cfg.memoryMiB)",
            "-device", "qemu-xhci", "-device", "usb-kbd", "-device", "usb-tablet", "-device", "ramfb",
            "-drive", "if=virtio,file=\(cfg.diskImagePath),format=qcow2",
            "-netdev", "user,id=net0,hostfwd=tcp:127.0.0.1:\(cfg.sshPort)-:22",
            "-device", "virtio-net-pci,netdev=net0", "-display", "none", "-daemonize",
        ]
        if let fw = cfg.firmwarePath, FileManager.default.fileExists(atPath: fw) {
            args.insert(contentsOf: ["-bios", fw], at: 0)
        }
        if let iso = cfg.isoPath, FileManager.default.fileExists(atPath: iso) {
            if cfg.usbInstaller == true {
                // WinPE can boot a VirtIO optical drive but cannot read its media
                // until a driver loads. Give each disc its own USB mass-storage device.
                let drivers = winDir.appendingPathComponent("virtio-win.iso")
                var media = [iso]
                if let info = try? drivers.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                   info.isRegularFile == true, info.isSymbolicLink != true {
                    media.append(drivers.path)
                }
                for (index, path) in media.enumerated() {
                    let id = "install\(index)"
                    let file = path.replacingOccurrences(of: ",", with: ",,")
                    args += ["-drive", "if=none,id=\(id),file=\(file),format=raw,media=cdrom,readonly=on",
                             "-device", "usb-storage,drive=\(id)"]
                }
            } else {
                args += ["-cdrom", iso]
            }
        }
        let pidURL = winDir.appendingPathComponent("\(vmName).pid", isDirectory: false)
        if let checkpoint { args += ["-loadvm", checkpoint] }
        let monitor = try monitorPath(for: pidURL)
        let console = monitor.deletingPathExtension().appendingPathExtension("rfb")
        args += ["-vnc", "unix:\(console.path)"]
        args.append(contentsOf: ["-pidfile", pidURL.path, "-qmp", "unix:\(monitor.path),server=on,wait=off"])

        let spec = RuntimeCommandSpec(executable: "qemu-system-aarch64", arguments: args)
        try executor.executeChecked(spec)
        return LocalVMActionReceipt(
            ok: true, action: "start", platform: .windows, vmName: vmName,
            backend: PlatformVMBackend.qemuHVF.rawValue, state: "running",
            commands: [spec.displayString],
            detail: "Started local QEMU+HVF Windows 11 ARM64 VM '\(vmName)' (forwarded SSH 127.0.0.1:\(cfg.sshPort))."
        )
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
        let config = pidURL.deletingPathExtension().appendingPathExtension("json")
        do {
            let settings = try JSONDecoder().decode(LocalWindowsVMConfig.self, from: Data(contentsOf: config))
            guard settings.attachOnlyPID == nil else {
                return receipt(false, "The external launcher owns shutdown of this attach-only VM.")
            }
        } catch CocoaError.fileReadNoSuchFile {
            // Legacy registrations can consist of a PID file alone.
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

    public func probeDefaultVM(hvAvailable: Bool? = nil) -> LocalVMInfo {
        let prober = ToolProber(executor: executor)
        let hvOK = hvAvailable ?? prober.probeVirtualizationFramework(host: nil).available
        let qemuProbe = prober.probeTool("qemu-system-aarch64", versionArgs: ["--version"], host: nil)
        let utm = prober.probeTool("utmctl", versionArgs: ["--version"], host: nil)
        let hypervisorReady = (qemuProbe.available && hvOK) || utm.available
        let defaultName = PlatformCapabilityMetadata.descriptor(for: LivePlatform.windows).defaultVMName
        let all = discoverAll(hvAvailable: hvOK)
        if let match = all.first(where: { $0.vmName == defaultName }) ?? all.first {
            return match
        }
        let winDir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        let cachedISO = findCachedWindowsISO(in: winDir)
        let isoNote = cachedISO.map { " Cached ISO: \(URL(fileURLWithPath: $0).lastPathComponent)." } ?? " Official Microsoft Windows 11 ARM64 ISO auto-fetch ready."
        return LocalVMInfo(
            platform: .windows, vmName: defaultName,
            backend: utm.available && !qemuProbe.available ? "utm" : PlatformVMBackend.qemuHVF.rawValue,
            hypervisorInstalled: hypervisorReady, provisioned: false,
            state: hypervisorReady ? "not-provisioned" : "missing-hypervisor",
            details: qemuProbe.available
                ? "QEMU+HVF installed; local Windows 11 ARM64 VM image not provisioned yet.\(isoNote)"
                : "QEMU/UTM not installed.\(isoNote)",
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
        var items = discoverUTMVMs()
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
                case 0: state = launchFile(pidURL, pid: pid) != nil ? "running" : "unknown"
                default: state = "unknown"
                }
            }
            let isoSummary = cfg.isoPath.map { ", iso=\(URL(fileURLWithPath: $0).lastPathComponent)" } ?? ""
            items.append(LocalVMInfo(
                platform: .windows, vmName: cfg.vmName, backend: PlatformVMBackend.qemuHVF.rawValue,
                hypervisorInstalled: qemuAvailable && hvAvailable, provisioned: provisioned, state: state,
                details: "QEMU disk=\(cfg.diskImagePath), sshPort=\(cfg.sshPort)\(isoSummary)",
                nextStep: state != offline ? nil : (provisioned ? "faber vm start windows --name \(cfg.vmName)" : "faber vm setup windows")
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
