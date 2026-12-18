import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("CLI faber logs command")
struct LogsCommandTests {
    @Test("CLIParser parses faber logs defaults and explicit flags")
    func parseLogsFlags() throws {
        let defaultCmd = try CLIParser.parse(["logs"])
        guard case .logs(let defaultOpts) = defaultCmd else {
            Issue.record("Expected .logs command")
            return
        }
        #expect(defaultOpts == LogsOptions(source: .all, level: .warn, since: nil, limit: 100, json: false))

        let fullCmd = try CLIParser.parse([
            "logs", "--source", "app", "--level", "error", "--since", "15m", "--limit", "25", "--json"
        ])
        guard case .logs(let fullOpts) = fullCmd else {
            Issue.record("Expected .logs command")
            return
        }
        #expect(fullOpts == LogsOptions(source: .app, level: .error, since: "15m", limit: 25, json: true))
    }

    @Test("faber logs --json reads structured entries and stderr tail directly from disk without faberd")
    func logsJSONWorksWithoutDaemon() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-logs-\(UUID().uuidString)", isDirectory: true)
        let logsDir = root.appendingPathComponent("logs", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let now = Date(timeIntervalSince1970: 1_797_636_000)
        FaberErrorLog.append(
            FaberLogEntry(
                timestamp: FaberErrorLog.formatTimestamp(now.addingTimeInterval(-120)),
                level: .info,
                source: .daemon,
                component: "daemon.lifecycle",
                message: "faberd started",
                profile: "stable"
            ),
            directory: logsDir
        )
        FaberErrorLog.append(
            FaberLogEntry(
                timestamp: FaberErrorLog.formatTimestamp(now.addingTimeInterval(-60)),
                level: .warn,
                source: .app,
                component: "media.socket",
                sessionId: "sess-9",
                message: "Media socket disconnected",
                profile: "stable"
            ),
            directory: logsDir
        )
        FaberErrorLog.append(
            FaberLogEntry(
                timestamp: FaberErrorLog.formatTimestamp(now.addingTimeInterval(-30)),
                level: .error,
                source: .daemon,
                component: "daemon.rpc",
                platform: "ios",
                rpcMethod: "session.start",
                errorCode: "-32003",
                message: "Simulator offline",
                remediation: "Run faber target provision ios",
                profile: "stable"
            ),
            directory: logsDir
        )
        try "fatal: bind failed\n".write(
            to: FaberErrorLog.daemonStderrURL(directory: logsDir),
            atomically: true,
            encoding: .utf8
        )

        let jsonOut = try LogsCommand.run(
            LogsOptions(source: .all, level: .warn, since: "15m", limit: 50, json: true),
            directory: logsDir,
            now: now
        )
        #expect(jsonOut.exitCode == 0)
        let report = try JSONDecoder().decode(FaberLogsReport.self, from: Data(jsonOut.stdout.utf8))
        #expect(report.logsDir == logsDir.standardizedFileURL.path)
        #expect(report.count == 2)
        #expect(report.entries.map(\.message) == ["Media socket disconnected", "Simulator offline"])
        #expect(report.stderrTail == ["fatal: bind failed"])

        // Human-readable output includes warn+error and omits info by default.
        let plainOut = try LogsCommand.run(
            LogsOptions(source: .all, level: .warn, since: nil, limit: 50, json: false),
            directory: logsDir,
            now: now
        )
        #expect(plainOut.exitCode == 0)
        #expect(plainOut.stdout.contains("Simulator offline"))
        #expect(plainOut.stdout.contains("Media socket disconnected"))
        #expect(!plainOut.stdout.contains("faberd started"))
        #expect(plainOut.stdout.contains("faberd.err.log"))
    }
}
