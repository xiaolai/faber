import Darwin
import FaberProtocol
import Foundation

// MARK: - Windows Agent Persistent Pipe / Loopback Endpoints

public enum WindowsAgentEndpoint: Equatable, Hashable, Sendable {
    /// Unix socket path (for POSIX/SSH-forwarded named pipes) or Windows pipe descriptor (`\\.\pipe\<name>`).
    case namedPipe(path: String)
    /// Strictly loopback-only TCP endpoint (`127.0.0.1`, `::1`, or `localhost`).
    case tcpLoopback(host: String, port: UInt16)
    /// Persistent `faber-win-agent serve --stdio` subprocess (e.g. wrapped in `ssh` to eliminate CLR cold start).
    case stdio(command: RuntimeCommandSpec)

    public var label: String {
        switch self {
        case .namedPipe: return "named-pipe"
        case .tcpLoopback: return "tcp-loopback"
        case .stdio: return "stdio-jsonrpc"
        }
    }

    public var poolKey: String {
        switch self {
        case .namedPipe(let path): return "pipe:\(path)"
        case .tcpLoopback(let host, let port): return "tcp:\(host):\(port)"
        case .stdio(let command): return "stdio:\(command.displayString)"
        }
    }

    /// Validates pipe paths (`\\.\pipe\<safe>` or absolute POSIX Unix socket path) and prevents traversal/injection.
    public static func validatePipePath(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.utf8.contains(0),
              !trimmed.contains("..") else {
            throw WarmGuestError(
                code: .invalidRequest,
                platform: .windows,
                message: "Invalid Windows agent pipe path '\(raw)'."
            )
        }
        if trimmed.lowercased().hasPrefix("\\\\.\\pipe\\") {
            let name = String(trimmed.dropFirst("\\\\.\\pipe\\".count))
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(allowed.contains) else {
                throw WarmGuestError(
                    code: .invalidRequest,
                    platform: .windows,
                    message: "Invalid Windows named pipe name '\(name)'."
                )
            }
            return trimmed
        }
        guard trimmed.hasPrefix("/") else {
            throw WarmGuestError(
                code: .invalidRequest,
                platform: .windows,
                message: "Pipe path must be either '\\\\.\\pipe\\<name>' or an absolute Unix socket path."
            )
        }
        return trimmed
    }
}

// MARK: - Persistent Windows Agent Client

/// Persistent JSON-RPC 2.0 client for `faber-win-agent serve` (`--pipe`, loopback `--tcp`, or `--stdio`).
/// Eliminates repeated PowerShell / .NET CLR cold starts while guaranteeing single-dispatch `OUTCOME_UNKNOWN`
/// semantics for mutating UIA/input commands.
public final class WindowsAgentPipeClient: @unchecked Sendable {
    public let endpoint: WindowsAgentEndpoint
    public let key: String
    public let defaultTimeout: TimeInterval

    private let ioLock = NSLock()
    private let stream: WarmGuestFDStream
    private let childProcess: Process?
    private var nextId: UInt64 = 1
    private var _poisoned = false
    private var _requestCount: UInt64 = 0
    private var _lastUsedAt: Date?

    public static let mutatingMethods: Set<String> = [
        "tap", "click", "type", "key", "input", "theme", "open", "launch", "navigate", "start", "stop", "shutdown",
    ]

    private init(
        endpoint: WindowsAgentEndpoint,
        key: String,
        stream: WarmGuestFDStream,
        childProcess: Process?,
        defaultTimeout: TimeInterval
    ) {
        self.endpoint = endpoint
        self.key = key
        self.stream = stream
        self.childProcess = childProcess
        self.defaultTimeout = defaultTimeout
    }

    deinit {
        close()
    }

    public var isAlive: Bool {
        ioLock.withLock {
            if _poisoned || stream.isClosed || stream.hasReachedEOF {
                return false
            }
            if let childProcess, !childProcess.isRunning {
                return false
            }
            return true
        }
    }

