#if !FABER_APP_STORE
import AppKit
import CoreGraphics
import Darwin
import FaberDaemonCore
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
    let epoch: UInt64?
    let unverifiedSettings: [String]?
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

    var isAmbiguousPostDispatchFailure: Bool {
        switch self {
        case .agentFailure(let failure):
            failure.code == .outcomeUnknown
        case .daemonUnavailable, .invalidResponse:
            true
        case .rpcError:
            false
        }
    }

    var agentFailureValue: AgentFailure? {
        if case .agentFailure(let failure) = self {
            return failure
        }
        return nil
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
        snapshot: String?,
        epoch: UInt64?,
        measuredRuleIds: [String],
        note: String?
    ) async throws -> PinRecord
    func listPins(projectId: String?) async throws -> [PinRecord]
    func verifyPin(pinId: String) async throws -> PinRecord?
    func resolvePin(pinId: String) async throws -> PinRecord?
    func startMediaStreamListener()
    func stopMediaStreamListener()
}

extension FaberDaemonClientProtocol {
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
        try await addPin(
            projectId: projectId,
            session: session,
            targetId: targetId,
            platform: platform,
            deviceClass: deviceClass,
            screenId: screenId,
            scenario: scenario,
            nx: nx,
            ny: ny,
            node: node,
            snapshot: nil,
            epoch: nil,
            measuredRuleIds: measuredRuleIds,
            note: note
        )
    }
}

// MARK: - FaberDaemonCore Adapter (On-Demand LaunchAgent + Custom Socket Overrides + Token-Bound FBM1)

/// Async Workbench client backed by `FaberDaemonCore.FaberDaemonClient`:
/// - Uses `DaemonPaths.standard` by default so first RPC starts `faberd` on demand via `DaemonLaunchAgent`.
/// - Retains explicit `controlSocketURL` / `mediaSocketURL` and `FABER_DAEMON_DIR` overrides without launching global `faberd`.
/// - Speaks token-bound `media.subscribe` + `MediaStream` (`FBM1` 48B-LE) without polling or post-dispatch replay.
final class FaberDaemonClient: FaberDaemonClientProtocol, @unchecked Sendable {
    let daemonPaths: DaemonPaths
    var controlSocketURL: URL { daemonPaths.controlURL }
    var mediaSocketURL: URL { daemonPaths.mediaURL }

    private let coreClient: FaberDaemonCore.FaberDaemonClient
    private let streamLock = NSLock()
    private var mediaStreamContinuation: AsyncStream<MediaFrame>.Continuation?
    private let underlyingMediaFrames: AsyncStream<MediaFrame>
    private var activeStreams: [String: StreamPump] = [:]
    private var isListeningMedia = false

    private final class StreamPump: @unchecked Sendable {
        let id = UUID()
        let stream: MediaStream
        var isReading = false
        init(stream: MediaStream) { self.stream = stream }
    }

    static var defaultDaemonDirectory: URL {
        if let envDir = ProcessInfo.processInfo.environment["FABER_DAEMON_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            return URL(fileURLWithPath: envDir, isDirectory: true).standardizedFileURL
        }
        return DaemonPaths.standard.directory
    }

