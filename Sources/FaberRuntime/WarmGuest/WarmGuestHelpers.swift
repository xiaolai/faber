import Darwin
import FaberProtocol
import Foundation
import Synchronization

// MARK: - Warm Guest Platform & Error Taxonomy

public enum WarmGuestPlatform: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case macos
    case windows
    case android
    case harmony

    public var helperBinary: String {
        switch self {
        case .macos: "faber-macos-guest"
        case .windows: "faber-win-agent"
        case .android: "adb"
        case .harmony: "hdc"
        }
    }

    public var defaultTransportMode: String {
        switch self {
        case .macos: "unix-socket-jsonrpc"
        case .windows: "named-pipe-or-loopback-jsonrpc"
        case .android: "multiplexed-adb-shell"
        case .harmony: "multiplexed-hdc-shell"
        }
    }

    public var setupRemediation: String {
        switch self {
        case .macos: "Run '\(FaberRemediation.command(for: .macos))' (or pass --socket <path> / --host <ssh>)."
        case .windows: "Run '\(FaberRemediation.command(for: .windows))' (or pass --host <ssh> / loopback --port <n>)."
        case .android: "Run '\(FaberRemediation.command(for: .android))' and ensure 'adb' sees a booted emulator-* target."
        case .harmony: "Run '\(FaberRemediation.command(for: .harmony))' and ensure 'hdc list targets' shows a booted emulator."
        }
    }
}

public enum WarmGuestErrorCode: String, Codable, Equatable, Hashable, Sendable {
    case hostIsolationRefused = "HOST_ISOLATION_REFUSED"
    case helperUnavailable = "HELPER_UNAVAILABLE"
    case transportDisconnected = "TRANSPORT_DISCONNECTED"
    case timeout = "TIMEOUT"
    case protocolError = "PROTOCOL_ERROR"
    case outcomeUnknown = "OUTCOME_UNKNOWN"
    case guestError = "GUEST_ERROR"
    case invalidRequest = "INVALID_REQUEST"
}

public struct WarmGuestError: Error, LocalizedError, Codable, Equatable, Sendable {
    public let code: WarmGuestErrorCode
    public let platform: WarmGuestPlatform
    public let message: String
    public let remediation: String?
    public let requestId: UInt64?
    public let mutating: Bool

    public init(
        code: WarmGuestErrorCode,
        platform: WarmGuestPlatform,
        message: String,
        remediation: String? = nil,
        requestId: UInt64? = nil,
        mutating: Bool = false
    ) {
        self.code = code
        self.platform = platform
        self.message = message
        self.remediation = remediation
        self.requestId = requestId
        self.mutating = mutating
    }

    public var errorDescription: String? {
        if let remediation, !remediation.isEmpty {
            return "[\(code.rawValue)] \(platform.rawValue): \(message) \(remediation)"
        }
        return "[\(code.rawValue)] \(platform.rawValue): \(message)"
    }
}

// MARK: - Telemetry & Registry

public struct WarmGuestSessionTelemetry: Codable, Equatable, Sendable {
    public let key: String
    public let transport: String
    public let alive: Bool
    public let requestCount: UInt64
    public let reconnectCount: UInt64
    public let lastUsedAt: String?

    public init(
        key: String,
        transport: String,
        alive: Bool,
        requestCount: UInt64,
        reconnectCount: UInt64,
        lastUsedAt: String?
    ) {
        self.key = key
        self.transport = transport
        self.alive = alive
        self.requestCount = requestCount
        self.reconnectCount = reconnectCount
        self.lastUsedAt = lastUsedAt
    }
}

public struct WarmGuestHelperStatus: Codable, Equatable, Sendable {
    public let platform: WarmGuestPlatform
    public let helperBinary: String
    public let mode: String
    public let available: Bool
    public let pooledConnections: Int
    public let activeSessions: Int
    public let hits: UInt64
    public let misses: UInt64
    public let reconnects: UInt64
    public let fallbacks: UInt64
    public let errors: UInt64
    public let outcomeUnknownCount: UInt64
    public let totalLatencyMs: Double
    public let lastErrorCode: WarmGuestErrorCode?
    public let lastErrorDetail: String?
    public let remediation: String?
    public let sessions: [WarmGuestSessionTelemetry]