    public static func connect(
        endpoint: WindowsAgentEndpoint,
        key: String? = nil,
        timeout: TimeInterval = 10.0
    ) throws -> WindowsAgentPipeClient {
        let resolvedKey = key ?? endpoint.poolKey
        switch endpoint {
        case .tcpLoopback(let host, let port):
            guard WarmGuestPOSIX.isLoopbackHost(host) else {
                throw WarmGuestError(
                    code: .hostIsolationRefused,
                    platform: .windows,
                    message: "Refused non-loopback Windows agent TCP endpoint '\(host)'. Only 127.0.0.1, ::1, or localhost is permitted.",
                    remediation: "Forward the guest pipe over SSH to 127.0.0.1 or use --host <ssh> with stdio mode."
                )
            }
            guard port > 0 else {
                throw WarmGuestError(code: .invalidRequest, platform: .windows, message: "TCP port must be in 1...65535.")
            }
            do {
                let stream = try WarmGuestFDStream.connectLoopbackTCP(host: host, port: port, timeoutSeconds: timeout)
                return WindowsAgentPipeClient(endpoint: endpoint, key: resolvedKey, stream: stream, childProcess: nil, defaultTimeout: timeout)
            } catch {
                throw WarmGuestError(
                    code: .helperUnavailable,
                    platform: .windows,
                    message: "Could not connect to Windows agent loopback \(host):\(port): \(error.localizedDescription)",
                    remediation: WarmGuestPlatform.windows.setupRemediation
                )
            }

        case .namedPipe(let rawPath):
            let validated = try WindowsAgentEndpoint.validatePipePath(rawPath)
            if validated.lowercased().hasPrefix("\\\\.\\pipe\\") {
                #if os(Windows)
                throw WarmGuestError(code: .helperUnavailable, platform: .windows, message: "Native Windows pipe dialing uses Win32 HANDLE.")
                #else
                throw WarmGuestError(
                    code: .helperUnavailable,
                    platform: .windows,
                    message: "Direct Windows named pipe '\(validated)' requires an SSH-forwarded local socket or loopback TCP port on macOS.",
                    remediation: "Pass a forwarded Unix socket path, loopback --port, or use stdio mode over SSH."
                )
                #endif
            }
            do {
                let stream = try WarmGuestFDStream.connectUnixSocket(path: validated, timeoutSeconds: timeout)
                return WindowsAgentPipeClient(endpoint: endpoint, key: resolvedKey, stream: stream, childProcess: nil, defaultTimeout: timeout)
            } catch {
                throw WarmGuestError(
                    code: .helperUnavailable,
                    platform: .windows,
                    message: "Could not connect to Windows agent pipe socket '\(validated)': \(error.localizedDescription)",
                    remediation: WarmGuestPlatform.windows.setupRemediation
                )
            }

        case .stdio(let command):
            let process = Process()
            if command.executable.hasPrefix("/") {
                process.executableURL = URL(fileURLWithPath: command.executable)
                process.arguments = command.arguments
            } else {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                process.arguments = [command.executable] + command.arguments
            }
            if let cwd = command.workingDirectory {
                process.currentDirectoryURL = URL(fileURLWithPath: cwd)
            }
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = ProcessCommandExecutor.augmentedPATH(existing: env["PATH"])
            env.merge(command.environment) { _, new in new }
            process.environment = env

            let stdinPipe = Pipe()
            let stdoutPipe = Pipe()
            process.standardInput = stdinPipe
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice
            defer {
                try? stdoutPipe.fileHandleForReading.close()
                try? stdinPipe.fileHandleForWriting.close()
                try? stdoutPipe.fileHandleForWriting.close()
                try? stdinPipe.fileHandleForReading.close()
            }

            do {
                try process.run()
            } catch {
                throw WarmGuestError(
                    code: .helperUnavailable,
                    platform: .windows,
                    message: "Failed to start faber-win-agent stdio worker: \(error.localizedDescription)",
                    remediation: WarmGuestPlatform.windows.setupRemediation
                )
            }

            let readDup = dup(stdoutPipe.fileHandleForReading.fileDescriptor)
            let writeDup = dup(stdinPipe.fileHandleForWriting.fileDescriptor)

            guard readDup >= 0, writeDup >= 0 else {
                if readDup >= 0 { Darwin.close(readDup) }
                if writeDup >= 0 { Darwin.close(writeDup) }
                process.terminate()
                throw WarmGuestError(code: .helperUnavailable, platform: .windows, message: "Failed to duplicate stdio pipes for faber-win-agent.")
            }

            let stream = WarmGuestFDStream(readFD: readDup, writeFD: writeDup)
            return WindowsAgentPipeClient(endpoint: endpoint, key: resolvedKey, stream: stream, childProcess: process, defaultTimeout: timeout)
        }
    }

