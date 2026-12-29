import Darwin
import FaberProtocol
import Foundation
import Synchronization

// MARK: - macOS Guest Transport Mode

public enum MacOSGuestTransportMode: Equatable, Hashable, Sendable {
    case unixSocket(path: String)
    case stdio(command: RuntimeCommandSpec)
    case vsock(cid: UInt32, port: UInt16)

    public var label: String {
        switch self {
        case .unixSocket: return "unix-socket"
        case .stdio: return "stdio-jsonrpc"
        case .vsock: return "vsock"
        }
    }

    public var poolKey: String {
        switch self {
        case .unixSocket(let path):
            return "unix:\(path)"
        case .stdio(let spec):
            return "stdio:\(spec.displayString)"
        case .vsock(let cid, let port):
            return "vsock:\(cid):\(port)"
        }
    }
}

// MARK: - Persistent JSON-RPC Client

/// Persistent warm connection to `faber-macos-guest --serve` over AF_UNIX socket or stdio pipes.
/// Preserves single-dispatch semantics: mutating RPCs (`input`, `clean-launch`, `clean-quit`)
/// are NEVER retried once written to the wire; transport failure raises `.outcomeUnknown`.
public final class MacOSGuestDaemonClient: @unchecked Sendable {
    public let mode: MacOSGuestTransportMode
    public let key: String
    public let defaultTimeout: TimeInterval

    private let ioLock = NSLock()
    private let stream: WarmGuestFDStream
    private let childProcess: Process?
    private var nextId: UInt64 = 1
    private var _requestCount: UInt64 = 0
    private var _lastUsedAt: Date?
    private var _poisoned = false

    public static let mutatingMethods: Set<String> = [
        "input", "clean-launch", "clean-quit", "theme", "navigate", "install", "shutdown",
    ]

    private init(
        mode: MacOSGuestTransportMode,
        key: String,
        stream: WarmGuestFDStream,
        childProcess: Process?,
        defaultTimeout: TimeInterval
    ) {
        self.mode = mode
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

    public var requestCount: UInt64 {
        ioLock.withLock { _requestCount }
    }

    public var lastUsedAt: Date? {
        ioLock.withLock { _lastUsedAt }
    }

    public static func connect(
        mode: MacOSGuestTransportMode,
        key: String? = nil,
        timeout: TimeInterval = 10.0
    ) throws -> MacOSGuestDaemonClient {
        let resolvedKey = key ?? mode.poolKey
        switch mode {
        case .unixSocket(let path):
            guard !path.isEmpty, !path.utf8.contains(0) else {
                throw WarmGuestError(
                    code: .invalidRequest,
                    platform: .macos,
                    message: "Invalid macOS guest Unix socket path.",
                    remediation: WarmGuestPlatform.macos.setupRemediation
                )
            }
            do {
                let stream = try WarmGuestFDStream.connectUnixSocket(path: path, timeoutSeconds: timeout)
                return MacOSGuestDaemonClient(mode: mode, key: resolvedKey, stream: stream, childProcess: nil, defaultTimeout: timeout)
            } catch {
                throw WarmGuestError(
                    code: .helperUnavailable,
                    platform: .macos,
                    message: "Could not connect to faber-macos-guest socket '\(path)': \(error.localizedDescription)",
                    remediation: WarmGuestPlatform.macos.setupRemediation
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
                    platform: .macos,
                    message: "Failed to launch faber-macos-guest stdio helper: \(error.localizedDescription)",
                    remediation: WarmGuestPlatform.macos.setupRemediation
                )
            }

            let readDup = dup(stdoutPipe.fileHandleForReading.fileDescriptor)
            let writeDup = dup(stdinPipe.fileHandleForWriting.fileDescriptor)

            guard readDup >= 0, writeDup >= 0 else {
                if readDup >= 0 { Darwin.close(readDup) }
                if writeDup >= 0 { Darwin.close(writeDup) }
                process.terminate()
                throw WarmGuestError(
                    code: .helperUnavailable,
                    platform: .macos,
                    message: "Failed to duplicate stdio descriptors for faber-macos-guest."
                )
            }

            let stream = WarmGuestFDStream(readFD: readDup, writeFD: writeDup)
            return MacOSGuestDaemonClient(mode: mode, key: resolvedKey, stream: stream, childProcess: process, defaultTimeout: timeout)

        case .vsock(_, let port):
            // Darwin host kernels do not expose AF_VSOCK directly without a Virtualization.framework VZVirtioSocket bridge.
            throw WarmGuestError(
                code: .helperUnavailable,
                platform: .macos,
                message: "AF_VSOCK port \(port) is not directly supported on this host transport; use --socket or --stdio.",
                remediation: "Start faber-macos-guest with '--serve --socket <path>' or '--serve --stdio'."
            )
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
                    platform: .macos,
                    message: "macOS guest connection is closed.",
                    mutating: isMutating
                )
            }
            if stream.hasReachedEOF {
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: .transportDisconnected,
                    platform: .macos,
                    message: "macOS guest closed connection before write.",
                    mutating: isMutating
                )
            }

