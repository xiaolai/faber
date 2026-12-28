import FaberRust
import FaberProtocol
import Foundation
import Darwin
import ImageIO
import CoreGraphics

/// Only the managed QEMU path uses a native console. A forwarded SSH port is
/// still reserved for optional guest tools, but no SSH login gates the display.
extension LocalVMManager {
    func probeWindowsVM(name: String?) -> LocalVMInfo {
        qemuBackend.probeDefaultVM(name: name)
    }

    package func managedWindowsDisplay(name: String, host: String? = nil) throws -> (pid: Int32, monitor: URL) {
        let validated = try RuntimeInputSanitizer.validateDeviceIdentifier(name)
        let dir = FaberPaths.vmPlatformDirectory(.windows, vmRoot: vmRootDirectory)
        guard let config = try? LocalWindowsVMConfig.load(name: validated, root: vmRootDirectory) else {
            throw LiveRuntimeError.invalidInput("No matching Windows VM registration.")
        }
        let endpoint = try SSHConnectionSpec.parse("127.0.0.1", explicitPort: config.sshPort, explicitProxyJump: nil)
        let owner = try windowsGuest(forwardedHost: endpoint.canonicalHostString)
        let monitor = try qmpSocket(for: dir.appendingPathComponent(validated + ".pid"))
        let argv = try executor.execute(RuntimeCommandSpec(executable: "/bin/ps",
            arguments: ["-ww", "-p", String(owner.pid), "-o", "command="]))
        guard host == nil || host == endpoint.canonicalHostString,
              owner.name == validated, config.arch == "aarch64", config.accelerator == "hvf",
              config.attachOnlyPID == nil || config.attachOnlyPID == owner.pid,
              argv.exitCode == 0,
              faber_windows_qemu_owned_v1(monitor.deletingPathExtension().path, argv.stdoutString) else {
            throw LiveRuntimeError.invalidInput("The Windows console requires a verified HVF guest and a separate authenticated display.")
        }
        return (owner.pid, monitor)
    }

    func startWindowsConsole(options: LiveStartOptions, startup: MobileGuestStartup) throws -> LiveSession {
        guard options.launchArgs?.isEmpty != false else {
            throw LiveRuntimeError.invalidInput("Windows console runner does not support custom launchArgs.")
        }
        let guest = probeWindowsVM(name: options.device)
        let name = try RuntimeInputSanitizer.validateDeviceIdentifier(guest.vmName)
        let config = try LocalWindowsVMConfig.load(name: name, root: vmRootDirectory)
        guard config.arch == "aarch64", config.accelerator == "hvf",
              options.port == nil || options.port == config.sshPort,
              options.proxyJump == nil else {
            throw LiveRuntimeError.invalidInput("Managed Windows console requires the configured ARM64 HVF guest endpoint.")
        }
        let endpoint = try SSHConnectionSpec.parse("127.0.0.1", explicitPort: config.sshPort, explicitProxyJump: nil)
        let started = guest.state == "stopped"
        if started {
            guard config.attachOnlyPID == nil else {
                throw LiveRuntimeError.ioFailed("The external Windows guest is stopped.")
            }
            let result = try start(platform: .windows, name: name)
            guard result.ok, result.backend == PlatformVMBackend.qemuHVF.rawValue else {
                if result.ok { _ = try? stop(platform: .windows, name: name) }
                throw LiveRuntimeError.ioFailed("Managed Windows console requires QEMU.")
            }
        } else if guest.state != "running" {
            throw LiveRuntimeError.ioFailed("Cannot confirm Windows guest state.")
        }
        let owner: (name: String, pid: Int32)
        do {
            owner = try windowsGuest(forwardedHost: endpoint.canonicalHostString)
            guard owner.name == name, config.attachOnlyPID == nil || config.attachOnlyPID == owner.pid else {
                throw LiveRuntimeError.ioFailed("Unexpected Windows VM owner.")
            }
        } catch {
            if started { _ = try? stop(platform: .windows, name: name) }
            throw error
        }
        if started {
            startup.simulatorBooted {
                (try? stopWindowsQEMU(vmName: name, expectedPID: owner.pid).state) == "stopped"
            }
        }
        var metadata = ["transport": "qemu-rfb", "vmPID": String(owner.pid), "vmName": name, "port": String(config.sshPort)]
        metadata["sshUser"] = config.sshUser
        if config.secureHardware == true { metadata["secureHardware"] = "1" }
        if config.attachOnlyPID != nil { metadata["vmLifetime"] = "external" }
        let session = LiveSession(sessionId: "windows-\(UUID().uuidString.lowercased())", platform: .windows,
            device: name, posture: options.posture ?? .desktop, host: endpoint.canonicalHostString,
            status: "running", startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata)
        // A pre-console guest must first be restarted via Faber to add the socket.
        _ = try consoleFrame(session)
        return session
    }

