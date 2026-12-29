import Darwin
import FaberSpecRegistry
import Foundation

/// Result of a bounded, deadlock-free subprocess execution via `SafeSubprocess.run`.
public struct SafeSubprocessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool
    public let durationMs: Int
    public let stderrTail: String?
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool

    public init(
        exitCode: Int32,
        stdout: Data,
        stderr: Data,
        timedOut: Bool,
        durationMs: Int,
        stderrTail: String?,
        stdoutTruncated: Bool = false,
        stderrTruncated: Bool = false
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.durationMs = durationMs
        self.stderrTail = stderrTail
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
    }

    public var succeeded: Bool { !timedOut && exitCode == 0 }
    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

/// Errors thrown by `SafeSubprocess.run`.
public enum SafeSubprocessError: Error, LocalizedError, Sendable, Equatable {
    case launchFailed(executable: String, reason: String)
    case timedOut(executable: String, timeoutSeconds: TimeInterval, stderrTail: String?)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let executable, let reason):
            return "Failed to launch '\(executable)': \(reason)"
        case .timedOut(let executable, let timeoutSeconds, let tail):
            let suffix = tail.map { " (stderr: \($0))" } ?? ""
            return "Command '\(executable)' timed out after \(timeoutSeconds)s\(suffix)"
        }
    }
}

/// Single safe subprocess runner enforcing all 5 Wave-4 reliability invariants:
/// 1. `defer` closes every pipe FD even when `process.run()` throws.
/// 2. Concurrent stdout/stderr draining threads start before exit wait with byte caps
///    (prevents >64 KB deadlocks and unbounded OOM).
/// 3. Mandatory finite `timeout` on every call; timeout sends `SIGTERM`, waits `gracePeriod`,
///    escalates to `SIGKILL`, and reaps child exit status cleanly.
/// 4. Captures a bounded redacted `stderrTail` for diagnostics.
/// 5. POSIX `poll()` + stop-flag draining guarantees readers exit cleanly even if a grandchild
///    process keeps inherited pipe FDs open.
public enum SafeSubprocess {
    public static let defaultMaxStdoutBytes = 16 * 1024 * 1024
    public static let defaultMaxStderrBytes = 4 * 1024 * 1024
    public static let defaultStderrTailBytes = 2048

    /// Canonical redactor backed by `FaberLogRedactor` for `stderrTail` diagnostics.
    public static let defaultStderrRedactor: @Sendable (String) -> String = { raw in
        FaberLogRedactor().logField(raw, maxBytes: defaultStderrTailBytes)
    }

    private final class DrainState: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var tail = Data()
        private var truncated = false
        private var stopRequested = false
        let captureFull: Bool
        let maxBytes: Int
        let tailMaxBytes: Int

        init(captureFull: Bool, maxBytes: Int, tailMaxBytes: Int) {
            self.captureFull = captureFull
            self.maxBytes = max(0, maxBytes)
            self.tailMaxBytes = max(0, tailMaxBytes)
        }

        func append(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
            guard let base = bytes.baseAddress, !bytes.isEmpty else { return false }
            lock.lock()
            defer { lock.unlock() }
            if captureFull {
                let remaining = maxBytes - data.count
                if remaining > 0 {
                    let take = min(remaining, bytes.count)
                    data.append(base, count: take)
                    if take < bytes.count {
                        truncated = true
                    }
                } else {
                    truncated = true
                }
            }
            if tailMaxBytes > 0 {
                if bytes.count >= tailMaxBytes {
                    tail = Data(bytes[(bytes.count - tailMaxBytes)...])
                } else {
                    tail.append(base, count: bytes.count)
                    if tail.count > tailMaxBytes {
                        tail.removeFirst(tail.count - tailMaxBytes)
                    }
                }
            }
            return truncated && !captureFull
        }

        func requestStop() {
            lock.lock()
            stopRequested = true
            lock.unlock()
        }

