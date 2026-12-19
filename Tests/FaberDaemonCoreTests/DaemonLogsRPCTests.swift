#if !FABER_APP_STORE
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Daemon logs RPC & LaunchAgent log paths")
struct DaemonLogsRPCTests {
    @Test("daemon.logs RPC returns daemon lifecycle and JSON-RPC error entries")
    func daemonLogsRPC() throws {
        let root = URL(fileURLWithPath: "/tmp/fb-logs-\(String(UUID().uuidString.prefix(8)).lowercased())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let service = try FaberDaemonService(paths: paths)
        try service.start()
        defer { service.stop() }

        let client = FaberDaemonClient(paths: paths, timeout: 5)

        // Trigger a JSON-RPC error so it is recorded into faberd.jsonl.
        do {
            _ = try client.call("unknown.method.test", params: .object(["platform": .string("macos")]))
            Issue.record("Expected unknown method to throw")
        } catch {
            // Expected JSON-RPC error
        }

        // Default daemon.logs returns warn + error entries.
        let errorReport = try client.call("daemon.logs", params: .object([
            "source": .string("daemon"),
            "level": .string("error"),
            "limit": .integer(20),
        ])).decode(FaberLogsReport.self)

        #expect(errorReport.logsDir == paths.logsURL.standardizedFileURL.path)
        #expect(errorReport.count == errorReport.entries.count)
        let rpcEntry = try #require(errorReport.entries.first { $0.rpcMethod == "unknown.method.test" })
        #expect(rpcEntry.level == .error)
        #expect(rpcEntry.source == .daemon)
        #expect(rpcEntry.errorCode == "-32601")
        #expect(rpcEntry.platform == "macos")

        // Including info also surfaces daemon startup lifecycle event.
        let infoReport = try client.call("daemon.logs", params: .object([
            "source": .string("daemon"),
            "level": .string("info"),
            "limit": .integer(50),
        ])).decode(FaberLogsReport.self)
        #expect(infoReport.entries.contains { $0.component == "daemon.lifecycle" && $0.message.contains("started") })
    }

    @Test("Oversized log requests produce an actionable RPC error instead of a dropped connection")
    func boundedResponse() throws {
        let message = String(repeating: "A", count: 4096)
        let entry = FaberLogEntry(level: .error, source: .daemon, component: "test", message: message)
        let report = FaberLogsReport(profile: "dev", logsDir: "logs", entries: Array(repeating: entry, count: 4096))
        do {
            _ = try DaemonRouter.logsPayload(report)
            Issue.record("Oversized response accepted")
        } catch let error as JSONRPCError {
            #expect(error.code == -32602)
            #expect(error.message.contains("Reduce limit"))
        }
    }

    @Test("DaemonLaunchAgent plist wires StandardOutPath and StandardErrorPath into profile logs dir")
    func launchAgentLogPaths() throws {
        let stableLogs = URL(fileURLWithPath: "/tmp/test-stable/logs", isDirectory: true)
        let stablePlist = FaberRuntimeProfile.$currentOverride.withValue(.stable) {
            DaemonLaunchAgent.job(executable: "/usr/local/bin/faberd", logsDirectory: stableLogs)
        }
        #expect(stablePlist["StandardOutPath"] as? String == "/tmp/test-stable/logs/faberd.out.log")
        #expect(stablePlist["StandardErrorPath"] as? String == "/tmp/test-stable/logs/faberd.err.log")
        #expect(stablePlist["Label"] as? String == "review.faber.daemon")

        let devLogs = URL(fileURLWithPath: "/tmp/test-dev/logs", isDirectory: true)
        let devPlist = FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            DaemonLaunchAgent.job(executable: "/usr/local/bin/faberd-dev", logsDirectory: devLogs)
        }
        #expect(devPlist["StandardOutPath"] as? String == "/tmp/test-dev/logs/faberd.out.log")
        #expect(devPlist["StandardErrorPath"] as? String == "/tmp/test-dev/logs/faberd.err.log")
        #expect(devPlist["Label"] as? String == "review.faber.dev.daemon")
    }
}
#endif
