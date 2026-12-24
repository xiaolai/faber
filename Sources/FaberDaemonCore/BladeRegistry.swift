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
}

public enum BladeRegistryError: Error, LocalizedError {
    case notFound(String)
    case untrusted(String)
    case timeout(String)
    case processFailed(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id): "Blade '\(id)' not found."
        case .untrusted(let id): "Project blade '\(id)' is not pinned in ~/.faber/trusted-blades.json."
        case .timeout(let id): "Blade '\(id)' timed out."
        case .processFailed(let msg): "Blade execution failed: \(msg)"
        case .invalidResponse(let msg): "Invalid blade response: \(msg)"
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
/// Maintains one long-lived worker per trusted blade, pins executable SHA-256 digests
/// (evicting immediately on drift), reaps idle workers, and restarts crashed workers
/// with exponential backoff while guarding against SIGPIPE.
public final class BladeWorkerPool: @unchecked Sendable {
    public static let shared = BladeWorkerPool()

    private struct WorkerKey: Equatable {
        let bladeId: String
        let workRootPath: String
        let command: [String]
        let digest: String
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

        var process: Process?
        var inHandle: FileHandle?
        var outHandle: FileHandle?
        var errHandle: FileHandle?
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
            }
        }
    }

    public let idleTimeoutSeconds: TimeInterval
    public let baseBackoffSeconds: TimeInterval
    public let maxBackoffSeconds: TimeInterval

    private let poolLock = NSLock()
    private var entries: [String: WorkerEntry] = [:]
    private var backoffs: [String: BackoffState] = [:]
    private let reaperQueue = DispatchQueue(label: "com.faber.blade-worker-pool.reaper", qos: .utility)
    private var reaperTimer: DispatchSourceTimer?

    public init(
        idleTimeoutSeconds: TimeInterval = 120.0,
        baseBackoffSeconds: TimeInterval = 0.05,
        maxBackoffSeconds: TimeInterval = 2.0
    ) {
        self.idleTimeoutSeconds = max(0.05, idleTimeoutSeconds)
        self.baseBackoffSeconds = max(0.005, baseBackoffSeconds)
        self.maxBackoffSeconds = max(self.baseBackoffSeconds, maxBackoffSeconds)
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

    public func evict(bladeId: String) {
        poolLock.lock()
        let removed = entries.removeValue(forKey: bladeId)
        if let removed { removed.retired = true }
        let isEmpty = entries.isEmpty
        if isEmpty { stopReaperTimerLocked() }
        poolLock.unlock()

        if let removed {
            removed.callLock.lock()
            terminateWorkerLocked(removed, sendShutdown: true)
            removed.callLock.unlock()
        }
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
        method: String,
        params: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        let key = WorkerKey(
            bladeId: blade.manifest.id,
            workRootPath: workRoot.standardizedFileURL.path,
            command: command,
            digest: blade.executableDigest ?? ""
        )
        let timeoutSec = Double(blade.manifest.transport.timeoutMs ?? 10_000) / 1000.0
        let overallDeadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0.1, timeoutSec) * 1_000_000_000)

        for _ in 0..<2 {
            let entry = acquireEntry(for: key)
            entry.callLock.lock()
            defer { entry.callLock.unlock() }
            if entry.retired { continue }

            // Track whether we had a live warm worker before this RPC; only transparently
            // restart and retry once when a previously warm worker died/EOF'd.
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
                    wasRestart = try ensureStartedLocked(entry: entry, workRoot: workRoot, maxWaitSeconds: remaining)
                } catch {
                    recordFailure(for: key.bladeId)
                    throw BladeRegistryError.processFailed(error.localizedDescription)
                }

                do {
                    let result = try roundTripLocked(
                        entry: entry,
                        bladeId: blade.manifest.id,
                        method: method,
                        params: params,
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
                    case .invalidPayload(let msg):
                        recordFailure(for: key.bladeId, countRestart: true)
                        throw BladeRegistryError.invalidResponse(msg)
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

    private func ensureStartedLocked(entry: WorkerEntry, workRoot: URL, maxWaitSeconds: TimeInterval) throws -> Bool {
        if let proc = entry.process {
            if proc.isRunning {
                return false
            }
            // Worker died between RPCs — reap and record restart with backoff before spawning replacement.
            terminateWorkerLocked(entry, sendShutdown: false)
            recordFailure(for: entry.key.bladeId, countRestart: true)
            let wait = nextSpawnWaitSeconds(for: entry.key.bladeId)
            if wait > maxWaitSeconds {
                throw BladeRegistryError.processFailed("Worker restart backoff exceeded RPC timeout.")
            }
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            try spawnWorkerLocked(entry: entry, workRoot: workRoot)
            return true
        }
        let wait = nextSpawnWaitSeconds(for: entry.key.bladeId)
        if wait > maxWaitSeconds {
            throw BladeRegistryError.processFailed("Worker restart backoff exceeded RPC timeout.")
        }
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        try spawnWorkerLocked(entry: entry, workRoot: workRoot)
        return false
    }

    private func spawnWorkerLocked(entry: WorkerEntry, workRoot: URL) throws {
        let cmd = entry.key.command
        let proc = Process()
        let exe = cmd[0]
        if exe.hasPrefix("/") {
            proc.executableURL = URL(fileURLWithPath: exe)
            proc.arguments = Array(cmd.dropFirst())
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = cmd
        }
        proc.currentDirectoryURL = workRoot
        // Minimal sanitized environment (zero secrets leaked to third-party or plugin blades).
        proc.environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]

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
        entry.inHandle = inPipe.fileHandleForWriting
        entry.outHandle = outPipe.fileHandleForReading
        entry.errHandle = errPipe.fileHandleForReading
        entry.lastUsed = Date()
    }

    private func terminateWorkerLocked(_ entry: WorkerEntry, sendShutdown: Bool) {
        let proc = entry.process
        let inHandle = entry.inHandle
        let outHandle = entry.outHandle
        let errHandle = entry.errHandle

        entry.process = nil
        entry.inHandle = nil
        entry.outHandle = nil
        entry.errHandle = nil
        entry.readBuffer.removeAll(keepingCapacity: false)

        errHandle?.readabilityHandler = nil

        if sendShutdown, let proc, proc.isRunning, let inHandle {
            let shutdownMsg = Data("{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"shutdown\",\"params\":{}}\n".utf8)
            _ = try? writeAll(fd: inHandle.fileDescriptor, data: shutdownMsg)
        }
        try? inHandle?.close()
        try? outHandle?.close()
        try? errHandle?.close()

        guard let proc else { return }
        if proc.isRunning && sendShutdown {
            let waitDeadline = Date().addingTimeInterval(0.25)
            while proc.isRunning && Date() < waitDeadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        _ = SafeSubprocess.terminateAndReap(proc, gracePeriod: 0.25)
    }

    private func roundTripLocked(
        entry: WorkerEntry,
        bladeId: String,
        method: String,
        params: [String: JSONValue],
        deadlineNs: UInt64
    ) throws -> [String: JSONValue] {
        guard let inHandle = entry.inHandle, let outHandle = entry.outHandle else {
            throw TransportFailure.brokenPipe("Worker pipes are not open.")
        }

        let reqId = entry.nextRequestId
        entry.nextRequestId += 1
        let reqObj: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .integer(reqId),
            "method": .string(method),
            "params": .object(params),
        ])
        let payload = try JSONEncoder().encode(reqObj) + Data([0x0A])

        try writeAll(fd: inHandle.fileDescriptor, data: payload)
        let lineData = try readLine(entry: entry, fd: outHandle.fileDescriptor, deadlineNs: deadlineNs)

        guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: lineData),
              case .object(let envelope) = decoded else {
            throw TransportFailure.invalidPayload("Empty or non-JSON response from '\(bladeId)'.")
        }
        if case .object(let errObj) = envelope["error"] {
            let msg: String
            if case .string(let s) = errObj["message"] { msg = s } else { msg = "RPC error" }
            throw BladeRegistryError.processFailed(msg)
        }
        guard case .object(let result) = envelope["result"] else {
            throw TransportFailure.invalidPayload("Missing 'result' object from '\(bladeId)'.")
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
                if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                    continue
                }
                return line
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
/// (`faber-review.yaml`), and dispatches them over a persistent sanitized stdio JSON-RPC worker pool.
public struct BladeRegistry: Sendable {
    public let repoRoot: URL?
    public let trustStoreURL: URL
    public let pool: BladeWorkerPool

