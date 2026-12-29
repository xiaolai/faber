import CryptoKit
import Darwin
import FaberProtocol
import FaberRust
import Foundation

public struct RegisteredBlade: Sendable {
    public let manifest: BladeManifestV1
    public let directory: URL
    public let executableDigest: String?
    public let trusted: Bool
    public let origin: String // "builtin" | "user" | "project"
    public let pinStatus: BladePinStatus

    public init(
        manifest: BladeManifestV1,
        directory: URL,
        executableDigest: String?,
        trusted: Bool,
        origin: String,
        pinStatus: BladePinStatus = .unpinned
    ) {
        self.manifest = manifest
        self.directory = directory
        self.executableDigest = executableDigest
        self.trusted = trusted
        self.origin = origin
        self.pinStatus = pinStatus
    }
}

public enum BladeRegistryError: Error, LocalizedError {
    case notFound(String)
    case untrusted(String)
    case legacyPin(String)
    case admissionDenied(String)
    case sandboxDenied(String)
    case timeout(String)
    case processFailed(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id):
            "Blade '\(id)' not found."
        case .untrusted(let id):
            "Blade '\(id)' is not pinned with a matching Merkle directory digest in trusted-blades.json. Re-pin with faber plugin trust \(id)."
        case .legacyPin(let id):
            "Blade '\(id)' uses a legacy single-file SHA-256 pin. Re-pin with faber plugin trust \(id)."
        case .admissionDenied(let msg):
            "Blade admission denied: \(msg)"
        case .sandboxDenied(let msg):
            "Blade sandbox denied: \(msg)"
        case .timeout(let id):
            "Blade '\(id)' timed out."
        case .processFailed(let msg):
            "Blade execution failed: \(msg)"
        case .invalidResponse(let msg):
            "Invalid blade response: \(msg)"
        }
    }
}

public struct BladeWorkerSnapshot: Sendable, Equatable {
    public let bladeId: String
    public let pid: Int32
    public let executableDigest: String?
    public let requestCount: Int
    public let restartCount: Int
    public let lastUsed: Date
    public let isRunning: Bool
}

/// Persistent stdio JSON-RPC 2.0 worker pool for out-of-process blades.
/// Maintains one long-lived sandboxed worker per trusted blade, pins Merkle directory digests
/// (evicting immediately on drift/revocation via Rattle T2-4 `faber_t2_admission_eval_v1`),
/// enforces absorbing request terminal transitions + 16 MiB response cap,
/// stages per-request read-only packet mailboxes, reaps idle workers, and restarts crashed workers
/// with exponential backoff while guarding against SIGPIPE.
public final class BladeWorkerPool: @unchecked Sendable {
    public static let shared = BladeWorkerPool()
    public static let defaultMaxResponseBytes = 16 * 1024 * 1024

    private struct WorkerKey: Equatable {
        let bladeId: String
        let workRootPath: String
        let bladeDirPath: String
        let command: [String]
        let digest: String
        let permissions: BladeManifestV1.Permissions
        let origin: String
        let trustStorePath: String
    }

    private struct BackoffState {
        var consecutiveFailures: Int = 0
        var nextAllowedSpawn: Date = .distantPast
        var totalRestarts: Int = 0
    }

    private final class WorkerEntry: @unchecked Sendable {
        let key: WorkerKey
        let callLock = NSLock()
        var retired = false

        var isRunningFlag = false
        var process: Process?
        var inHandle: FileHandle?
        var outHandle: FileHandle?
        var errHandle: FileHandle?
        var mailboxDir: URL?
        var readBuffer = Data()
        var stderrBuffer = Data()
        let stderrLock = NSLock()
        var nextRequestId: Int64 = 1
        var requestCount: Int = 0
        var lastUsed: Date = Date()

        init(key: WorkerKey) {
            self.key = key
        }

        func appendStderr(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            stderrLock.lock()
            stderrBuffer.append(chunk)
            let maxStderrBytes = 16_384
            if stderrBuffer.count > maxStderrBytes {
                stderrBuffer.removeFirst(stderrBuffer.count - maxStderrBytes)
            }
            stderrLock.unlock()
        }