    public func call(
        method: String,
        params: [String: WarmGuestJSONValue] = [:],
        timeout: TimeInterval? = nil,
        mutating: Bool? = nil
    ) throws -> WarmGuestRPCResponse {
        let isMutating = mutating ?? Self.mutatingMethods.contains(method)
        let effectiveTimeout = timeout ?? defaultTimeout
        return try ioLock.withLock {
            guard !_poisoned, !stream.isClosed else {
                throw WarmGuestError(
                    code: .transportDisconnected,
                    platform: .windows,
                    message: "Windows agent pipe is closed.",
                    mutating: isMutating
                )
            }
            if stream.hasReachedEOF {
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: .transportDisconnected,
                    platform: .windows,
                    message: "Windows agent closed pipe before write.",
                    mutating: isMutating
                )
            }

            let reqId = nextId
            nextId &+= 1
            let request = WarmGuestRPCRequest(id: reqId, method: method, params: params)
            let frame = try WarmGuestJSONLineFraming.encodeRequest(request, platform: .windows)
            let writeOutcome = stream.writeAll(frame, timeoutSeconds: effectiveTimeout)
            if !writeOutcome.ok {
                _poisoned = true
                stream.close()
                let code: WarmGuestErrorCode
                if isMutating && writeOutcome.wroteAny {
                    code = .outcomeUnknown
                } else if writeOutcome.timedOut {
                    code = .timeout
                } else {
                    code = .transportDisconnected
                }
                throw WarmGuestError(
                    code: code,
                    platform: .windows,
                    message: code == .outcomeUnknown
                        ? "Transport failed after writing mutating Windows agent request '\(method)'; do not retry."
                        : "Failed writing Windows agent request '\(method)' (errno \(writeOutcome.errnoValue)).",
                    requestId: reqId,
                    mutating: isMutating
                )
            }

            switch stream.readLine(timeoutSeconds: effectiveTimeout) {
            case .success(let line):
                do {
                    let response = try WarmGuestJSONLineFraming.decodeResponse(line, expectedId: reqId, platform: .windows)
                    _requestCount += 1
                    _lastUsedAt = Date()
                    return response
                } catch let err as WarmGuestError {
                    if err.code == .protocolError {
                        _poisoned = true
                        stream.close()
                    }
                    throw err
                }
            case .failure(.timeout):
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: isMutating ? .outcomeUnknown : .timeout,
                    platform: .windows,
                    message: isMutating
                        ? "Timed out awaiting response for mutating Windows agent request '\(method)'; outcome unknown."
                        : "Timed out awaiting response for Windows agent request '\(method)'.",
                    requestId: reqId,
                    mutating: isMutating
                )
            case .failure(.eof):
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: isMutating ? .outcomeUnknown : .transportDisconnected,
                    platform: .windows,
                    message: isMutating
                        ? "Windows agent disconnected after receiving mutating request '\(method)'; outcome unknown."
                        : "Windows agent closed pipe while awaiting response for '\(method)'.",
                    requestId: reqId,
                    mutating: isMutating
                )
            case .failure(.oversized(let limit)):
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: .protocolError,
                    platform: .windows,
                    message: "Windows agent response exceeded \(limit) bytes.",
                    requestId: reqId,
                    mutating: isMutating
                )
            case .failure(.ioError(let code)):
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: isMutating ? .outcomeUnknown : .transportDisconnected,
                    platform: .windows,
                    message: "I/O error reading Windows agent response (errno \(code)).",
                    requestId: reqId,
                    mutating: isMutating
                )
            }
        }
    }

    public func close() {
        ioLock.withLock {
            _poisoned = true
            stream.close()
            if let childProcess, childProcess.isRunning {
                childProcess.terminate()
                let deadline = ContinuousClock.now + .milliseconds(300)
                while childProcess.isRunning && ContinuousClock.now < deadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if childProcess.isRunning {
                    kill(childProcess.processIdentifier, SIGKILL)
                    childProcess.waitUntilExit()
                }
            }
        }
    }
}

