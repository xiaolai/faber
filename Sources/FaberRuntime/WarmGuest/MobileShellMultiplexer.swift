import CryptoKit
import Darwin
import FaberProtocol
import Foundation

// MARK: - Multiplexed Mobile Shell Target & Result

public struct MobileShellTarget: Equatable, Hashable, Sendable {
    public let platform: WarmGuestPlatform
    public let device: String
    public let executable: String
    public let host: String?
    /// Optional explicit command override (used for headless mock-shell integration tests).
    public let customCommand: RuntimeCommandSpec?

    public init(
        platform: WarmGuestPlatform,
        device: String,
        executable: String? = nil,
        host: String? = nil,
        customCommand: RuntimeCommandSpec? = nil
    ) throws {
        guard platform == .android || platform == .harmony else {
            throw WarmGuestError(
                code: .invalidRequest,
                platform: platform,
                message: "Multiplexed shell supports only 'android' (adb) and 'harmony' (hdc)."
            )
        }
        self.platform = platform
        self.device = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let defaultExec = platform == .android ? "adb" : "hdc"
        let resolvedExec = executable?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.executable = (resolvedExec?.isEmpty == false) ? resolvedExec! : defaultExec
        if let host, !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, host != "local" {
            self.host = try RuntimeInputSanitizer.validateRemoteHost(host)
        } else {
            self.host = nil
        }
        self.customCommand = customCommand
    }

    public var poolKey: String {
        if let customCommand {
            return "\(platform.rawValue)|\(device)|custom:\(customCommand.displayString)"
        }
        return "\(platform.rawValue)|\(device)|\(executable)|\(host ?? "local")"
    }

    public func buildShellCommandSpec() throws -> RuntimeCommandSpec {
        if let customCommand {
            return customCommand
        }
        let base: RuntimeCommandSpec
        switch platform {
        case .android:
            base = RuntimeCommandSpec(executable: executable, arguments: ["-s", device, "shell"])
        case .harmony:
            base = RuntimeCommandSpec(executable: executable, arguments: ["-t", device, "shell"])
        default:
            throw WarmGuestError(code: .invalidRequest, platform: platform, message: "Unsupported mobile shell platform.")
        }
        return try SSHCommandBuilder.wrap(base, host: host)
    }
}

public struct MultiplexedShellResult: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let durationMs: Double
    public let reusedSession: Bool
    public let requestId: UInt64

    public var stdoutString: String {
        String(decoding: stdout, as: UTF8.self)
    }

    public init(exitCode: Int32, stdout: Data, durationMs: Double, reusedSession: Bool, requestId: UInt64) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.durationMs = durationMs
        self.reusedSession = reusedSession
        self.requestId = requestId
    }
}

// MARK: - Persistent Sentinel-Framed Shell Session

/// Maintains one persistent interactive `adb shell` / `hdc shell` process with
/// cryptographic per-session nonce sentinels and monotonic request IDs.
public final class MobileShellSession: @unchecked Sendable {
    public let target: MobileShellTarget
    public let nonce: String
    public let pid: Int32
    public let defaultTimeout: TimeInterval

    private let ioLock = NSLock()
    private let process: Process
    private let stream: WarmGuestFDStream
    private var nextId: UInt64 = 1
    private var _requestCount: UInt64 = 0
    private var _lastUsedAt: Date?
    private var _poisoned = false