            let reqId = nextId
            nextId &+= 1
            let request = WarmGuestRPCRequest(id: reqId, method: method, params: params)
            let frame = try WarmGuestJSONLineFraming.encodeRequest(
                request,
                maxBytes: WarmGuestJSONLineFraming.defaultMaxFrameBytes,
                platform: .macos
            )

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
                    platform: .macos,
                    message: code == .outcomeUnknown
                        ? "Transport failed after writing mutating macOS guest request '\(method)'; do not retry."
                        : "Failed writing macOS guest request '\(method)' (errno \(writeOutcome.errnoValue)).",
                    requestId: reqId,
                    mutating: isMutating
                )
            }

            switch stream.readLine(timeoutSeconds: effectiveTimeout) {
            case .success(let line):
                do {
                    let response = try WarmGuestJSONLineFraming.decodeResponse(line, expectedId: reqId, platform: .macos)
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
                    platform: .macos,
                    message: isMutating
                        ? "Timed out awaiting response for mutating macOS guest request '\(method)'; outcome unknown."
                        : "Timed out awaiting response for macOS guest request '\(method)'.",
                    requestId: reqId,
                    mutating: isMutating
                )
            case .failure(.eof):
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: isMutating ? .outcomeUnknown : .transportDisconnected,
                    platform: .macos,
                    message: isMutating
                        ? "macOS guest disconnected after receiving mutating request '\(method)'; outcome unknown."
                        : "macOS guest closed connection while awaiting response for '\(method)'.",
                    requestId: reqId,
                    mutating: isMutating
                )
            case .failure(.oversized(let limit)):
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: .protocolError,
                    platform: .macos,
                    message: "macOS guest response exceeded \(limit) bytes.",
                    requestId: reqId,
                    mutating: isMutating
                )
            case .failure(.ioError(let code)):
                _poisoned = true
                stream.close()
                throw WarmGuestError(
                    code: isMutating ? .outcomeUnknown : .transportDisconnected,
                    platform: .macos,
                    message: "I/O error reading macOS guest response (errno \(code)).",
                    requestId: reqId,
                    mutating: isMutating
                )
            }
        }
    }

    public func ping(timeout: TimeInterval = 5.0) throws -> WarmGuestRPCResponse {
        try call(method: "ping", timeout: timeout, mutating: false)
    }

    public func capturePNG(timeout: TimeInterval = 15.0) throws -> Data {
        let resp = try call(method: "capture", timeout: timeout, mutating: false)
        guard let obj = resp.result?.objectValue,
              let b64 = obj["base64"]?.stringValue,
              let png = Data(base64Encoded: b64),
              png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw WarmGuestError(
                code: .protocolError,
                platform: .macos,
                message: "macOS guest capture response did not contain a valid PNG payload."
            )
        }
        return png
    }

    public func axTree(bundleId: String? = nil, maxDepth: Int = 16, timeout: TimeInterval = 15.0) throws -> Data {
        var params: [String: WarmGuestJSONValue] = ["maxDepth": .init(.int(Int64(max(1, min(16, maxDepth)))))]
        if let bundleId, !bundleId.isEmpty {
            let safe = try RuntimeInputSanitizer.validateBundleIdentifier(bundleId)
            params["bundleId"] = .init(.string(safe))
        }
        let resp = try call(method: "ax-tree", params: params, timeout: timeout, mutating: false)
        if let treeObj = resp.result?.objectValue?["tree"] {
            return try treeObj.dataRepresentation()
        }
        if let result = resp.result {
            return try result.dataRepresentation()
        }
        throw WarmGuestError(code: .protocolError, platform: .macos, message: "macOS guest ax-tree response missing result payload.")
    }

    public func sendInput(payload: [String: String], bundleId: String? = nil, timeout: TimeInterval = 10.0) throws {
        var params: [String: WarmGuestJSONValue] = [:]
        for (k, v) in payload {
            params[k] = .init(.string(v))
        }
        if let bundleId, !bundleId.isEmpty {
            let safe = try RuntimeInputSanitizer.validateBundleIdentifier(bundleId)
            params["bundleId"] = .init(.string(safe))
        }
        _ = try call(method: "input", params: params, timeout: timeout, mutating: true)
    }

    public func close() {
        ioLock.withLock {
            _poisoned = true
            stream.close()
            if let childProcess {
                _ = SafeSubprocess.terminateAndReap(childProcess, gracePeriod: 0.3)
            }
        }
    }
}