    public init(
        platform: WarmGuestPlatform,
        helperBinary: String,
        mode: String,
        available: Bool,
        pooledConnections: Int,
        activeSessions: Int,
        hits: UInt64,
        misses: UInt64,
        reconnects: UInt64,
        fallbacks: UInt64,
        errors: UInt64,
        outcomeUnknownCount: UInt64,
        totalLatencyMs: Double,
        lastErrorCode: WarmGuestErrorCode? = nil,
        lastErrorDetail: String? = nil,
        remediation: String? = nil,
        sessions: [WarmGuestSessionTelemetry] = []
    ) {
        self.platform = platform
        self.helperBinary = helperBinary
        self.mode = mode
        self.available = available
        self.pooledConnections = pooledConnections
        self.activeSessions = activeSessions
        self.hits = hits
        self.misses = misses
        self.reconnects = reconnects
        self.fallbacks = fallbacks
        self.errors = errors
        self.outcomeUnknownCount = outcomeUnknownCount
        self.totalLatencyMs = totalLatencyMs
        self.lastErrorCode = lastErrorCode
        self.lastErrorDetail = lastErrorDetail
        self.remediation = remediation
        self.sessions = sessions
    }
}

public struct WarmGuestHelpersReport: Codable, Equatable, Sendable {
    public static let protocolVersion = "json-rpc-2.0"
    public static let isolationPolicy = "local-first-no-host-hijack"

    public let ok: Bool
    public let protocolVersion: String
    public let isolationPolicy: String
    public let helpers: [WarmGuestHelperStatus]

    public init(ok: Bool = true, helpers: [WarmGuestHelperStatus]) {
        self.ok = ok
        self.protocolVersion = Self.protocolVersion
        self.isolationPolicy = Self.isolationPolicy
        self.helpers = helpers
    }
}

public struct WarmGuestDrainReceipt: Codable, Equatable, Sendable {
    public let ok: Bool
    public let drainedPlatforms: [WarmGuestPlatform]
    public let closedConnections: Int

    public init(ok: Bool = true, drainedPlatforms: [WarmGuestPlatform], closedConnections: Int) {
        self.ok = ok
        self.drainedPlatforms = drainedPlatforms
        self.closedConnections = closedConnections
    }
}

public struct WarmGuestPingReceipt: Codable, Equatable, Sendable {
    public let ok: Bool
    public let platform: WarmGuestPlatform
    public let transport: String
    public let latencyMs: Double
    public let protocolVersion: String?
    public let reusedConnection: Bool
    public let errorCode: WarmGuestErrorCode?
    public let detail: String
    public let remediation: String?

    public init(
        ok: Bool,
        platform: WarmGuestPlatform,
        transport: String,
        latencyMs: Double,
        protocolVersion: String? = nil,
        reusedConnection: Bool = false,
        errorCode: WarmGuestErrorCode? = nil,
        detail: String,
        remediation: String? = nil
    ) {
        self.ok = ok
        self.platform = platform
        self.transport = transport
        self.latencyMs = latencyMs
        self.protocolVersion = protocolVersion
        self.reusedConnection = reusedConnection
        self.errorCode = errorCode
        self.detail = detail
        self.remediation = remediation
    }
}

public final class WarmGuestCounters: Sendable {
    public struct Snapshot: Sendable {
        public var hits: UInt64 = 0
        public var misses: UInt64 = 0
        public var reconnects: UInt64 = 0
        public var fallbacks: UInt64 = 0
        public var errors: UInt64 = 0
        public var outcomeUnknownCount: UInt64 = 0
        public var totalLatencyMs: Double = 0
        public var lastErrorCode: WarmGuestErrorCode?
        public var lastErrorDetail: String?
    }

    private let state = Mutex(Snapshot())

    public init() {}

    public func recordHit(latencyMs: Double = 0) {
        state.withLock {
            $0.hits += 1
            $0.totalLatencyMs += max(0, latencyMs)
        }
    }

