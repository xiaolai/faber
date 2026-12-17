#if !FABER_APP_STORE
import Darwin
import Foundation
import FaberProtocol
import FaberRuntime
import FaberCore
import Synchronization

/// One service owns both channels and the same ledger for the lifetime of faberd.
public final class FaberDaemonService: Sendable {
    private let server: DaemonServer
    private let ledger: SQLiteLedger

    public convenience init(paths: DaemonPaths = .standard) throws {
        try self.init(paths: paths, runtime: RuntimeSessions(paths: paths))
    }

    init(paths: DaemonPaths, runtime: any SessionRuntime) throws {
        let router = try DaemonRouter(paths: paths, runtime: runtime)
        ledger = router.ledger
        server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL,
                              mediaHub: router.media, handler: router.handle)
    }

    public func start() throws { try server.start(onAcquire: ledger.beginBoot) }
    public func stop() { server.stop() }
}

struct SessionStart: Decodable {
    let targetId: String
    let platform: FaberPlatform
    let device: String?
    let posture: FaberPosture?
    let viewport: [Int]?
    let baseURL, bundleId, manifestPath: String?
}

typealias Session = SQLiteLedger.Session
enum StopOutcome { case stopped, detached }

/// Resolve a request without mutating the surface. Only an update that is
/// ready for dispatch should invalidate existing references.
struct TargetUpdate {
    var unverifiedSettings: [String] = []
    let perform: () throws -> Void
}

/// A driver returns the actual runtime identity. It must throw on unverified
/// shutdown and must never re-dispatch input after a lost acknowledgement.
protocol SessionRuntime: Sendable {
    func start(_ request: SessionStart) throws -> LiveSession
    func discardStart(_ live: LiveSession) throws
    func stop(_ session: Session) throws -> StopOutcome
    func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation
    func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt
    func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate
}

extension SessionRuntime {
    // Drivers with no separate runtime registry need no compensating write.
    func discardStart(_ live: LiveSession) throws {}
}

extension JSONRPCError {
    static func invalid(_ message: String = "Invalid params") -> Self { .init(code: -32602, message: message) }
    static func offline(_ message: String) -> Self {
        .init(code: -32003, message: message, data: .object(["exitCode": .integer(3)]))
    }
}

final class DaemonRouter: Sendable {
    let ledger: SQLiteLedger
    let artifacts: ArtifactStore
    let paths: DaemonPaths
    let media = MediaHub(allowsListeners: true)
    private let runtime: any SessionRuntime
    private let boot = DispatchTime.now().uptimeNanoseconds
    // Serialize changes to one surface without holding a global lock during I/O.
    private let lanes = Mutex<[String: (lock: NSLock, users: Int)]>([:])

    private func serialized<T>(_ id: String, _ body: () throws -> T) rethrows -> T {
        let lock = lanes.withLock { lanes in
            var entry = lanes[id] ?? (lock: NSLock(), users: 0)
            entry.users += 1
            lanes[id] = entry
            return entry.lock
        }
        defer {
            lanes.withLock { lanes in
                lanes[id]?.users -= 1
                if lanes[id]?.users == 0 { lanes[id] = nil }
            }
        }
        return try lock.withLock(body)
    }

    init(paths: DaemonPaths, runtime: any SessionRuntime) throws {
        self.paths = paths
        self.runtime = runtime
        ledger = try SQLiteLedger(url: paths.databaseURL)
        artifacts = ArtifactStore(root: paths.artifactsURL)
    }

