import Foundation

public enum FaberLogLevel: String, Codable, Equatable, Hashable, Sendable, CaseIterable, Comparable {
    case info
    case warn
    case error

    private var rank: Int {
        switch self {
        case .info: 0
        case .warn: 1
        case .error: 2
        }
    }

    public static func < (lhs: FaberLogLevel, rhs: FaberLogLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum FaberLogSource: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case daemon
    case app

    public var fileName: String {
        switch self {
        case .daemon: FaberErrorLog.daemonJSONLFileName
        case .app: FaberErrorLog.appJSONLFileName
        }
    }
}

public enum FaberLogQuerySource: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case all
    case daemon
    case app
    case stderr
}

public struct FaberLogEntry: Codable, Equatable, Hashable, Sendable {
    public let timestamp: String
    public let level: FaberLogLevel
    public let source: FaberLogSource
    public let component: String
    public let platform: String?
    public let sessionId: String?
    public let rpcMethod: String?
    public let errorCode: String?
    public let message: String
    public let remediation: String?
    public let profile: String

    public init(
        timestamp: String = FaberErrorLog.formatTimestamp(Date()),
        level: FaberLogLevel,
        source: FaberLogSource,
        component: String,
        platform: String? = nil,
        sessionId: String? = nil,
        rpcMethod: String? = nil,
        errorCode: String? = nil,
        message: String,
        remediation: String? = nil,
        profile: String = FaberRuntimeProfile.current.kind.rawValue
    ) {
        self.timestamp = timestamp
        self.level = level
        self.source = source
        self.component = component
        self.platform = platform
        self.sessionId = sessionId
        self.rpcMethod = rpcMethod
        self.errorCode = errorCode
        self.message = message
        self.remediation = remediation
        self.profile = profile
    }

    /// Apply the same policy before writing and when returning older, unsanitized files.
    fileprivate var sanitized: Self {
        let redactor = FaberLogRedactor()
        func field(_ text: String) -> String { redactor.logField(text) }
        return Self(
            timestamp: field(timestamp),
            level: level,
            source: source,
            component: field(component),
            platform: platform.map(field),
            sessionId: sessionId.map(field),
            rpcMethod: rpcMethod.map(field),
            errorCode: errorCode.map(field),
            message: field(message),
            remediation: remediation.map(field),
            profile: field(profile)
        )
    }
}

public struct FaberLogsReport: Codable, Equatable, Sendable {
    public let profile: String
    public let logsDir: String
    public let count: Int
    public let entries: [FaberLogEntry]
    public let stderrTail: [String]?

    public init(
        profile: String,
        logsDir: String,
        entries: [FaberLogEntry],
        stderrTail: [String]? = nil
    ) {
        self.profile = profile
        self.logsDir = logsDir
        self.count = entries.count
        self.entries = entries
        self.stderrTail = stderrTail
    }
}

/// Thread-safe, profile-isolated rolling JSONL logger shared by `faberd`, `FaberApp`, and `faber logs`.
public enum FaberErrorLog {
    public static let daemonJSONLFileName = "faberd.jsonl"
    public static let appJSONLFileName = "faber-app.jsonl"
    public static let daemonStdoutFileName = "faberd.out.log"
    public static let daemonStderrFileName = "faberd.err.log"

    public static let defaultMaxFileBytes: Int = 5 * 1024 * 1024
    public static let defaultMaxBackups: Int = 3

    /// Task-local directory override for isolated unit tests.
    @TaskLocal public static var directoryOverride: URL?

    private static let locksGuard = NSLock()
    private nonisolated(unsafe) static var fileLocks: [String: NSLock] = [:]

    private static func lockForFile(_ path: String) -> NSLock {
        locksGuard.withLock {
            if let existing = fileLocks[path] {
                return existing
            }
            let created = NSLock()
            fileLocks[path] = created
            return created
        }
    }

    public static var defaultLogsDirectory: URL {
        directoryOverride ?? logsDirectory(for: .current)
    }

    public static func logsDirectory(
        for profile: FaberRuntimeProfile = .current,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        profile
            .dataDir(environment: environment, homeDirectory: homeDirectory)
            .appendingPathComponent("logs", isDirectory: true)
            .standardizedFileURL
    }

    public static func fileURL(for source: FaberLogSource, directory: URL? = nil) -> URL {
        (directory ?? defaultLogsDirectory).appendingPathComponent(source.fileName)
    }

    public static func daemonStdoutURL(directory: URL? = nil) -> URL {
        (directory ?? defaultLogsDirectory).appendingPathComponent(daemonStdoutFileName)
    }

    public static func daemonStderrURL(directory: URL? = nil) -> URL {
        (directory ?? defaultLogsDirectory).appendingPathComponent(daemonStderrFileName)
    }