    public func recordMiss(latencyMs: Double = 0) {
        state.withLock {
            $0.misses += 1
            $0.totalLatencyMs += max(0, latencyMs)
        }
    }

    public func recordReconnect() {
        state.withLock { $0.reconnects += 1 }
    }

    public func recordFallback() {
        state.withLock { $0.fallbacks += 1 }
    }

    public func recordError(_ error: WarmGuestError) {
        state.withLock {
            $0.errors += 1
            if error.code == .outcomeUnknown {
                $0.outcomeUnknownCount += 1
            }
            $0.lastErrorCode = error.code
            $0.lastErrorDetail = error.message
        }
    }

    public func snapshot() -> Snapshot {
        state.withLock { $0 }
    }
}

public protocol WarmGuestPoolProviding: Sendable {
    var platform: WarmGuestPlatform { get }
    func status() -> WarmGuestHelperStatus
    func drain(key: String?) -> Int
}

public final class WarmGuestHelperRegistry: Sendable {
    public static let shared = WarmGuestHelperRegistry()

    private let macOSPool: MacOSGuestDaemonPool
    private let windowsPool: WindowsAgentPipePool
    private let mobilePool: MobileShellPool

    public init(
        macOSPool: MacOSGuestDaemonPool = .shared,
        windowsPool: WindowsAgentPipePool = .shared,
        mobilePool: MobileShellPool = .shared
    ) {
        self.macOSPool = macOSPool
        self.windowsPool = windowsPool
        self.mobilePool = mobilePool
    }

    public func report(platform: WarmGuestPlatform? = nil) -> WarmGuestHelpersReport {
        let targets = platform.map { [$0] } ?? WarmGuestPlatform.allCases
        let statuses = targets.map { target -> WarmGuestHelperStatus in
            switch target {
            case .macos: return macOSPool.status()
            case .windows: return windowsPool.status()
            case .android: return mobilePool.status(platform: .android)
            case .harmony: return mobilePool.status(platform: .harmony)
            }
        }
        return WarmGuestHelpersReport(ok: true, helpers: statuses)
    }

    public func drain(platform: WarmGuestPlatform? = nil, key: String? = nil) -> WarmGuestDrainReceipt {
        let targets = platform.map { [$0] } ?? WarmGuestPlatform.allCases
        var closed = 0
        for target in targets {
            switch target {
            case .macos: closed += macOSPool.drain(key: key)
            case .windows: closed += windowsPool.drain(key: key)
            case .android: closed += mobilePool.drain(platform: .android, key: key)
            case .harmony: closed += mobilePool.drain(platform: .harmony, key: key)
            }
        }
        return WarmGuestDrainReceipt(ok: true, drainedPlatforms: targets, closedConnections: closed)
    }
}

// MARK: - JSON-RPC 2.0 Line Framing

public struct WarmGuestJSONValue: Codable, Equatable, Sendable {
    public let raw: AnySendableJSON

    public init(_ raw: AnySendableJSON) {
        self.raw = raw
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            raw = .null
        } else if let b = try? container.decode(Bool.self) {
            raw = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            raw = .int(i)
        } else if let d = try? container.decode(Double.self) {
            raw = .double(d)
        } else if let s = try? container.decode(String.self) {
            raw = .string(s)
        } else if let a = try? container.decode([WarmGuestJSONValue].self) {
            raw = .array(a.map(\.raw))
        } else if let o = try? container.decode([String: WarmGuestJSONValue].self) {
            raw = .object(o.mapValues(\.raw))
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch raw {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a.map(WarmGuestJSONValue.init))
        case .object(let o): try container.encode(o.mapValues(WarmGuestJSONValue.init))
        }
    }

    public var objectValue: [String: WarmGuestJSONValue]? {
        if case .object(let dict) = raw { return dict.mapValues(WarmGuestJSONValue.init) }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = raw { return s }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = raw { return b }
        return nil
    }

    public var intValue: Int64? {
        if case .int(let i) = raw { return i }
        return nil
    }

    public var doubleValue: Double? {
        switch raw {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public func dataRepresentation() throws -> Data {
        try JSONEncoder().encode(self)
    }
}

public indirect enum AnySendableJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([AnySendableJSON])
    case object([String: AnySendableJSON])
}

