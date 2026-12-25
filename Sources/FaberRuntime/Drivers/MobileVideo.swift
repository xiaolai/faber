import FaberProtocol
import FaberRust
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads one multipart WDA image or one lossless frame from the scrcpy decoder.
/// Decoded frames are retained only by the receiver, never queued by the parser.
struct MobileImageStream {
    enum Format { case jpeg, png, consentedRGBA }
    let format: Format
    private var pending = Data()
    private var searched = 0
    private var sequence: UInt32 = 0
    init(_ format: Format) { self.format = format }

    mutating func append(_ chunk: Data, emit: (Data) throws -> Void) throws {
        pending.append(chunk)
        let encoding: UInt8 = format == .jpeg ? 0 : (format == .png ? 1 : 2)
        while !pending.isEmpty {
            let packet = pending.withUnsafeBytes { buffer in
                faber_observe_packet_v1(buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count, encoding, sequence, searched)
            }
            searched = packet.searched
            switch packet.status {
            case 0: return
            case 1: throw LiveRuntimeError.ioFailed("Capture consent was not confirmed.")
            case 2: throw LiveRuntimeError.ioFailed("Invalid or repeated screen capture packet.")
            case 3: break
            case 4: throw LiveRuntimeError.ioFailed("Invalid mobile stream header.")
            default: throw LiveRuntimeError.ioFailed("Unbounded mobile frame.")
            }
            let pixels = Data(pending.dropFirst(packet.begin).prefix(packet.end - packet.begin))
            pending.removeFirst(packet.end)
            if format == .consentedRGBA {
                let width = packet.width, height = packet.height
                guard let provider = CGDataProvider(data: pixels as CFData),
                      let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                        decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                    throw LiveRuntimeError.ioFailed("Invalid HarmonyOS screen pixels.")
                }
                sequence = packet.serial
                try emit(Self.png(image))
                continue
            }
            try emit(pixels)
        }
    }

    static func png(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            throw LiveRuntimeError.ioFailed("Cannot create mobile image destination.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw LiveRuntimeError.ioFailed("Cannot encode mobile PNG.") }
        return output as Data
    }

    static func decoded(_ data: Data) throws -> CGImage {
        guard data.count <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              faber_observe_decoded_v1(width, height, data.count),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LiveRuntimeError.ioFailed("Invalid or incomplete mobile frame.")
        }
        return image
    }
}

/// One reader per mobile session. Do not reuse a pre-action image when the
/// transport has stalled, and do not block the daemon behind a backlog of frames.
final class MobileVideo: @unchecked Sendable {
    let wda: URL?
    let sessionBase: URL?
    private let condition = NSCondition()
    private var latest: Data?
    private var finished = false
    private var children: [Process] = []
    private var cleanup: (() -> Void)?
    private let format: MobileImageStream.Format

    private init(format: MobileImageStream.Format, wda: URL? = nil, sessionBase: URL? = nil) {
        self.format = format
        self.wda = wda
        self.sessionBase = sessionBase
    }