        func recentStderr() -> String {
            stderrLock.lock()
            let copy = stderrBuffer
            stderrLock.unlock()
            return String(data: copy, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        func resetStderr() {
            stderrLock.lock()
            stderrBuffer.removeAll(keepingCapacity: false)
            stderrLock.unlock()
        }
    }

    private enum TransportFailure: Error, LocalizedError {
        case brokenPipe(String)
        case timedOut
        case processExited(String)
        case invalidPayload(String)
        case payloadTooLarge(Int)

        var errorDescription: String? {
            switch self {
            case .brokenPipe(let detail):
                return detail.isEmpty ? "Blade worker pipe closed unexpectedly." : "Blade worker pipe closed: \(detail)"
            case .timedOut:
                return "Blade worker timed out before completing the request."
            case .processExited(let detail):
                return detail.isEmpty ? "Blade worker exited unexpectedly." : "Blade worker exited: \(detail)"
            case .invalidPayload(let detail):
                return detail.isEmpty ? "Blade worker returned an invalid JSON-RPC payload." : "Invalid blade payload: \(detail)"
            case .payloadTooLarge(let limit):
                return "Blade response exceeded \(limit) byte cap."
            }
        }
    }

    public let idleTimeoutSeconds: TimeInterval
    public let baseBackoffSeconds: TimeInterval
    public let maxBackoffSeconds: TimeInterval
    public let maxResponseBytes: Int
    public let maxInFlightPerBlade: Int
    public let sandboxRunner: any BladeSandboxRunner

    private let poolLock = NSLock()
    private var entries: [String: WorkerEntry] = [:]
    private var backoffs: [String: BackoffState] = [:]
    private var inFlightByBlade: [String: Int] = [:]
    private let reaperQueue = DispatchQueue(label: "com.faber.blade-worker-pool.reaper", qos: .utility)
    private var reaperTimer: DispatchSourceTimer?

    public init(
        idleTimeoutSeconds: TimeInterval = 120.0,
        baseBackoffSeconds: TimeInterval = 0.05,
        maxBackoffSeconds: TimeInterval = 2.0,
        maxResponseBytes: Int = defaultMaxResponseBytes,
        maxInFlightPerBlade: Int = 4,
        sandboxRunner: any BladeSandboxRunner = SeatbeltSandboxRunner()
    ) {
        self.idleTimeoutSeconds = max(0.05, idleTimeoutSeconds)
        self.baseBackoffSeconds = max(0.005, baseBackoffSeconds)
        self.maxBackoffSeconds = max(self.baseBackoffSeconds, maxBackoffSeconds)
        self.maxResponseBytes = max(1024, maxResponseBytes)
        self.maxInFlightPerBlade = max(1, maxInFlightPerBlade)
        self.sandboxRunner = sandboxRunner
    }

    deinit {
        stopReaperTimerLocked()
        shutdownAll()
    }

    public func activeWorkerCount() -> Int {
        poolLock.lock()
        defer { poolLock.unlock() }
        return entries.values.filter { $0.process?.isRunning == true }.count
    }

    public func inFlightCount(for bladeId: String) -> Int {
        poolLock.lock()
        defer { poolLock.unlock() }
        return inFlightByBlade[bladeId] ?? 0
    }

    public func hasWarmWorker(for bladeId: String) -> Bool {
        poolLock.lock()
        defer { poolLock.unlock() }
        return entries[bladeId]?.isRunningFlag == true
    }

    public func workerSnapshot(for bladeId: String) -> BladeWorkerSnapshot? {
        poolLock.lock()
        guard let entry = entries[bladeId] else {
            poolLock.unlock()
            return nil
        }
        let restarts = backoffs[bladeId]?.totalRestarts ?? 0
        poolLock.unlock()

        entry.callLock.lock()
        defer { entry.callLock.unlock() }
        guard let proc = entry.process else { return nil }
        return BladeWorkerSnapshot(
            bladeId: bladeId,
            pid: proc.processIdentifier,
            executableDigest: entry.key.digest.isEmpty ? nil : entry.key.digest,
            requestCount: entry.requestCount,
            restartCount: restarts,
            lastUsed: entry.lastUsed,
            isRunning: proc.isRunning
        )
    }

    public func workerPID(for bladeId: String) -> Int32? {
        workerSnapshot(for: bladeId).flatMap { $0.isRunning ? $0.pid : nil }
    }

    @discardableResult
    public func evict(bladeId: String) -> Bool {
        poolLock.lock()
        let removed = entries.removeValue(forKey: bladeId)
        if let removed { removed.retired = true }
        let isEmpty = entries.isEmpty
        if isEmpty { stopReaperTimerLocked() }
        poolLock.unlock()

        if let removed {
            removed.callLock.lock()
            let wasRunning = (removed.process?.isRunning == true)
            terminateWorkerLocked(removed, sendShutdown: true)
            removed.callLock.unlock()
            return wasRunning
        }
        return false
    }

    /// Atomically checks T2-4 `extension_invoke_allow` (`op: 2`) and reserves an in-flight slot under `poolLock`.
    func tryReserveInFlightSlot(bladeId: String, sandboxState: UInt64, budgetOK: UInt64) -> UInt64 {
        poolLock.lock()
        defer { poolLock.unlock() }
        let inFlight = UInt64(inFlightByBlade[bladeId] ?? 0)
        let verdict = faber_t2_admission_eval_v1(FaberT2AdmissionInput(
            op: 2, // extension_invoke_allow
            a0: sandboxState,
            a1: 0, // op_is_mutating = 0
            a2: 0, // grant_write = 0
            a3: inFlight,
            a4: UInt64(maxInFlightPerBlade),
            a5: budgetOK,
            a6: 0, a7: 0
        ))
        if verdict == 4 {
            inFlightByBlade[bladeId, default: 0] += 1
        }
        return verdict
    }

    func releaseInFlightSlot(bladeId: String) {
        poolLock.lock()
        let next = (inFlightByBlade[bladeId] ?? 1) - 1
        if next <= 0 {
            inFlightByBlade.removeValue(forKey: bladeId)
        } else {
            inFlightByBlade[bladeId] = next
        }
        poolLock.unlock()
    }

    @discardableResult
    public func reapIdleWorkers(now: Date = Date()) -> Int {
        var toEvict: [WorkerEntry] = []
        poolLock.lock()
        for (bladeId, entry) in entries {
            guard entry.callLock.try() else { continue }
            let idle = now.timeIntervalSince(entry.lastUsed) >= idleTimeoutSeconds
            let diedUnexpectedly = entry.process.map { !$0.isRunning } ?? false
            let dead = entry.process.map { !$0.isRunning } ?? true
            if idle || dead {
                if diedUnexpectedly && !idle {
                    var state = backoffs[bladeId] ?? BackoffState()
                    state.consecutiveFailures += 1
                    state.totalRestarts += 1
                    let delay = min(maxBackoffSeconds, baseBackoffSeconds * pow(2.0, Double(max(0, state.consecutiveFailures - 1))))
                    state.nextAllowedSpawn = now.addingTimeInterval(delay)
                    backoffs[bladeId] = state
                }
                entry.retired = true
                entries.removeValue(forKey: bladeId)
                toEvict.append(entry)
            }
            entry.callLock.unlock()
        }
        if entries.isEmpty { stopReaperTimerLocked() }
        poolLock.unlock()

        for entry in toEvict {
            entry.callLock.lock()
            terminateWorkerLocked(entry, sendShutdown: true)
            entry.callLock.unlock()
        }
        return toEvict.count
    }

    public func shutdownAll() {
        poolLock.lock()
        let all = Array(entries.values)
        for entry in all { entry.retired = true }
        entries.removeAll()
        stopReaperTimerLocked()
        poolLock.unlock()

        for entry in all {
            entry.callLock.lock()
            terminateWorkerLocked(entry, sendShutdown: true)
            entry.callLock.unlock()
        }
    }

    func invoke(
        blade: RegisteredBlade,
        command: [String],
        workRoot: URL,
        repoRoot: URL?,
        trustStoreURL: URL,
        method: String,
        params: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        let key = WorkerKey(
            bladeId: blade.manifest.id,
            workRootPath: workRoot.standardizedFileURL.path,
            bladeDirPath: blade.directory.standardizedFileURL.path,
            command: command,
            digest: blade.executableDigest ?? "",
            permissions: blade.manifest.permissions,
            origin: blade.origin,
            trustStorePath: trustStoreURL.standardizedFileURL.path
        )
        let timeoutMs = blade.manifest.transport.timeoutMs ?? 10_000
        let timeoutSec = Double(timeoutMs) / 1000.0
        let overallDeadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0.1, timeoutSec) * 1_000_000_000)