    func handle(_ method: String, _ params: JSONValue?) throws -> JSONValue {
        let value = params ?? .object([:])
        guard case .object(let fields) = value else { throw JSONRPCError.invalid() }
        do {
            switch method {
            case "daemon.health":
                return try health()
            case "session.start":
                let request = try value.decode(SessionStart.self)
                guard !request.targetId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      request.viewport.map({ $0.count == 2 && $0.allSatisfy { (1...65535).contains($0) } }) != false
                else { throw JSONRPCError.invalid() }
                let live = try runtime.start(request)
                let record: Session
                do {
                    guard live.platform.rawValue == request.platform.rawValue else {
                        throw JSONRPCError.offline("Unexpected runtime platform")
                    }
                    record = try ledger.startSession(targetId: request.targetId, platform: request.platform,
                        device: live.device, posture: live.posture?.rawValue,
                        captureKind: request.platform == .web ? .continuousVideo : .sampledPreview,
                        sessionId: live.sessionId, manifestPath: request.manifestPath)
                } catch {
                    try runtime.discardStart(live)
                    throw error
                }
                return try JSONValue(encoding: record)
            case "session.list":
                struct Filter: Decodable { let targetId: String?; let platform: FaberPlatform? }
                let filter = try value.decode(Filter.self)
                let sessions = try ledger.sessions(targetId: filter.targetId, platform: filter.platform)
                return .object(["sessions": try JSONValue(encoding: sessions)])
            case "app.run": return try app(value)
            case "matrix.run": return try matrix(value)
            case "pins.op": return try pins(value)
            case "target.set":
                guard case .string(let id) = fields["session"], !id.isEmpty else { throw JSONRPCError.invalid() }
                let (observation, sha, unverified) = try applyTarget(fields, session: id)
                var result: [String: JSONValue] = [
                    "status": .string(observation.isGradable && unverified.isEmpty ? "settled" : "sampled"),
                    "frameSha256": .string(sha), "epoch": .unsigned(observation.epoch)
                ]
                if !unverified.isEmpty { result["unverifiedSettings"] = .array(unverified.map(JSONValue.string)) }
                return .object(["resultsBySession": .object([id: .object(result)])])
            case "act", "inspect", "session.stop", "media.subscribe":
                guard case .string(let id) = fields["session"], !id.isEmpty else { throw JSONRPCError.invalid() }
                return try withSession(id, method: method, value: value)
            case "diff.run", "baseline.op", "hig.query", "audit.run":
                return try analysis(method, value: value)
            default: throw JSONRPCError(code: -32601, message: "Method not found")
            }
        } catch is AgentContractError {
            throw JSONRPCError.invalid()
        } catch let error as LiveRuntimeError {
            throw JSONRPCError.offline(error.localizedDescription)
        } catch let error as VisualDiffError {
            throw JSONRPCError.invalid(error.localizedDescription)
        }
    }

    private func health() throws -> JSONValue {
        let all = try ledger.sessions()
        let heavy = all.filter { [.macos, .windows, .linux].contains($0.platform) }
        let ram = ProcessInfo.processInfo.physicalMemory
        let reserve: UInt64 = 10 << 30
        let ceiling = min(ram / 5 * 3 + ram % 5 * 3 / 5, ram - min(ram, reserve))
        return .object([
            "pid": .integer(Int64(getpid())), "version": .string("0.3.0"),
            "uptimeMs": .integer(Int64((DispatchTime.now().uptimeNanoseconds - boot) / 1_000_000)),
            "memoryCeilingBytes": .integer(Int64(ceiling)), "activeHeavyVMs": .integer(Int64(heavy.count)),
            "sessionsCount": .integer(Int64(all.count))
        ])
    }

    /// Matrix and interactive navigation must capture exactly the state
    /// applied by this request. Other targets have independent locks.
    func applyTarget(_ fields: [String: JSONValue], session id: String) throws
        -> (observation: InspectObservation, sha256: String, unverifiedSettings: [String]) {
        let supported = ["session", "routeId", "theme", "fixture", "posture", "scope", "contrast", "textScale", "locale"]
        guard fields["session"] == .string(id), fields.keys.allSatisfy(supported.contains),
              ["this", "single", "visible", "all"].contains(try fields["scope"]?.decode(String.self) ?? "single")
        else { throw JSONRPCError.invalid("Unsupported target setting or scope") }
        let posture = try fields["posture"]?.decode(FaberPosture.self)
        return try serialized(id) {
            guard let current = try ledger.sessions().first(where: { $0.session == id }) else {
                throw JSONRPCError.invalid("Unknown session")
            }
            let update = try runtime.prepareTarget(fields, session: current)
            // Invalidate references before applying a potentially destructive
            // navigation, including when its acknowledgement goes missing.
            let epoch = try ledger.advanceEpoch(id)
            try update.perform()
            if let posture { try ledger.setPosture(posture, session: id) }
            guard let updated = try ledger.sessions().first(where: { $0.session == id }) else {
                throw JSONRPCError.offline("Session ended during update")
            }
            let request = try InspectRequest(session: id, epoch: epoch, timeoutMs: 10_000)
            let observation = try runtime.inspect(request, session: updated)
            return (observation, try persist(observation, in: updated), update.unverifiedSettings)
        }
    }

