import Darwin
import Foundation
import FaberProtocol
import FaberRuntime

public struct DaemonPaths: Sendable, Equatable {
    public static var standard: DaemonPaths {
        DaemonPaths(rootURL: FaberEnvironment.current.dataDir)
    }
    public let rootURL: URL
    private let customControlURL: URL?
    private let customMediaURL: URL?
    public var directory: URL { rootURL.appendingPathComponent("daemon", isDirectory: true) }
    public var controlURL: URL { customControlURL ?? directory.appendingPathComponent("control.sock") }
    public var mediaURL: URL { customMediaURL ?? directory.appendingPathComponent("media.sock") }
    public var databaseURL: URL { rootURL.appendingPathComponent("state/faber.db") }
    /// Canonical live-session registry path shared with CLI (`FaberPaths.liveSessionsFileURL`).
    public var liveSessionsURL: URL {
        if self == .standard,
           let env = ProcessInfo.processInfo.environment["FABER_LIVE_SESSIONS_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json", isDirectory: false)
    }
    /// Canonical centralized `machines.json` path delegated strictly to `FaberEnvironment`.
    public var machinesConfigURL: URL {
        FaberEnvironment.current.machinesConfigURL(forDataDir: rootURL)
    }

    /// Canonical `runners.json` path delegated strictly to `FaberEnvironment` (no 3-way split).
    public var runnersConfigURL: URL {
        FaberEnvironment.current.runnersConfigURL(forDataDir: rootURL)
    }

    /// Authoritative machine/runner configuration file URL for this `DaemonPaths`.
    /// Prefers `machines.json` when present or on the standard profile (when `FABER_RUNNERS_CONFIG_PATH`
    /// is unset), while preserving explicit `runners.json` overrides for isolated tests.
    public var effectiveRunnerConfigURL: URL {
        if FileManager.default.fileExists(atPath: machinesConfigURL.path) {
            return machinesConfigURL
        }
        if self == .standard && MachinesRegistry.usesMachinesStoreForDefaultRunnersPath() {
            return machinesConfigURL
        }
        return runnersConfigURL
    }
    public var artifactsURL: URL { rootURL.appendingPathComponent("artifacts/sha256", isDirectory: true) }
    public var logsURL: URL { rootURL.appendingPathComponent("logs", isDirectory: true) }

    public init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL
        self.customControlURL = nil
        self.customMediaURL = nil
    }

    public init(controlURL: URL, mediaURL: URL, rootURL: URL? = nil) {
        let cleanControl = controlURL.standardizedFileURL
        let cleanMedia = mediaURL.standardizedFileURL
        self.rootURL = (rootURL ?? cleanControl.deletingLastPathComponent()).standardizedFileURL
        self.customControlURL = cleanControl
        self.customMediaURL = cleanMedia
    }

    public static func controlSocketPath(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let raw = environment["FABER_CONTROL_SOCK"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        if let dir = environment["FABER_DAEMON_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("control.sock").path
        }
        if let home = environment["FABER_HOME"], home.hasPrefix("/") {
            return URL(fileURLWithPath: home).appending(path: "daemon/control.sock").path
        }
        return standard.controlURL.path
    }

    public static func fromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DaemonPaths {
        let path = controlSocketPath(environment: environment)
        // Don't re-standardize a default socket before it exists. Foundation
        // may spell /tmp differently for the parent and its missing child.
        let defaults = standard
        if path == defaults.controlURL.path { return defaults }
        let control = URL(fileURLWithPath: path)
        let media = control.deletingLastPathComponent().appendingPathComponent("media.sock")
        if control.standardizedFileURL == defaults.controlURL.standardizedFileURL {
            return defaults
        }
        return DaemonPaths(controlURL: control, mediaURL: media)
    }
}

// DaemonHealthStatus and DaemonSessionSummary live in FaberProtocol so sandboxed FaberApp can share them.


// DaemonRuntimeCapability lives in FaberProtocol so sandboxed FaberApp can share it.

public struct DaemonCallResult: Sendable, Equatable {
    public let data: Data
    public let exitCode: Int32

    public init(data: Data, exitCode: Int32) {
        self.data = data
        self.exitCode = exitCode
    }
}

/// Thread-safe bounded pool of persistent Unix domain sockets keyed by socket path.
/// Reuses connections accepted by `DaemonServer.serveControl` while discarding dead sockets pre-write.
final class UnixSocketPool: @unchecked Sendable {
    static let shared = UnixSocketPool(maxIdlePerPath: 8)