    public init(target: MobileShellTarget, timeout: TimeInterval = 15.0) throws {
        self.target = target
        self.defaultTimeout = timeout
        self.nonce = Self.generateNonce()

        let spec = try target.buildShellCommandSpec()
        let proc = Process()
        if spec.executable.hasPrefix("/") {
            proc.executableURL = URL(fileURLWithPath: spec.executable)
            proc.arguments = spec.arguments
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = [spec.executable] + spec.arguments
        }
        if let cwd = spec.workingDirectory {
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ProcessCommandExecutor.augmentedPATH(existing: env["PATH"])
        env.merge(spec.environment) { _, new in new }
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = FileHandle.nullDevice
        defer {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdinPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stdinPipe.fileHandleForReading.close()
        }

        do {
            try proc.run()
        } catch {
            throw WarmGuestError(
                code: .helperUnavailable,
                platform: target.platform,
                message: "Failed to spawn multiplexed \(target.platform.helperBinary) shell: \(error.localizedDescription)",
                remediation: target.platform.setupRemediation
            )
        }

        let readDup = dup(stdoutPipe.fileHandleForReading.fileDescriptor)
        let writeDup = dup(stdinPipe.fileHandleForWriting.fileDescriptor)

        guard readDup >= 0, writeDup >= 0 else {
            if readDup >= 0 { Darwin.close(readDup) }
            if writeDup >= 0 { Darwin.close(writeDup) }
            proc.terminate()
            throw WarmGuestError(
                code: .helperUnavailable,
                platform: target.platform,
                message: "Failed to duplicate pipe descriptors for \(target.platform.helperBinary) shell."
            )
        }

        self.process = proc
        self.pid = proc.processIdentifier
        self.stream = WarmGuestFDStream(readFD: readDup, writeFD: writeDup)
    }

    deinit {
        close()
    }

    public var isAlive: Bool {
        ioLock.withLock {
            !_poisoned && process.isRunning && !stream.isClosed && !stream.hasReachedEOF
        }
    }

    public var requestCount: UInt64 {
        ioLock.withLock { _requestCount }
    }

    public var lastUsedAt: Date? {
        ioLock.withLock { _lastUsedAt }
    }

    /// Executes one shell command over the persistent stream, returning exact stdout bytes and exit code.
    /// Rejects NULs/newlines in `command`. If `mutating` is true and transport fails after write, raises `.outcomeUnknown`.
    public func execute(
        command: String,
        timeout: TimeInterval? = nil,
        mutating: Bool = false,
        reusedSession: Bool = true
    ) throws -> MultiplexedShellResult {
        guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !command.utf8.contains(0),
              !command.contains("\n"),
              !command.contains("\r") else {
            throw WarmGuestError(
                code: .invalidRequest,
                platform: target.platform,
                message: "Multiplexed shell command must be non-empty single-line text without NUL bytes.",
                mutating: mutating
            )
        }
        let effectiveTimeout = timeout ?? defaultTimeout
        let started = ContinuousClock.now
        return try ioLock.withLock {
            guard !_poisoned, process.isRunning, !stream.isClosed else {
                throw WarmGuestError(
                    code: .transportDisconnected,
                    platform: target.platform,
                    message: "Multiplexed \(target.platform.helperBinary) shell is not running.",
                    mutating: mutating
                )
            }
            if stream.hasReachedEOF {
                terminateLocked()
                throw WarmGuestError(
                    code: .transportDisconnected,
                    platform: target.platform,
                    message: "Multiplexed \(target.platform.helperBinary) shell closed before write.",
                    mutating: mutating
                )
            }

            let reqId = nextId
            nextId &+= 1
            let beginTag = "__FABER_BEGIN_\(nonce)_\(reqId)__\n"
            let endPrefix = "__FABER_END_\(nonce)_\(reqId)_"
            let script = "printf '%s\\n' '\(beginTag.dropLast())'; ( \(command) ); __faber_rc=$?; printf '\\n\(endPrefix)%d__\\n' \"$__faber_rc\"\n"

            let writeOutcome = stream.writeAll(Data(script.utf8), timeoutSeconds: effectiveTimeout)
            if !writeOutcome.ok {
                terminateLocked()
                let code: WarmGuestErrorCode
                if mutating && writeOutcome.wroteAny {
                    code = .outcomeUnknown
                } else if writeOutcome.timedOut {
                    code = .timeout
                } else {
                    code = .transportDisconnected
                }
                throw WarmGuestError(
                    code: code,
                    platform: target.platform,
                    message: code == .outcomeUnknown
                        ? "Multiplexed shell failed after writing mutating command; outcome unknown."
                        : "Failed writing command to multiplexed \(target.platform.helperBinary) shell (errno \(writeOutcome.errnoValue)).",
                    requestId: reqId,
                    mutating: mutating
                )
            }

            // 1. Sync strictly to BEGIN marker so stray boot/motd noise cannot pollute stdout.
            let beginMarker = Data(beginTag.utf8)
            let deadline = ContinuousClock.now + .milliseconds(max(1, Int((effectiveTimeout * 1000).rounded())))
            switch stream.readUntilMarker(beginMarker, timeoutSeconds: remainingSeconds(until: deadline)) {
            case .success:
                break
            case .failure(let reason):
                terminateLocked()
                throw mapReadFailure(reason, reqId: reqId, mutating: mutating, phase: "BEGIN")
            }

            // 2. Read raw payload until END sentinel prefix, then read exit code up to "__\n".
            let endMarker = Data(("\n" + endPrefix).utf8)
            var payload: Data
            switch stream.readUntilMarker(endMarker, timeoutSeconds: remainingSeconds(until: deadline)) {
            case .success(let chunk):
                payload = chunk.dropLast(endMarker.count)
            case .failure(let reason):
                terminateLocked()
                throw mapReadFailure(reason, reqId: reqId, mutating: mutating, phase: "END")
            }

            let suffix: Data
            switch stream.readLine(timeoutSeconds: remainingSeconds(until: deadline), maxBytes: 64) {
            case .success(let line):
                suffix = line
            case .failure(let reason):
                terminateLocked()
                throw mapReadFailure(reason, reqId: reqId, mutating: mutating, phase: "EXIT_CODE")
            }

            let suffixStr = String(decoding: suffix, as: UTF8.self)
            guard suffixStr.hasSuffix("__"),
                  let exitCode = Int32(suffixStr.dropLast(2)) else {
                terminateLocked()
                throw WarmGuestError(
                    code: mutating ? .outcomeUnknown : .protocolError,
                    platform: target.platform,
                    message: "Malformed exit sentinel from multiplexed \(target.platform.helperBinary) shell.",
                    requestId: reqId,
                    mutating: mutating
                )
            }

            _requestCount += 1
            _lastUsedAt = Date()
            return MultiplexedShellResult(
                exitCode: exitCode,
                stdout: payload,
                durationMs: WarmGuestPOSIX.elapsedMs(since: started),
                reusedSession: reusedSession,
                requestId: reqId
            )
        }
    }

    public func close() {
        ioLock.withLock {
            terminateLocked()
        }
    }

    private func terminateLocked() {
        guard !_poisoned else { return }
        _poisoned = true
        stream.close()
        if process.isRunning {
            process.terminate()
            let deadline = ContinuousClock.now + .milliseconds(250)
            while process.isRunning && ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
        }
    }

    private func mapReadFailure(
        _ reason: WarmGuestFDStream.ReadLineFailure,
        reqId: UInt64,
        mutating: Bool,
        phase: String
    ) -> WarmGuestError {
        switch reason {
        case .timeout:
            return WarmGuestError(
                code: mutating ? .outcomeUnknown : .timeout,
                platform: target.platform,
                message: mutating
                    ? "Timed out waiting for \(phase) sentinel on mutating shell command; outcome unknown."
                    : "Timed out waiting for \(phase) sentinel on multiplexed \(target.platform.helperBinary) shell.",
                requestId: reqId,
                mutating: mutating
            )
        case .eof, .ioError:
            return WarmGuestError(
                code: mutating ? .outcomeUnknown : .transportDisconnected,
                platform: target.platform,
                message: mutating
                    ? "Shell disconnected while awaiting \(phase) sentinel on mutating command; outcome unknown."
                    : "Multiplexed \(target.platform.helperBinary) shell disconnected during \(phase).",
                requestId: reqId,
                mutating: mutating
            )
        case .oversized(let limit):
            return WarmGuestError(
                code: .protocolError,
                platform: target.platform,
                message: "Multiplexed shell output exceeded \(limit) bytes before \(phase) sentinel.",
                requestId: reqId,
                mutating: mutating
            )
        }
    }

    private func remainingSeconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
        let rem = ContinuousClock.now.duration(to: deadline)
        let secs = Double(rem.components.seconds) + Double(rem.components.attoseconds) / 1e18
        return max(0.001, secs)
    }