    @discardableResult
    public static func ensureLogsDirectory(at directory: URL? = nil) throws -> URL {
        let dir = (directory ?? defaultLogsDirectory).standardizedFileURL
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    public static func formatTimestamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func parseTimestamp(_ raw: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: raw) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }

    /// Parses compact relative durations such as `30s`, `15m`, `1h`, `24h`, `7d`.
    public static func parseDuration(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count >= 2, let unit = trimmed.last else { return nil }
        let numberPart = String(trimmed.dropLast())
        guard let value = Double(numberPart), value > 0, value.isFinite else { return nil }
        switch unit {
        case "s": return value
        case "m": return value * 60
        case "h": return value * 3600
        case "d": return value * 86_400
        default: return nil
        }
    }

    /// Resolves a `--since` argument (either a compact duration like `15m`/`1h`/`24h` or an ISO-8601 timestamp).
    public static func resolveSince(_ raw: String, now: Date = Date()) -> Date? {
        if let seconds = parseDuration(raw) {
            return now.addingTimeInterval(-seconds)
        }
        return parseTimestamp(raw)
    }

    /// Appends a structured entry to the appropriate JSONL file (`faberd.jsonl` or `faber-app.jsonl`).
    /// Safe to call from any thread; rotates automatically at `maxFileBytes` keeping up to `maxBackups` backups.
    public static func append(
        _ entry: FaberLogEntry,
        directory: URL? = nil,
        maxFileBytes: Int = defaultMaxFileBytes,
        maxBackups: Int = defaultMaxBackups
    ) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var lineData = try? encoder.encode(entry.sanitized) else { return }
        lineData.append(0x0A) // '\n'

        let targetDir = (directory ?? defaultLogsDirectory).standardizedFileURL
        let fileURL = targetDir.appendingPathComponent(entry.source.fileName)