        for _ in 0..<2 {
            let entry = acquireEntry(for: key)
            entry.callLock.lock()
            defer { entry.callLock.unlock() }
            if entry.retired { continue }

            let hadWarmWorker = (entry.process != nil)
            var attempt = 0
            while true {
                attempt += 1
                let remaining = remainingSeconds(until: overallDeadline)
                if remaining <= 0 {
                    recordFailure(for: key.bladeId)
                    throw BladeRegistryError.timeout(blade.manifest.id)
                }

                let wasRestart: Bool
                do {
                    wasRestart = try ensureStartedLocked(
                        entry: entry,
                        workRoot: workRoot,
                        repoRoot: repoRoot,
                        maxWaitSeconds: remaining
                    )
                } catch let err as BladeRegistryError {
                    recordFailure(for: key.bladeId)
                    throw err
                } catch let err as BladeSandboxError {
                    recordFailure(for: key.bladeId)
                    throw BladeRegistryError.sandboxDenied(err.localizedDescription)
                } catch {
                    recordFailure(for: key.bladeId)
                    throw BladeRegistryError.processFailed(error.localizedDescription)
                }

                // Stage read-only packet mailbox copy for fs == "read-packet-only"; omit completely for fs == "none".
                let effectiveParams: [String: JSONValue]
                let cleanupDir: URL?
                if key.permissions.fs == "read-packet-only", let mailboxDir = entry.mailboxDir {
                    do {
                        let staged = try BladePacketMailbox.stageRequestParams(
                            params,
                            mailboxDir: mailboxDir,
                            requestId: entry.nextRequestId,
                            maxBytes: min(blade.manifest.quotaPolicy.maxFolderBytes, BladeMerkleDigest.defaultMaxBytes)
                        )
                        effectiveParams = staged.params
                        cleanupDir = staged.cleanupDir
                    } catch {
                        recordFailure(for: key.bladeId)
                        throw BladeRegistryError.sandboxDenied(error.localizedDescription)
                    }
                } else {
                    effectiveParams = params
                    cleanupDir = nil
                }
                defer {
                    if let cleanupDir {
                        BladePacketMailbox.removeDirectory(cleanupDir)
                    }
                }

                do {
                    let result = try roundTripLocked(
                        entry: entry,
                        bladeId: blade.manifest.id,
                        method: method,
                        params: effectiveParams,
                        deadlineNs: overallDeadline
                    )
                    entry.lastUsed = Date()
                    entry.requestCount += 1
                    recordSuccess(for: key.bladeId)
                    return result
                } catch let failure as TransportFailure {
                    let stderrTail = entry.recentStderr()
                    terminateWorkerLocked(entry, sendShutdown: false)
                    switch failure {
                    case .timedOut:
                        recordFailure(for: key.bladeId)
                        throw BladeRegistryError.timeout(blade.manifest.id)
                    case .brokenPipe(let msg), .processExited(let msg):
                        recordFailure(for: key.bladeId, countRestart: true)
                        let shouldRetry = (attempt == 1) && (hadWarmWorker || !wasRestart)
                        if shouldRetry && remainingSeconds(until: overallDeadline) > baseBackoffSeconds {
                            continue
                        }
                        let detail = stderrTail.isEmpty ? msg : stderrTail
                        throw BladeRegistryError.processFailed(detail)
                    case .invalidPayload, .payloadTooLarge:
                        recordFailure(for: key.bladeId, countRestart: true)
                        throw BladeRegistryError.invalidResponse(failure.localizedDescription)
                    }
                } catch let err as BladeRegistryError {
                    entry.lastUsed = Date()
                    entry.requestCount += 1
                    recordSuccess(for: key.bladeId)
                    throw err
                } catch {
                    terminateWorkerLocked(entry, sendShutdown: false)
                    recordFailure(for: key.bladeId)
                    throw BladeRegistryError.processFailed(error.localizedDescription)
                }
            }
        }
        throw BladeRegistryError.processFailed("Unable to acquire worker for '\(blade.manifest.id)'.")
    }

    // MARK: - Pool Entry & Timer Management

    private func acquireEntry(for key: WorkerKey) -> WorkerEntry {
        var stale: WorkerEntry?
        poolLock.lock()
        if let existing = entries[key.bladeId] {
            if existing.key == key && !existing.retired {
                ensureReaperTimerLocked()
                poolLock.unlock()
                return existing
            }
            existing.retired = true
            stale = existing
            entries.removeValue(forKey: key.bladeId)
        }
        let fresh = WorkerEntry(key: key)
        entries[key.bladeId] = fresh
        ensureReaperTimerLocked()
        poolLock.unlock()

        if let stale {
            stale.callLock.lock()
            terminateWorkerLocked(stale, sendShutdown: true)
            stale.callLock.unlock()
        }
        return fresh
    }

    private func ensureReaperTimerLocked() {
        guard reaperTimer == nil else { return }
        let interval = min(max(idleTimeoutSeconds / 2.0, 0.05), 30.0)
        let timer = DispatchSource.makeTimerSource(queue: reaperQueue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            self?.reapIdleWorkers()
        }
        timer.resume()
        reaperTimer = timer
    }

    private func stopReaperTimerLocked() {
        reaperTimer?.cancel()
        reaperTimer = nil
    }

    private func recordSuccess(for bladeId: String) {
        poolLock.lock()
        if var state = backoffs[bladeId] {
            state.consecutiveFailures = 0
            state.nextAllowedSpawn = .distantPast
            backoffs[bladeId] = state
        }
        poolLock.unlock()
    }

    private func recordFailure(for bladeId: String, countRestart: Bool = false) {
        poolLock.lock()
        var state = backoffs[bladeId] ?? BackoffState()
        state.consecutiveFailures += 1
        if countRestart { state.totalRestarts += 1 }
        let exponent = Double(max(0, state.consecutiveFailures - 1))
        let delay = min(maxBackoffSeconds, baseBackoffSeconds * pow(2.0, exponent))
        state.nextAllowedSpawn = Date().addingTimeInterval(delay)
        backoffs[bladeId] = state
        poolLock.unlock()
    }

