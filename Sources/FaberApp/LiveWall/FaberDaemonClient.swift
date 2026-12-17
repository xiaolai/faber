#if !FABER_APP_STORE
import AppKit
import CoreGraphics
import Darwin
import FaberProtocol
import Foundation
import ImageIO

// MARK: - Decoded Binary FBM1 Media Frame

/// Decoded binary media frame delivered over `faberd`'s `media.sock` (`FBM1` 48-byte LE header + image payload).
struct DecodedMediaFrame: @unchecked Sendable {
    let header: MediaFrameHeader
    let sessionId: String?
    let image: NSImage
    let cgImage: CGImage
    let receivedAt: Date

    var pixelSize: CGSize {
        CGSize(width: cgImage.width, height: cgImage.height)
    }

    var declaredHeaderSize: CGSize {
        CGSize(width: Int(header.width), height: Int(header.height))
    }

    nonisolated static func decode(from frame: MediaFrame, sessionId: String? = nil) -> DecodedMediaFrame? {
        switch frame.header.codec {
        case .png, .jpeg:
            guard let source = CGImageSourceCreateWithData(frame.payload as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            return DecodedMediaFrame(
                header: frame.header,
                sessionId: sessionId,
                image: nsImage,
                cgImage: cgImage,
                receivedAt: Date()
            )
        case .h264AnnexB:
            return nil
        }
    }
}

// MARK: - Daemon RPC Response Models

struct DaemonHealthStatus: Codable, Equatable, Sendable {
    let pid: Int
    let version: String
    let uptimeMs: UInt64
    let memoryCeilingBytes: UInt64?
    let activeHeavyVMs: Int?
    let sessionsCount: Int?
}

struct DaemonSessionSummary: Codable, Equatable, Hashable, Sendable {
    let session: String
    let targetId: String
    let platform: FaberPlatform
    let posture: FaberPosture?
    let status: String
    let captureKind: CaptureKind
    let epoch: UInt64
    let viewport: [Int]?
}

struct TargetSetSessionResult: Codable, Equatable, Sendable {
    let status: String
    let frameSha256: String?
    let error: String?
}

struct MediaSubscribeReceipt: Codable, Equatable, Sendable {
    let streamToken: String
    let generation: UInt64
}

struct MatrixRunCell: Codable, Equatable, Hashable, Sendable {
    let id: String?
    let target: String
    let route: String
    let scenario: String?
    let theme: String?
    let beforePath: String?
    let afterPath: String?
    let heatmapPath: String?
    let passed: Bool?
    let ssim: Double?
}

struct MatrixRunResult: Codable, Equatable, Sendable {
    let runId: String
    let cells: [MatrixRunCell]
    let artifactsDir: String?
}

struct DiffRunResult: Codable, Equatable, Sendable {
    let passed: Bool
    let pixelDiffRatio: Double?
    let ssim: Double?
    let heatmapPath: String?
    let sheetPath: String?
}

enum DaemonClientError: Error, LocalizedError, Equatable, Sendable {
    case daemonUnavailable(socketPath: String, reason: String)
    case invalidResponse(String)
    case rpcError(code: Int, message: String)
    case agentFailure(AgentFailure)