        var shouldStop: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopRequested
        }

        func snapshot() -> (data: Data, tail: Data, truncated: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (data, tail, truncated)
        }
    }

    /// Runs `executableURL` with `arguments` and a mandatory finite `timeout`.
    public static func run(
        executableURL: URL,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        stdin: FileHandle? = .nullDevice,
        captureStdout: Bool = true,
        captureStderr: Bool = true,
        maxStdoutBytes: Int = defaultMaxStdoutBytes,
        maxStderrBytes: Int = defaultMaxStderrBytes,
        stderrTailBytes: Int = defaultStderrTailBytes,
        timeout: TimeInterval,
        gracePeriod: TimeInterval = 0.5,
        throwOnTimeout: Bool = false,
        onLaunch: (() -> Void)? = nil,
        stderrRedactor: (@Sendable (String) -> String)? = nil
    ) throws -> SafeSubprocessResult {
        let clampedTimeout = max(0.05, timeout)
        let clampedGrace = max(0.05, gracePeriod)
        let started = ContinuousClock.now

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        if let environment {
            process.environment = environment
        }
        if let stdin {
            process.standardInput = stdin
        }

        let wantStderrPipe = captureStderr || stderrTailBytes > 0
        let stdoutPipe = captureStdout ? Pipe() : nil
        let stderrPipe = wantStderrPipe ? Pipe() : nil
        process.standardOutput = stdoutPipe ?? FileHandle.nullDevice
        process.standardError = stderrPipe ?? FileHandle.nullDevice

        let outState = stdoutPipe.map { _ in DrainState(captureFull: true, maxBytes: maxStdoutBytes, tailMaxBytes: 0) }
        let errState = stderrPipe.map { _ in DrainState(captureFull: captureStderr, maxBytes: maxStderrBytes, tailMaxBytes: stderrTailBytes) }

        let exitSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exitSem.signal() }

        defer {
            if let stdoutPipe {
                try? stdoutPipe.fileHandleForWriting.close()
                try? stdoutPipe.fileHandleForReading.close()
            }
            if let stderrPipe {
                try? stderrPipe.fileHandleForWriting.close()
                try? stderrPipe.fileHandleForReading.close()
            }
        }

        do {
            try process.run()
        } catch {
            throw SafeSubprocessError.launchFailed(executable: executableURL.path, reason: error.localizedDescription)
        }

        try? stdoutPipe?.fileHandleForWriting.close()
        try? stderrPipe?.fileHandleForWriting.close()

        let drainGroup = DispatchGroup()
        if let stdoutPipe, let outState {
            startDrain(fd: stdoutPipe.fileHandleForReading.fileDescriptor, state: outState, group: drainGroup)
        }
        if let stderrPipe, let errState {
            startDrain(fd: stderrPipe.fileHandleForReading.fileDescriptor, state: errState, group: drainGroup)
        }

        onLaunch?()

        var timedOut = false
        if exitSem.wait(timeout: .now() + clampedTimeout) != .success {
            timedOut = true
            let pid = process.processIdentifier
            if process.isRunning {
                process.terminate()
            }
            if exitSem.wait(timeout: .now() + clampedGrace) != .success, process.isRunning, pid > 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }

        // Always reap child process before returning or throwing to guarantee zero zombies.
        process.waitUntilExit()

        // Wait briefly for drain threads to hit EOF; if a grandchild held a pipe open,
        // stop cooperatively via poll() timeout before defer closes FDs.
        if drainGroup.wait(timeout: .now() + .milliseconds(250)) != .success {
            outState?.requestStop()
            errState?.requestStop()
            _ = drainGroup.wait(timeout: .now() + .milliseconds(500))
        }

        let elapsed = started.duration(to: .now)
        let durationMs = max(
            0,
            Int(elapsed.components.seconds) * 1000 + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
        )

        let outSnap = outState?.snapshot() ?? (data: Data(), tail: Data(), truncated: false)
        let errSnap = errState?.snapshot() ?? (data: Data(), tail: Data(), truncated: false)
        let redactor = stderrRedactor ?? defaultStderrRedactor
        let redactedTail = Self.formatStderrTail(errSnap.tail, maxBytes: stderrTailBytes, redactor: redactor)

        if timedOut && throwOnTimeout {
            throw SafeSubprocessError.timedOut(
                executable: executableURL.path,
                timeoutSeconds: clampedTimeout,
                stderrTail: redactedTail
            )
        }

        return SafeSubprocessResult(
            exitCode: timedOut ? -1 : process.terminationStatus,
            stdout: outSnap.data,
            stderr: errSnap.data,
            timedOut: timedOut,
            durationMs: durationMs,
            stderrTail: redactedTail,
            stdoutTruncated: outSnap.truncated,
            stderrTruncated: errSnap.truncated
        )
    }

    /// Convenience overload resolving relative executables via `/usr/bin/env`.
    public static func run(
        executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environment: [String: String]? = nil,
        stdin: FileHandle? = .nullDevice,
        captureStdout: Bool = true,
        captureStderr: Bool = true,
        maxStdoutBytes: Int = defaultMaxStdoutBytes,
        maxStderrBytes: Int = defaultMaxStderrBytes,
        stderrTailBytes: Int = defaultStderrTailBytes,
        timeout: TimeInterval,
        gracePeriod: TimeInterval = 0.5,
        throwOnTimeout: Bool = false,
        onLaunch: (() -> Void)? = nil,
        stderrRedactor: (@Sendable (String) -> String)? = nil
    ) throws -> SafeSubprocessResult {
        let exeURL: URL
        let resolvedArgs: [String]
        if executable.hasPrefix("/") {
            exeURL = URL(fileURLWithPath: executable)
            resolvedArgs = arguments
        } else {
            exeURL = URL(fileURLWithPath: "/usr/bin/env")
            resolvedArgs = [executable] + arguments
        }
        return try run(
            executableURL: exeURL,
            arguments: resolvedArgs,
            workingDirectory: workingDirectory,
            environment: environment,
            stdin: stdin,
            captureStdout: captureStdout,
            captureStderr: captureStderr,
            maxStdoutBytes: maxStdoutBytes,
            maxStderrBytes: maxStderrBytes,
            stderrTailBytes: stderrTailBytes,
            timeout: timeout,
            gracePeriod: gracePeriod,
            throwOnTimeout: throwOnTimeout,
            onLaunch: onLaunch,
            stderrRedactor: stderrRedactor
        )
    }

    private static func processExists(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 {
            return true
        }
        return errno != ESRCH
    }

    private static func decodeWaitStatus(_ status: Int32) -> Int32 {
        let signal = status & 0x7f
        if signal == 0 {
            return (status >> 8) & 0xff
        }
        if signal != 0x7f {
            return 128 + signal
        }
        return -1
    }

    private static func clampedMillis(_ seconds: TimeInterval, defaultSeconds: TimeInterval, maxSeconds: TimeInterval = 3600.0) -> Int {
        let safe = seconds.isFinite ? seconds : defaultSeconds
        let clamped = min(maxSeconds, max(0.05, safe))
        return Int(clamped * 1000.0)
    }

    private static func waitForExitFlag(_ process: Process, pid: Int32, timeoutMs: Int) -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(max(10, timeoutMs))
        while process.isRunning && ContinuousClock.now < deadline {
            if !processExists(pid) {
                // The kernel confirms no process remains for this PID; give NSConcreteTask
                // a short bounded window to flip `isRunning`, never blocking indefinitely.
                let settleDeadline = min(deadline, ContinuousClock.now + .milliseconds(150))
                while process.isRunning && ContinuousClock.now < settleDeadline {
                    Thread.sleep(forTimeInterval: 0.005)
                }
                return !process.isRunning
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return !process.isRunning
    }

    /// Deterministically terminates a long-lived child `Process` (`SIGTERM`, grace wait, `SIGKILL` escalation)
    /// and reaps its exit status without blocking indefinitely in `-[NSConcreteTask waitUntilExit]`.
    @discardableResult
    public static func terminateAndReap(_ process: Process, gracePeriod: TimeInterval = 0.3) -> Int32 {
        let pid = process.processIdentifier
        guard pid > 0 else { return 0 }
        if !process.isRunning {
            return process.terminationStatus
        }
        let graceMs = clampedMillis(gracePeriod, defaultSeconds: 0.3)
        if process.isRunning && processExists(pid) {
            process.terminate()
            _ = waitForExitFlag(process, pid: pid, timeoutMs: graceMs)
        }
        if process.isRunning && processExists(pid) {
            _ = Darwin.kill(pid, SIGKILL)
            _ = waitForExitFlag(process, pid: pid, timeoutMs: 2_000)
        }
        if process.isRunning {
            // Avoid an unbounded `waitUntilExit()` or throwing `terminationStatus` if Foundation
            // stalled after the child exited or was externally reaped.
            if processExists(pid) {
                var status: Int32 = 0
                if Darwin.waitpid(pid, &status, WNOHANG) == pid {
                    return decodeWaitStatus(status)
                }
            }
            return -1
        }
        // Never call `waitpid(pid, ...)` after `!process.isRunning`; Foundation already reaped
        // the child and the kernel may have reused `pid`.
        return process.terminationStatus
    }

    /// Waits briefly for a terminating `Process` to exit without blocking indefinitely in `waitUntilExit()`.
    public static func reap(_ process: Process, timeout: TimeInterval = 2.0) {
        let pid = process.processIdentifier
        guard pid > 0, process.isRunning else { return }
        _ = waitForExitFlag(process, pid: pid, timeoutMs: clampedMillis(timeout, defaultSeconds: 2.0))
        if process.isRunning && processExists(pid) {
            var status: Int32 = 0
            _ = Darwin.waitpid(pid, &status, WNOHANG)
        }
    }

    /// Streams stdout of `producer` directly into stdin of `consumer` via a POSIX pipe
    /// with bounded stderr draining, finite timeout, and deterministic cleanup of both children.
    public static func runPipeline(
        producerExecutable: URL,
        producerArguments: [String],
        consumerExecutable: URL,
        consumerArguments: [String],
        timeout: TimeInterval,
        gracePeriod: TimeInterval = 0.5,
        stderrTailBytes: Int = defaultStderrTailBytes,
        stderrRedactor: (@Sendable (String) -> String)? = nil
    ) throws -> (producerExit: Int32, consumerExit: Int32, timedOut: Bool, stderrTail: String?) {
        let streamPipe = Pipe()
        let prodErrPipe = Pipe()
        let consErrPipe = Pipe()

        let producer = Process()
        producer.executableURL = producerExecutable
        producer.arguments = producerArguments
        producer.standardInput = FileHandle.nullDevice
        producer.standardOutput = streamPipe
        producer.standardError = prodErrPipe

        let consumer = Process()
        consumer.executableURL = consumerExecutable
        consumer.arguments = consumerArguments
        consumer.standardInput = streamPipe
        consumer.standardOutput = FileHandle.nullDevice
        consumer.standardError = consErrPipe

        var prodErrClosed = false
        var consErrClosed = false
        var streamReadClosed = false
        var streamWriteClosed = false
        defer {
            if !streamWriteClosed { try? streamPipe.fileHandleForWriting.close() }
            if !streamReadClosed { try? streamPipe.fileHandleForReading.close() }
            if !prodErrClosed { try? prodErrPipe.fileHandleForReading.close() }
            if !consErrClosed { try? consErrPipe.fileHandleForReading.close() }
            try? prodErrPipe.fileHandleForWriting.close()
            try? consErrPipe.fileHandleForWriting.close()
        }

        let prodErrState = DrainState(captureFull: false, maxBytes: 0, tailMaxBytes: stderrTailBytes)
        let consErrState = DrainState(captureFull: false, maxBytes: 0, tailMaxBytes: stderrTailBytes)
        let drainGroup = DispatchGroup()

        do {
            try consumer.run()
        } catch {
            throw SafeSubprocessError.launchFailed(executable: consumerExecutable.path, reason: error.localizedDescription)
        }
        do {
            try producer.run()
        } catch {
            _ = terminateAndReap(consumer, gracePeriod: gracePeriod)
            throw SafeSubprocessError.launchFailed(executable: producerExecutable.path, reason: error.localizedDescription)
        }

        // Close parent copies of stream pipe FDs so EOF propagates to consumer as soon as producer exits.
        try? streamPipe.fileHandleForWriting.close()
        streamWriteClosed = true
        try? streamPipe.fileHandleForReading.close()
        streamReadClosed = true
        try? prodErrPipe.fileHandleForWriting.close()
        try? consErrPipe.fileHandleForWriting.close()

        startDrain(fd: prodErrPipe.fileHandleForReading.fileDescriptor, state: prodErrState, group: drainGroup)
        startDrain(fd: consErrPipe.fileHandleForReading.fileDescriptor, state: consErrState, group: drainGroup)

        let timeoutMs = clampedMillis(timeout, defaultSeconds: 120.0)
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        var timedOut = false
        while producer.isRunning || consumer.isRunning {
            if ContinuousClock.now >= deadline {
                timedOut = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }

        let prodExit: Int32
        let consExit: Int32
        if timedOut {
            prodExit = terminateAndReap(producer, gracePeriod: gracePeriod)
            consExit = terminateAndReap(consumer, gracePeriod: gracePeriod)
        } else {
            prodExit = producer.isRunning ? terminateAndReap(producer, gracePeriod: gracePeriod) : producer.terminationStatus
            consExit = consumer.isRunning ? terminateAndReap(consumer, gracePeriod: gracePeriod) : consumer.terminationStatus
        }

        prodErrState.requestStop()
        consErrState.requestStop()
        _ = drainGroup.wait(timeout: .now() + .milliseconds(500))
        try? prodErrPipe.fileHandleForReading.close()
        prodErrClosed = true
        try? consErrPipe.fileHandleForReading.close()
        consErrClosed = true

        let prodTail = String(decoding: prodErrState.snapshot().tail, as: UTF8.self)
        let consTail = String(decoding: consErrState.snapshot().tail, as: UTF8.self)
        let combinedTail = [prodTail, consTail].filter { !$0.isEmpty }.joined(separator: " | ")
        let redacted = combinedTail.isEmpty ? nil : (stderrRedactor?(combinedTail) ?? combinedTail)
        return (prodExit, consExit, timedOut, redacted)
    }

    private static func startDrain(fd: Int32, state: DrainState, group: DispatchGroup) {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            #if canImport(ObjectiveC)
            autoreleasepool {
                drainLoop(fd: fd, state: state)
            }
            #else
            drainLoop(fd: fd, state: state)
            #endif
            group.leave()
        }
    }

    private static func drainLoop(fd: Int32, state: DrainState) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var pfd = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
        while true {
            if state.shouldStop { break }
            pfd.revents = 0
            let pr = Darwin.poll(&pfd, 1, 100)
            if pr == 0 {
                continue
            }
            if pr < 0 {
                if errno == EINTR { continue }
                break
            }
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base, raw.count)
            }
            if n > 0 {
                buffer.withUnsafeBufferPointer { ptr in
                    let slice = UnsafeBufferPointer(start: ptr.baseAddress, count: n)
                    _ = state.append(slice)
                }
            } else if n == 0 {
                break
            } else if errno == EINTR || errno == EAGAIN {
                continue
            } else {
                break
            }
        }
    }

    private static func formatStderrTail(
        _ data: Data,
        maxBytes: Int,
        redactor: @Sendable (String) -> String
    ) -> String? {
        guard maxBytes > 0, !data.isEmpty else { return nil }
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let redacted = redactor(raw)
        return redacted.isEmpty ? nil : redacted
    }
}

/// Host `ToolchainCommandRunner` backed by `SafeSubprocess.run` (keeps `FaberSpecRegistry` pure-portable).
public struct SafeSubprocessToolchainRunner: ToolchainCommandRunner {
    public let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 30) {
        self.timeoutSeconds = timeoutSeconds
    }

    public func run(executablePath: String, arguments: [String]) -> ToolchainCommandOutput {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return ToolchainCommandOutput(
                exitCode: 127,
                stdout: "",
                stderr: "Executable not found: \(executablePath)"
            )
        }
        do {
            let result = try SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: executablePath),
                arguments: arguments,
                timeout: timeoutSeconds
            )
            let errText = result.timedOut ? "Command timed out after \(Int(timeoutSeconds))s." : result.stderrString
            return ToolchainCommandOutput(exitCode: result.exitCode, stdout: result.stdoutString, stderr: errText)
        } catch {
            return ToolchainCommandOutput(
                exitCode: 126,
                stdout: "",
                stderr: error.localizedDescription
            )
        }
    }
}