public struct WarmGuestRPCRequest: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: UInt64
    public let method: String
    public let params: [String: WarmGuestJSONValue]

    public init(id: UInt64, method: String, params: [String: WarmGuestJSONValue] = [:]) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct WarmGuestRPCErrorObject: Codable, Equatable, Sendable {
    public let code: Int
    public let message: String
    public let errorCode: String?
    public let data: [String: WarmGuestJSONValue]?

    public init(code: Int, message: String, errorCode: String? = nil, data: [String: WarmGuestJSONValue]? = nil) {
        self.code = code
        self.message = message
        self.errorCode = errorCode
        self.data = data
    }
}

public struct WarmGuestRPCResponse: Codable, Equatable, Sendable {
    public let jsonrpc: String?
    public let id: UInt64?
    public let result: WarmGuestJSONValue?
    public let error: WarmGuestRPCErrorObject?

    public init(jsonrpc: String? = "2.0", id: UInt64?, result: WarmGuestJSONValue? = nil, error: WarmGuestRPCErrorObject? = nil) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.result = result
        self.error = error
    }
}

public enum WarmGuestJSONLineFraming {
    public static let defaultMaxFrameBytes = 16 * 1024 * 1024
    public static let maxImageFrameBytes = 64 * 1024 * 1024

    public static func encodeRequest(_ request: WarmGuestRPCRequest, maxBytes: Int = defaultMaxFrameBytes, platform: WarmGuestPlatform) throws -> Data {
        guard !request.method.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !request.method.utf8.contains(0) else {
            throw WarmGuestError(code: .invalidRequest, platform: platform, message: "RPC method must be non-empty and contain no NUL bytes.", requestId: request.id)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var encoded = try encoder.encode(request)
        if encoded.contains(0x0A) || encoded.contains(0x00) {
            throw WarmGuestError(code: .protocolError, platform: platform, message: "Encoded JSON-RPC frame contains forbidden delimiter bytes.", requestId: request.id)
        }
        guard encoded.count + 1 <= maxBytes else {
            throw WarmGuestError(code: .invalidRequest, platform: platform, message: "Encoded JSON-RPC request exceeds \(maxBytes) byte limit.", requestId: request.id)
        }
        encoded.append(0x0A)
        return encoded
    }

    public static func decodeResponse(
        _ line: Data,
        expectedId: UInt64,
        platform: WarmGuestPlatform,
        maxBytes: Int = maxImageFrameBytes
    ) throws -> WarmGuestRPCResponse {
        guard line.count <= maxBytes else {
            throw WarmGuestError(code: .protocolError, platform: platform, message: "JSON-RPC response exceeds \(maxBytes) byte limit.", requestId: expectedId)
        }
        guard !line.isEmpty else {
            throw WarmGuestError(code: .protocolError, platform: platform, message: "Received empty JSON-RPC response frame.", requestId: expectedId)
        }
        guard !line.contains(0x00) else {
            throw WarmGuestError(code: .protocolError, platform: platform, message: "JSON-RPC response contains NUL bytes.", requestId: expectedId)
        }
        let decoded: WarmGuestRPCResponse
        do {
            decoded = try JSONDecoder().decode(WarmGuestRPCResponse.self, from: line)
        } catch {
            throw WarmGuestError(code: .protocolError, platform: platform, message: "Malformed JSON-RPC response frame: \(error.localizedDescription)", requestId: expectedId)
        }
        if let rpcError = decoded.error {
            if let responseId = decoded.id, responseId != expectedId {
                throw WarmGuestError(code: .protocolError, platform: platform, message: "JSON-RPC response id \(responseId) did not match expected \(expectedId).", requestId: expectedId)
            }
            let mappedCode: WarmGuestErrorCode = {
                switch rpcError.code {
                case -32700, -32600, -32601: return .protocolError
                case -32602, -32001: return .invalidRequest
                case -32003: return .hostIsolationRefused
                case -32004: return .helperUnavailable
                default: return .guestError
                }
            }()
            throw WarmGuestError(
                code: mappedCode,
                platform: platform,
                message: rpcError.message,
                remediation: mappedCode == .helperUnavailable ? platform.setupRemediation : nil,
                requestId: expectedId
            )
        }
        guard decoded.id == expectedId else {
            throw WarmGuestError(code: .protocolError, platform: platform, message: "JSON-RPC response id \(String(describing: decoded.id)) did not match expected \(expectedId).", requestId: expectedId)
        }
        return decoded
    }
}

// MARK: - Private Directory & POSIX Stream Helpers

public enum WarmGuestPOSIX {
    /// Creates a user-private directory (`0o700`) for Unix domain sockets.
    public static func ensurePrivateDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var st = stat()
        guard lstat(directory.path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else {
            throw POSIXError(.EINVAL)
        }
        _ = chmod(directory.path, 0o700)
    }