    private static func generateNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Pool of Multiplexed Android/HarmonyOS Shells

public final class MobileShellPool: @unchecked Sendable {
    public static let shared = MobileShellPool()

    private let lock = NSLock()
    private var sessions: [String: MobileShellSession] = [:]
    private var reconnectsByKey: [String: UInt64] = [:]
    private var totalRequestsByKey: [String: UInt64] = [:]
    private var lastUsedByKey: [String: Date] = [:]
    private let androidCounters = WarmGuestCounters()
    private let harmonyCounters = WarmGuestCounters()

    public init() {}

    public func execute(
        target: MobileShellTarget,
        command: String,
        timeout: TimeInterval = 15.0,
        mutating: Bool = false
    ) throws -> MultiplexedShellResult {
        let counters = target.platform == .android ? androidCounters : harmonyCounters
        let key = target.poolKey

        var existing = lock.withLock { sessions[key] }
        var reused = existing != nil

        if let session = existing, !session.isAlive {
            session.close()
            lock.withLock {
                sessions.removeValue(forKey: key)
                reconnectsByKey[key, default: 0] += 1
            }
            counters.recordReconnect()
            existing = nil
            reused = false
        }

        if let session = existing {
            do {
                let res = try session.execute(command: command, timeout: timeout, mutating: mutating, reusedSession: true)
                counters.recordHit(latencyMs: res.durationMs)
                lock.withLock {
                    totalRequestsByKey[key, default: 0] += 1
                    lastUsedByKey[key] = Date()
                }
                return res
            } catch let err as WarmGuestError {
                session.close()
                lock.withLock { sessions.removeValue(forKey: key) }
                // Only respawn once on pre-write EOF for non-mutating reads.
                if !mutating && err.code == .transportDisconnected && err.message.contains("before write") {
                    counters.recordReconnect()
                    lock.withLock { reconnectsByKey[key, default: 0] += 1 }
                    reused = false
                } else {
                    counters.recordError(err)
                    throw err
                }
            }
        }

        let created: MobileShellSession
        do {
            created = try MobileShellSession(target: target, timeout: timeout)
        } catch let err as WarmGuestError {
            counters.recordError(err)
            throw err
        }
        lock.withLock { sessions[key] = created }
        do {
            let res = try created.execute(command: command, timeout: timeout, mutating: mutating, reusedSession: reused)
            counters.recordMiss(latencyMs: res.durationMs)
            lock.withLock {
                totalRequestsByKey[key, default: 0] += 1
                lastUsedByKey[key] = Date()
            }
            return res
        } catch let err as WarmGuestError {
            created.close()
            lock.withLock { sessions.removeValue(forKey: key) }
            counters.recordError(err)
            throw err
        }
    }