    private func nextSpawnWaitSeconds(for bladeId: String) -> TimeInterval {
        poolLock.lock()
        let next = backoffs[bladeId]?.nextAllowedSpawn ?? .distantPast
        poolLock.unlock()
        return max(0.0, next.timeIntervalSinceNow)
    }

    // MARK: - Process Lifecycle & Safe POSIX Framing

    private func ensureStartedLocked(
        entry: WorkerEntry,
        workRoot: URL,
        repoRoot: URL?,
        maxWaitSeconds: TimeInterval
    ) throws -> Bool {
        if let proc = entry.process {
            if proc.isRunning {
                return false
            }
            terminateWorkerLocked(entry, sendShutdown: false)
            recordFailure(for: entry.key.bladeId, countRestart: true)
            let wait = nextSpawnWaitSeconds(for: entry.key.bladeId)
            if wait > maxWaitSeconds {
                throw BladeRegistryError.processFailed("Worker restart backoff exceeded RPC timeout.")
            }
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            try spawnWorkerLocked(entry: entry, workRoot: workRoot, repoRoot: repoRoot)
            return true
        }
        let wait = nextSpawnWaitSeconds(for: entry.key.bladeId)
        if wait > maxWaitSeconds {
            throw BladeRegistryError.processFailed("Worker restart backoff exceeded RPC timeout.")
        }
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        try spawnWorkerLocked(entry: entry, workRoot: workRoot, repoRoot: repoRoot)
        return false
    }

    private func spawnWorkerLocked(entry: WorkerEntry, workRoot: URL, repoRoot: URL?) throws {
        // Create per-worker read-only packet mailbox ONLY when permissions.fs == "read-packet-only".
        let mailboxDir: URL?
        if entry.key.permissions.fs == "read-packet-only" {
            mailboxDir = try BladePacketMailbox.createWorkerMailbox(bladeId: entry.key.bladeId)
        } else {
            mailboxDir = nil
        }

        let allowedExecPaths: [String]?
        let additionalReadPaths: [String]
        let additionalReadDataLiterals: [String]
        if entry.key.origin == "builtin" {
            allowedExecPaths = entry.key.permissions.exec
                ? SeatbeltSandboxRunner.resolvedBuiltinAllowedExecPaths(bladeId: entry.key.bladeId, repoRoot: repoRoot)
                : []
            additionalReadPaths = SeatbeltSandboxRunner.resolvedBuiltinAdditionalReadPaths(
                bladeId: entry.key.bladeId,
                repoRoot: repoRoot
            )
            var dirLiterals: [String] = [workRoot.path]
            if let root = repoRoot {
                dirLiterals.append(root.appendingPathComponent("conformance").path)
                dirLiterals.append(root.appendingPathComponent("conformance/blades").path)
                if entry.key.bladeId == "faber.icon-asset" {
                    dirLiterals.append(root.appendingPathComponent("conformance/analyzers").path)
                }
            }
            additionalReadDataLiterals = dirLiterals
        } else {
            if entry.key.permissions.exec {
                guard let declared = entry.key.permissions.execPaths, !declared.isEmpty else {
                    if let mailboxDir { BladePacketMailbox.removeDirectory(mailboxDir) }
                    throw BladeRegistryError.sandboxDenied(
                        "Third-party blade '\(entry.key.bladeId)' declares permissions.exec=true without an explicit permissions.execPaths allowlist."
                    )
                }
                var validated: [String] = []
                for rawPath in declared {
                    var execStat = stat()
                    guard rawPath.hasPrefix("/"),
                          !rawPath.utf8.contains(0),
                          !rawPath.contains("\n"),
                          !rawPath.contains("\r"),
                          let resolved = BladeMerkleDigest.realPath(of: rawPath),
                          stat(resolved, &execStat) == 0,
                          (execStat.st_mode & S_IFMT) == S_IFREG,
                          FileManager.default.isExecutableFile(atPath: resolved) else {
                        if let mailboxDir { BladePacketMailbox.removeDirectory(mailboxDir) }
                        throw BladeRegistryError.sandboxDenied(
                            "Third-party blade '\(entry.key.bladeId)' declares invalid or non-executable permissions.execPaths entry '\(rawPath)'."
                        )
                    }
                    if !validated.contains(resolved) {
                        validated.append(resolved)
                    }
                }
                allowedExecPaths = validated
            } else {
                allowedExecPaths = []
            }
            additionalReadPaths = []
            additionalReadDataLiterals = [workRoot.path]
        }

        let sandboxConfig = BladeSandboxConfig(
            bladeId: entry.key.bladeId,
            bladeDirectory: URL(fileURLWithPath: entry.key.bladeDirPath, isDirectory: true),
            command: entry.key.command,
            permissions: entry.key.permissions,
            mailboxDirectory: mailboxDir,
            trustedBladesURL: URL(fileURLWithPath: entry.key.trustStorePath),
            allowedExecPaths: allowedExecPaths,
            additionalReadPaths: additionalReadPaths,
            additionalReadDataLiterals: additionalReadDataLiterals
        )

        let wrapped: BladeSandboxedCommand
        do {
            wrapped = try sandboxRunner.wrap(config: sandboxConfig)
        } catch {
            if let mailboxDir { BladePacketMailbox.removeDirectory(mailboxDir) }
            throw error
        }

        let proc = Process()
        proc.executableURL = wrapped.executableURL
        proc.arguments = wrapped.arguments
        proc.currentDirectoryURL = workRoot
        // Minimal sanitized environment (zero secrets leaked to third-party or plugin blades).
        var env: [String: String] = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        if entry.key.origin == "builtin",
           (entry.key.bladeId == "faber.icon-asset" || entry.key.bladeId == "faber.ui-visual"),
           let confBin = SeatbeltSandboxRunner.findConformanceExecutable(repoRoot: repoRoot) {
            env["FABER_CONFORMANCE_BIN"] = confBin
        }
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var transferred = false
        defer {
            try? inPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            if !transferred {
                errPipe.fileHandleForReading.readabilityHandler = nil
                try? inPipe.fileHandleForWriting.close()
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                if let mailboxDir { BladePacketMailbox.removeDirectory(mailboxDir) }
            }
        }

        entry.readBuffer.removeAll(keepingCapacity: false)
        entry.resetStderr()

        errPipe.fileHandleForReading.readabilityHandler = { [weak entry] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                entry?.appendStderr(data)
            }
        }