    var errorDescription: String? {
        switch self {
        case .daemonUnavailable(let path, let reason):
            "faberd unavailable at \(path): \(reason)"
        case .invalidResponse(let detail):
            "Invalid faberd response: \(detail)"
        case .rpcError(let code, let message):
            "faberd RPC error (\(code)): \(message)"
        case .agentFailure(let failure):
            "\(failure.code.rawValue): \(failure.message)"
        }
    }
}

// MARK: - Daemon Client Protocol

protocol FaberDaemonClientProtocol: Sendable {
    var mediaFrames: AsyncStream<MediaFrame> { get }
    func health() async throws -> DaemonHealthStatus
    func listSessions(targetId: String?, platform: FaberPlatform?) async throws -> [DaemonSessionSummary]
    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String?,
        posture: FaberPosture?,
        viewport: [Int]?,
        baseURL: String?,
        bundleId: String?
    ) async throws -> DaemonSessionSummary
    func stopSession(session: String) async throws -> Bool
    func setTargetState(
        session: String,
        routeId: String?,
        fixture: String?,
        theme: String?,
        contrast: String?,
        textScale: Double?,
        locale: String?,
        posture: FaberPosture?,
        scope: String?
    ) async throws -> [String: TargetSetSessionResult]
    func inspect(request: InspectRequest) async throws -> InspectObservation
    func act(request: ActRequest) async throws -> ActReceipt
    func runMatrix(manifestPath: String, targets: [String]?, scenarios: [String]?, routes: [String]?) async throws -> MatrixRunResult
    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult
    func runAudit(targetPath: String?, session: String?, snapshot: String?, platform: FaberPlatform) async throws -> FaberProtocol.AuditReceipt
    func subscribeMedia(session: String, codecPref: String, maxFps: Int) async throws -> MediaSubscribeReceipt
    func addPin(
        projectId: String,
        session: String,
        targetId: String,
        platform: FaberPlatform,
        deviceClass: PinRecord.DeviceClass,
        screenId: String,
        scenario: PinRecord.Scenario,
        nx: Double,
        ny: Double,
        node: InspectNode?,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord
    func listPins(projectId: String?) async throws -> [PinRecord]
    func verifyPin(pinId: String) async throws -> PinRecord?
    func resolvePin(pinId: String) async throws -> PinRecord?
    func startMediaStreamListener()
    func stopMediaStreamListener()
}

// MARK: - Unix-Domain Socket Client (JSONRPCCodec 4B-BE + MediaFrameCodec 48B-LE FBM1)

/// Lightweight Unix-domain socket client speaking `faberd`'s locked `control.sock` and `media.sock` wire protocol.
/// Pure Unix-domain socket IPC without subprocess spawning or JSON file polling.
final class FaberDaemonClient: FaberDaemonClientProtocol, @unchecked Sendable {
    let controlSocketURL: URL
    let mediaSocketURL: URL

    private let rpcLock = NSLock()
    private var nextRequestID: Int64 = 1

    private let streamLock = NSLock()
    private var mediaStreamContinuation: AsyncStream<MediaFrame>.Continuation?
    private let underlyingMediaFrames: AsyncStream<MediaFrame>
    private var mediaReaderTask: Task<Void, Never>?
    private var mediaSocketFD: Int32 = -1
    private var isListeningMedia = false