    private struct Entry {
        let socket: UnixSocket
        let inode: ino_t
    }

    private let maxIdlePerPath: Int
    private let lock = NSLock()
    private var idle: [String: [Entry]] = [:]

    init(maxIdlePerPath: Int) {
        self.maxIdlePerPath = max(1, maxIdlePerPath)
    }

    static func socketInode(at path: String) -> ino_t? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK else { return nil }
        return info.st_ino
    }

    func checkout(path: String, timeout: TimeInterval) -> (socket: UnixSocket, inode: ino_t)? {
        guard let currentInode = Self.socketInode(at: path) else {
            drain(path: path)
            return nil
        }
        while true {
            let candidate: Entry? = lock.withLock {
                guard var list = idle[path], !list.isEmpty else { return nil }
                let entry = list.removeLast()
                idle[path] = list.isEmpty ? nil : list
                return entry
            }
            guard let entry = candidate else { return nil }
            // Discard sockets belonging to an older server inode or closed by peer before writing.
            if entry.inode != currentInode || entry.socket.hasReachedEOF {
                entry.socket.close()
                continue
            }
            do {
                try entry.socket.setTimeout(timeout)
                return (entry.socket, entry.inode)
            } catch {
                entry.socket.close()
                continue
            }
        }
    }

    func checkin(_ socket: UnixSocket, path: String, inode: ino_t?) {
        guard let inode, Self.socketInode(at: path) == inode, !socket.hasReachedEOF else {
            socket.close()
            return
        }
        let drop: Bool = lock.withLock {
            var list = idle[path] ?? []
            guard list.count < maxIdlePerPath else { return true }
            list.append(Entry(socket: socket, inode: inode))
            idle[path] = list
            return false
        }
        if drop {
            socket.close()
        }
    }

    func drain(path: String? = nil) {
        let entries: [Entry] = lock.withLock {
            if let path {
                return idle.removeValue(forKey: path) ?? []
            }
            let all = idle.values.flatMap { $0 }
            idle.removeAll()
            return all
        }
        for entry in entries { entry.socket.close() }
    }
}

/// Persistent pooled RPCs reuse idle control sockets when healthy.
/// Call from a background task, including when reading a media stream.
/// A mutating `act` call is never retransmitted once written.
public struct FaberDaemonClient: Sendable {
    public let paths: DaemonPaths
    public let timeout: TimeInterval
    private let launch: @Sendable () throws -> Void

    public init(paths: DaemonPaths = .standard, timeout: TimeInterval = 30) {
        self.init(paths: paths, timeout: timeout) {
            guard paths == .standard else { throw POSIXError(.ENOENT) }
            try DaemonLaunchAgent.start()
        }
    }

    init(paths: DaemonPaths, timeout: TimeInterval, launch: @escaping @Sendable () throws -> Void) {
        self.paths = paths
        self.timeout = timeout
        self.launch = launch
    }

