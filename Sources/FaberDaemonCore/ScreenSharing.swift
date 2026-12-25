import Darwin
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

/// Native processes and peer credentials are macOS facts. Rust owns address
/// parsing, display admission, the RFB handshake and the lifetime of the relay.
package enum ScreenSharing {
    static let rdpAppCandidates: [String] = [
        "/Applications/Windows App.app",
        "/Applications/Microsoft Remote Desktop.app",
    ]

    package static func findRDPApp(searchPaths: [String]? = nil, fileManager: FileManager = .default) -> URL? {
        for path in (searchPaths ?? rdpAppCandidates) {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return nil
    }

    /// Builds a credential-free `.rdp` connection file for Microsoft Windows App (macOS).
    /// Rejects CR/LF/NUL, URL schemes, credentials embedded in host, and invalid ports.
    package static func buildRDPFileContents(host: String, port: Int, username: String? = nil) throws -> String {
        guard !host.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
              let canonical = RealMachineRFBEndpoint.canonicalHost(host),
              (1...65535).contains(port) else {
            throw LiveRuntimeError.invalidInput(
                "Enter a valid computer name or IP address and port 1–65535 for RDP. Omit credentials and URL schemes."
            )
        }
        let address = canonical.contains(":") ? "[\(canonical)]:\(port)" : "\(canonical):\(port)"
        var lines = [
            "full address:s:\(address)",
            "prompt for credentials:i:1",
            "screen mode id:i:2",
            "use multimon:i:0",
        ]
        if let rawUser = username {
            guard !rawUser.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
                throw LiveRuntimeError.invalidInput("Invalid RDP username: control characters are not allowed.")
            }
            let trimmedUser = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUser.isEmpty {
                lines.append("username:s:\(trimmedUser)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes a temporary `0o600` `.rdp` file (zero passwords) and opens it in Microsoft Windows App.
    @discardableResult
    package static func openRDP(
        host: String,
        port: Int = ScreenSharingMachineResolver.defaultRDPPort,
        username: String? = nil,
        rdpAppURL: URL? = nil,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        launch: Bool = true
    ) throws -> URL {
        let content = try buildRDPFileContents(host: host, port: port, username: username)
        let appURL: URL
        if let rdpAppURL {
            appURL = rdpAppURL
        } else if let found = findRDPApp() {
            appURL = found
        } else {
            throw LiveRuntimeError.ioFailed(
                "Install Microsoft 'Windows App' from the Mac App Store to connect over RDP."
            )
        }
        let fm = FileManager.default
        let dir = temporaryDirectory.appendingPathComponent("faber-rdp", isDirectory: true)
        var preStat = stat()
        if lstat(dir.path, &preStat) == 0 {
            guard (preStat.st_mode & S_IFMT) == S_IFDIR, preStat.st_uid == getuid() else {
                throw LiveRuntimeError.ioFailed("Temporary RDP directory is unsafe or not owned by the current user.")
            }
        } else {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let dirFD = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else {
            throw LiveRuntimeError.ioFailed("Temporary RDP directory is unsafe or not a directory.")
        }
        defer { Darwin.close(dirFD) }
        var st = stat()
        guard fstat(dirFD, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR,
              st.st_uid == getuid() else {
            throw LiveRuntimeError.ioFailed("Temporary RDP directory is unsafe or not owned by the current user.")
        }
        guard fchmod(dirFD, 0o700) == 0 else {
            throw LiveRuntimeError.ioFailed("Could not secure temporary RDP directory permissions.")
        }
        // Best-effort cleanup of stale .rdp files older than 1 hour.
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
            let cutoff = Date().addingTimeInterval(-3600)
            for item in items where item.pathExtension == "rdp" {
                if let mtime = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                   mtime < cutoff {
                    try? fm.removeItem(at: item)
                }
            }
        }
        let fileURL = dir.appendingPathComponent("faber-\(UUID().uuidString.lowercased()).rdp", isDirectory: false)
        let data = Data(content.utf8)
        let fd = Darwin.open(fileURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw LiveRuntimeError.ioFailed("Could not create temporary RDP connection file.")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        if launch {
            let command = RuntimeCommandSpec(
                executable: "/usr/bin/open",
                arguments: ["-a", appURL.path, fileURL.path]
            )
            guard try ProcessCommandExecutor().execute(command).exitCode == 0 else {
                throw LiveRuntimeError.ioFailed("Could not open Microsoft Windows App.")
            }
        }
        return fileURL
    }

    static func destination(host: String, port: Int) throws -> String {
        let bytes = Array(host.utf8)
        var output = [UInt8](repeating: 0, count: 280)
        let size = faber_sharing_url_v1(bytes, bytes.count, Int32(exactly: port) ?? 0, &output, output.count)
        guard size > 0 else {
            throw LiveRuntimeError.invalidInput("Enter a computer name or IP address and port 1–65535. Omit credentials and URL schemes.")
        }
        return String(decoding: output.prefix(size), as: UTF8.self)
    }

    package static func openMachine(
        host: String,
        port: Int,
        platform: LivePlatform? = nil,
        viaSSHTunnel: Bool = false,
        preflight: Bool = true
    ) throws {
        let url = try destination(host: host, port: port)
        if preflight {
            let report = ScreenSharingPreflight.probe(
                host: host,
                port: port,
                platform: platform,
                viaSSHTunnel: viaSSHTunnel
            )
            guard report.canOpenScreenSharing else {
                throw ScreenSharingPreflightError.rejected(report)
            }
        }
        let command = RuntimeCommandSpec(executable: "/usr/bin/open",
            arguments: ["-a", "/System/Applications/Utilities/Screen Sharing.app", url])
        guard try ProcessCommandExecutor().execute(command).exitCode == 0 else {
            throw LiveRuntimeError.ioFailed("Could not open Screen Sharing.")
        }
    }

    package static func isLocalHost(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return false
        }
        return trimmed == "local"
            || trimmed == "127.0.0.1"
            || trimmed.hasPrefix("127.0.0.1:")
            || trimmed == "::1"
            || trimmed.hasPrefix("[::1]:")
            || trimmed == "localhost"
            || trimmed.hasPrefix("localhost:")
    }

    private static func managedDisplay(_ platform: LivePlatform, _ device: String,
                                       _ manager: LocalVMManager) throws -> (pid: Int32, monitor: URL) {
        switch platform {
        case .windows: return try manager.managedWindowsDisplay(name: device)
        case .linux: return try manager.managedLinuxDisplay(name: device)
        default: throw LiveRuntimeError.invalidInput("Choose a local QEMU desktop.")
        }
    }

    // The daemon holds the same per-display OS lock as CLI and GUI viewers.
    // Freeze and external input therefore cannot overlap, even between polls.
    static func reserveDisplay(_ monitor: URL) throws -> FileHandle {
        let url = monitor.deletingPathExtension().appendingPathExtension("share")
        let file = url.appendingPathExtension("lock")
        let fd = Darwin.open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LiveRuntimeError.ioFailed("Cannot reserve the sharing display.") }
        let reservation = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw LiveRuntimeError.invalidInput("Disconnect Screen Sharing or dismiss the annotation layer before continuing.")
        }
        return reservation
    }

    static func reserveOverlay(_ live: LiveSession, manager: LocalVMManager) throws -> FileHandle? {
        guard live.metadata["transport"] == "qemu-rfb" else { return nil }
        guard let device = live.metadata["vmName"], device == live.device else {
            throw LiveRuntimeError.invalidInput("Missing console binding.")
        }
        let display = try managedDisplay(live.platform, device, manager)
        guard live.metadata["vmPID"] == String(display.pid) else {
            throw LiveRuntimeError.invalidInput("Console ownership changed.")
        }
        return try reserveDisplay(display.monitor)
    }

    package static func openGuest(platform: LivePlatform, name: String, sessionID: String? = nil,
                                  epoch: UInt64? = nil) throws -> ScreenSharingLease {
        let device = try RuntimeInputSanitizer.validateDeviceIdentifier(name)
        let manager = LocalVMManager()
        let display = try managedDisplay(platform, device, manager)
        let binding = SharingBinding(platform: platform, name: device, pid: display.pid, session: sessionID, epoch: epoch)
        try binding.verify()
        let url = display.monitor.deletingPathExtension().appendingPathExtension("share")
        let reservation = try reserveDisplay(display.monitor)
        let password = String((0..<8).map { _ in "23456789abcdefghijkmnpqrstuvwxyz".randomElement()! })
        try QMPCheckpoint(url: display.monitor, expectedPID: display.pid, timeout: 4).armSharingDisplay(password: password)
        let socket = try UnixSocket.connect(to: url, timeout: 4)
        var pid: Int32 = 0
        var count = socklen_t(MemoryLayout.size(ofValue: pid))
        let verified = getsockopt(socket.fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &count) == 0 && pid == display.pid
        guard faber_desktop_v1(1, verified, !socket.hasReachedEOF, display.pid > 1) == 2,
              let handle = faber_sharing_begin_v1(socket.fd) else {
            throw LiveRuntimeError.ioFailed("The authenticated QEMU display is unavailable. Verify the guest launch settings.")
        }
        let lease = ScreenSharingLease(handle: handle, password: password, reservation: reservation)
        do {
            try binding.verify()
            try openMachine(host: "127.0.0.1", port: lease.port, platform: platform, preflight: false)
            lease.monitor(binding)
            return lease
        } catch {
            lease.close()
            throw error
        }
    }
}

private struct SharingBinding: Sendable {
    let platform: LivePlatform
    let name: String
    let pid: Int32
    let session: String?
    let epoch: UInt64?

    func verify() throws {
        let paths = DaemonPaths.fromEnvironment()
        let registry = paths.liveSessionsURL
        let guests = try LiveSessionManager(sessionsFileURL: registry).loadSessions().filter {
            $0.platform == platform && $0.device == name
        }
        let changed = LiveRuntimeError.invalidInput("Open the current local guest and dismiss any annotation layer before sharing.")
        let live = guests.first
        if let live, live.metadata["transport"] != "qemu-rfb" || !ScreenSharing.isLocalHost(live.host) {
            throw LiveRuntimeError.invalidInput(
                "This target is a remote machine, not a local QEMU guest. Use 'faber screen-sharing --machine <id> --ssh-tunnel' or '--protocol rdp'."
            )
        }
        let running = live?.sessionId == session && live?.status == "running"
        let sameGuest = live?.metadata["vmPID"] == String(pid) && live?.metadata["transport"] == "qemu-rfb" &&
            live?.metadata["vmName"] == name && ScreenSharing.isLocalHost(live?.host) &&
            (platform != .linux || (live?.host == "local" && live?.metadata["instance"] == name))
        var direct = false
        if let session, let epoch, running, sameGuest {
            let status = try FaberDaemonClient(paths: paths, timeout: 2).call("overlay.status",
                params: JSONValue(encoding: ConsoleOverlayRequest(session: session, epoch: epoch)), autoLaunch: false)
            let state = try status.decode(ConsoleOverlayState.self)
            direct = state.session == session && state.epoch == epoch && state.token == nil
        }
        guard faber_sharing_binding_v1(session != nil, epoch != nil, guests.count, running, sameGuest, direct)
        else { throw changed }
    }
}

/// Access to the opaque Rust owner is serialized with close, including deinit.
package final class ScreenSharingLease: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?
    private var reservation: FileHandle?
    package let password: String

    fileprivate init(handle: OpaquePointer, password: String, reservation: FileHandle) {
        self.reservation = reservation
        self.handle = handle
        self.password = password
    }

    fileprivate var port: Int { lock.withLock { Int(faber_sharing_port_v1(handle)) } }
    package var authenticated: Bool { lock.withLock { faber_sharing_authenticated_v1(handle) } }
    package var isActive: Bool { port > 0 }

    fileprivate func monitor(_ binding: SharingBinding) {
        Task.detached { [weak self] in
            while self?.isActive == true {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                guard self?.isActive == true else { return }
                do { try binding.verify() } catch { self?.close(); return }
            }
        }
    }

    package func close() {
        lock.withLock {
            if let handle { faber_sharing_end_v1(handle) }
            handle = nil
            reservation = nil
        }
    }
    deinit { close() }
}