    public func ping(target: MobileShellTarget, timeout: TimeInterval = 5.0) -> WarmGuestPingReceipt {
        let started = ContinuousClock.now
        do {
            let res = try execute(target: target, command: "echo faber-pong", timeout: timeout, mutating: false)
            let trimmed = res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard res.exitCode == 0, trimmed == "faber-pong" else {
                return WarmGuestPingReceipt(
                    ok: false,
                    platform: target.platform,
                    transport: target.platform.defaultTransportMode,
                    latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                    reusedConnection: res.reusedSession,
                    errorCode: .protocolError,
                    detail: "Unexpected shell ping response (exit \(res.exitCode)).",
                    remediation: target.platform.setupRemediation
                )
            }
            return WarmGuestPingReceipt(
                ok: true,
                platform: target.platform,
                transport: target.platform.defaultTransportMode,
                latencyMs: res.durationMs,
                protocolVersion: "sentinel-v1",
                reusedConnection: res.reusedSession,
                detail: "\(target.platform.helperBinary) multiplexed shell responded to ping."
            )
        } catch let err as WarmGuestError {
            return WarmGuestPingReceipt(
                ok: false,
                platform: target.platform,
                transport: target.platform.defaultTransportMode,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                errorCode: err.code,
                detail: err.message,
                remediation: err.remediation
            )
        } catch {
            return WarmGuestPingReceipt(
                ok: false,
                platform: target.platform,
                transport: target.platform.defaultTransportMode,
                latencyMs: WarmGuestPOSIX.elapsedMs(since: started),
                errorCode: .helperUnavailable,
                detail: error.localizedDescription,
                remediation: target.platform.setupRemediation
            )
        }
    }