    private func read(_ pipe: Pipe) {
        let format = self.format
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
                self?.finish()
            }
            var parser = MobileImageStream(format)
            do {
                while let data = try pipe.fileHandleForReading.read(upToCount: 65536), !data.isEmpty {
                    try parser.append(data) { bytes in
                        guard let self else { throw CancellationError() }
                        self.condition.lock()
                        defer { self.condition.unlock() }
                        guard !self.finished else { throw CancellationError() }
                        self.latest = bytes
                        self.condition.broadcast()
                    }
                }
            } catch { return }
        }
    }

    func next() throws -> (png: Data, width: Int, height: Int) {
        let timeout = Date().addingTimeInterval(format == .consentedRGBA ? 30 : 8)
        condition.lock()
        latest = nil
        while faber_observe_video_wait_v1(latest != nil, finished) == 2 && condition.wait(until: timeout) {}
        let data = faber_observe_video_wait_v1(latest != nil, finished) == 1 ? latest : nil
        condition.unlock()
        guard let data else {
            throw LiveRuntimeError.ioFailed("No fresh mobile video frame. Check the capture agent.")
        }
        let image = try MobileImageStream.decoded(data)
        return (format == .jpeg ? try MobileImageStream.png(image) : data, image.width, image.height)
    }

    private func finish() {
        condition.lock()
        finished = true
        latest = nil
        condition.broadcast()
        condition.unlock()
    }

    deinit {
        finish()
        for child in children.reversed() {
            _ = SafeSubprocess.terminateAndReap(child, gracePeriod: 0.25)
        }
        cleanup?()
    }

    private static func launch(_ command: RuntimeCommandSpec, input: FileHandle = .nullDevice,
                               output: Pipe? = nil) throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = [command.executable] + command.arguments
        let allowed = ["PATH", "HOME", "TMPDIR", "LANG", "DEVELOPER_DIR", "ANDROID_HOME", "ANDROID_SDK_ROOT"]
        var env = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        env["PATH"] = ProcessCommandExecutor.augmentedPATH(existing: env["PATH"])
        env.merge(command.environment) { _, value in value }
        child.environment = env
        child.standardInput = input
        if let output { child.standardOutput = output } else { child.standardOutput = FileHandle.nullDevice }
        child.standardError = FileHandle.nullDevice
        try child.run()
        return child
    }

    /// Separate ephemeral ports prevent one simulator from inheriting another's WDA session.
    private static func listener() throws -> (FileHandle, UInt16) {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let ready = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, size) == 0 && Darwin.getsockname(fd, $0, &size) == 0 && Darwin.listen(fd, 1) == 0
            }
        }
        guard ready else { throw LiveRuntimeError.ioFailed("Cannot reserve a private video socket.") }
        return (handle, UInt16(bigEndian: address.sin_port))
    }

    static func scrcpy(serial: String, adbPath: String, binary: String, version: String, executor: any RuntimeCommandExecutor) throws -> MobileVideo {
        let cli = URL(fileURLWithPath: binary).resolvingSymlinksInPath()
        let jar = cli.deletingLastPathComponent().deletingLastPathComponent().appending(path: "share/scrcpy/scrcpy-server")
        guard FileManager.default.isReadableFile(atPath: jar.path) else {
            throw LiveRuntimeError.ioFailed("Install scrcpy \(version) with its matching scrcpy-server.")
        }
        let session = MobileVideo(format: .png)
        let id = String(format: "%08x", UInt32.random(in: 1...0x7fffffff))
        let path = "/data/local/tmp/faber-scrcpy-\(id).jar"
        let socket = "localabstract:scrcpy_\(id)"
        @Sendable func adb(_ args: [String]) -> RuntimeCommandSpec {
            .init(executable: adbPath, arguments: ["-s", serial] + args)
        }
        let (listener, port) = try listener()
        defer { try? listener.close() }
        try executor.executeChecked(adb(["push", jar.path, path]))
        session.cleanup = {
            _ = try? executor.execute(adb(["reverse", "--remove", socket]))
            _ = try? executor.execute(adb(["shell", "rm", "-f", path]))
        }
        try executor.executeChecked(adb(["reverse", "--no-rebind", socket, "tcp:\(port)"]))
        // scrcpy's SurfaceEncoder repeats idle frames after 100 ms. Wait for
        // those real packets instead of replaying a potentially stale bitmap.
        let server = try launch(adb(["shell", "CLASSPATH=\(path)", "app_process", "/", "com.genymobile.scrcpy.Server",
            version, "scid=\(id)", "video_codec=h264", "audio=false", "control=false", "raw_stream=true",
            "cleanup=false", "max_fps=15"]))
        session.children.append(server)
        var poller = pollfd(fd: listener.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, 8_000) > 0, poller.revents & Int16(POLLIN) != 0 else {
            throw LiveRuntimeError.ioFailed("scrcpy-server did not establish its video stream.")
        }
        let fd = Darwin.accept(listener.fileDescriptor, nil, nil)
        guard fd >= 0 else { throw LiveRuntimeError.ioFailed("Cannot accept scrcpy video.") }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        let pipe = Pipe()
        var handedOff = false
        defer {
            try? pipe.fileHandleForWriting.close()
            if !handedOff { try? pipe.fileHandleForReading.close() }
        }
        let decoder = try launch(.init(executable: "ffmpeg", arguments: [
            "-nostdin", "-loglevel", "error", "-probesize", "32", "-analyzeduration", "0",
            "-threads", "1", "-flags", "low_delay", "-reinit_filter", "1", "-f", "h264", "-i", "pipe:0",
            "-noautoscale", "-fps_mode", "passthrough", "-threads", "1", "-f", "image2pipe", "-c:v", "png", "pipe:1"
        ]), input: input, output: pipe)
        session.children.append(decoder)
        session.read(pipe)
        handedOff = true
        return session
    }

    static func harmony(_ command: RuntimeCommandSpec, cleanup: @escaping () -> Void) throws -> MobileVideo {
        let stream = MobileVideo(format: .consentedRGBA)
        stream.cleanup = cleanup
        let pipe = Pipe()
        var handedOff = false
        defer {
            try? pipe.fileHandleForWriting.close()
            if !handedOff { try? pipe.fileHandleForReading.close() }
        }
        stream.children.append(try launch(command, output: pipe))
        stream.read(pipe)
        handedOff = true
        return stream
    }

    static func ios(device: String, agent: String?, adapter: IOSLiveAdapter, isPhysicalDevice: Bool = false) throws -> MobileVideo {
        let environment = ProcessInfo.processInfo.environment
        var owner: Process?
        var temporary: URL?
        var started = false
        defer {
            if !started && owner?.isRunning == true { owner?.terminate() }
            if !started, let temporary { try? FileManager.default.removeItem(at: temporary) }
        }
        let http: URL, mjpeg: URL
        if let remote = environment["FABER_IOS_WDA_URL"], environment["FABER_IOS_WDA_UDID"] == device {
            http = try loopback(remote)
            mjpeg = try loopback(environment["FABER_IOS_WDA_MJPEG_URL"] ?? "http://127.0.0.1:9100")
        } else {
            guard let path = agent ?? environment["FABER_WDA_AGENT"], path.hasPrefix("/") else {
                throw LiveRuntimeError.ioFailed("Provision WebDriverAgent for this simulator.")
            }
            let (one, port) = try listener()
            let (two, videoPort) = try listener()
            http = try loopback("http://127.0.0.1:\(port)")
            mjpeg = try loopback("http://127.0.0.1:\(videoPort)")
            let vars = ["USE_IP": "127.0.0.1", "USE_PORT": String(port), "MJPEG_SERVER_PORT": String(videoPort)]
            let command: RuntimeCommandSpec
            if path.hasSuffix(".xctestrun") {
                let url = URL(fileURLWithPath: path)
                let copy = url.deletingLastPathComponent().appending(path: ".faber-\(UUID().uuidString).xctestrun")
                let data = try configuredTests(Data(contentsOf: url), variables: vars)
                try data.write(to: copy, options: [.withoutOverwriting])
                temporary = copy
                command = .init(executable: "xcodebuild", arguments: ["test-without-building", "-xctestrun", copy.path,
                    "-destination", isPhysicalDevice ? "id=\(device)" : "platform=iOS Simulator,id=\(device)",
                    "-parallel-testing-enabled", "NO"])
            } else {
                command = .init(executable: path, arguments: [device, String(port), String(videoPort)], environment: vars)
            }
            try one.close()
            try two.close()
            owner = try launch(command)
        }
        // An HTTP 200 alone could be a different service or physical device.
        // Require the simulator-only status field before opening an XCTest session;
        // physical devices skip simulatorVersion when connectionMode == "physical_device".
        let deadline = Date().addingTimeInterval(45)
        while true {
            guard owner?.isRunning != false else { throw LiveRuntimeError.ioFailed("WebDriverAgent stopped during startup.") }
            if let data = try? adapter.performWDARequest(method: "GET", url: http.appending(path: "status")),
               Self.isReady(data, isPhysicalDevice: isPhysicalDevice) { break }
            guard owner != nil, Date() < deadline else {
                throw LiveRuntimeError.ioFailed(isPhysicalDevice
                    ? "WebDriverAgent did not confirm a ready physical iOS device."
                    : "WebDriverAgent did not confirm a ready iOS Simulator.")
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        let base = try adapter.startWDASession(http)
        let stream = MobileVideo(format: .jpeg, wda: http, sessionBase: base)
        if let owner { stream.children.append(owner) }
        if let temporary { stream.cleanup = { try? FileManager.default.removeItem(at: temporary) } }
        let pipe = Pipe()
        var handedOff = false
        defer {
            try? pipe.fileHandleForWriting.close()
            if !handedOff { try? pipe.fileHandleForReading.close() }
        }
        stream.children.append(try launch(.init(executable: "/usr/bin/curl",
            arguments: ["-q", "--noproxy", "*", "--silent", "--fail", "--no-buffer", "--connect-timeout", "5", mjpeg.absoluteString]), output: pipe))
        stream.read(pipe)
        handedOff = true
        started = true
        return stream
    }

    static func isReady(_ data: Data, isPhysicalDevice: Bool) -> Bool {
        guard isPhysicalDevice else { return isReadySimulator(data) }
        struct PhysicalStatus: Decodable {
            struct IOS: Decodable { let simulatorVersion: String? }
            struct Value: Decodable {
                let ready: Bool
                let ios: IOS?
            }
            let value: Value
        }
        guard let status = try? JSONDecoder().decode(PhysicalStatus.self, from: data).value else { return false }
        return faber_observe_wda_ready_v1(status.ready, status.ios?.simulatorVersion == nil)
    }

    static func isReadySimulator(_ data: Data) -> Bool {
        struct Status: Decodable {
            struct Value: Decodable {
                struct IOS: Decodable { let simulatorVersion: String }
                let ready: Bool
                let ios: IOS
            }
            let value: Value
        }
        guard let status = try? JSONDecoder().decode(Status.self, from: data).value else { return false }
        return faber_observe_wda_ready_v1(status.ready, status.ios.simulatorVersion.wholeMatch(of: /[0-9]+(?:\.[0-9]+)+/) != nil)
    }

    static func loopback(_ string: String) throws -> URL {
        guard let url = URL(string: string), let host = url.host, let port = url.port,
              faber_observe_wda_url_v1(url.scheme == "http", ["localhost", "127.0.0.1", "::1"].contains(host),
                url.user == nil && url.password == nil && url.query == nil && url.fragment == nil,
                (1...65535).contains(port)) else {
            throw LiveRuntimeError.invalidInput("WDA must use a local simulator endpoint.")
        }
        return url
    }

    static func configuredTests(_ data: Data, variables: [String: String]) throws -> Data {
        var applied = false
        func update(_ value: Any) -> Any {
            if var dict = value as? [String: Any] {
                if let bundle = dict["TestBundlePath"] as? String {
                    guard bundle.contains("WebDriverAgentRunner") else { return dict }
                    var env = dict["EnvironmentVariables"] as? [String: String] ?? [:]
                    env.merge(variables) { _, value in value }
                    dict["EnvironmentVariables"] = env
                    applied = true
                    return dict
                }
                return dict.mapValues(update)
            }
            if let array = value as? [Any] { return array.map(update) }
            return value
        }
        let changed = update(try PropertyListSerialization.propertyList(from: data, format: nil))
        guard applied else { throw LiveRuntimeError.invalidInput("No WebDriverAgentRunner in the supplied XCTest plan.") }
        return try PropertyListSerialization.data(fromPropertyList: changed, format: .xml, options: 0)
    }
}