    private func withSession(_ id: String, method: String, value: JSONValue) throws -> JSONValue {
        try serialized(id) {
            // Resolve durable outcomes even for stopped sessions. A new action
            // cannot be reserved without a live, current snapshot.
            if method == "act" {
                let request = try value.decode(ActRequest.self)
                let receipt = try ledger.performAction(request) {
                    guard let current = try ledger.sessions().first(where: { $0.session == id }),
                          let digest = try ledger.snapshotTreeSHA256(session: id, snapshot: request.snapshot) else {
                        throw AgentFailure(code: .staleRef, message: "Missing observation.", actionId: request.actionId)
                    }
                    guard let prior = try? JSONDecoder().decode(InspectObservation.self, from: artifacts.read(digest)),
                          prior.session == id, prior.platform == current.platform, prior.epoch == request.epoch,
                          prior.snapshot == request.snapshot else {
                        throw AgentFailure(code: .staleRef, message: "Invalid observation.", actionId: request.actionId)
                    }
                    let result = try runtime.act(request, session: current, previous: prior)
                    guard result.session == id, result.epoch == request.epoch, result.snapshot == request.snapshot,
                          result.actionId == request.actionId else { throw POSIXError(.EPROTO) }
                    if let observation = result.observation {
                        // A lost post-action capture must never be described as
                        // STALE_REF (not sent) once dispatch has occurred.
                        do { try persist(observation, in: current) }
                        catch { throw AgentFailure(code: .outcomeUnknown, message: "Post-action capture failed.",
                                                   actionId: request.actionId) }
                    }
                    return result
                }
                return try JSONValue(encoding: receipt)
            }
            guard let current = try ledger.sessions().first(where: { $0.session == id }) else {
                if method == "inspect" { throw AgentFailure(code: .staleRef, message: "Session stopped.") }
                throw JSONRPCError.invalid("Unknown session")
            }
            switch method {
            case "session.stop":
                let outcome = try runtime.stop(current)
                try ledger.stopSession(id)
                media.end(session: id)
                if outcome == .detached {
                    return .object(["ok": .bool(true), "verifiedDead": .bool(false), "detached": .bool(true)])
                }
                return .object(["ok": .bool(true), "verifiedDead": .bool(true)])
            case "media.subscribe":
                struct Preference: Decodable {
                    enum Codec: String, Decodable { case png, jpeg, h264 }
                    enum Binding: String, Decodable { case token }
                    let binding: Binding?
                    let codecPref: Codec?
                    let maxFps: Int?
                }
                let preference = try value.decode(Preference.self)
                guard (1...240).contains(preference.maxFps ?? 30) else { throw JSONRPCError.invalid() }
                if !media.hasFrame(session: id, generation: current.epoch) {
                    // A viewer joining a quiet target needs an initial frame. This
                    // preview must not supersede the agent’s current snapshot.
                    let request = try InspectRequest(session: id, epoch: current.epoch, timeoutMs: 10_000)
                    let preview = try runtime.inspect(request, session: current)
                    try persist(preview, in: current, previewOnly: true)
                }
                let peer = DaemonServer.requestPeer
                return try media.subscribe(session: id, generation: current.epoch, maxFps: preference.maxFps,
                                           peer: peer, dedicated: peer == nil || preference.binding == .token)
            case "inspect":
                let request = try value.decode(InspectRequest.self)
                guard request.epoch == current.epoch else { throw AgentFailure(code: .staleRef, message: "Epoch changed.") }
                let observation = try runtime.inspect(request, session: current)
                try persist(observation, in: current)
                return try JSONValue(encoding: observation)
            default: throw JSONRPCError(code: -32601, message: "Method not found")
            }
        }
    }

    @discardableResult
    private func persist(_ observation: InspectObservation, in session: Session, previewOnly: Bool = false) throws -> String {
        guard observation.session == session.session, observation.epoch == session.epoch,
              observation.platform == session.platform else { throw JSONRPCError.offline("Mismatched capture identity") }
        let frame = observation.frame
        let bytes = try Data(contentsOf: URL(fileURLWithPath: frame.clean.image))
        guard bytes.count <= MediaFrameHeader.maxPayloadSize else { throw WireCodecError.payloadTooLarge }
        guard let size = LayerNormalizer.rasterDimensions(from: bytes),
              [Int(size.width), Int(size.height)] == frame.clean.px,
              bytes.starts(with: [0xff, 0xd8]) || bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw JSONRPCError.offline("Invalid capture or frame dimensions")
        }
        let clean = try artifacts.put(bytes)
        if !previewOnly {
            let som = try frame.som.map { try artifacts.put(Data(contentsOf: URL(fileURLWithPath: $0.image))) }
            let tree = try artifacts.put(JSONEncoder().encode(observation))
            try ledger.saveSnapshot(observation, cleanSHA256: clean, somSHA256: som, treeSHA256: tree)
        }
        let now = DispatchTime.now().uptimeNanoseconds
        let header = try MediaFrameHeader(
            codec: bytes.starts(with: [0xff, 0xd8]) ? .jpeg : .png,
            captureKind: observation.isGradable ? .settledStill : .sampledPreview,
            flags: observation.isGradable ? [.keyframe, .settled] : [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash(session.session), generation: session.epoch,
            seq: now, ptsNs: now, width: UInt16(frame.clean.px[0]), height: UInt16(frame.clean.px[1]),
            payloadLen: UInt32(bytes.count))
        try media.publish(MediaFrame(header: header, payload: bytes))
        return clean
    }
}
#endif