    static var defaultDaemonDirectory: URL {
        if let envDir = ProcessInfo.processInfo.environment["FABER_DAEMON_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            return URL(fileURLWithPath: envDir, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".faber", isDirectory: true)
            .appendingPathComponent("daemon", isDirectory: true)
    }

    init(
        controlSocketURL: URL? = nil,
        mediaSocketURL: URL? = nil
    ) {
        let dir = Self.defaultDaemonDirectory
        self.controlSocketURL = controlSocketURL ?? dir.appendingPathComponent("control.sock")
        self.mediaSocketURL = mediaSocketURL ?? dir.appendingPathComponent("media.sock")

        var capturedContinuation: AsyncStream<MediaFrame>.Continuation?
        self.underlyingMediaFrames = AsyncStream<MediaFrame>(bufferingPolicy: .bufferingNewest(LiveWallMetrics.mediaFrameMaxBufferDepth * 8)) { continuation in
            capturedContinuation = continuation
        }
        self.mediaStreamContinuation = capturedContinuation
    }

    deinit {
        stopMediaStreamListener()
        mediaStreamContinuation?.finish()
    }

    var mediaFrames: AsyncStream<MediaFrame> {
        underlyingMediaFrames
    }

    // MARK: - Control Channel RPCs

    func health() async throws -> DaemonHealthStatus {
        let value = try await call(method: "daemon.health", params: .object([:]))
        return try value.decode(DaemonHealthStatus.self)
    }

    func listSessions(targetId: String? = nil, platform: FaberPlatform? = nil) async throws -> [DaemonSessionSummary] {
        var params: [String: JSONValue] = [:]
        if let targetId { params["targetId"] = .string(targetId) }
        if let platform { params["platform"] = .string(platform.rawValue) }
        let value = try await call(method: "session.list", params: .object(params))
        struct Envelope: Codable { let sessions: [DaemonSessionSummary] }
        return try value.decode(Envelope.self).sessions
    }

    func startSession(
        targetId: String,
        platform: FaberPlatform,
        manifestPath: String? = nil,
        posture: FaberPosture? = nil,
        viewport: [Int]? = nil,
        baseURL: String? = nil,
        bundleId: String? = nil
    ) async throws -> DaemonSessionSummary {
        var params: [String: JSONValue] = [
            "targetId": .string(targetId),
            "platform": .string(platform.rawValue),
        ]
        if let manifestPath { params["manifestPath"] = .string(manifestPath) }
        if let posture { params["posture"] = .string(posture.rawValue) }
        if let viewport { params["viewport"] = .array(viewport.map { .integer(Int64($0)) }) }
        if let baseURL { params["baseURL"] = .string(baseURL) }
        if let bundleId { params["bundleId"] = .string(bundleId) }

        let value = try await call(method: "session.start", params: .object(params))
        struct StartResult: Codable {
            let session: String
            let epoch: UInt64
            let captureKind: CaptureKind
        }
        let decoded = try value.decode(StartResult.self)
        return DaemonSessionSummary(
            session: decoded.session,
            targetId: targetId,
            platform: platform,
            posture: posture,
            status: "live",
            captureKind: decoded.captureKind,
            epoch: decoded.epoch,
            viewport: viewport
        )
    }

    func stopSession(session: String) async throws -> Bool {
        let value = try await call(method: "session.stop", params: .object(["session": .string(session)]))
        struct StopResult: Codable { let ok: Bool }
        return try value.decode(StopResult.self).ok
    }

    func setTargetState(
        session: String,
        routeId: String? = nil,
        fixture: String? = nil,
        theme: String? = nil,
        contrast: String? = nil,
        textScale: Double? = nil,
        locale: String? = nil,
        posture: FaberPosture? = nil,
        scope: String? = nil
    ) async throws -> [String: TargetSetSessionResult] {
        var params: [String: JSONValue] = ["session": .string(session)]
        if let routeId { params["routeId"] = .string(routeId) }
        if let fixture { params["fixture"] = .string(fixture) }
        if let theme { params["theme"] = .string(theme) }
        if let contrast { params["contrast"] = .string(contrast) }
        if let textScale { params["textScale"] = .number(textScale) }
        if let locale { params["locale"] = .string(locale) }
        if let posture { params["posture"] = .string(posture.rawValue) }
        if let scope { params["scope"] = .string(scope) }

        let value = try await call(method: "target.set", params: .object(params))
        struct Envelope: Codable { let resultsBySession: [String: TargetSetSessionResult] }
        return try value.decode(Envelope.self).resultsBySession
    }

    func inspect(request: InspectRequest) async throws -> InspectObservation {
        let params = try JSONValue(encoding: request)
        let value = try await call(method: "inspect", params: params)
        return try value.decode(InspectObservation.self)
    }

    func act(request: ActRequest) async throws -> ActReceipt {
        let params = try JSONValue(encoding: request)
        let value = try await call(method: "act", params: params)
        return try value.decode(ActReceipt.self)
    }

    func runMatrix(
        manifestPath: String,
        targets: [String]? = nil,
        scenarios: [String]? = nil,
        routes: [String]? = nil
    ) async throws -> MatrixRunResult {
        var params: [String: JSONValue] = ["manifestPath": .string(manifestPath)]
        if let targets { params["targets"] = .array(targets.map(JSONValue.string)) }
        if let scenarios { params["scenarios"] = .array(scenarios.map(JSONValue.string)) }
        if let routes { params["routes"] = .array(routes.map(JSONValue.string)) }
        let value = try await call(method: "matrix.run", params: .object(params))
        return try value.decode(MatrixRunResult.self)
    }

    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult {
        let params: JSONValue = .object([
            "beforePath": .string(beforePath),
            "afterPath": .string(afterPath),
        ])
        let value = try await call(method: "diff.run", params: params)
        return try value.decode(DiffRunResult.self)
    }

    func runAudit(
        targetPath: String? = nil,
        session: String? = nil,
        snapshot: String? = nil,
        platform: FaberPlatform
    ) async throws -> FaberProtocol.AuditReceipt {
        var params: [String: JSONValue] = [
            "platform": .string(platform.rawValue),
            "static": .bool(targetPath != nil),
            "live": .bool(session != nil),
        ]
        if let targetPath { params["targetPath"] = .string(targetPath) }
        if let session { params["session"] = .string(session) }
        if let snapshot { params["snapshot"] = .string(snapshot) }
        let value = try await call(method: "audit.run", params: .object(params))
        return try value.decode(FaberProtocol.AuditReceipt.self)
    }

    func subscribeMedia(session: String, codecPref: String = "jpeg", maxFps: Int = 30) async throws -> MediaSubscribeReceipt {
        let params: JSONValue = .object([
            "session": .string(session),
            "codecPref": .string(codecPref),
            "maxFps": .integer(Int64(maxFps)),
        ])
        let value = try await call(method: "media.subscribe", params: params)
        return try value.decode(MediaSubscribeReceipt.self)
    }

    func addPin(
        projectId: String,
        session: String,
        targetId: String,
        platform: FaberPlatform,
        deviceClass: PinRecord.DeviceClass,
        screenId: String,
        scenario: PinRecord.Scenario,
        nx: Double,
        ny: Double,
        node: InspectNode?,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord {
        var params: [String: JSONValue] = [
            "op": .string("add"),
            "projectId": .string(projectId),
            "session": .string(session),
            "targetId": .string(targetId),
            "platform": .string(platform.rawValue),
            "deviceClass": .string(deviceClass.rawValue),
            "screenId": .string(screenId),
            "scenario": try JSONValue(encoding: scenario),
            "nx": .number(nx),
            "ny": .number(ny),
            "measuredRuleIds": .array(measuredRuleIds.map(JSONValue.string)),
        ]
        if let node { params["node"] = try JSONValue(encoding: node) }
        if let note { params["note"] = .string(note) }
        let value = try await call(method: "pins.op", params: .object(params))
        if case .object(let obj) = value, let pinVal = obj["pin"] {
            return try pinVal.decode(PinRecord.self)
        }
        return try value.decode(PinRecord.self)
    }

    func listPins(projectId: String? = nil) async throws -> [PinRecord] {
        var params: [String: JSONValue] = ["op": .string("list")]
        if let projectId { params["projectId"] = .string(projectId) }
        let value = try await call(method: "pins.op", params: .object(params))
        struct Envelope: Codable { let pins: [PinRecord] }
        return try value.decode(Envelope.self).pins
    }

    func verifyPin(pinId: String) async throws -> PinRecord? {
        let value = try await call(method: "pins.op", params: .object(["op": .string("verify"), "pinId": .string(pinId)]))
        if case .object(let obj) = value, let pinVal = obj["pin"] {
            return try? pinVal.decode(PinRecord.self)
        }
        return try? value.decode(PinRecord.self)
    }

    func resolvePin(pinId: String) async throws -> PinRecord? {
        let value = try await call(method: "pins.op", params: .object(["op": .string("resolve"), "pinId": .string(pinId)]))
        if case .object(let obj) = value, let pinVal = obj["pin"] {
            return try? pinVal.decode(PinRecord.self)
        }
        return try? value.decode(PinRecord.self)
    }

    // MARK: - Media Channel Subscription Reader

    func startMediaStreamListener() {
        streamLock.lock()
        if isListeningMedia {
            streamLock.unlock()
            return
        }
        isListeningMedia = true
        streamLock.unlock()

        let socketURL = mediaSocketURL
        let continuation = mediaStreamContinuation

        mediaReaderTask = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let shouldContinue = self.streamLock.withLock { self.isListeningMedia }
                if !shouldContinue { break }

                do {
                    let fd = try Self.connectUnixSocket(at: socketURL.path)
                    self.streamLock.withLock { self.mediaSocketFD = fd }
                    defer {
                        self.streamLock.withLock {
                            if self.mediaSocketFD == fd { self.mediaSocketFD = -1 }
                        }
                        Darwin.close(fd)
                    }

                    var buffer = Data()
                    var chunk = [UInt8](repeating: 0, count: 65_536)
                    while !Task.isCancelled {
                        let n = Darwin.read(fd, &chunk, chunk.count)
                        if n <= 0 { break }
                        buffer.append(contentsOf: chunk[0..<n])
                        while let frame = try MediaFrameCodec.decodeNext(from: &buffer) {
                            continuation?.yield(frame)
                        }
                    }
                } catch {
                    try? await Task.sleep(nanoseconds: LiveWallMetrics.mediaRetryDelayNanoseconds)
                }
            }
        }
    }

