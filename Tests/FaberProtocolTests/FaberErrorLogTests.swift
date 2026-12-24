import FaberProtocol
import Foundation
import Testing

@Suite("FaberErrorLog — Rolling JSONL Logger & Profile Isolation")
struct FaberErrorLogTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-log-test-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Auto-creates logs directory with 0700 permissions and appends structured JSONL entries")
    func appendAndPermissions() throws {
        let base = try makeTempDir("append")
        defer { try? FileManager.default.removeItem(at: base) }
        let logsDir = base.appendingPathComponent("logs", isDirectory: true)

        let entry = FaberLogEntry(
            timestamp: "2026-12-18T23:20:00.100Z",
            level: .error,
            source: .daemon,
            component: "daemon.rpc",
            platform: "macos",
            sessionId: "sess-1",
            rpcMethod: "session.start",
            errorCode: "-32003",
            message: "VM offline",
            remediation: "Run faber target provision macos",
            profile: "dev"
        )
        FaberErrorLog.append(entry, directory: logsDir)

        let attrs = try FileManager.default.attributesOfItem(atPath: logsDir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)

        let readBack = FaberErrorLog.read(source: .daemon, level: .info, directory: logsDir)
        #expect(readBack == [entry])
    }

    @Test("Structured fields are scrubbed on disk and on reads from legacy backups")
    func scrubsStructuredLogs() throws {
        let dir = try makeTempDir("scrub")
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = "testMarkerForRedaction"
        let value = "Bearer " + marker
        let entry = FaberLogEntry(
            level: .error, source: .daemon, component: value, platform: value,
            sessionId: value, rpcMethod: value, errorCode: value,
            message: value + String(repeating: "界", count: 2000),
            remediation: value, profile: value
        )
        let url = FaberErrorLog.fileURL(for: .daemon, directory: dir)
        FaberErrorLog.append(entry, directory: dir)
        let stored = try Data(contentsOf: url)
        #expect(!String(decoding: stored, as: UTF8.self).contains(marker))
        let safe = try JSONDecoder().decode(FaberLogEntry.self, from: stored)
        #expect(safe.rpcMethod == "Bearer [REDACTED]")
        #expect(safe.message.hasPrefix("Bearer [REDACTED]界"))
        #expect(safe.message.utf8.count <= 4096)
        #expect(!safe.message.contains("�"))

        try JSONEncoder().encode(entry).write(to: url.appendingPathExtension("1"))
        let report = FaberErrorLog.report(directory: dir)
        #expect(report.entries == [safe, safe])
    }

    @Test("A bounded stderr tail discards partial lines and scrubs before clipping")
    func scrubsStderrTail() throws {
        let dir = try makeTempDir("stderr")
        defer { try? FileManager.default.removeItem(at: dir) }
        let value = "Bearer " + "syntheticMarker"
        let input = "older\nBearer " + String(repeating: "x", count: 300_000)
            + "\nrecent \(value)\n" + String(repeating: "a", count: 4080) + " \(value)\n"
        try input.write(to: FaberErrorLog.daemonStderrURL(directory: dir), atomically: true, encoding: .utf8)
        let tail = try #require(FaberErrorLog.report(source: .stderr, directory: dir).stderrTail)
        try #require(tail.count == 2)
        #expect(tail[0] == "recent Bearer [REDACTED]")
        #expect(tail[1].utf8.count == 4096)
        #expect(!tail[1].contains("synthe"))
        #expect(FaberErrorLog.readStderrTail(limit: 1, directory: dir) == [tail[1]])
    }

    @Test("Rotates files keeping up to 3 backups (.1, .2, .3) and reads newest entries across rotated files")
    func rotationAndCrossFileRead() throws {
        let base = try makeTempDir("rotate")
        defer { try? FileManager.default.removeItem(at: base) }
        let logsDir = base.appendingPathComponent("logs", isDirectory: true)

        let startDate = Date(timeIntervalSince1970: 1_797_636_000)
        for idx in 1...18 {
            let ts = FaberErrorLog.formatTimestamp(startDate.addingTimeInterval(Double(idx)))
            let entry = FaberLogEntry(
                timestamp: ts,
                level: .error,
                source: .daemon,
                component: "test.rotate",
                message: "entry-\(idx) " + String(repeating: "x", count: 80),
                profile: "stable"
            )
            // Small threshold forces rotation every ~2 entries so .1, .2, .3 are all populated.
            FaberErrorLog.append(entry, directory: logsDir, maxFileBytes: 420, maxBackups: 3)
        }

        let baseFile = logsDir.appendingPathComponent(FaberErrorLog.daemonJSONLFileName)
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: baseFile.path))
        #expect(fm.fileExists(atPath: baseFile.path + ".1"))
        #expect(fm.fileExists(atPath: baseFile.path + ".2"))
        #expect(fm.fileExists(atPath: baseFile.path + ".3"))
        #expect(!fm.fileExists(atPath: baseFile.path + ".4"))

        let allRetained = FaberErrorLog.read(source: .daemon, level: .info, limit: 100, directory: logsDir, maxBackups: 3)
        #expect(allRetained.count >= 4)
        #expect(allRetained.last?.message.hasPrefix("entry-18 ") == true)

        // Requesting a subset returns the newest N entries in chronological order.
        let latestThree = FaberErrorLog.read(source: .daemon, level: .info, limit: 3, directory: logsDir, maxBackups: 3)
        #expect(latestThree.count == 3)
        #expect(latestThree[0].message.hasPrefix("entry-16 ") == true)
        #expect(latestThree[1].message.hasPrefix("entry-17 ") == true)
        #expect(latestThree[2].message.hasPrefix("entry-18 ") == true)
    }

    @Test("Filters by source, minimum severity level, since timestamp, and limit")
    func filteringBySourceLevelSinceLimit() throws {
        let base = try makeTempDir("filter")
        defer { try? FileManager.default.removeItem(at: base) }
        let logsDir = base.appendingPathComponent("logs", isDirectory: true)

        let t0 = Date(timeIntervalSince1970: 1_797_636_000)
        let entries: [FaberLogEntry] = [
            FaberLogEntry(timestamp: FaberErrorLog.formatTimestamp(t0), level: .info, source: .daemon, component: "c", message: "d-info", profile: "stable"),
            FaberLogEntry(timestamp: FaberErrorLog.formatTimestamp(t0.addingTimeInterval(10)), level: .warn, source: .daemon, component: "c", message: "d-warn", profile: "stable"),
            FaberLogEntry(timestamp: FaberErrorLog.formatTimestamp(t0.addingTimeInterval(20)), level: .error, source: .app, component: "c", message: "a-err", profile: "stable"),
            FaberLogEntry(timestamp: FaberErrorLog.formatTimestamp(t0.addingTimeInterval(30)), level: .warn, source: .app, component: "c", message: "a-warn", profile: "stable"),
            FaberLogEntry(timestamp: FaberErrorLog.formatTimestamp(t0.addingTimeInterval(40)), level: .error, source: .daemon, component: "c", message: "d-err", profile: "stable"),
        ]
        for entry in entries {
            FaberErrorLog.append(entry, directory: logsDir)
        }

        // Default warn+ across all sources omits info.
        let warnAll = FaberErrorLog.read(source: .all, level: .warn, directory: logsDir)
        #expect(warnAll.map(\.message) == ["d-warn", "a-err", "a-warn", "d-err"])

        // Error only across all sources.
        let errorAll = FaberErrorLog.read(source: .all, level: .error, directory: logsDir)
        #expect(errorAll.map(\.message) == ["a-err", "d-err"])

        // App source only.
        let appOnly = FaberErrorLog.read(source: .app, level: .info, directory: logsDir)
        #expect(appOnly.map(\.message) == ["a-err", "a-warn"])

        // Since filter + limit.
        let sinceFiltered = FaberErrorLog.read(
            source: .all,
            level: .warn,
            since: t0.addingTimeInterval(20),
            limit: 2,
            directory: logsDir
        )
        #expect(sinceFiltered.map(\.message) == ["a-warn", "d-err"])

        // Stderr tail reading.
        let stderrURL = FaberErrorLog.daemonStderrURL(directory: logsDir)
        try "line-1\nline-2\nline-3\n".write(to: stderrURL, atomically: true, encoding: .utf8)
        #expect(FaberErrorLog.readStderrTail(limit: 2, directory: logsDir) == ["line-2", "line-3"])
        #expect(FaberErrorLog.read(source: .stderr, level: .info, directory: logsDir).isEmpty)
    }

    @Test("Profile isolation separates ~/.faber/logs from ~/.faber-dev/logs")
    func profileIsolation() {
        let home = URL(fileURLWithPath: "/tmp/faber-home-example", isDirectory: true)
        let stableDir = FaberErrorLog.logsDirectory(for: .stable, environment: [:], homeDirectory: home)
        let devDir = FaberErrorLog.logsDirectory(for: .dev, environment: [:], homeDirectory: home)

        #expect(stableDir.path == "/tmp/faber-home-example/.faber/logs")
        #expect(devDir.path == "/tmp/faber-home-example/.faber-dev/logs")
        #expect(stableDir != devDir)

        let customEnv = ["FABER_HOME": "/tmp/custom-faber-root"]
        let envDir = FaberErrorLog.logsDirectory(for: .stable, environment: customEnv, homeDirectory: home)
        #expect(envDir.path == "/tmp/custom-faber-root/logs")

        #expect(FaberErrorLog.parseDuration("15m") == 900)
        #expect(FaberErrorLog.parseDuration("1h") == 3600)
        #expect(FaberErrorLog.parseDuration("24h") == 86_400)
        #expect(FaberErrorLog.parseDuration("1e308d") == nil)
        #expect(FaberErrorLog.parseDuration("bad") == nil)
    }
}