// MARK: - Pool & Decision #254 Host Isolation Guard

public final class MacOSGuestDaemonPool: @unchecked Sendable, WarmGuestPoolProviding {
    public static let shared = MacOSGuestDaemonPool()

    public let platform: WarmGuestPlatform = .macos
    public let maxIdlePerKey: Int

    private let lock = NSLock()
    private var idle: [String: [MacOSGuestDaemonClient]] = [:]
    private var activeCount = 0
    private var totalRequestsByKey: [String: UInt64] = [:]
    private var reconnectsByKey: [String: UInt64] = [:]
    private var lastUsedByKey: [String: Date] = [:]
    private var transportByKey: [String: String] = [:]
    private let counters = WarmGuestCounters()

    public init(maxIdlePerKey: Int = 4) {
        self.maxIdlePerKey = max(1, maxIdlePerKey)
    }

    /// Decision #254 guard: resolves a warm guest transport without ever hijacking the host macOS desktop by default.
    /// Persisted `session.metadata["allowHostWindow"]` is NEVER sufficient on its own; callers must supply explicit per-request `allowHostWindow: true`.
    public static func resolveTransport(for session: LiveSession, allowHostWindow: Bool = false) throws -> MacOSGuestTransportMode {
        guard session.platform == .macos else {
            throw WarmGuestError(
                code: .invalidRequest,
                platform: .macos,
                message: "Session platform '\(session.platform.rawValue)' is not macOS."
            )
        }
        if let socketPath = session.metadata["guestSocket"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !socketPath.isEmpty {
            return .unixSocket(path: socketPath)
        }
        let host = session.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLocal = host.isEmpty || host == "local"
        if isLocal {
            let metaAllowHost = session.metadata["allowHostWindow"] == "1"
            let hasExplicitVM = !(session.metadata["vmName"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isLocalWindowMode = session.metadata["mode"] == "local-window"
            let hostPermitted = SessionAuthorityKernel.hostAuthorityDecision(
                opMutates: false,
                targetKind: (isLocalWindowMode || !hasExplicitVM) ? .hostBound : .guest,
                sessionMetaAllowHost: metaAllowHost,
                reqExplicitHostConsent: allowHostWindow
            ) == .host
            if isLocalWindowMode && !hostPermitted {
                throw WarmGuestError(
                    code: .hostIsolationRefused,
                    platform: .macos,
                    message: "Refused local macOS host-desktop warm helper without explicit --allow-host-window opt-in.",
                    remediation: WarmGuestPlatform.macos.setupRemediation
                )
            }
            if !hasExplicitVM && !hostPermitted {
                throw WarmGuestError(
                    code: .hostIsolationRefused,
                    platform: .macos,
                    message: "Refused local macOS guest helper: no isolated Tart VM or guestSocket configured.",
                    remediation: WarmGuestPlatform.macos.setupRemediation
                )
            }
            if hasExplicitVM && !isLocalWindowMode {
                let vmName = try RuntimeInputSanitizer.validateDeviceIdentifier(session.metadata["vmName"]!)
                return .stdio(command: RuntimeCommandSpec(
                    executable: "tart",
                    arguments: ["exec", vmName, QualifiedDesktopDrivers.guestBinary, "--serve", "--stdio"]
                ))
            }
            // Explicit per-request opt-in host window helper.
            return .stdio(command: RuntimeCommandSpec(
                executable: QualifiedDesktopDrivers.guestBinary,
                arguments: ["--serve", "--stdio"]
            ))
        }
        let guestSpec = RuntimeCommandSpec(
            executable: QualifiedDesktopDrivers.guestBinary,
            arguments: ["--serve", "--stdio"]
        )
        let wrapped = try SSHCommandBuilder.wrap(guestSpec, host: host)
        return .stdio(command: wrapped)
    }

    public func call(
        mode: MacOSGuestTransportMode,
        key: String? = nil,
        method: String,
        params: [String: WarmGuestJSONValue] = [:],
        timeout: TimeInterval = 10.0,
        mutating: Bool? = nil
    ) throws -> (response: WarmGuestRPCResponse, reused: Bool) {
        let isMutating = mutating ?? MacOSGuestDaemonClient.mutatingMethods.contains(method)
        let resolvedKey = key ?? mode.poolKey
        let started = ContinuousClock.now

        if let existing = checkout(key: resolvedKey) {
            do {
                let resp = try existing.call(method: method, params: params, timeout: timeout, mutating: isMutating)
                checkin(existing, key: resolvedKey, latencyMs: WarmGuestPOSIX.elapsedMs(since: started), hit: true)
                return (resp, true)
            } catch let err as WarmGuestError {
                existing.close()
                releaseActive()
                // Only reconnect on pre-write EOF/disconnect for non-mutating ops; NEVER retry outcomeUnknown.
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

        let client: MacOSGuestDaemonClient
        do {
            client = try MacOSGuestDaemonClient.connect(mode: mode, key: resolvedKey, timeout: timeout)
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

    public func ping(mode: MacOSGuestTransportMode, timeout: TimeInterval = 5.0) -> WarmGuestPingReceipt {
        let started = ContinuousClock.now
        do {
            let (resp, reused) = try call(mode: mode, method: "ping", timeout: timeout, mutating: false)
            let version = resp.result?.objectValue?["protocolVersion"]?.intValue.map(String.init)
                ?? resp.result?.objectValue?["serveProtocol"]?.stringValue
            return WarmGuestPingReceipt(
                ok: true,
                platform: .macos,
                transport: mode.label,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                protocolVersion: version,
                reusedConnection: reused,
                detail: "macOS warm guest responded to ping."
            )
        } catch let err as WarmGuestError {
            return WarmGuestPingReceipt(
                ok: false,
                platform: .macos,
                transport: mode.label,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                errorCode: err.code,
                detail: err.message,
                remediation: err.remediation
            )
        } catch {
            return WarmGuestPingReceipt(
                ok: false,
                platform: .macos,
                transport: mode.label,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                errorCode: .helperUnavailable,
                detail: error.localizedDescription,
                remediation: WarmGuestPlatform.macos.setupRemediation
            )
        }
    }

    public func recordFallback(reason: String) {
        counters.recordFallback()
        counters.recordError(WarmGuestError(code: .helperUnavailable, platform: .macos, message: reason))
    }

    public func status() -> WarmGuestHelperStatus {
        let snap = counters.snapshot()
        return lock.withLock {
            let pooled = idle.values.reduce(0) { $0 + $1.count }
            let sessions = idle.keys.sorted().map { key in
                let list = idle[key] ?? []
                return WarmGuestSessionTelemetry(
                    key: key,
                    transport: transportByKey[key] ?? "unix-socket",
                    alive: list.contains(where: \.isAlive),
                    requestCount: totalRequestsByKey[key] ?? 0,
                    reconnectCount: reconnectsByKey[key] ?? 0,
                    lastUsedAt: lastUsedByKey[key].map { WarmGuestPOSIX.isoTimestamp($0) }
                )
            }
            return WarmGuestHelperStatus(
                platform: .macos,
                helperBinary: WarmGuestPlatform.macos.helperBinary,
                mode: WarmGuestPlatform.macos.defaultTransportMode,
                available: FileManager.default.isExecutableFile(atPath: QualifiedDesktopDrivers.guestBinary) || pooled > 0,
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
                remediation: pooled > 0 || FileManager.default.isExecutableFile(atPath: QualifiedDesktopDrivers.guestBinary)
                    ? nil
                    : WarmGuestPlatform.macos.setupRemediation,
                sessions: sessions
            )
        }
    }

    @discardableResult
    public func drain(key: String? = nil) -> Int {
        let toClose: [MacOSGuestDaemonClient] = lock.withLock {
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

    private func checkout(key: String) -> MacOSGuestDaemonClient? {
        while true {
            let candidate: MacOSGuestDaemonClient? = lock.withLock {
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

    private func checkin(_ client: MacOSGuestDaemonClient, key: String, latencyMs: Double, hit: Bool) {
        if hit {
            counters.recordHit(latencyMs: latencyMs)
        } else {
            counters.recordMiss(latencyMs: latencyMs)
        }
        let drop: Bool = lock.withLock {
            activeCount = max(0, activeCount - 1)
            totalRequestsByKey[key, default: 0] += 1
            lastUsedByKey[key] = Date()
            transportByKey[key] = client.mode.label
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