    public static func forEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: TimeInterval = 30
    ) -> FaberDaemonClient {
        FaberDaemonClient(paths: DaemonPaths.fromEnvironment(environment), timeout: timeout)
    }

    public static func isControlSocketPresent(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        var info = stat()
        return lstat(DaemonPaths.controlSocketPath(environment: environment), &info) == 0
            && info.st_mode & S_IFMT == S_IFSOCK
            && info.st_uid == geteuid()
    }

    @TaskLocal public static var controlModeOverride: String?

    public static func controlMode(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let override = controlModeOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return override.lowercased()
        }
        if let mode = environment["FABER_CONTROL_MODE"]?.trimmingCharacters(in: .whitespacesAndNewlines), !mode.isEmpty {
            return mode.lowercased()
        }
        // One source of truth whenever faberd owns the session. Do not retry a
        // failed RPC in local mode, even if the socket disappears mid-command.
        return isControlSocketPresent(environment: environment) ? "daemon" : "local"
    }

    private static let safeIdempotentRetryMethods: Set<String> = [
        "daemon.health",
        "daemon.logs",
        "runtime.capabilities",
        "session.list",
        "doctor",
        "workbench.state",
        "console.inventory",
        "hig.query",
    ]

    private func checkoutConnection(
        method: String,
        autoLaunch: Bool = true,
        timeout overrideTimeout: TimeInterval? = nil
    ) throws -> (socket: UnixSocket, recycled: Bool, inode: ino_t?) {
        let effectiveTimeout = overrideTimeout ?? timeout
        // Only pool/reuse sockets for explicitly idempotent read-only methods so non-idempotent
        // calls never hit an idle-close race after the pre-write EOF probe.
        if Self.safeIdempotentRetryMethods.contains(method),
           let pooled = UnixSocketPool.shared.checkout(path: paths.controlURL.path, timeout: effectiveTimeout) {
            return (pooled.socket, true, pooled.inode)
        }
        let fresh = try connection(autoLaunch: autoLaunch, timeout: overrideTimeout)
        return (fresh, false, UnixSocketPool.socketInode(at: paths.controlURL.path))
    }

    private func connection(autoLaunch: Bool = true, timeout overrideTimeout: TimeInterval? = nil) throws -> UnixSocket {
        let effectiveTimeout = overrideTimeout ?? timeout
        do {
            return try UnixSocket.connect(to: paths.controlURL, timeout: effectiveTimeout)
        } catch let error as POSIXError where autoLaunch && (error.code == .ENOENT || error.code == .ECONNREFUSED) {
            // Only a failed connect is safe to retry. Never retry a write or a read.
            try launch()
            let deadline = ContinuousClock.now + .seconds(min(5, effectiveTimeout))
            while true {
                do {
                    return try UnixSocket.connect(to: paths.controlURL, timeout: effectiveTimeout)
                } catch let failure as POSIXError where failure.code == .ENOENT || failure.code == .ECONNREFUSED {
                    guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
                    Thread.sleep(forTimeInterval: 0.025)
                }
            }
        }
    }

    public func ensureDaemonRunning() throws {
        guard case .object(let health) = try call("daemon.health"),
              case .integer(let pid) = health["pid"], pid > 0 else { throw POSIXError(.EPROTO) }
    }

    public func health(autoLaunch: Bool = true) throws -> DaemonHealthStatus {
        try call("daemon.health", autoLaunch: autoLaunch).decode(DaemonHealthStatus.self)
    }

    public func listSessions(targetId: String? = nil, platform: FaberPlatform? = nil) throws -> [DaemonSessionSummary] {
        struct Envelope: Decodable { let sessions: [DaemonSessionSummary] }
        var params: [String: JSONValue] = [:]
        if let targetId { params["targetId"] = .string(targetId) }
        if let platform { params["platform"] = .string(platform.rawValue) }
        return try call("session.list", params: params.isEmpty ? nil : .object(params)).decode(Envelope.self).sessions
    }

    public func design(_ request: DesignRequest, autoLaunch: Bool = false) throws -> DesignReceipt {
        let params = try JSONValue(encoding: request)
        return try call("design.\(request.op.rawValue)", params: params, autoLaunch: autoLaunch)
            .decode(DesignReceipt.self)
    }

    public func call(
        _ method: String,
        params: JSONValue? = nil,
        autoLaunch: Bool = true,
        timeout overrideTimeout: TimeInterval? = nil
    ) throws -> JSONValue {
        let id: JSONValue = .string(UUID().uuidString)
        let data = try JSONRPCCodec.encode(.request(id: id, method: method, params: params))
        let effectiveTimeout = overrideTimeout ?? timeout
        let (socket, recycled, socketInode) = try checkoutConnection(method: method, autoLaunch: autoLaunch, timeout: effectiveTimeout)
        var shouldReturnToPool = false
        defer {
            if shouldReturnToPool {
                UnixSocketPool.shared.checkin(socket, path: paths.controlURL.path, inode: socketInode)
            } else {
                socket.close()
            }
        }
        do {
            try socket.write(data)
            let message = try socket.readRPC()
            switch message {
            case .result(id, let result):
                shouldReturnToPool = Self.safeIdempotentRetryMethods.contains(method)
                return result
            case .error(id, let error):
                shouldReturnToPool = Self.safeIdempotentRetryMethods.contains(method)
                if let failure = Self.decodeAgentFailure(from: error.data) { throw failure }
                throw error
            default:
                throw POSIXError(.EPROTO)
            }
        } catch let error as JSONRPCError {
            throw error
        } catch let error as AgentFailure {
            throw error
        } catch {
            // If a recycled idle socket died on an idempotent read-only RPC, evict stale pool entries & reconnect once.
            if recycled, Self.safeIdempotentRetryMethods.contains(method) {
                socket.close()
                UnixSocketPool.shared.drain(path: paths.controlURL.path)
                let fresh = try connection(autoLaunch: autoLaunch, timeout: effectiveTimeout)
                let freshInode = UnixSocketPool.socketInode(at: paths.controlURL.path)
                var freshHealthy = false
                defer {
                    if freshHealthy {
                        UnixSocketPool.shared.checkin(fresh, path: paths.controlURL.path, inode: freshInode)
                    } else {
                        fresh.close()
                    }
                }
                try fresh.write(data)
                let message = try fresh.readRPC()
                switch message {
                case .result(id, let result):
                    freshHealthy = true
                    return result
                case .error(id, let error):
                    freshHealthy = true
                    if let failure = Self.decodeAgentFailure(from: error.data) { throw failure }
                    throw error
                default:
                    throw POSIXError(.EPROTO)
                }
            }
            guard method == "act" else { throw error }
            var actionId: String?
            if case .object(let fields) = params, case .string(let value) = fields["actionId"] { actionId = value }
            throw AgentFailure(code: .outcomeUnknown, message: "No valid reply after dispatch.", actionId: actionId)
        }
    }

    private static func decodeAgentFailure(from data: JSONValue?) -> AgentFailure? {
        guard let data else { return nil }
        if case .object(var fields) = data {
            fields.removeValue(forKey: "requestId")
            fields.removeValue(forKey: "correlationId")
            return try? JSONValue.object(fields).decode(AgentFailure.self)
        }
        return try? data.decode(AgentFailure.self)
    }

    /// Low-level framed JSON-RPC exchange preserving raw response bytes for CLI/daemon forwarding.
    /// Never retries after dispatch; unacknowledged `act` requests throw `AgentFailure(.outcomeUnknown)`.
    public func rawExchange(
        method: String,
        params: [String: Any],
        id: JSONValue = .integer(1),
        autoLaunch: Bool = false
    ) throws -> Data {
        let actionId = method == "act" ? params["actionId"] as? String : nil
        let requestUUID = UUID().uuidString
        let expectedID: JSONValue = (id == .integer(1)) ? .integer(1) : .string(requestUUID)
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id == .integer(1) ? 1 : requestUUID,
            "method": method,
            "params": params,
        ]
        let payload = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        guard !payload.isEmpty, payload.count <= JSONRPCCodec.maxPayloadSize else {
            throw WireCodecError.payloadTooLarge
        }
        var frame = withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) }
        frame.append(payload)
        let (socket, recycled, socketInode) = try checkoutConnection(method: method, autoLaunch: autoLaunch)
        var shouldReturnToPool = false
        defer {
            if shouldReturnToPool {
                UnixSocketPool.shared.checkin(socket, path: paths.controlURL.path, inode: socketInode)
            } else {
                socket.close()
            }
        }
        do {
            try socket.write(frame)
            let responseFrame = try socket.readControlFrame()
            let responseBody = Data(responseFrame.dropFirst(JSONRPCCodec.headerSize))
            if let actionId {
                switch try JSONDecoder().decode(JSONRPCMessage.self, from: responseBody) {
                case .error(.integer(1), _): break
                case .result(.integer(1), .object(let receipt)) where receipt["actionId"] == .string(actionId): break
                default: throw POSIXError(.EPROTO)
                }
            } else if Self.safeIdempotentRetryMethods.contains(method),
                      let msg = try? JSONDecoder().decode(JSONRPCMessage.self, from: responseBody) {
                switch msg {
                case .result(let respId, _), .error(let respId, _):
                    if respId == expectedID {
                        shouldReturnToPool = true
                    }
                default:
                    break
                }
            }
            return responseBody
        } catch let failure as AgentFailure {
            throw failure
        } catch {
            if recycled, actionId == nil, Self.safeIdempotentRetryMethods.contains(method) {
                socket.close()
                UnixSocketPool.shared.drain(path: paths.controlURL.path)
                let fresh = try connection(autoLaunch: autoLaunch)
                let freshInode = UnixSocketPool.socketInode(at: paths.controlURL.path)
                var freshHealthy = false
                defer {
                    if freshHealthy {
                        UnixSocketPool.shared.checkin(fresh, path: paths.controlURL.path, inode: freshInode)
                    } else {
                        fresh.close()
                    }
                }
                try fresh.write(frame)
                let responseFrame = try fresh.readControlFrame()
                let responseBody = Data(responseFrame.dropFirst(JSONRPCCodec.headerSize))
                freshHealthy = true
                return responseBody
            }
            guard let actionId else { throw error }
            throw AgentFailure(code: .outcomeUnknown, message: "No valid reply after dispatch.", actionId: actionId)
        }
    }

    /// Executes a daemon JSON-RPC method and maps the reply into a CLI-ready JSON envelope and exit code.
    public func callResult(
        method: String,
        params: [String: Any],
        autoLaunch: Bool = false
    ) throws -> DaemonCallResult {
        let raw = try rawExchange(method: method, params: params, autoLaunch: autoLaunch)
        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return DaemonCallResult(data: raw, exitCode: 1)
        }
        if let err = object["error"] as? [String: Any] {
            let rpcCode = (err["code"] as? NSNumber)?.intValue ?? -32000
            let message = (err["message"] as? String) ?? "Daemon RPC error."
            if var failure = err["data"] as? [String: Any] {
                // Preserve AgentFailure contracts (STALE_REF, OUTCOME_UNKNOWN) intact.
                if failure["dispatch"] != nil || failure["retry"] != nil {
                    let encoded = try JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys])
                    return DaemonCallResult(data: encoded, exitCode: 1)
                }
                if let rawCode = (failure["exitCode"] as? NSNumber)?.intValue {
                    let code: Int32 = (rawCode > 0 && rawCode <= 255) ? Int32(rawCode) : 1
                    let msg = (failure["error"] as? String) ?? message
                    let errorCode = (failure["code"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        ?? (code == 3 ? "INFRA_UNAVAILABLE" : (code == 2 ? "USAGE_ERROR" : "DAEMON_ERROR"))
                    let retryable = (failure["retryable"] as? Bool) ?? (code == 3)
                    failure["ok"] = false
                    failure["exitCode"] = Int(code)
                    failure["error"] = [
                        "code": errorCode,
                        "message": msg,
                        "hint": code == 3
                            ? "Check daemon and runtime readiness with 'faber status --json' or 'faber doctor --json'."
                            : "Inspect the error details and adjust request parameters.",
                        "retryable": retryable,
                    ]
                    return DaemonCallResult(
                        data: try JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys]),
                        exitCode: code
                    )
                }
                let nonMetaKeys = Set(failure.keys).subtracting(["requestId", "correlationId"])
                if !nonMetaKeys.isEmpty {
                    let fallback = Self.rpcErrorEnvelope(rpcCode: rpcCode, message: message)
                    failure["ok"] = false
                    failure["exitCode"] = Int(fallback.exitCode)
                    if failure["error"] == nil, let errObj = fallback.body["error"] {
                        failure["error"] = errObj
                    }
                    let encoded = try JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys])
                    return DaemonCallResult(data: encoded, exitCode: fallback.exitCode)
                }
                // `data` carried only requestId/correlationId (attached by DaemonServer).
                // Emit the structured RPC error envelope with ok=false and non-zero exit code.
                var envelope = Self.rpcErrorEnvelope(rpcCode: rpcCode, message: message)
                if let reqId = failure["requestId"] { envelope.body["requestId"] = reqId }
                if let corrId = failure["correlationId"] { envelope.body["correlationId"] = corrId }
                let encoded = try JSONSerialization.data(withJSONObject: envelope.body, options: [.sortedKeys])
                return DaemonCallResult(data: encoded, exitCode: envelope.exitCode)
            }
            let envelope = Self.rpcErrorEnvelope(rpcCode: rpcCode, message: message)
            let encoded = try JSONSerialization.data(withJSONObject: envelope.body, options: [.sortedKeys])
            return DaemonCallResult(data: encoded, exitCode: envelope.exitCode)
        }
        guard let result = object["result"] else {
            return DaemonCallResult(data: raw, exitCode: 1)
        }
        let encoded = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        var exitCode: Int32 = 0
        if let dict = result as? [String: Any] {
            if let explicit = dict["exitCode"] as? Int {
                exitCode = (0...5).contains(explicit) ? Int32(explicit) : 1
            } else if let ok = dict["ok"] as? Bool, !ok {
                exitCode = 1
            } else if let effect = dict["effect"] as? String, effect == "failed" {
                exitCode = 1
            }
        }
        return DaemonCallResult(data: encoded, exitCode: exitCode)
    }

    private static func rpcErrorEnvelope(rpcCode: Int, message: String) -> (body: [String: Any], exitCode: Int32) {
        let exitCode: Int32
        let errorCode: String
        let hint: String
        let retryable: Bool
        switch rpcCode {
        case -32602:
            exitCode = 2
            errorCode = "INVALID_PARAMS"
            hint = "Check required arguments and valid enum values for this command."
            retryable = false
        case -32601:
            exitCode = 2
            errorCode = "METHOD_NOT_FOUND"
            hint = "Verify faberd version matches faber CLI ('faber status --json')."
            retryable = false
        case -32001:
            exitCode = 3
            errorCode = "INFRA_UNAVAILABLE"
            hint = "Check daemon and runtime readiness with 'faber status --json' or 'faber doctor --json'."
            retryable = true
        default:
            exitCode = 1
            errorCode = "DAEMON_ERROR"
            hint = "Inspect the error message and retry after correcting the target state."
            retryable = false
        }
        return (
            body: [
                "ok": false,
                "exitCode": Int(exitCode),
                "error": [
                    "code": errorCode,
                    "message": message,
                    "hint": hint,
                    "retryable": retryable,
                ],
            ],
            exitCode: exitCode
        )
    }

    // The first subscription may cold-start XCTest (45s), then open a WDA
    // session, decode its first frame and collect the accessibility tree.
    // Only the initial RPC needs this budget. Keep ordinary socket deadlines.
    var mediaHandshakeTimeout: TimeInterval { max(timeout, 90) }

    public func subscribe(session: String, codecPref: String? = nil, maxFps: Int? = nil,
                          shmCapable: Bool = false, autoLaunch: Bool = true) throws -> MediaStream {
        var params: [String: JSONValue] = ["session": .string(session), "binding": .string("token")]
        params["codecPref"] = codecPref.map(JSONValue.string)
        params["maxFps"] = maxFps.map { .integer(Int64($0)) }
        if shmCapable {
            params["shmCapable"] = .bool(true)
        }
        struct Subscription: Decodable { let streamToken: String; let generation: UInt64 }
        let ticket = try call("media.subscribe", params: .object(params), autoLaunch: autoLaunch,
                              timeout: mediaHandshakeTimeout).decode(Subscription.self)
        let socket = try UnixSocket.connect(to: paths.mediaURL, timeout: timeout)
        try socket.sendToken(ticket.streamToken)
        // A settled surface can legitimately be idle until its next interaction.
        try socket.setTimeout(0)
        return MediaStream(socket: socket, session: session, generation: ticket.generation)
    }
}