    public func recordFallback(platform: WarmGuestPlatform, reason: String) {
        let counters = platform == .android ? androidCounters : harmonyCounters
        counters.recordFallback()
        counters.recordError(WarmGuestError(code: .helperUnavailable, platform: platform, message: reason))
    }

    public func status(platform: WarmGuestPlatform) -> WarmGuestHelperStatus {
        let counters = platform == .android ? androidCounters : harmonyCounters
        let snap = counters.snapshot()
        return lock.withLock {
            let matching = sessions.filter { $0.value.target.platform == platform }
            let rows = matching.keys.sorted().compactMap { key -> WarmGuestSessionTelemetry? in
                guard let session = matching[key] else { return nil }
                return WarmGuestSessionTelemetry(
                    key: key,
                    transport: platform.defaultTransportMode,
                    alive: session.isAlive,
                    requestCount: totalRequestsByKey[key] ?? session.requestCount,
                    reconnectCount: reconnectsByKey[key] ?? 0,
                    lastUsedAt: (lastUsedByKey[key] ?? session.lastUsedAt).map { WarmGuestPOSIX.isoTimestamp($0) }
                )
            }
            let aliveCount = matching.values.filter(\.isAlive).count
            return WarmGuestHelperStatus(
                platform: platform,
                helperBinary: platform.helperBinary,
                mode: platform.defaultTransportMode,
                available: aliveCount > 0,
                pooledConnections: aliveCount,
                activeSessions: matching.count,
                hits: snap.hits,
                misses: snap.misses,
                reconnects: snap.reconnects,
                fallbacks: snap.fallbacks,
                errors: snap.errors,
                outcomeUnknownCount: snap.outcomeUnknownCount,
                totalLatencyMs: snap.totalLatencyMs,
                lastErrorCode: snap.lastErrorCode,
                lastErrorDetail: snap.lastErrorDetail,
                remediation: aliveCount > 0 ? nil : platform.setupRemediation,
                sessions: rows
            )
        }
    }

    @discardableResult
    public func drain(platform: WarmGuestPlatform? = nil, key: String? = nil) -> Int {
        let toClose: [MobileShellSession] = lock.withLock {
            var removed: [MobileShellSession] = []
            for (k, s) in sessions {
                let matchesPlatform = platform == nil || s.target.platform == platform
                let matchesKey = key == nil || k == key
                if matchesPlatform && matchesKey {
                    removed.append(s)
                    sessions.removeValue(forKey: k)
                }
            }
            return removed
        }
        for session in toClose { session.close() }
        return toClose.count
    }

    public func currentPID(for target: MobileShellTarget) -> Int32? {
        lock.withLock { sessions[target.poolKey]?.pid }
    }
}