    func stopMediaStreamListener() {
        streamLock.lock()
        isListeningMedia = false
        let fd = mediaSocketFD
        mediaSocketFD = -1
        let task = mediaReaderTask
        mediaReaderTask = nil
        streamLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        task?.cancel()
    }

    // MARK: - Raw JSON-RPC over Unix Socket

    private func call(method: String, params: JSONValue) async throws -> JSONValue {
        let reqID: Int64 = rpcLock.withLock {
            let current = nextRequestID
            nextRequestID += 1
            return current
        }
        let socketURL = controlSocketURL
        let request = JSONRPCMessage.request(id: .integer(reqID), method: method, params: params)

        return try await Task.detached(priority: .userInitiated) {
            let fd = try Self.connectUnixSocket(at: socketURL.path)
            defer { Darwin.close(fd) }

            let payload = try JSONRPCCodec.encode(request)
            try Self.writeAll(fd: fd, data: payload)

            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 16_384)
            while true {
                if let message = try JSONRPCCodec.decodeNext(from: &buffer) {
                    switch message {
                    case .result(_, let value):
                        return value
                    case .error(_, let rpcError):
                        if let data = rpcError.data, let failure = try? data.decode(AgentFailure.self) {
                            throw DaemonClientError.agentFailure(failure)
                        }
                        throw DaemonClientError.rpcError(code: rpcError.code, message: rpcError.message)
                    default:
                        throw DaemonClientError.invalidResponse("Unexpected JSON-RPC message kind.")
                    }
                }
                let n = Darwin.read(fd, &chunk, chunk.count)
                if n < 0 {
                    throw DaemonClientError.daemonUnavailable(
                        socketPath: socketURL.path,
                        reason: String(cString: strerror(errno))
                    )
                }
                if n == 0 {
                    throw DaemonClientError.invalidResponse("Socket closed before complete JSON-RPC reply.")
                }
                buffer.append(contentsOf: chunk[0..<n])
            }
        }.value
    }

    private nonisolated static func connectUnixSocket(at path: String) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DaemonClientError.daemonUnavailable(
                socketPath: path,
                reason: String(cString: strerror(errno))
            )
        }
        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            throw DaemonClientError.daemonUnavailable(socketPath: path, reason: "Socket path exceeds sun_path limit")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (idx, byte) in bytes.enumerated() {
                buf[idx] = UInt8(bitPattern: byte)
            }
        }
        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard res == 0 else {
            let reason = String(cString: strerror(errno))
            Darwin.close(fd)
            throw DaemonClientError.daemonUnavailable(socketPath: path, reason: reason)
        }
        return fd
    }

    private nonisolated static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 {
                    throw DaemonClientError.daemonUnavailable(
                        socketPath: "control.sock",
                        reason: String(cString: strerror(errno))
                    )
                }
                sent += n
            }
        }
    }
}
#endif