// MARK: - Windows Agent Pipe Connection Pool

public final class WindowsAgentPipePool: @unchecked Sendable, WarmGuestPoolProviding {
    public static let shared = WindowsAgentPipePool()

    public let platform: WarmGuestPlatform = .windows
    public let maxIdlePerKey: Int

    private let lock = NSLock()
    private var idle: [String: [WindowsAgentPipeClient]] = [:]
    private var activeCount = 0
    private var totalRequestsByKey: [String: UInt64] = [:]
    private var reconnectsByKey: [String: UInt64] = [:]
    private var lastUsedByKey: [String: Date] = [:]
    private var transportByKey: [String: String] = [:]
    private let counters = WarmGuestCounters()

    public init(maxIdlePerKey: Int = 4) {
        self.maxIdlePerKey = max(1, maxIdlePerKey)
    }

    public func call(
        endpoint: WindowsAgentEndpoint,
        key: String? = nil,
        method: String,
        params: [String: WarmGuestJSONValue] = [:],
        timeout: TimeInterval = 10.0,
        mutating: Bool? = nil
    ) throws -> (response: WarmGuestRPCResponse, reused: Bool) {
        let isMutating = mutating ?? WindowsAgentPipeClient.mutatingMethods.contains(method)
        let resolvedKey = key ?? endpoint.poolKey
        let started = ContinuousClock.now

        if let existing = checkout(key: resolvedKey) {
            do {
                let resp = try existing.call(method: method, params: params, timeout: timeout, mutating: isMutating)
                checkin(existing, key: resolvedKey, latencyMs: WarmGuestPOSIX.elapsedMs(since: started), hit: true)
                return (resp, true)
            } catch let err as WarmGuestError {
                existing.close()
                releaseActive()
                if !isMutating && err.code == .transportDisconnected && err.message.contains("before write") {
                    counters.recordReconnect()
                    lock.withLock { reconnectsByKey[resolvedKey, default: 0] += 1 }
                } else {
                    counters.recordError(err)
                    throw err
                }
            } catch {
                existing.close()
                releaseActive()
                throw error
            }
        }

        let client: WindowsAgentPipeClient
        do {
            client = try WindowsAgentPipeClient.connect(endpoint: endpoint, key: resolvedKey, timeout: timeout)
        } catch let err as WarmGuestError {
            counters.recordError(err)
            throw err
        }
        markActive()
        do {
            let resp = try client.call(method: method, params: params, timeout: timeout, mutating: isMutating)
            checkin(client, key: resolvedKey, latencyMs: WarmGuestPOSIX.elapsedMs(since: started), hit: false)
            return (resp, false)
        } catch let err as WarmGuestError {
            client.close()
            releaseActive()
            counters.recordError(err)
            throw err
        } catch {
            client.close()
            releaseActive()
            throw error
        }
    }

    public func ping(endpoint: WindowsAgentEndpoint, timeout: TimeInterval = 5.0) -> WarmGuestPingReceipt {
        let started = ContinuousClock.now
        do {
            let (resp, reused) = try call(endpoint: endpoint, method: "ping", timeout: timeout, mutating: false)
            let version = resp.result?.objectValue?["agentVersion"]?.stringValue
                ?? resp.result?.objectValue?["version"]?.stringValue
            return WarmGuestPingReceipt(
                ok: true,
                platform: .windows,
                transport: endpoint.label,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                protocolVersion: version,
                reusedConnection: reused,
                detail: "Windows warm agent responded to ping."
            )
        } catch let err as WarmGuestError {
            return WarmGuestPingReceipt(
                ok: false,
                platform: .windows,
                transport: endpoint.label,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                errorCode: err.code,
                detail: err.message,
                remediation: err.remediation
            )
        } catch {
            return WarmGuestPingReceipt(
                ok: false,
                platform: .windows,
                transport: endpoint.label,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                errorCode: .helperUnavailable,
                detail: error.localizedDescription,
                remediation: WarmGuestPlatform.windows.setupRemediation
            )
        }
    }