        // Prevent SIGPIPE from killing the host if a worker dies mid-write.
        _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        try proc.run()
        transferred = true
        entry.process = proc
        poolLock.lock()
        entry.isRunningFlag = true
        poolLock.unlock()
        entry.inHandle = inPipe.fileHandleForWriting
        entry.outHandle = outPipe.fileHandleForReading
        entry.errHandle = errPipe.fileHandleForReading
        entry.mailboxDir = mailboxDir
        entry.lastUsed = Date()
    }

    private func terminateWorkerLocked(_ entry: WorkerEntry, sendShutdown: Bool) {
        let proc = entry.process
        poolLock.lock()
        entry.isRunningFlag = false
        poolLock.unlock()
        let inHandle = entry.inHandle
        let outHandle = entry.outHandle
        let errHandle = entry.errHandle
        let mailboxDir = entry.mailboxDir

        entry.process = nil
        entry.inHandle = nil
        entry.outHandle = nil
        entry.errHandle = nil
        entry.mailboxDir = nil
        entry.readBuffer.removeAll(keepingCapacity: false)

        errHandle?.readabilityHandler = nil

        if sendShutdown, let proc, proc.isRunning, let inHandle {
            let shutdownMsg = Data("{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"shutdown\",\"params\":{}}\n".utf8)
            _ = try? writeAll(fd: inHandle.fileDescriptor, data: shutdownMsg)
        }
        try? inHandle?.close()
        try? outHandle?.close()
        try? errHandle?.close()

        if let proc {
            if proc.isRunning && sendShutdown {
                let waitDeadline = Date().addingTimeInterval(0.25)
                while proc.isRunning && Date() < waitDeadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
            _ = SafeSubprocess.terminateAndReap(proc, gracePeriod: 0.25)
        }
        if let mailboxDir {
            BladePacketMailbox.removeDirectory(mailboxDir)
        }
    }

    private func transitionRequest(
        curState: UInt64,
        event: UInt64,
        reqIdMatches: Bool,
        schemaValid: Bool,
        sizeOK: Bool
    ) -> UInt64 {
        faber_t2_admission_eval_v1(FaberT2AdmissionInput(
            op: 4,
            a0: curState,
            a1: event,
            a2: reqIdMatches ? 1 : 0,
            a3: schemaValid ? 1 : 0,
            a4: sizeOK ? 1 : 0,
            a5: 0, a6: 0, a7: 0
        ))
    }

    private func hostResponseCommit(_ reqState: UInt64) -> Bool {
        faber_t2_admission_eval_v1(FaberT2AdmissionInput(
            op: 5,
            a0: reqState,
            a1: 0, a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
        )) == 1
    }

    private func roundTripLocked(
        entry: WorkerEntry,
        bladeId: String,
        method: String,
        params: [String: JSONValue],
        deadlineNs: UInt64
    ) throws -> [String: JSONValue] {
        guard let inHandle = entry.inHandle, let outHandle = entry.outHandle else {
            _ = transitionRequest(curState: 0, event: 3, reqIdMatches: false, schemaValid: false, sizeOK: false)
            throw TransportFailure.brokenPipe("Worker pipes are not open.")
        }

        var reqState: UInt64 = 0 // InFlight
        let reqId = entry.nextRequestId
        entry.nextRequestId += 1
        let reqObj: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .integer(reqId),
            "method": .string(method),
            "params": .object(params),
        ])
        let payload = try JSONEncoder().encode(reqObj) + Data([0x0A])

        do {
            try writeAll(fd: inHandle.fileDescriptor, data: payload)
        } catch let failure as TransportFailure {
            reqState = transitionRequest(curState: reqState, event: 3, reqIdMatches: false, schemaValid: false, sizeOK: false)
            throw failure
        }

        let lineData: Data
        do {
            lineData = try readLine(entry: entry, fd: outHandle.fileDescriptor, deadlineNs: deadlineNs)
        } catch TransportFailure.timedOut {
            reqState = transitionRequest(curState: reqState, event: 2, reqIdMatches: false, schemaValid: false, sizeOK: false)
            throw TransportFailure.timedOut
        } catch TransportFailure.payloadTooLarge(let limit) {
            reqState = transitionRequest(curState: reqState, event: 0, reqIdMatches: false, schemaValid: false, sizeOK: false)
            throw TransportFailure.payloadTooLarge(limit)
        } catch let failure as TransportFailure {
            reqState = transitionRequest(curState: reqState, event: 3, reqIdMatches: false, schemaValid: false, sizeOK: false)
            throw failure
        }

        let sizeOK = lineData.count <= maxResponseBytes
        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: lineData),
              case .object(let envelope) = decoded else {
            reqState = transitionRequest(curState: reqState, event: 0, reqIdMatches: false, schemaValid: false, sizeOK: sizeOK)
            throw TransportFailure.invalidPayload("Empty or non-JSON response from '\(bladeId)'.")
        }
        let reqIdMatches: Bool = {
            switch envelope["id"] {
            case .integer(let n): return n == reqId
            case .unsigned(let u): return u == UInt64(reqId)
            default: return false
            }
        }()
        let jsonrpcOK = (envelope["jsonrpc"] == .string("2.0"))

        if case .object(let errObj) = envelope["error"] {
            guard reqIdMatches, jsonrpcOK, sizeOK else {
                reqState = transitionRequest(curState: reqState, event: 0, reqIdMatches: reqIdMatches, schemaValid: jsonrpcOK, sizeOK: sizeOK)
                throw TransportFailure.invalidPayload("Malformed or mismatched JSON-RPC error from '\(bladeId)' (state=\(reqState)).")
            }
            reqState = transitionRequest(curState: reqState, event: 1, reqIdMatches: reqIdMatches, schemaValid: jsonrpcOK, sizeOK: sizeOK)
            let msg: String
            if case .string(let s) = errObj["message"] { msg = s } else { msg = "RPC error" }
            throw BladeRegistryError.processFailed(msg)
        }

        if envelope["error"] != nil {
            reqState = transitionRequest(curState: reqState, event: 0, reqIdMatches: reqIdMatches, schemaValid: false, sizeOK: sizeOK)
            throw TransportFailure.invalidPayload("Invalid non-object 'error' field from '\(bladeId)'.")
        }

        guard case .object(let result) = envelope["result"] else {
            reqState = transitionRequest(curState: reqState, event: 0, reqIdMatches: reqIdMatches, schemaValid: false, sizeOK: sizeOK)
            throw TransportFailure.invalidPayload("Missing 'result' object from '\(bladeId)'.")
        }

        reqState = transitionRequest(
            curState: reqState,
            event: 0,
            reqIdMatches: reqIdMatches,
            schemaValid: jsonrpcOK,
            sizeOK: sizeOK
        )
        guard hostResponseCommit(reqState) else {
            throw TransportFailure.invalidPayload("Response rejected by T2-4 admission kernel (state=\(reqState), idMatch=\(reqIdMatches), sizeOK=\(sizeOK)).")
        }
        return result
    }

    private func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw TransportFailure.brokenPipe("Pipe write failed (errno=\(errno)).")
                }
            }
        }
    }

    private func readLine(entry: WorkerEntry, fd: Int32, deadlineNs: UInt64) throws -> Data {
        var chunk = [UInt8](repeating: 0, count: 8192)
        while true {
            if let newlineIdx = entry.readBuffer.firstIndex(of: 0x0A) {
                let line = entry.readBuffer.subdata(in: entry.readBuffer.startIndex..<newlineIdx)
                entry.readBuffer.removeSubrange(entry.readBuffer.startIndex...newlineIdx)
                if line.count > maxResponseBytes {
                    throw TransportFailure.payloadTooLarge(maxResponseBytes)
                }
                if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                    continue
                }
                return line
            }
            if entry.readBuffer.count > maxResponseBytes {
                throw TransportFailure.payloadTooLarge(maxResponseBytes)
            }
            let remainingMs = remainingMilliseconds(until: deadlineNs)
            if remainingMs <= 0 {
                throw TransportFailure.timedOut
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, Int32(min(remainingMs, Int64(Int32.max))))
            if ready < 0 {
                if errno == EINTR { continue }
                throw TransportFailure.processExited("poll failed (errno=\(errno)).")
            }
            if ready == 0 {
                throw TransportFailure.timedOut
            }
            let bytesRead = chunk.withUnsafeMutableBytes { buf in
                Darwin.read(fd, buf.baseAddress, buf.count)
            }
            if bytesRead > 0 {
                entry.readBuffer.append(contentsOf: chunk[0..<bytesRead])
                if let firstNewline = entry.readBuffer.firstIndex(of: 0x0A) {
                    if entry.readBuffer.distance(from: entry.readBuffer.startIndex, to: firstNewline) > maxResponseBytes {
                        throw TransportFailure.payloadTooLarge(maxResponseBytes)
                    }
                } else if entry.readBuffer.count > maxResponseBytes {
                    throw TransportFailure.payloadTooLarge(maxResponseBytes)
                }
            } else if bytesRead == 0 {
                throw TransportFailure.processExited("Worker closed stdout unexpectedly.")
            } else if errno == EINTR || errno == EAGAIN {
                continue
            } else {
                throw TransportFailure.processExited("read failed (errno=\(errno)).")
            }
        }
    }

    private func remainingSeconds(until deadlineNs: UInt64) -> TimeInterval {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadlineNs > now else { return 0 }
        return TimeInterval(deadlineNs - now) / 1_000_000_000.0
    }

    private func remainingMilliseconds(until deadlineNs: UInt64) -> Int64 {
        let now = DispatchTime.now().uptimeNanoseconds
        guard deadlineNs > now else { return 0 }
        return Int64((deadlineNs - now) / 1_000_000)
    }
}