    public static func elapsedMs(since start: ContinuousClock.Instant) -> Double {
        let dur = start.duration(to: .now)
        return Double(dur.components.seconds) * 1000.0 + Double(dur.components.attoseconds) / 1_000_000_000_000_000.0
    }

    public static func isoTimestamp(_ date: Date = Date()) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// Validates that a host string refers strictly to local loopback (for `--tcp` warm Windows worker).
    public static func isLoopbackHost(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let unwrapped = lower.hasPrefix("[") && lower.hasSuffix("]")
            ? String(lower.dropFirst().dropLast())
            : lower
        return unwrapped == "127.0.0.1" || unwrapped == "::1" || unwrapped == "localhost"
    }
}

/// Thread-safe deadline-bounded POSIX file descriptor stream (supports Unix sockets, loopback TCP, and pipes).
public final class WarmGuestFDStream: @unchecked Sendable {
    private let lock = NSLock()
    private var readFD: Int32
    private var writeFD: Int32
    private let ownsSeparateWriteFD: Bool
    private var buffer = Data()
    private var closed = false
    private let isSocket: Bool

    public init(socketFD: Int32) {
        self.readFD = socketFD
        self.writeFD = socketFD
        self.ownsSeparateWriteFD = false
        self.isSocket = true
        var one: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    public init(readFD: Int32, writeFD: Int32) {
        self.readFD = readFD
        self.writeFD = writeFD
        self.ownsSeparateWriteFD = (readFD != writeFD)
        self.isSocket = false
    }

    deinit {
        close()
    }

    public var isClosed: Bool {
        lock.withLock { closed }
    }

    /// Probes peer liveness before writing any bytes. Never consumes queued data.
    public var hasReachedEOF: Bool {
        lock.withLock {
            guard !closed, readFD >= 0, writeFD >= 0 else { return true }
            var pfd = pollfd(fd: readFD, events: Int16(POLLIN | POLLERR | POLLHUP | POLLNVAL), revents: 0)
            let rc = poll(&pfd, 1, 0)
            if rc < 0 { return true }
            if rc == 0 { return false }
            if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                // Only treat as EOF if no unread bytes are sitting in kernel buffer when socket.
                if isSocket {
                    var byte: UInt8 = 0
                    let peeked = recv(readFD, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
                    return peeked <= 0
                }
                return true
            }
            if isSocket && (pfd.revents & Int16(POLLIN)) != 0 {
                var byte: UInt8 = 0
                let peeked = recv(readFD, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
                return peeked == 0
            }
            return false
        }
    }

    /// Writes all bytes before `deadline`. Returns `true` if ANY byte was written to the kernel fd.
    public func writeAll(_ data: Data, timeoutSeconds: TimeInterval) -> (ok: Bool, wroteAny: Bool, timedOut: Bool, errnoValue: Int32) {
        lock.withLock {
            guard !closed, writeFD >= 0 else { return (false, false, false, EBADF) }
            let deadline = ContinuousClock.now + .milliseconds(max(1, Int((timeoutSeconds * 1000).rounded())))
            var offset = 0
            var wroteAny = false
            return data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return (true, false, false, 0) }
                while offset < data.count {
                    let remainingMs = Self.remainingMilliseconds(until: deadline)
                    if remainingMs <= 0 {
                        return (false, wroteAny, true, ETIMEDOUT)
                    }
                    var pfd = pollfd(fd: writeFD, events: Int16(POLLOUT), revents: 0)
                    let ready = poll(&pfd, 1, Int32(min(remainingMs, Int(Int32.max))))
                    if ready == 0 {
                        return (false, wroteAny, true, ETIMEDOUT)
                    }
                    if ready < 0 {
                        if errno == EINTR { continue }
                        return (false, wroteAny, false, errno)
                    }
                    let remaining = data.count - offset
                    let ptr = base.advanced(by: offset)
                    let written: Int
                    if isSocket {
                        written = send(writeFD, ptr, remaining, 0)
                    } else {
                        written = Darwin.write(writeFD, ptr, remaining)
                    }
                    if written > 0 {
                        wroteAny = true
                        offset += written
                    } else if written < 0 && errno == EINTR {
                        continue
                    } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        continue
                    } else {
                        return (false, wroteAny, false, errno == 0 ? EPIPE : errno)
                    }
                }
                return (true, wroteAny, false, 0)
            }
        }
    }