    public func recordFallback(reason: String) {
        counters.recordFallback()
        counters.recordError(WarmGuestError(code: .helperUnavailable, platform: .windows, message: reason))
    }

    public func status() -> WarmGuestHelperStatus {
        let snap = counters.snapshot()
        return lock.withLock {
            let pooled = idle.values.reduce(0) { $0 + $1.count }
            let sessions = idle.keys.sorted().map { key in
                let list = idle[key] ?? []
                return WarmGuestSessionTelemetry(
                    key: key,
                    transport: transportByKey[key] ?? "named-pipe",
                    alive: list.contains(where: \.isAlive),
                    requestCount: totalRequestsByKey[key] ?? 0,
                    reconnectCount: reconnectsByKey[key] ?? 0,
                    lastUsedAt: lastUsedByKey[key].map { WarmGuestPOSIX.isoTimestamp($0) }
                )
            }
            return WarmGuestHelperStatus(
                platform: .windows,
                helperBinary: WarmGuestPlatform.windows.helperBinary,
                mode: WarmGuestPlatform.windows.defaultTransportMode,
                available: pooled > 0,
                pooledConnections: pooled,
                activeSessions: activeCount,
                hits: snap.hits,
                misses: snap.misses,
                reconnects: snap.reconnects,
                fallbacks: snap.fallbacks,
                errors: snap.errors,
                outcomeUnknownCount: snap.outcomeUnknownCount,
                totalLatencyMs: snap.totalLatencyMs,
                lastErrorCode: snap.lastErrorCode,
                lastErrorDetail: snap.lastErrorDetail,
                remediation: pooled > 0 ? nil : WarmGuestPlatform.windows.setupRemediation,
                sessions: sessions
            )
        }
    }

    @discardableResult
    public func drain(key: String? = nil) -> Int {
        let toClose: [WindowsAgentPipeClient] = lock.withLock {
            if let key {
                return idle.removeValue(forKey: key) ?? []
            }
            let all = idle.values.flatMap { $0 }
            idle.removeAll()
            return all
        }
        for client in toClose { client.close() }
        return toClose.count
    }

    private func checkout(key: String) -> WindowsAgentPipeClient? {
        while true {
            let candidate: WindowsAgentPipeClient? = lock.withLock {
                guard var list = idle[key], !list.isEmpty else { return nil }
                let client = list.removeLast()
                idle[key] = list.isEmpty ? nil : list
                if client.isAlive {
                    activeCount += 1
                }
                return client
            }
            guard let candidate else { return nil }
            if candidate.isAlive {
                return candidate
            }
            candidate.close()
            counters.recordReconnect()
            lock.withLock { reconnectsByKey[key, default: 0] += 1 }
        }
    }

    private func checkin(_ client: WindowsAgentPipeClient, key: String, latencyMs: Double, hit: Bool) {
        if hit {
            counters.recordHit(latencyMs: latencyMs)
        } else {
            counters.recordMiss(latencyMs: latencyMs)
        }
        let drop: Bool = lock.withLock {
            activeCount = max(0, activeCount - 1)
            totalRequestsByKey[key, default: 0] += 1
            lastUsedByKey[key] = Date()
            transportByKey[key] = client.endpoint.label
            guard client.isAlive else { return true }
            var list = idle[key] ?? []
            guard list.count < maxIdlePerKey else { return true }
            list.append(client)
            idle[key] = list
            return false
        }
        if drop {
            client.close()
        }
    }

    private func markActive() {
        lock.withLock { activeCount += 1 }
    }

    private func releaseActive() {
        lock.withLock { activeCount = max(0, activeCount - 1) }
    }
}
