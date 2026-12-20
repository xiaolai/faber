#if !FABER_APP_STORE
import Darwin
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

/// Native processes and peer credentials are macOS facts. Rust owns address
/// parsing, display admission, the RFB handshake and the lifetime of the relay.
package enum ScreenSharing {
    static func destination(host: String, port: Int) throws -> String {
        let bytes = Array(host.utf8)
        var output = [UInt8](repeating: 0, count: 280)
        let size = faber_sharing_url_v1(bytes, bytes.count, Int32(exactly: port) ?? 0, &output, output.count)
        guard size > 0 else {
            throw LiveRuntimeError.invalidInput("Enter a computer name or IP address and port 1–65535. Omit credentials and URL schemes.")
        }
        return String(decoding: output.prefix(size), as: UTF8.self)
    }

    package static func openMachine(host: String, port: Int) throws {
        let url = try destination(host: host, port: port)
        let command = RuntimeCommandSpec(executable: "/usr/bin/open",
            arguments: ["-a", "/System/Applications/Utilities/Screen Sharing.app", url])
        guard try ProcessCommandExecutor().execute(command).exitCode == 0 else {
            throw LiveRuntimeError.ioFailed("Could not open Screen Sharing.")
        }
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
            try openMachine(host: "127.0.0.1", port: lease.port)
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
        let registry = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json")
        let guests = try LiveSessionManager(sessionsFileURL: registry).loadSessions().filter {
            $0.platform == platform && $0.device == name
        }
        let changed = LiveRuntimeError.invalidInput("Open the current local guest and dismiss any annotation layer before sharing.")
        let live = guests.first
        let running = live?.sessionId == session && live?.status == "running"
        let sameGuest = live?.metadata["vmPID"] == String(pid) && live?.metadata["transport"] == "qemu-rfb" &&
            live?.metadata["vmName"] == name &&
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
#endif