    static func resolvePaths(controlSocketURL: URL? = nil, mediaSocketURL: URL? = nil) -> DaemonPaths {
        if controlSocketURL == nil && mediaSocketURL == nil {
            if let envDir = ProcessInfo.processInfo.environment["FABER_DAEMON_DIR"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !envDir.isEmpty {
                let dirURL = URL(fileURLWithPath: envDir, isDirectory: true).standardizedFileURL
                if dirURL == DaemonPaths.standard.directory.standardizedFileURL {
                    return .standard
                }
                return DaemonPaths(
                    controlURL: dirURL.appendingPathComponent("control.sock"),
                    mediaURL: dirURL.appendingPathComponent("media.sock")
                )
            }
            return .standard
        }

        let fallbackDir = defaultDaemonDirectory
        let resolvedControl = (controlSocketURL ?? fallbackDir.appendingPathComponent("control.sock")).standardizedFileURL
        let resolvedMedia = (mediaSocketURL ?? fallbackDir.appendingPathComponent("media.sock")).standardizedFileURL
        if resolvedControl == DaemonPaths.standard.controlURL.standardizedFileURL &&
            resolvedMedia == DaemonPaths.standard.mediaURL.standardizedFileURL {
            return .standard
        }
        return DaemonPaths(controlURL: resolvedControl, mediaURL: resolvedMedia)
    }

    init(
        controlSocketURL: URL? = nil,
        mediaSocketURL: URL? = nil,
        timeout: TimeInterval = 30
    ) {
        let paths = Self.resolvePaths(controlSocketURL: controlSocketURL, mediaSocketURL: mediaSocketURL)
        self.daemonPaths = paths
        self.coreClient = FaberDaemonCore.FaberDaemonClient(paths: paths, timeout: timeout)

        var capturedContinuation: AsyncStream<MediaFrame>.Continuation?
        self.underlyingMediaFrames = AsyncStream<MediaFrame>(
            bufferingPolicy: .bufferingNewest(LiveWallMetrics.mediaFrameMaxBufferDepth * 8)
        ) { continuation in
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
        return try decodeValue(DaemonHealthStatus.self, from: value)
    }

    func listSessions(targetId: String? = nil, platform: FaberPlatform? = nil) async throws -> [DaemonSessionSummary] {
        var params: [String: JSONValue] = [:]
        if let targetId { params["targetId"] = .string(targetId) }
        if let platform { params["platform"] = .string(platform.rawValue) }
        let value = try await call(method: "session.list", params: .object(params))
        struct Envelope: Codable { let sessions: [DaemonSessionSummary] }
        return try decodeValue(Envelope.self, from: value).sessions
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
            let status: String?
            let posture: FaberPosture?
        }
        let decoded = try decodeValue(StartResult.self, from: value)
        return DaemonSessionSummary(
            session: decoded.session,
            targetId: targetId,
            platform: platform,
            posture: decoded.posture ?? posture,
            status: decoded.status ?? "live",
            captureKind: decoded.captureKind,
            epoch: decoded.epoch,
            viewport: viewport
        )
    }

    func stopSession(session: String) async throws -> Bool {
        let value = try await call(method: "session.stop", params: .object(["session": .string(session)]))
        struct StopResult: Codable { let ok: Bool }
        return try decodeValue(StopResult.self, from: value).ok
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
        return try decodeValue(Envelope.self, from: value).resultsBySession
    }

    func inspect(request: InspectRequest) async throws -> InspectObservation {
        let params = try JSONValue(encoding: request)
        let value = try await call(method: "inspect", params: params)
        return try decodeValue(InspectObservation.self, from: value)
    }

    func act(request: ActRequest) async throws -> ActReceipt {
        let params = try JSONValue(encoding: request)
        let value = try await call(method: "act", params: params)
        return try decodeValue(ActReceipt.self, from: value)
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
        return try decodeValue(MatrixRunResult.self, from: value)
    }

    func runDiff(beforePath: String, afterPath: String) async throws -> DiffRunResult {
        let params: JSONValue = .object([
            "beforePath": .string(beforePath),
            "afterPath": .string(afterPath),
        ])
        let value = try await call(method: "diff.run", params: params)
        return try decodeValue(DiffRunResult.self, from: value)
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
        return try decodeValue(FaberProtocol.AuditReceipt.self, from: value)
    }

    func subscribeMedia(session: String, codecPref: String = "jpeg", maxFps: Int = 30) async throws -> MediaSubscribeReceipt {
        let client = coreClient
        let socketPath = controlSocketURL.path
        let stream: MediaStream = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let attached = try client.subscribe(session: session, codecPref: codecPref, maxFps: maxFps)
                    continuation.resume(returning: attached)
                } catch {
                    continuation.resume(throwing: Self.mapClientError(error, socketPath: socketPath))
                }
            }
        }

        let pump = StreamPump(stream: stream)
        var shouldStartReading = false
        let replaced: StreamPump? = streamLock.withLock {
            let old = activeStreams[session]
            activeStreams[session] = pump
            if isListeningMedia {
                pump.isReading = true
                shouldStartReading = true
            }
            return old
        }
        replaced?.stream.close()

        if shouldStartReading {
            startPumpLoop(session: session, pump: pump)
        }
        return MediaSubscribeReceipt(streamToken: "token-bound", generation: stream.generation)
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
        snapshot: String? = nil,
        epoch: UInt64? = nil,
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
        if let node {
            params["node"] = try JSONValue(encoding: node)
            if let ref = node.ref { params["ref"] = .string(ref) }
        }
        if let snapshot { params["snapshot"] = .string(snapshot) }
        if let epoch { params["epoch"] = .unsigned(epoch) }
        if let note { params["note"] = .string(note) }
        let value = try await call(method: "pins.op", params: .object(params))
        if case .object(let obj) = value, let pinVal = obj["pin"] {
            return try decodeValue(PinRecord.self, from: pinVal)
        }
        return try decodeValue(PinRecord.self, from: value)
    }

    func listPins(projectId: String? = nil) async throws -> [PinRecord] {
        var params: [String: JSONValue] = ["op": .string("list")]
        if let projectId { params["projectId"] = .string(projectId) }
        let value = try await call(method: "pins.op", params: .object(params))
        struct Envelope: Codable { let pins: [PinRecord] }
        return try decodeValue(Envelope.self, from: value).pins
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
        let pumpsToStart: [(String, StreamPump)] = streamLock.withLock {
            isListeningMedia = true
            var list: [(String, StreamPump)] = []
            for (session, pump) in activeStreams where !pump.isReading {
                pump.isReading = true
                list.append((session, pump))
            }
            return list
        }
        for (session, pump) in pumpsToStart {
            startPumpLoop(session: session, pump: pump)
        }
    }

    func stopMediaStreamListener() {
        let streamsToClose: [StreamPump] = streamLock.withLock {
            isListeningMedia = false
            let drained = Array(activeStreams.values)
            activeStreams.removeAll()
            return drained
        }
        for pump in streamsToClose {
            pump.stream.close()
        }
    }

    private func startPumpLoop(session: String, pump: StreamPump) {
        let continuation = mediaStreamContinuation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                self?.streamLock.withLock {
                    if self?.activeStreams[session]?.id == pump.id {
                        self?.activeStreams.removeValue(forKey: session)
                    }
                }
                pump.stream.close()
            }
            while true {
                let keepGoing = self?.streamLock.withLock {
                    self?.isListeningMedia == true && self?.activeStreams[session]?.id == pump.id
                } ?? false
                if !keepGoing { break }
                do {
                    let frame = try pump.stream.readFrame()
                    continuation?.yield(frame)
                } catch {
                    break
                }
            }
        }
    }

    // MARK: - Control RPC Execution via FaberDaemonCore

    private func call(method: String, params: JSONValue) async throws -> JSONValue {
        let client = coreClient
        let socketPath = controlSocketURL.path
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try client.call(method, params: params)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: Self.mapClientError(error, socketPath: socketPath))
                }
            }
        }
    }

    private func decodeValue<T: Decodable>(_ type: T.Type, from value: JSONValue) throws -> T {
        do {
            return try value.decode(type)
        } catch {
            throw DaemonClientError.invalidResponse(error.localizedDescription)
        }
    }

    private nonisolated static func mapClientError(_ error: Error, socketPath: String) -> DaemonClientError {
        if let clientError = error as? DaemonClientError {
            return clientError
        }
        if let failure = error as? AgentFailure {
            return .agentFailure(failure)
        }
        if let rpcError = error as? JSONRPCError {
            return .rpcError(code: rpcError.code, message: rpcError.message)
        }
        if let posix = error as? POSIXError {
            return .daemonUnavailable(socketPath: socketPath, reason: posix.localizedDescription)
        }
        if let wire = error as? WireCodecError {
            return .invalidResponse("\(wire)")
        }
        return .invalidResponse(error.localizedDescription)
    }
}
#endif