    package func consoleFrame(_ session: LiveSession, width: Int = 0, height: Int = 0,
                              action: LiveInputAction? = nil, wheel: ActRequest.Action? = nil) throws -> NativeFrame {
        guard session.status == "running", session.metadata["transport"] == "qemu-rfb",
              let name = session.metadata["vmName"], name == session.device,
              let pid = session.metadata["vmPID"].flatMap(pid_t.init), pid > 1 else {
            throw LiveRuntimeError.invalidInput("Missing managed console binding.")
        }
        let owner: (pid: Int32, monitor: URL)
        switch session.platform {
        case .linux where session.host == "local" && session.metadata["instance"] == name:
            owner = try managedLinuxDisplay(name: name)
        case .windows:
            owner = try managedWindowsDisplay(name: name, host: session.host)
        default:
            throw LiveRuntimeError.invalidInput("Invalid managed console platform.")
        }
        guard owner.pid == pid else { throw LiveRuntimeError.invalidInput("Console ownership changed.") }
        let endpoint = owner.monitor.deletingPathExtension().appendingPathExtension("rfb")
        var command = FaberRFBAction()
        guard let w = UInt32(exactly: width), let h = UInt32(exactly: height) else {
            throw LiveRuntimeError.invalidInput("Invalid console size.")
        }
        command.width = w
        command.height = h
        var text = ""
        switch action {
        case nil:
            if let wheel {
                guard wheel.op == .scroll, let point = wheel.norm, point.count == 2,
                      let delta = wheel.delta, delta.count == 2 else {
                    throw LiveRuntimeError.invalidInput("Invalid console wheel event.")
                }
                command.op = 5
                command.x = point[0]
                command.y = point[1]
                command.endX = delta[0]
                command.endY = delta[1]
            }
        case let .tap(x?, y?, nil):
            command.op = 1
            command.x = x
            command.y = y
        case let .swipe(x, y, ex, ey, duration):
            command.op = 2
            command.x = x
            command.y = y
            command.endX = ex
            command.endY = ey
            command.duration = UInt32(clamping: duration ?? 250)
        case let .type(value, nil):
            command.op = 3
            text = value
        case let .key(key):
            command.op = 4
            text = key
        default: throw LiveRuntimeError.invalidInput("Unsupported Windows console input.")
        }
        let fd = try WindowsConsole.connect(endpoint, expectedPID: pid)
        // Rust owns the descriptor from this point and closes it on all paths.
        let image = WindowsConsole()
        let ok = Array(text.utf8).withUnsafeBufferPointer { bytes in
            command.text = bytes.baseAddress
            command.length = bytes.count
            return faber_rfb_exchange_v1(fd, command, Unmanaged.passUnretained(image).toOpaque()) {
                context, width, height, pixels in
                guard let context, let pixels else { return false }
                return Unmanaged<WindowsConsole>.fromOpaque(context).takeUnretainedValue()
                    .encode(Int(width), Int(height), pixels)
            }
        }
        guard ok, let png = image.png else {
            throw LiveRuntimeError.ioFailed("Unable to confirm a complete Windows console frame.")
        }
        return NativeFrame(png: png, scale: 1, captureKind: .sampledPreview)
    }
}

final class WindowsConsole {
    var png: Data?

    func encode(_ width: Int, _ height: Int, _ pixels: UnsafePointer<UInt8>) -> Bool {
        let bytes = Data(bytes: pixels, count: width * height * 4)
        let output = NSMutableData()
        guard let source = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: source, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        png = output as Data
        return true
    }

    static func connect(_ endpoint: URL, expectedPID: pid_t) throws -> Int32 {
        var address = sockaddr_un()
        let bytes = Array(endpoint.path.utf8) + [0]
        let failure = LiveRuntimeError.ioFailed("No matching Windows console socket. Restart the managed VM with Faber.")
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw failure }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw failure }
        var peer = pid_t()
        var length = socklen_t(MemoryLayout.size(ofValue: peer))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peer, &length) == 0, peer == expectedPID else {
            close(fd)
            throw failure
        }
        return fd
    }
}
