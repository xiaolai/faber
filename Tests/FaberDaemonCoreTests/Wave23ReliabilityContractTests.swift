@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("Wave 2 & 3 Reliability Contract Tests (Gate #5)")
struct Wave23ReliabilityContractTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-w23-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeSyntheticJSONL(to url: URL, source: FaberLogSource, targetBytes: Int) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let now = Date()
        var chunk = Data()
        chunk.reserveCapacity(128 * 1024)
        var written = 0
        var idx = 0
        let pad = String(repeating: "p", count: 160)
        while written < targetBytes {
            let ts = FaberErrorLog.formatTimestamp(now.addingTimeInterval(-Double(idx % 300)))
            let line = "{\"component\":\"bench\",\"level\":\"error\",\"message\":\"synthetic-\(idx) \(pad)\",\"profile\":\"stable\",\"source\":\"\(source.rawValue)\",\"timestamp\":\"\(ts)\"}\n"
            let data = Data(line.utf8)
            chunk.append(data)
            written += data.count
            idx += 1
            if chunk.count >= 128 * 1024 {
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: chunk)
                try handle.close()
                chunk.removeAll(keepingCapacity: true)
            }
        }
        if !chunk.isEmpty {
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: chunk)
            try handle.close()
        }
    }

    @Test("daemon.health completes in <50ms against 5MB faberd.jsonl + 5MB faber-app.jsonl")
    func daemonHealthSub50msWith10MBLogs() throws {
        let root = try makeTempDir("health-bench")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let fiveMB = 5 * 1024 * 1024

        try writeSyntheticJSONL(
            to: paths.logsURL.appendingPathComponent(FaberErrorLog.daemonJSONLFileName),
            source: .daemon,
            targetBytes: fiveMB
        )
        try writeSyntheticJSONL(
            to: paths.logsURL.appendingPathComponent(FaberErrorLog.appJSONLFileName),
            source: .app,
            targetBytes: fiveMB
        )

        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        // Prime SQLite/metadata once? Measure cold-ish first call directly so we catch regressions.
        let start = ContinuousClock.now
        let health = try router.handle("daemon.health", nil)
        let elapsed = ContinuousClock.now - start
        let elapsedMs = Double(elapsed.components.seconds) * 1000.0
            + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        print("BENCH daemon.health with 10MB logs: \(String(format: "%.2f", elapsedMs)) ms")
        #expect(elapsedMs < 50.0, "Expected daemon.health < 50 ms, got \(elapsedMs) ms")

        guard case .object(let fields) = health else {
            Issue.record("Expected object from daemon.health")
            return
        }
        #expect(fields["version"] == .string(FaberVersion.current))
        #expect(fields["recentErrorCount1h"] != nil)
        #expect(fields["activeErrorCount"] == .integer(0))

        // Tail-read limit=10 against the 10MB fixture should also return quickly without loading all bytes.
        let readStart = ContinuousClock.now
        let tail = FaberErrorLog.read(source: .all, level: .warn, limit: 10, directory: paths.logsURL)
        let readElapsed = ContinuousClock.now - readStart
        let readMs = Double(readElapsed.components.seconds) * 1000.0
            + Double(readElapsed.components.attoseconds) / 1_000_000_000_000_000.0
        print("BENCH FaberErrorLog.read(limit: 10) with 10MB logs: \(String(format: "%.2f", readMs)) ms")
        #expect(tail.count == 10)
        #expect(readMs < 200.0)
    }

    @Test("faberd recoverReservations transitions dead PID in live-sessions.json to stopped (boot_gc) and prunes it")
    func deadLiveSessionBootGC() throws {
        let root = try makeTempDir("boot-gc")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        try FileManager.default.createDirectory(
            at: paths.liveSessionsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        // Obtain a guaranteed-dead PID by spawning and reaping /usr/bin/true.
        let exited = Process()
        exited.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try exited.run()
        exited.waitUntilExit()
        let deadPID = exited.processIdentifier

        let deadSession = LiveSession(
            sessionId: "sess-dead-boot-gc",
            platform: .macos,
            device: "faber-macos",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: FaberErrorLog.formatTimestamp(Date().addingTimeInterval(-3600)),
            metadata: ["targetId": "macosMain", "vmPID": String(deadPID)]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode([deadSession]).write(to: paths.liveSessionsURL, options: .atomic)

        let gov = ResourceGovernor(physicalRAM: 64 * ResourceGovernor.gib, capacity: { _ in 200 * ResourceGovernor.gib })
        let runtime = RuntimeSessions(paths: paths)
        let router = try DaemonRouter(paths: paths, runtime: runtime, governor: gov)
        try router.recoverReservations()

        // 1. Dead session must NOT be resurrected as active/unverified or charge RAM.
        #expect(try router.ledger.sessions(includeSuspended: true).isEmpty)
        #expect(gov.usage.activeHeavyVMs == 0)

        // 2. Dead session MUST be recorded as stopped with stopReason == "boot_gc".
        let summary = try #require(try router.ledger.sessionRecordSummary("sess-dead-boot-gc"))
        #expect(summary.status == "stopped")
        #expect(summary.stopReason == "boot_gc")

        // 3. live-sessions.json MUST be pruned.
        let remaining = try runtime.registrations()
        #expect(remaining.isEmpty)
    }

    @Test("ReviewWatcher and LinuxSourceWatcher remain dormant when idle and wake on demand")
    func watchersDormantWhenIdle() throws {
        let root = try makeTempDir("dormant-watchers")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let reviewWatcher = ReviewWatcher(engine: .init(ledger: router.ledger, artifacts: router.artifacts))
        let linuxWatcher = LinuxSourceWatcher(router: router)

        #expect(!reviewWatcher.isActive)
        #expect(!linuxWatcher.isActive)

        reviewWatcher.wake()
        linuxWatcher.wake()
        #expect(reviewWatcher.isActive)
        #expect(linuxWatcher.isActive)
    }

    @Test("FaberErrorLog enforces 2MBx2 defaults, 60s coalescing, fast RFC3339 parsing, and requestId")
    func errorLogCoalescingAndDefaults() throws {
        let root = try makeTempDir("log-coalesce")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(FaberErrorLog.defaultMaxFileBytes == 2 * 1024 * 1024)
        #expect(FaberErrorLog.defaultMaxBackups == 2)

        // Fast POSIX RFC3339 parsing checks (Z, fractional seconds, positive/negative offset).
        let base = try #require(FaberErrorLog.parseTimestamp("2026-12-24T08:00:00Z"))
        let frac = try #require(FaberErrorLog.parseTimestamp("2026-12-24T08:00:00.250Z"))
        let offset = try #require(FaberErrorLog.parseTimestamp("2026-12-24T16:00:00+08:00"))
        #expect(abs(frac.timeIntervalSince(base) - 0.25) < 0.001)
        #expect(abs(offset.timeIntervalSince(base)) < 0.001)
        #expect(FaberErrorLog.parseTimestamp("not-a-timestamp") == nil)

        // 60s coalescing per (source, component, errorCode).
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<5 {
            FaberErrorLog.append(
                FaberLogEntry(
                    timestamp: FaberErrorLog.formatTimestamp(t0.addingTimeInterval(Double(i * 5))),
                    level: .error,
                    source: .daemon,
                    component: "daemon.rpc",
                    rpcMethod: "session.start",
                    errorCode: "-32003",
                    requestId: "req-\(i)",
                    message: "VM offline"
                ),
                directory: root,
                coalesceWindowSeconds: 60
            )
        }
        // Entry past 60s window writes a fresh disk line.
        FaberErrorLog.append(
            FaberLogEntry(
                timestamp: FaberErrorLog.formatTimestamp(t0.addingTimeInterval(65)),
                level: .error,
                source: .daemon,
                component: "daemon.rpc",
                rpcMethod: "session.start",
                errorCode: "-32003",
                requestId: "req-after",
                message: "VM offline"
            ),
            directory: root,
            coalesceWindowSeconds: 60
        )

        let entries = FaberErrorLog.read(source: .daemon, level: .error, directory: root)
        #expect(entries.count == 2)
        #expect(entries[0].requestId == "req-0")
        #expect(entries[1].requestId == "req-after")

        // Ring buffer tracks deduped count cleanly.
        let summary = FaberErrorLog.rollingSummary(directory: root, now: t0.addingTimeInterval(70))
        #expect(summary.errorCount == 1)
        #expect(summary.recent.first?.count == 6)
    }

    @Test("DaemonServer attaches requestId/correlationId to RPC error envelopes and logs once")
    func rpcErrorEnvelopeIncludesCorrelationIdAndLogsOnce() throws {
        // Use a short /tmp path so Unix sockaddr_un.sun_path stays well under 104 bytes on macOS.
        let root = URL(fileURLWithPath: "/tmp/fw23-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL,
                                  mediaHub: router.media, handler: router.handle)
        try server.start()
        defer { server.stop() }

        let client = FaberDaemonClient(paths: paths, timeout: 5)
        do {
            _ = try client.call("nonexistent.method", autoLaunch: false)
            Issue.record("Expected JSONRPCError for nonexistent.method")
        } catch let error as JSONRPCError {
            guard case .object(let dataObj) = error.data,
                  case .string(let reqId) = dataObj["requestId"], !reqId.isEmpty,
                  case .string(let corrId) = dataObj["correlationId"], corrId == reqId else {
                Issue.record("Expected requestId and correlationId on RPC error data, got: \(String(describing: error.data))")
                return
            }
            let daemonEntries = FaberErrorLog.read(source: .daemon, level: .error, directory: paths.logsURL)
            let appEntries = FaberErrorLog.read(source: .app, level: .error, directory: paths.logsURL)
            #expect(daemonEntries.count == 1)
            #expect(daemonEntries[0].requestId == reqId)
            #expect(appEntries.isEmpty)
        }
    }
}