    public init(
        repoRoot: URL? = nil,
        trustStoreURL: URL? = nil,
        pool: BladeWorkerPool = .shared
    ) {
        self.repoRoot = repoRoot ?? Self.detectBuiltInRepoRoot()
        self.trustStoreURL = trustStoreURL ?? FaberEnvironment.current.trustedBladesURL
        self.pool = pool
    }

    public static func detectBuiltInRepoRoot() -> URL? {
        // 1. Explicit env override
        if let env = ProcessInfo.processInfo.environment["FABER_REPO_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("conformance/blades").path) {
                return url
            }
        }
        // 2. Installed share directory next to executable or ~/.local/share/faber
        let share = FaberEnvironment.userLocalShareDirectory(shareDirName: "faber")
        if FileManager.default.fileExists(atPath: share.appendingPathComponent("conformance/blades").path) {
            return share
        }
        // 3. App bundle Resources
        if let res = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: res.appendingPathComponent("conformance/blades").path) {
            return res
        }
        // 4. Current working directory (dev / swift test)
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if FileManager.default.fileExists(atPath: cwd.appendingPathComponent("conformance/blades").path) {
            return cwd
        }
        // 5. Walk up from #filePath (swift test fallback)
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 {
            if FileManager.default.fileExists(atPath: cursor.appendingPathComponent("conformance/blades").path) {
                return cursor
            }
            cursor.deleteLastPathComponent()
        }
        return nil
    }

    public func discover(projectRoot: URL? = nil) -> [RegisteredBlade] {
        var blades: [RegisteredBlade] = []
        let fm = FileManager.default
        let trustPins = loadTrustPins()

        // 1. Built-in blades under conformance/blades/<dir>/blade.json
        if let root = repoRoot {
            let dir = root.appendingPathComponent("conformance/blades", isDirectory: true)
            if let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let manifestURL = child.appendingPathComponent("blade.json")
                    if let blade = loadBlade(manifestURL: manifestURL, origin: "builtin", trustPins: trustPins, baseRoot: root) {
                        blades.append(blade)
                    }
                }
            }
        }

        // 2. User blades under FaberEnvironment.current.bladesDir
        let userDir = FaberEnvironment.current.bladesDir
        if let children = try? fm.contentsOfDirectory(at: userDir, includingPropertiesForKeys: nil) {
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let manifestURL = child.appendingPathComponent("blade.json")
                if let blade = loadBlade(manifestURL: manifestURL, origin: "user", trustPins: trustPins, baseRoot: child) {
                    blades.append(blade)
                }
            }
        }

        // 3. Project blades referenced from faber-review.yaml (require explicit SHA-256 trust pin!)
        if let proj = projectRoot {
            let sidecar = proj.appendingPathComponent("faber-review.yaml")
            if let text = try? String(contentsOf: sidecar, encoding: .utf8) {
                for relPath in Self.extractManifestPaths(from: text) {
                    let manifestURL = proj.appendingPathComponent(relPath).standardizedFileURL
                    guard manifestURL.path.hasPrefix(proj.standardizedFileURL.path) else { continue }
                    if let blade = loadBlade(manifestURL: manifestURL, origin: "project", trustPins: trustPins, baseRoot: proj) {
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
        trustPins: [String: String],
        baseRoot: URL
    ) -> RegisteredBlade? {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(BladeManifestV1.self, from: data) else {
            return nil
        }
        let dir = manifestURL.deletingLastPathComponent()
        let digest = Self.computeScriptDigest(manifest: manifest, dir: dir, baseRoot: baseRoot)
        let trusted: Bool
        if origin == "builtin" {
            trusted = true
        } else if let digest, let pinned = trustPins[manifest.id] {
            trusted = (pinned == digest)
        } else {
            trusted = false
        }
        return RegisteredBlade(manifest: manifest, directory: dir, executableDigest: digest, trusted: trusted, origin: origin)
    }

    private static func computeScriptDigest(manifest: BladeManifestV1, dir: URL, baseRoot: URL) -> String? {
        guard let cmd = manifest.transport.command, let script = cmd.last else { return nil }
        let candidate = script.hasPrefix("/") ? URL(fileURLWithPath: script) : baseRoot.appendingPathComponent(script)
        let fallback = dir.appendingPathComponent(URL(fileURLWithPath: script).lastPathComponent)
        let target = FileManager.default.fileExists(atPath: candidate.path) ? candidate : fallback
        guard let bytes = try? Data(contentsOf: target) else { return nil }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func loadTrustPins() -> [String: String] {
        guard let data = try? Data(contentsOf: trustStoreURL),
              let obj = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return obj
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

    /// Selects the highest-priority trusted blade matching `artifactURL`.
    public func match(artifactURL: URL, projectRoot: URL? = nil) -> (RegisteredBlade, String)? {
        let candidates = discover(projectRoot: projectRoot)
        var best: (RegisteredBlade, Int, String)?
        for blade in candidates where blade.trusted {
            guard let res = try? invoke(blade: blade, method: "match", params: ["path": .string(artifactURL.path)]),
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

    /// Invokes a JSON-RPC 2.0 method on a persistent pooled worker with SHA-256 trust pinning,
    /// sanitized environment, idle reaping, and automatic crash restart with backoff.
    public func invoke(
        blade: RegisteredBlade,
        method: String,
        params: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        guard blade.trusted else {
            pool.evict(bladeId: blade.manifest.id)
            throw BladeRegistryError.untrusted(blade.manifest.id)
        }
        guard let cmd = blade.manifest.transport.command, !cmd.isEmpty else {
            throw BladeRegistryError.invalidResponse("Blade '\(blade.manifest.id)' has no transport command.")
        }
        let workRoot = blade.origin == "builtin" ? (repoRoot ?? blade.directory) : blade.directory

        // Re-verify SHA-256 trust pin on non-builtin blades before reusing any warm worker.
        if blade.origin != "builtin" {
            let liveDigest = Self.computeScriptDigest(manifest: blade.manifest, dir: blade.directory, baseRoot: workRoot)
            let pinned = loadTrustPins()[blade.manifest.id]
            guard let liveDigest, let pinned, liveDigest == pinned, liveDigest == blade.executableDigest else {
                pool.evict(bladeId: blade.manifest.id)
                throw BladeRegistryError.untrusted(blade.manifest.id)
            }
        }

        return try pool.invoke(blade: blade, command: cmd, workRoot: workRoot, method: method, params: params)
    }
}