/// Swift-concurrency actor wrapper over `FaberDaemonClient` for structured async callers.
public actor FaberDaemonAsyncClient {
    private let client: FaberDaemonClient

    public init(paths: DaemonPaths = .standard, timeout: TimeInterval = 30) {
        self.client = FaberDaemonClient(paths: paths, timeout: timeout)
    }

    public init(client: FaberDaemonClient) {
        self.client = client
    }

    public func health() async throws -> DaemonHealthStatus {
        let client = self.client
        return try await Task.detached(priority: .userInitiated) {
            try client.health()
        }.value
    }

    public func listSessions(targetId: String? = nil, platform: FaberPlatform? = nil) async throws -> [DaemonSessionSummary] {
        let client = self.client
        return try await Task.detached(priority: .userInitiated) {
            try client.listSessions(targetId: targetId, platform: platform)
        }.value
    }

    public func call(_ method: String, params: JSONValue? = nil, timeout: TimeInterval? = nil) async throws -> JSONValue {
        let client = self.client
        return try await Task.detached(priority: .userInitiated) {
            try client.call(method, params: params, timeout: timeout)
        }.value
    }

    public func design(_ request: DesignRequest, autoLaunch: Bool = false) async throws -> DesignReceipt {
        let client = self.client
        return try await Task.detached(priority: .userInitiated) {
            try client.design(request, autoLaunch: autoLaunch)
        }.value
    }
}

public final class MediaStream: Sendable {
    private let socket: UnixSocket
    private let hash: UInt64
    public let generation: UInt64

    fileprivate init(socket: UnixSocket, session: String, generation: UInt64) {
        self.socket = socket
        self.hash = MediaFrameHeader.sessionHash(session)
        self.generation = generation
    }

    /// Read from one consumer. close() may be called from any thread to interrupt it.
    public func readFrame() throws -> MediaFrame {
        let frame = try socket.readFrame()
        guard frame.header.sessionHash == hash, frame.header.generation >= generation
        else { throw WireCodecError.invalidMediaHeader }
        return frame
    }

    public func setReadTimeout(_ seconds: TimeInterval) throws {
        try socket.setTimeout(seconds)
    }

    public func close() { socket.close() }
}