        let fileLock = lockForFile(fileURL.path)
        fileLock.withLock {
            let fm = FileManager.default
            do {
                if !fm.fileExists(atPath: targetDir.path) {
                    try fm.createDirectory(
                        at: targetDir,
                        withIntermediateDirectories: true,
                        attributes: [.posixPermissions: 0o700]
                    )
                }

                if maxFileBytes > 0, fm.fileExists(atPath: fileURL.path) {
                    let currentSize = (try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
                    if currentSize > 0 && currentSize + lineData.count > maxFileBytes {
                        rotateLocked(fileURL: fileURL, maxBackups: maxBackups, fileManager: fm)
                    }
                }

                if !fm.fileExists(atPath: fileURL.path) {
                    fm.createFile(
                        atPath: fileURL.path,
                        contents: lineData,
                        attributes: [.posixPermissions: 0o600]
                    )
                } else {
                    let handle = try FileHandle(forWritingTo: fileURL)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: lineData)
                }
            } catch {
                // Logging must never crash or disrupt the caller.
            }
        }
    }

    /// Convenience helper for recording a structured log entry.
    public static func log(
        level: FaberLogLevel,
        source: FaberLogSource,
        component: String,
        platform: String? = nil,
        sessionId: String? = nil,
        rpcMethod: String? = nil,
        errorCode: String? = nil,
        message: String,
        remediation: String? = nil,
        profile: FaberRuntimeProfile = .current,
        directory: URL? = nil,
        maxFileBytes: Int = defaultMaxFileBytes,
        maxBackups: Int = defaultMaxBackups
    ) {
        let entry = FaberLogEntry(
            level: level,
            source: source,
            component: component,
            platform: platform,
            sessionId: sessionId,
            rpcMethod: rpcMethod,
            errorCode: errorCode,
            message: message,
            remediation: remediation,
            profile: profile.kind.rawValue
        )
        append(entry, directory: directory, maxFileBytes: maxFileBytes, maxBackups: maxBackups)
    }

    /// Reads structured log entries across rotated backups (`.3`, `.2`, `.1`, current),
    /// returning the newest `limit` matching entries in chronological order (oldest -> newest).
    public static func read(
        source: FaberLogQuerySource = .all,
        level: FaberLogLevel? = nil,
        since: Date? = nil,
        limit: Int = 100,
        directory: URL? = nil,
        maxBackups: Int = defaultMaxBackups
    ) -> [FaberLogEntry] {
        guard limit > 0 else { return [] }
        let sources: [FaberLogSource]
        switch source {
        case .all:
            sources = [.daemon, .app]
        case .daemon:
            sources = [.daemon]
        case .app:
            sources = [.app]
        case .stderr:
            return []
        }

        let targetDir = (directory ?? defaultLogsDirectory).standardizedFileURL
        let decoder = JSONDecoder()

        struct IndexedEntry {
            let entry: FaberLogEntry
            let date: Date
            let sequence: Int
        }

        var collected: [IndexedEntry] = []
        var seq = 0

        let fm = FileManager.default
        for src in sources {
            let baseURL = targetDir.appendingPathComponent(src.fileName)
            let fileLock = lockForFile(baseURL.path)
            fileLock.withLock {
                var files: [URL] = []
                if maxBackups > 0 {
                    for backupIndex in stride(from: maxBackups, through: 1, by: -1) {
                        let backupURL = URL(fileURLWithPath: baseURL.path + ".\(backupIndex)")
                        if fm.fileExists(atPath: backupURL.path) {
                            files.append(backupURL)
                        }
                    }
                }
                if fm.fileExists(atPath: baseURL.path) {
                    files.append(baseURL)
                }

                for file in files {
                    guard let data = try? Data(contentsOf: file),
                          let content = String(data: data, encoding: .utf8) else {
                        continue
                    }
                    for rawLine in content.split(whereSeparator: \.isNewline) {
                        guard !rawLine.isEmpty,
                              let lineData = rawLine.data(using: .utf8),
                              let entry = try? decoder.decode(FaberLogEntry.self, from: lineData) else {
                            continue
                        }
                        if let minLevel = level, entry.level < minLevel {
                            continue
                        }
                        let parsedDate = parseTimestamp(entry.timestamp) ?? .distantPast
                        if let since, parsedDate < since {
                            continue
                        }
                        seq += 1
                        collected.append(IndexedEntry(entry: entry, date: parsedDate, sequence: seq))
                    }
                }
            }
        }

        collected.sort { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date < rhs.date
            }
            return lhs.sequence < rhs.sequence
        }

        return collected.suffix(limit).map { $0.entry.sanitized }
    }

    /// Reads up to `limit` non-empty lines from the final 256 KiB of launchd's stderr file.
    public static func readStderrTail(
        limit: Int = 100,
        directory: URL? = nil
    ) -> [String] {
        guard limit > 0 else { return [] }
        let url = daemonStderrURL(directory: directory)
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            let window = 256 * 1024
            let count = min(size, UInt64(window + 1))
            try handle.seek(toOffset: size - count)
            guard var data = try handle.read(upToCount: Int(count)) else { return [] }
            if size > UInt64(window) {
                // A prefix containing a credential marker may fall outside the window.
                // Drop the entire partial line including the overlap byte.
                guard let newline = data.firstIndex(of: 0x0A) else { return [] }
                data = data[data.index(after: newline)...]
            }
            let redactor = FaberLogRedactor()
            let text = redactor.redact(String(decoding: data, as: UTF8.self))
            return text.split(whereSeparator: \.isNewline)
                .suffix(limit)
                .map { redactor.clipRedacted(String($0)) }
        } catch {
            return []
        }
    }

    /// Builds a unified `FaberLogsReport` used by both `daemon.logs` RPC and `faber logs --json`.
    public static func report(
        source: FaberLogQuerySource = .all,
        level: FaberLogLevel? = .warn,
        since: Date? = nil,
        limit: Int = 100,
        directory: URL? = nil,
        profile: FaberRuntimeProfile = .current,
        maxBackups: Int = defaultMaxBackups
    ) -> FaberLogsReport {
        let dir = (directory ?? defaultLogsDirectory).standardizedFileURL
        let entries = read(
            source: source,
            level: level,
            since: since,
            limit: limit,
            directory: dir,
            maxBackups: maxBackups
        )
        let stderrTail: [String]?
        switch source {
        case .stderr:
            stderrTail = readStderrTail(limit: limit, directory: dir)
        case .all:
            let tail = readStderrTail(limit: min(limit, 50), directory: dir)
            stderrTail = tail.isEmpty ? nil : tail
        case .daemon, .app:
            stderrTail = nil
        }
        return FaberLogsReport(
            profile: profile.kind.rawValue,
            logsDir: FaberLogRedactor().logField(dir.path),
            entries: entries,
            stderrTail: stderrTail
        )
    }

    private static func rotateLocked(fileURL: URL, maxBackups: Int, fileManager fm: FileManager) {
        guard maxBackups > 0 else {
            try? fm.removeItem(at: fileURL)
            return
        }
        let oldest = URL(fileURLWithPath: fileURL.path + ".\(maxBackups)")
        if fm.fileExists(atPath: oldest.path) {
            try? fm.removeItem(at: oldest)
        }
        if maxBackups > 1 {
            for index in stride(from: maxBackups - 1, through: 1, by: -1) {
                let src = URL(fileURLWithPath: fileURL.path + ".\(index)")
                let dst = URL(fileURLWithPath: fileURL.path + ".\(index + 1)")
                if fm.fileExists(atPath: src.path) {
                    if fm.fileExists(atPath: dst.path) {
                        try? fm.removeItem(at: dst)
                    }
                    try? fm.moveItem(at: src, to: dst)
                }
            }
        }
        let firstBackup = URL(fileURLWithPath: fileURL.path + ".1")
        if fm.fileExists(atPath: firstBackup.path) {
            try? fm.removeItem(at: firstBackup)
        }
        try? fm.moveItem(at: fileURL, to: firstBackup)
    }
}