/// Discovers built-in, user (`~/.config/faber/blades/`), and opt-in trusted project blades
/// (`faber-review.yaml`), enforces Merkle directory SHA-256 trust pinning, macOS Seatbelt
/// sandboxing, and Rattle T2-4 admission gating (`faber_t2_admission_eval_v1`).
public struct BladeRegistry: Sendable {
    public static let supportedABIVersion: UInt64 = 1

    public static func abiVersion(for manifest: BladeManifestV1) -> UInt64 {
        manifest.schemaVersion == "1.0" ? 1 : 0
    }

    public let repoRoot: URL?
    public let trustStoreURL: URL
    public let userBladesDir: URL?
    public let pool: BladeWorkerPool

    public init(
        repoRoot: URL? = nil,
        trustStoreURL: URL? = nil,
        userBladesDir: URL? = nil,
        pool: BladeWorkerPool = .shared
    ) {
        self.repoRoot = repoRoot ?? Self.detectBuiltInRepoRoot()
        self.trustStoreURL = trustStoreURL ?? FaberEnvironment.current.trustedBladesURL
        self.userBladesDir = userBladesDir
        self.pool = pool
    }

    public static func detectBuiltInRepoRoot() -> URL? {
        if let env = ProcessInfo.processInfo.environment["FABER_REPO_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("conformance/blades").path) {
                return url
            }
        }
        if let res = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: res.appendingPathComponent("conformance/blades").path) {
            return res
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if FileManager.default.fileExists(atPath: cwd.appendingPathComponent("conformance/blades").path) {
            return cwd
        }
        // Prefer active source checkout/worktree over stale ~/.local/share/faber during swift test / dev runs.
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 {
            if FileManager.default.fileExists(atPath: cursor.appendingPathComponent("conformance/blades").path) {
                return cursor
            }
            cursor.deleteLastPathComponent()
        }
        let share = FaberEnvironment.userLocalShareDirectory(shareDirName: "faber")
        if FileManager.default.fileExists(atPath: share.appendingPathComponent("conformance/blades").path) {
            return share
        }
        return nil
    }

    public func discover(projectRoot: URL? = nil) -> [RegisteredBlade] {
        var blades: [RegisteredBlade] = []
        let fm = FileManager.default
        let trustPins = BladeTrustStore(fileURL: trustStoreURL).loadPins()

        // 1. Built-in blades under conformance/blades/<dir>/blade.json
        if let root = repoRoot {
            let dir = root.appendingPathComponent("conformance/blades", isDirectory: true)
            if let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let manifestURL = child.appendingPathComponent("blade.json")
                    if let blade = loadBlade(manifestURL: manifestURL, origin: "builtin", trustPins: trustPins) {
                        blades.append(blade)
                    }
                }
            }
        }

        // 2. User blades under userBladesDir ?? FaberEnvironment.current.bladesDir
        let userDir = userBladesDir ?? FaberEnvironment.current.bladesDir
        if let children = try? fm.contentsOfDirectory(at: userDir, includingPropertiesForKeys: nil) {
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let manifestURL = child.appendingPathComponent("blade.json")
                if let blade = loadBlade(manifestURL: manifestURL, origin: "user", trustPins: trustPins) {
                    blades.append(blade)
                }
            }
        }

        // 3. Project blades referenced from faber-review.yaml (require explicit Merkle directory trust pin!)
        if let proj = projectRoot {
            let sidecar = proj.appendingPathComponent("faber-review.yaml")
            if let text = try? String(contentsOf: sidecar, encoding: .utf8) {
                for relPath in Self.extractManifestPaths(from: text) {
                    let manifestURL = proj.appendingPathComponent(relPath).standardizedFileURL
                    guard manifestURL.path.hasPrefix(proj.standardizedFileURL.path) else { continue }
                    if let blade = loadBlade(manifestURL: manifestURL, origin: "project", trustPins: trustPins) {
                        blades.append(blade)
                    }
                }
            }
        }

        return blades.sorted {
            if $0.manifest.match.priority != $1.manifest.match.priority {
                return $0.manifest.match.priority > $1.manifest.match.priority
            }
            return $0.manifest.id < $1.manifest.id
        }
    }

    private func loadBlade(
        manifestURL: URL,
        origin: String,
        trustPins: [String: String]
    ) -> RegisteredBlade? {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(BladeManifestV1.self, from: data),
              BladeMerkleDigest.isValidBladeID(manifest.id) else {
            return nil
        }
        let dir = manifestURL.deletingLastPathComponent()
        let digest = try? BladeMerkleDigest.computeDirectoryDigest(directory: dir)
        let pinStatus = BladeMerkleDigest.evaluatePinStatus(
            origin: origin,
            digest: digest,
            pinned: trustPins[manifest.id]
        )
        let trusted: Bool
        if origin == "builtin" {
            trusted = (digest != nil)
        } else {
            trusted = (pinStatus == .pinned)
        }
        return RegisteredBlade(
            manifest: manifest,
            directory: dir,
            executableDigest: digest,
            trusted: trusted,
            origin: origin,
            pinStatus: pinStatus
        )
    }

    /// Computes canonical `merkle-v1:<hex64>` digest for a blade directory.
    public static func computeMerkleDirectoryDigest(
        directory: URL,
        maxFiles: Int = BladeMerkleDigest.defaultMaxFiles,
        maxBytes: UInt64 = BladeMerkleDigest.defaultMaxBytes
    ) throws -> String {
        try BladeMerkleDigest.computeDirectoryDigest(directory: directory, maxFiles: maxFiles, maxBytes: maxBytes)
    }

    private static func extractManifestPaths(from yaml: String) -> [String] {
        yaml.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("manifestPath:") else { return nil }
            let val = line.dropFirst("manifestPath:".count)
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return val.isEmpty || val.contains("..") ? nil : val
        }
    }

    /// Evaluates T2-4 `extension_bundle_trust` (`op: 0`) identically for auto-match (`entryMode = 0`)
    /// and explicit `bladeId` (`entryMode = 1`) dispatch.
    public func evaluateAdmission(
        blade: RegisteredBlade,
        entryMode: UInt64,
        singleBinding: Bool = true,
        magicOK: Bool = true,
        abiVersion: UInt64 = supportedABIVersion
    ) -> Result<UInt64, BladeRegistryError> {
        let liveDigest = try? BladeMerkleDigest.computeDirectoryDigest(directory: blade.directory)
        let pins = BladeTrustStore(fileURL: trustStoreURL).loadPins()
        let livePinStatus = BladeMerkleDigest.evaluatePinStatus(
            origin: blade.origin,
            digest: liveDigest,
            pinned: pins[blade.manifest.id]
        )

        let merkleMatch: Bool
        let revoked: Bool
        if blade.origin == "builtin" {
            merkleMatch = (liveDigest != nil && liveDigest == blade.executableDigest)
            revoked = false
        } else {
            switch livePinStatus {
            case .pinned:
                merkleMatch = (liveDigest != nil && liveDigest == blade.executableDigest)
                revoked = !blade.trusted
            case .legacy:
                merkleMatch = false
                revoked = false
            case .drifted:
                merkleMatch = false
                revoked = false
            case .unpinned:
                merkleMatch = false
                revoked = true
            }
        }

        let abiOK = (abiVersion == Self.supportedABIVersion)
        let warmPresent = pool.hasWarmWorker(for: blade.manifest.id)
        if warmPresent {
            let evictCode = faber_t2_admission_eval_v1(FaberT2AdmissionInput(
                op: 3, // worker_pool_evict
                a0: 1,
                a1: merkleMatch ? 1 : 0,
                a2: revoked ? 1 : 0,
                a3: abiOK ? 1 : 0,
                a4: 0, a5: 0, a6: 0, a7: 0
            ))
            if evictCode == 1 {
                pool.evict(bladeId: blade.manifest.id)
            }
        }

        let trustState = faber_t2_admission_eval_v1(FaberT2AdmissionInput(
            op: 0, // extension_bundle_trust
            a0: entryMode,
            a1: singleBinding ? 1 : 0,
            a2: merkleMatch ? 1 : 0,
            a3: revoked ? 1 : 0,
            a4: magicOK ? 1 : 0,
            a5: abiVersion,
            a6: Self.supportedABIVersion,
            a7: Self.supportedABIVersion
        ))
        switch trustState {
        case 6:
            return .success(trustState)
        case 0:
            return .failure(.admissionDenied("Invalid admission entry mode (\(entryMode)) for '\(blade.manifest.id)'."))
        case 1:
            return .failure(.admissionDenied("Ambiguous binding for blade '\(blade.manifest.id)'."))
        case 2:
            pool.evict(bladeId: blade.manifest.id)
            if livePinStatus == .legacy {
                return .failure(.legacyPin(blade.manifest.id))
            }
            return .failure(.untrusted(blade.manifest.id))
        case 3:
            pool.evict(bladeId: blade.manifest.id)
            return .failure(.untrusted(blade.manifest.id))
        case 4:
            return .failure(.admissionDenied("Magic-byte gate rejected artifact for '\(blade.manifest.id)'."))
        case 5:
            pool.evict(bladeId: blade.manifest.id)
            return .failure(.admissionDenied("Incompatible blade ABI version \(abiVersion) for '\(blade.manifest.id)'."))
        default:
            return .failure(.admissionDenied("Unknown admission verdict (\(trustState)) for '\(blade.manifest.id)'."))
        }
    }

    /// Selects the highest-priority trusted blade matching `artifactURL` through unified admission.
    public func match(artifactURL: URL, projectRoot: URL? = nil) -> (RegisteredBlade, String)? {
        let candidates = discover(projectRoot: projectRoot)
        let countsById = Dictionary(grouping: candidates, by: \.manifest.id).mapValues(\.count)
        // Evict any lingering warm workers for revoked/drifted/untrusted blades discovered now.
        for blade in candidates where !blade.trusted {
            pool.evict(bladeId: blade.manifest.id)
        }
        var best: (RegisteredBlade, Int, String)?
        for blade in candidates where blade.trusted {
            let singleBinding = (countsById[blade.manifest.id] == 1)
            guard let res = try? admitAndInvoke(
                blade: blade,
                entryMode: 0,
                method: "match",
                params: ["path": .string(artifactURL.path)],
                singleBinding: singleBinding,
                abiVersion: Self.abiVersion(for: blade.manifest)
            ),
                  case .bool(true) = res["matches"] else {
                continue
            }
            let conf: Int
            switch res["confidence"] {
            case .integer(let n): conf = Int(n)
            case .unsigned(let n): conf = Int(n)
            case .number(let n): conf = Int(n)
            default: conf = 0
            }
            let mediaType: String
            if case .string(let s) = res["mediaType"] { mediaType = s } else { mediaType = "application/octet-stream" }
            if let cur = best {
                if conf > cur.1 || (conf == cur.1 && blade.manifest.match.priority > cur.0.manifest.match.priority) {
                    best = (blade, conf, mediaType)
                }
            } else {
                best = (blade, conf, mediaType)
            }
        }
        return best.map { ($0.0, $0.2) }
    }

    /// Unified Rattle T2-4 admission + sandbox + invocation gate (`op: 0, 1, 2, 3, 6`).
    public func admitAndInvoke(
        blade: RegisteredBlade,
        entryMode: UInt64,
        method: String,
        params: [String: JSONValue],
        singleBinding: Bool = true,
        magicOK: Bool = true,
        abiVersion: UInt64 = supportedABIVersion
    ) throws -> [String: JSONValue] {
        let trustState: UInt64
        switch evaluateAdmission(
            blade: blade,
            entryMode: entryMode,
            singleBinding: singleBinding,
            magicOK: magicOK,
            abiVersion: abiVersion
        ) {
        case .success(let state):
            trustState = state
        case .failure(let error):
            throw error
        }

        // Sandbox monotonicity check (op: 6): host is T2 (2); blade child tier cannot exceed host.
        let childTier: UInt64 = blade.manifest.permissions.exec ? 1 : 0
        guard faber_t2_admission_eval_v1(FaberT2AdmissionInput(
            op: 6,
            a0: 2,
            a1: childTier,
            a2: 0, a3: 0, a4: 0, a5: 0, a6: 0, a7: 0
        )) == 1 else {
            throw BladeRegistryError.sandboxDenied("Sandbox tier escalation denied for '\(blade.manifest.id)'.")
        }

        // Validate permissions.fs strictly before op: 1.
        let fs = blade.manifest.permissions.fs
        let fsValid = (fs == "read-packet-only" || fs == "none")
        let reqRead: UInt64 = fsValid ? (fs == "read-packet-only" ? 1 : 0) : 2
        let reqNet: UInt64 = blade.manifest.permissions.network ? 1 : 0
        let isolationOK: UInt64 = (fsValid && pool.sandboxRunner.isAvailable) ? 1 : 0
        let sandboxState = faber_t2_admission_eval_v1(FaberT2AdmissionInput(
            op: 1, // extension_sandbox_allow
            a0: trustState,
            a1: reqRead,
            a2: 0, // req_write = 0 (zero in-place blade mutation)
            a3: reqNet,
            a4: reqRead,
            a5: 0, // grant_write = 0
            a6: reqNet,
            a7: isolationOK
        ))
        guard sandboxState == 4 else {
            throw BladeRegistryError.sandboxDenied("Sandbox gate rejected '\(blade.manifest.id)' (state=\(sandboxState), fs=\(fs), sandboxAvailable=\(pool.sandboxRunner.isAvailable)).")
        }

        // Enforce op: 2 invocation budget and bounded in-flight count atomically under poolLock.
        let timeoutMs = blade.manifest.transport.timeoutMs ?? 10_000
        let budgetOK: UInt64 = (timeoutMs > 0 && timeoutMs <= 120_000) ? 1 : 0
        let invokeVerdict = pool.tryReserveInFlightSlot(
            bladeId: blade.manifest.id,
            sandboxState: sandboxState,
            budgetOK: budgetOK
        )
        guard invokeVerdict == 4 else {
            throw BladeRegistryError.admissionDenied("Invocation gate denied '\(blade.manifest.id)' (verdict=\(invokeVerdict)).")
        }
        defer { pool.releaseInFlightSlot(bladeId: blade.manifest.id) }

        guard let cmd = blade.manifest.transport.command, !cmd.isEmpty else {
            throw BladeRegistryError.invalidResponse("Blade '\(blade.manifest.id)' has no transport command.")
        }
        let workRoot = blade.origin == "builtin" ? (repoRoot ?? blade.directory) : blade.directory
        return try pool.invoke(
            blade: blade,
            command: cmd,
            workRoot: workRoot,
            repoRoot: repoRoot,
            trustStoreURL: trustStoreURL,
            method: method,
            params: params
        )
    }

    /// Invokes a JSON-RPC 2.0 method on a persistent sandboxed pooled worker via `admitAndInvoke`.
    public func invoke(
        blade: RegisteredBlade,
        method: String,
        params: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        try admitAndInvoke(
            blade: blade,
            entryMode: 1,
            method: method,
            params: params,
            abiVersion: Self.abiVersion(for: blade.manifest)
        )
    }
}