    /// Reads until `\n` (excluding the trailing `\n` and optional `\r`) before `deadline`.
    public func readLine(
        timeoutSeconds: TimeInterval,
        maxBytes: Int = WarmGuestJSONLineFraming.maxImageFrameBytes
    ) -> Result<Data, ReadLineFailure> {
        lock.withLock {
            guard !closed, readFD >= 0 else { return .failure(.eof) }
            let deadline = ContinuousClock.now + .milliseconds(max(1, Int((timeoutSeconds * 1000).rounded())))
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                if let nlIdx = buffer.firstIndex(of: 0x0A) {
                    var line = buffer.prefix(upTo: nlIdx)
                    buffer.removeSubrange(buffer.startIndex...nlIdx)
                    if line.last == 0x0D {
                        line = line.dropLast()
                    }
                    return .success(Data(line))
                }
                if buffer.count > maxBytes {
                    return .failure(.oversized(maxBytes))
                }
                let remainingMs = Self.remainingMilliseconds(until: deadline)
                if remainingMs <= 0 {
                    return .failure(.timeout)
                }
                var pfd = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, Int32(min(remainingMs, Int(Int32.max))))
                if ready == 0 {
                    return .failure(.timeout)
                }
                if ready < 0 {
                    if errno == EINTR { continue }
                    return .failure(.ioError(errno))
                }
                let n = Darwin.read(readFD, &chunk, chunk.count)
                if n > 0 {
                    buffer.append(contentsOf: chunk.prefix(n))
                    if buffer.count > maxBytes && buffer.firstIndex(of: 0x0A) == nil {
                        return .failure(.oversized(maxBytes))
                    }
                } else if n == 0 {
                    return .failure(.eof)
                } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                } else {
                    return .failure(.ioError(errno))
                }
            }
        }
    }

    /// Reads raw bytes until `marker` bytes appear in the accumulated buffer, returning everything up to and including `marker`.
    public func readUntilMarker(
        _ marker: Data,
        timeoutSeconds: TimeInterval,
        maxBytes: Int = WarmGuestJSONLineFraming.maxImageFrameBytes
    ) -> Result<Data, ReadLineFailure> {
        lock.withLock {
            guard !closed, readFD >= 0 else { return .failure(.eof) }
            let deadline = ContinuousClock.now + .milliseconds(max(1, Int((timeoutSeconds * 1000).rounded())))
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                if let range = buffer.range(of: marker) {
                    let result = Data(buffer[buffer.startIndex..<range.upperBound])
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    return .success(result)
                }
                if buffer.count > maxBytes {
                    return .failure(.oversized(maxBytes))
                }
                let remainingMs = Self.remainingMilliseconds(until: deadline)
                if remainingMs <= 0 {
                    return .failure(.timeout)
                }
                var pfd = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, Int32(min(remainingMs, Int(Int32.max))))
                if ready == 0 {
                    return .failure(.timeout)
                }
                if ready < 0 {
                    if errno == EINTR { continue }
                    return .failure(.ioError(errno))
                }
                let n = Darwin.read(readFD, &chunk, chunk.count)
                if n > 0 {
                    buffer.append(contentsOf: chunk.prefix(n))
                } else if n == 0 {
                    return .failure(.eof)
                } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                    continue
                } else {
                    return .failure(.ioError(errno))
                }
            }
        }
    }

    public func close() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            if readFD >= 0 {
                Darwin.close(readFD)
            }
            if ownsSeparateWriteFD && writeFD >= 0 {
                Darwin.close(writeFD)
            }
            readFD = -1
            writeFD = -1
            buffer.removeAll(keepingCapacity: false)
        }
    }

    private static func remainingMilliseconds(until deadline: ContinuousClock.Instant) -> Int {
        let rem = ContinuousClock.now.duration(to: deadline)
        let ms = Int(rem.components.seconds) * 1000 + Int(rem.components.attoseconds / 1_000_000_000_000_000)
        return max(0, ms)
    }

    public enum ReadLineFailure: Error, LocalizedError, Equatable, Sendable {
        case eof
        case timeout
        case oversized(Int)
        case ioError(Int32)

        public var errorDescription: String? {
            switch self {
            case .eof:
                return "Guest stream closed unexpectedly (EOF)."
            case .timeout:
                return "Timed out waiting for response from warm guest stream."
            case .oversized(let limit):
                return "Warm guest response exceeded the \(limit)-byte line limit."
            case .ioError(let code):
                return "Warm guest stream I/O failed (\(String(cString: strerror(code)))): errno \(code)."
            }
        }
    }

    public static func connectUnixSocket(path: String, timeoutSeconds: TimeInterval) throws -> WarmGuestFDStream {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard !bytes.isEmpty, bytes.count < maxLen, !bytes.contains(0) else {
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (idx, b) in bytes.enumerated() {
                raw[idx] = b
            }
            raw[bytes.count] = 0
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            try connectWithTimeout(fd: fd, timeoutSeconds: timeoutSeconds) {
                withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
            }
            return WarmGuestFDStream(socketFD: fd)
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    public static func connectLoopbackTCP(host: String, port: UInt16, timeoutSeconds: TimeInterval) throws -> WarmGuestFDStream {
        guard WarmGuestPOSIX.isLoopbackHost(host), port > 0 else {
            throw POSIXError(.EACCES)
        }
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(cleanHost, String(port), &hints, &res)
        guard status == 0, let first = res else {
            throw POSIXError(.ECONNREFUSED)
        }
        defer { freeaddrinfo(res) }
        var lastError: Error = POSIXError(.ECONNREFUSED)
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                do {
                    try connectWithTimeout(fd: fd, timeoutSeconds: timeoutSeconds) {
                        Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
                    }
                    return WarmGuestFDStream(socketFD: fd)
                } catch {
                    Darwin.close(fd)
                    lastError = error
                }
            }
            cursor = info.pointee.ai_next
        }
        throw lastError
    }

    private static func connectWithTimeout(fd: Int32, timeoutSeconds: TimeInterval, attempt: () -> Int32) throws {
        let origFlags = fcntl(fd, F_GETFL, 0)
        guard origFlags >= 0, fcntl(fd, F_SETFL, origFlags | O_NONBLOCK) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let rc = attempt()
        if rc != 0 {
            if errno != EINPROGRESS {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED)
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let waitMs = Int32(max(1, min(Int((timeoutSeconds * 1000).rounded()), Int(Int32.max))))
            let ready = poll(&pfd, 1, waitMs)
            if ready == 0 {
                throw POSIXError(.ETIMEDOUT)
            }
            if ready < 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var soErr: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen) == 0, soErr == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: soErr) ?? .ECONNREFUSED)
            }
        }
        _ = fcntl(fd, F_SETFL, origFlags)
    }
}
