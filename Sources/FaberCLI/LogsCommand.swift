import FaberProtocol
import Foundation

struct LogsOptions: Equatable, Sendable {
    let source: FaberLogQuerySource
    let level: FaberLogLevel
    let since: String?
    let limit: Int
    let json: Bool

    init(
        source: FaberLogQuerySource = .all,
        level: FaberLogLevel = .warn,
        since: String? = nil,
        limit: Int = 100,
        json: Bool = false
    ) {
        self.source = source
        self.level = level
        self.since = since
        self.limit = limit
        self.json = json
    }
}

enum LogsCommand {
    static func parse(_ args: [String]) throws -> CLICommand {
        var source: FaberLogQuerySource = .all
        var level: FaberLogLevel = .warn
        var since: String?
        var limit = 100
        var json = false

        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "-h", "--help":
                return .help(subcommand: "logs")
            case "--json":
                json = true
                index += 1
            case "--source":
                index += 1
                guard index < args.count else {
                    throw CLIError.usage("Missing value for --source (expected: all, daemon, app, stderr).")
                }
                let raw = args[index].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let parsed = FaberLogQuerySource(rawValue: raw) else {
                    throw CLIError.usage("Invalid --source '\(args[index])'. Expected: all, daemon, app, stderr.")
                }
                source = parsed
                index += 1
            case "--level":
                index += 1
                guard index < args.count else {
                    throw CLIError.usage("Missing value for --level (expected: error, warn, info).")
                }
                let raw = args[index].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let parsed = FaberLogLevel(rawValue: raw) else {
                    throw CLIError.usage("Invalid --level '\(args[index])'. Expected: error, warn, info.")
                }
                level = parsed
                index += 1
            case "--since":
                index += 1
                guard index < args.count else {
                    throw CLIError.usage("Missing value for --since (e.g. 15m, 1h, 24h).")
                }
                let raw = args[index].trimmingCharacters(in: .whitespacesAndNewlines)
                guard FaberErrorLog.resolveSince(raw) != nil else {
                    throw CLIError.usage("Invalid --since '\(args[index])'. Expected duration like 15m, 1h, 24h or ISO-8601 timestamp.")
                }
                since = raw
                index += 1
            case "--limit":
                index += 1
                guard index < args.count else {
                    throw CLIError.usage("Missing value for --limit.")
                }
                guard let parsed = Int(args[index]), (1...10_000).contains(parsed) else {
                    throw CLIError.usage("Invalid --limit '\(args[index])'. Expected an integer in 1...10000.")
                }
                limit = parsed
                index += 1
            default:
                throw CLIError.usage("Unknown argument '\(arg)' for 'logs'. Run '\(CLIConstants.toolName) logs --help' for usage.")
            }
        }

        return .logs(LogsOptions(source: source, level: level, since: since, limit: limit, json: json))
    }

    static func run(_ options: LogsOptions, directory: URL? = nil, now: Date = Date()) throws -> CLIOutput {
        let sinceDate: Date?
        if let rawSince = options.since {
            guard let resolved = FaberErrorLog.resolveSince(rawSince, now: now) else {
                throw CLIError.usage("Invalid --since '\(rawSince)'. Expected duration like 15m, 1h, 24h or ISO-8601 timestamp.")
            }
            sinceDate = resolved
        } else {
            sinceDate = nil
        }

        let report = FaberErrorLog.report(
            source: options.source,
            level: options.level,
            since: sinceDate,
            limit: options.limit,
            directory: directory
        )

        if options.json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(report)
            return CLIOutput(stdout: String(decoding: data, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = []
        for entry in report.entries {
            lines.append(formatEntry(entry))
        }
        if let stderrTail = report.stderrTail, !stderrTail.isEmpty {
            if !lines.isEmpty { lines.append("") }
            lines.append("--- \(FaberErrorLog.daemonStderrFileName) ---")
            lines.append(contentsOf: stderrTail)
        }
        if lines.isEmpty {
            lines.append("No log entries matching filters in \(report.logsDir) (profile=\(report.profile)).")
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    static func formatEntry(_ entry: FaberLogEntry) -> String {
        var meta: [String] = []
        if let platform = entry.platform, !platform.isEmpty { meta.append("platform=\(platform)") }
        if let sessionId = entry.sessionId, !sessionId.isEmpty { meta.append("session=\(sessionId)") }
        if let rpcMethod = entry.rpcMethod, !rpcMethod.isEmpty { meta.append("rpc=\(rpcMethod)") }
        if let errorCode = entry.errorCode, !errorCode.isEmpty { meta.append("code=\(errorCode)") }
        let metaText = meta.isEmpty ? "" : " (\(meta.joined(separator: ", ")))"
        let remediationText = entry.remediation.map { " | remediation: \($0)" } ?? ""
        return "[\(entry.timestamp)] [\(entry.level.rawValue.uppercased())] [\(entry.source.rawValue)/\(entry.component)]\(metaText) \(entry.message)\(remediationText)"
    }

    static func helpText() -> String {
        """
        Usage: \(CLIConstants.toolName) logs [options]

        Inspects structured error and lifecycle logs directly from disk (<dataDir>/logs/).
        Works even when faberd is stopped or crashed.

        Options:
          --source <src>            Log source: all, daemon, app, stderr (default: all)
          --level <lvl>             Minimum severity: error, warn, info (default: warn)
          --since <dur|iso8601>     Relative window (e.g. 15m, 1h, 24h) or ISO-8601 timestamp
          --limit <n>               Maximum entries to return, 1..10000 (default: 100)
          --json                    Emit machine-readable JSON report
          -h, --help                Show this help text
        """
    }
}
