import Darwin
import FaberRust
import Foundation

public enum FaberLogLevel: String, Codable, Equatable, Hashable, Sendable, CaseIterable, Comparable {
    case info
    case warn
    case error

    fileprivate var rank: UInt8 {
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
    public let requestId: String?
    public let message: String
    public let remediation: String?
    public let profile: String
    public let count: Int?
    public let firstSeenAt: String?
    public let lastSeenAt: String?

    public init(
        timestamp: String = FaberErrorLog.formatTimestamp(Date()),
        level: FaberLogLevel,
        source: FaberLogSource,
        component: String,
        platform: String? = nil,
        sessionId: String? = nil,
        rpcMethod: String? = nil,
        errorCode: String? = nil,
        requestId: String? = nil,
        message: String,
        remediation: String? = nil,
        profile: String = FaberRuntimeProfile.current.kind.rawValue,
        count: Int? = nil,
        firstSeenAt: String? = nil,
        lastSeenAt: String? = nil
    ) {
        self.timestamp = timestamp
        self.level = level
        self.source = source
        self.component = component
        self.platform = platform
        self.sessionId = sessionId
        self.rpcMethod = rpcMethod
        self.errorCode = errorCode
        self.requestId = requestId
        self.message = message
        self.remediation = remediation
        self.profile = profile
        self.count = count
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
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
            requestId: requestId.map(field),
            message: field(message),
            remediation: remediation.map(field),
            profile: field(profile),
            count: count,
            firstSeenAt: firstSeenAt.map(field),
            lastSeenAt: lastSeenAt.map(field)
        )
    }

    fileprivate func withCoalesceMetadata(count: Int, firstSeenAt: String, lastSeenAt: String) -> Self {
        Self(
            timestamp: timestamp,
            level: level,
            source: source,
            component: component,
            platform: platform,
            sessionId: sessionId,
            rpcMethod: rpcMethod,
            errorCode: errorCode,
            requestId: requestId,
            message: message,
            remediation: remediation,
            profile: profile,
            count: count,
            firstSeenAt: firstSeenAt,
            lastSeenAt: lastSeenAt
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

/// O(1) in-memory rolling summary of recent warnings and errors (last 60m, deduped fingerprints).
public struct FaberDiagnosticsSummary: Codable, Equatable, Hashable, Sendable {
    public let windowSeconds: Int
    public let since: String
    public let errorCount: Int
    public let warningCount: Int
    public let recent: [FaberLogEntry]

    public init(
        windowSeconds: Int = 3600,
        since: String,
        errorCount: Int,
        warningCount: Int,
        recent: [FaberLogEntry]
    ) {
        self.windowSeconds = windowSeconds
        self.since = since
        self.errorCount = errorCount
        self.warningCount = warningCount
        self.recent = recent
    }
}

/// Thread-safe, cross-process-locked, profile-isolated rolling JSONL logger shared by
/// `faberd`, `FaberApp`, and `faber logs`.
public enum FaberErrorLog {
    public static let daemonJSONLFileName = "faberd.jsonl"
    public static let appJSONLFileName = "faber-app.jsonl"
    public static let daemonStdoutFileName = "faberd.out.log"
    public static let daemonStderrFileName = "faberd.err.log"

    public static let defaultMaxFileBytes: Int = 2 * 1024 * 1024
    public static let defaultMaxBackups: Int = 2
    public static let defaultCoalesceWindowSeconds: TimeInterval = 60
    public static let rollingWindowSeconds: TimeInterval = 3600
    public static let rollingMaxRecent: Int = 10

    private static let tailReadChunkBytes = 64 * 1024

    /// Task-local directory override for isolated unit tests.
    @TaskLocal public static var directoryOverride: URL?

    private struct CoalesceKey: Hashable {
        let dir: String
        let source: FaberLogSource
        let component: String
        let errorCode: String
    }

    private struct CoalesceRecord {
        var windowStart: Date
        var firstSeenAt: String
        var lastSeenAt: String
        var count: Int
    }

    private struct RingRecord {
        let fingerprint: String
        var entry: FaberLogEntry
        var firstSeenAt: String
        var lastSeenAt: String
        var lastSeenDate: Date
        var count: Int
    }

    private final class DirectoryRingBuffer {
        var records: [RingRecord] = []
        var byFingerprint: [String: Int] = [:]

        func prune(cutoff: Date) {
            let kept = records.filter { $0.lastSeenDate >= cutoff }
            if kept.count != records.count {
                records = kept
                byFingerprint.removeAll(keepingCapacity: true)
                for (idx, rec) in records.enumerated() {
                    byFingerprint[rec.fingerprint] = idx
                }
            }
        }

        func record(_ entry: FaberLogEntry, date: Date, now: Date) {
            guard entry.level >= .warn else { return }
            let cutoff = now.addingTimeInterval(-rollingWindowSeconds)
            prune(cutoff: cutoff)
            guard date >= cutoff else { return }
            let fp = "\(entry.source.rawValue)|\(entry.component)|\(entry.errorCode ?? "")|\(entry.rpcMethod ?? "")|\(entry.message)"
            if let existingIdx = byFingerprint[fp] {
                var rec = records[existingIdx]
                rec.count += 1
                if date >= rec.lastSeenDate {
                    rec.lastSeenDate = date
                    rec.lastSeenAt = entry.timestamp
                    rec.entry = entry.withCoalesceMetadata(
                        count: rec.count,
                        firstSeenAt: rec.firstSeenAt,
                        lastSeenAt: rec.lastSeenAt
                    )
                } else {
                    rec.entry = rec.entry.withCoalesceMetadata(
                        count: rec.count,
                        firstSeenAt: rec.firstSeenAt,
                        lastSeenAt: rec.lastSeenAt
                    )
                }
                records.remove(at: existingIdx)
                records.append(rec)
                byFingerprint.removeAll(keepingCapacity: true)
                for (idx, item) in records.enumerated() {
                    byFingerprint[item.fingerprint] = idx
                }
            } else {
                let rec = RingRecord(
                    fingerprint: fp,
                    entry: entry.withCoalesceMetadata(
                        count: entry.count ?? 1,
                        firstSeenAt: entry.firstSeenAt ?? entry.timestamp,
                        lastSeenAt: entry.lastSeenAt ?? entry.timestamp
                    ),
                    firstSeenAt: entry.firstSeenAt ?? entry.timestamp,
                    lastSeenAt: entry.lastSeenAt ?? entry.timestamp,
                    lastSeenDate: date,
                    count: entry.count ?? 1
                )
                records.append(rec)
                byFingerprint[fp] = records.count - 1
            }
            if records.count > 256 {
                let overflow = records.count - 256
                records.removeFirst(overflow)
                byFingerprint.removeAll(keepingCapacity: true)
                for (idx, item) in records.enumerated() {
                    byFingerprint[item.fingerprint] = idx
                }
            }
        }

        func summary(now: Date, maxRecent: Int) -> FaberDiagnosticsSummary {
            let cutoff = now.addingTimeInterval(-rollingWindowSeconds)
            prune(cutoff: cutoff)
            var errors = 0
            var warnings = 0
            for rec in records {
                if rec.entry.level == .error {
                    errors += 1
                } else if rec.entry.level == .warn {
                    warnings += 1
                }
            }
            let tail = Array(records.suffix(max(0, maxRecent)).map(\.entry))
            return FaberDiagnosticsSummary(
                windowSeconds: Int(rollingWindowSeconds),
                since: formatTimestamp(cutoff),
                errorCount: errors,
                warningCount: warnings,
                recent: tail
            )
        }
    }

    private static let locksGuard = NSLock()
    private nonisolated(unsafe) static var fileLocks: [String: NSLock] = [:]

    private static let stateGuard = NSLock()
    private nonisolated(unsafe) static var coalesceMap: [CoalesceKey: CoalesceRecord] = [:]
    private nonisolated(unsafe) static var ringBuffers: [String: DirectoryRingBuffer] = [:]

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

    /// Acquires both an in-process `NSLock` and a cross-process POSIX `flock` sidecar lock
    /// so concurrent `faberd`, `Faber.app`, and CLI writers never interleave or race rotation.
    private static func withCrossProcessLock<T>(
        for fileURL: URL,
        exclusive: Bool,
        createIfMissing: Bool,
        _ body: () -> T
    ) -> T {
        let inProcess = lockForFile(fileURL.path)
        return inProcess.withLock {
            let lockPath = fileURL.path + ".lock"
            let flags: Int32 = createIfMissing
                ? (O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC)
                : (O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            let fd = open(lockPath, flags, 0o600)
            guard fd >= 0 else {
                return body()
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                return body()
            }
            let op: Int32 = exclusive ? LOCK_EX : LOCK_SH
            let locked = flock(fd, op) == 0
            defer {
                if locked { _ = flock(fd, LOCK_UN) }
            }
            return body()
        }
    }

    public static var defaultLogsDirectory: URL {
        directoryOverride ?? logsDirectory(for: .current)
    }

    public static func logsDirectory(
        for profile: FaberRuntimeProfile = .current,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL? = nil
    ) -> URL {
        FaberEnvironment.resolve(
            profile: profile,
            environment: environment,
            explicitHomeDirectory: homeDirectory
        ).logsDir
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

    /// Returns the O(1) in-memory rolling summary of deduped warnings/errors in the last 60 minutes.
    public static func rollingSummary(
        directory: URL? = nil,
        now: Date = Date(),
        maxRecent: Int = rollingMaxRecent
    ) -> FaberDiagnosticsSummary {
        let key = (directory ?? defaultLogsDirectory).standardizedFileURL.path
        return stateGuard.withLock {
            guard let buffer = ringBuffers[key] else {
                return FaberDiagnosticsSummary(
                    windowSeconds: Int(rollingWindowSeconds),
                    since: formatTimestamp(now.addingTimeInterval(-rollingWindowSeconds)),
                    errorCount: 0,
                    warningCount: 0,
                    recent: []
                )
            }
            return buffer.summary(now: now, maxRecent: maxRecent)
        }
    }

    /// Clears in-memory coalescing and ring-buffer state for deterministic tests.
    public static func resetInMemoryState(directory: URL? = nil) {
        stateGuard.withLock {
            if let directory {
                let path = directory.standardizedFileURL.path
                ringBuffers.removeValue(forKey: path)
                coalesceMap = coalesceMap.filter { $0.key.dir != path }
            } else {
                ringBuffers.removeAll()
                coalesceMap.removeAll()
            }
        }
    }

    /// Thread-safe, zero-allocation POSIX UTC RFC-3339 formatter (`YYYY-MM-DDTHH:MM:SS.SSSZ`).
    public static func formatTimestamp(_ date: Date = Date()) -> String {
        let raw = date.timeIntervalSince1970
        let wholeFloor = floor(raw)
        var seconds = time_t(wholeFloor)
        var millis = Int(((raw - wholeFloor) * 1000.0).rounded())
        if millis >= 1000 {
            millis -= 1000
            seconds += 1
        } else if millis < 0 {
            millis += 1000
            seconds -= 1
        }
        var tmValue = tm()
        gmtime_r(&seconds, &tmValue)
        let year = max(0, min(9999, Int(tmValue.tm_year) + 1900))
        let month = max(1, min(12, Int(tmValue.tm_mon) + 1))
        let day = max(1, min(31, Int(tmValue.tm_mday)))
        let hour = max(0, min(23, Int(tmValue.tm_hour)))
        let minute = max(0, min(59, Int(tmValue.tm_min)))
        let second = max(0, min(60, Int(tmValue.tm_sec)))
        @inline(__always) func d(_ v: Int) -> UInt8 { UInt8(0x30 + (v % 10)) }
        let bytes: [UInt8] = [
            d(year / 1000), d(year / 100), d(year / 10), d(year),
            0x2D,
            d(month / 10), d(month),
            0x2D,
            d(day / 10), d(day),
            0x54,
            d(hour / 10), d(hour),
            0x3A,
            d(minute / 10), d(minute),
            0x3A,
            d(second / 10), d(second),
            0x2E,
            d(millis / 100), d(millis / 10), d(millis),
            0x5A,
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Fast, allocation-free POSIX RFC-3339 parser supporting fractional seconds and `Z`/`±HH:MM` offsets.
    public static func parseTimestamp(_ raw: String) -> Date? {
        raw.utf8.withContiguousStorageIfAvailable { bytes -> Date? in
            parseTimestampUTF8(bytes)
        } ?? Array(raw.utf8).withUnsafeBufferPointer { parseTimestampUTF8($0) }
    }

    private static func parseDigits(_ b: UnsafeBufferPointer<UInt8>, start: Int, count: Int) -> Int? {
        guard start >= 0, start + count <= b.count else { return nil }
        var value = 0
        for idx in start..<(start + count) {
            let ch = b[idx]
            guard ch >= 0x30 && ch <= 0x39 else { return nil }
            value = value * 10 + Int(ch - 0x30)
        }
        return value
    }

    private static func parseTimestampUTF8(_ b: UnsafeBufferPointer<UInt8>) -> Date? {
        // Minimum length: "YYYY-MM-DDTHH:MM:SSZ" (20 bytes)
        guard b.count >= 20,
              b[4] == 0x2D, b[7] == 0x2D, // '-'
              (b[10] == 0x54 || b[10] == 0x74 || b[10] == 0x20), // 'T', 't', ' '
              b[13] == 0x3A, b[16] == 0x3A, // ':'
              let year = parseDigits(b, start: 0, count: 4),
              let month = parseDigits(b, start: 5, count: 2),
              let day = parseDigits(b, start: 8, count: 2),
              let hour = parseDigits(b, start: 11, count: 2),
              let minute = parseDigits(b, start: 14, count: 2),
              let second = parseDigits(b, start: 17, count: 2),
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour),
              (0...59).contains(minute),
              (0...60).contains(second) else {
            return nil
        }

        var cursor = 19
        var fractional = 0.0
        if cursor < b.count && b[cursor] == 0x2E { // '.'
            cursor += 1
            let fracStart = cursor
            var scale = 0.1
            while cursor < b.count && b[cursor] >= 0x30 && b[cursor] <= 0x39 {
                if cursor - fracStart < 9 {
                    fractional += Double(b[cursor] - 0x30) * scale
                    scale *= 0.1
                }
                cursor += 1
            }
            guard cursor > fracStart else { return nil }
        }

        guard cursor < b.count else { return nil }
        var offsetSeconds = 0
        let tz = b[cursor]
        if tz == 0x5A || tz == 0x7A { // 'Z' or 'z'
            cursor += 1
        } else if tz == 0x2B || tz == 0x2D { // '+' or '-'
            let sign = tz == 0x2B ? 1 : -1
            cursor += 1
            guard let tzHour = parseDigits(b, start: cursor, count: 2), (0...23).contains(tzHour) else {
                return nil
            }
            cursor += 2
            if cursor < b.count && b[cursor] == 0x3A { cursor += 1 }
            guard let tzMin = parseDigits(b, start: cursor, count: 2), (0...59).contains(tzMin) else {
                return nil
            }
            cursor += 2
            offsetSeconds = sign * (tzHour * 3600 + tzMin * 60)
        } else {
            return nil
        }
        guard cursor == b.count else { return nil }

        var tmValue = tm()
        tmValue.tm_year = Int32(year - 1900)
        tmValue.tm_mon = Int32(month - 1)
        tmValue.tm_mday = Int32(day)
        tmValue.tm_hour = Int32(hour)
        tmValue.tm_min = Int32(minute)
        tmValue.tm_sec = Int32(second)
        tmValue.tm_isdst = 0
        let epochSeconds = timegm(&tmValue)
        return Date(timeIntervalSince1970: Double(epochSeconds - offsetSeconds) + fractional)
    }

    /// Parses compact relative durations such as `30s`, `15m`, `1h`, `24h`, `7d`.
    public static func parseDuration(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count >= 2, let unit = trimmed.last else { return nil }
        let numberPart = String(trimmed.dropLast())
        guard let value = Double(numberPart), let ascii = unit.asciiValue else { return nil }
        let seconds = faber_log_duration_v1(value, ascii)
        return seconds > 0 ? seconds : nil
    }

    /// Resolves a `--since` argument (either a compact duration like `15m`/`1h`/`24h` or an ISO-8601 timestamp).
    public static func resolveSince(_ raw: String, now: Date = Date()) -> Date? {
        if let seconds = parseDuration(raw) {
            return now.addingTimeInterval(-seconds)
        }
        return parseTimestamp(raw)
    }

    /// Appends a structured entry to the appropriate JSONL file (`faberd.jsonl` or `faber-app.jsonl`).
    /// Safe across threads and processes (`flock`), updates the O(1) in-memory rolling ring buffer,
    /// coalesces duplicate `(source, component, errorCode)` warnings/errors within `coalesceWindowSeconds`,
    /// and rotates automatically at `maxFileBytes` keeping up to `maxBackups` backups.
    public static func append(
        _ entry: FaberLogEntry,
        directory: URL? = nil,
        maxFileBytes: Int = defaultMaxFileBytes,
        maxBackups: Int = defaultMaxBackups,
        coalesceWindowSeconds: TimeInterval = defaultCoalesceWindowSeconds
    ) {
        let targetDir = (directory ?? defaultLogsDirectory).standardizedFileURL
        let sanitized = entry.sanitized
        let entryDate = parseTimestamp(sanitized.timestamp) ?? Date()

        let shouldWriteToDisk: Bool = stateGuard.withLock {
            let dirKey = targetDir.path
            let buffer = ringBuffers[dirKey] ?? {
                let created = DirectoryRingBuffer()
                ringBuffers[dirKey] = created
                return created
            }()
            buffer.record(sanitized, date: entryDate, now: max(entryDate, Date()))

            guard sanitized.level >= .warn,
                  coalesceWindowSeconds > 0,
                  let code = sanitized.errorCode,
                  !code.isEmpty else {
                return true
            }
            let key = CoalesceKey(
                dir: dirKey,
                source: sanitized.source,
                component: sanitized.component,
                errorCode: code
            )
            if var existing = coalesceMap[key] {
                let elapsed = entryDate.timeIntervalSince(existing.windowStart)
                if elapsed >= 0 && elapsed < coalesceWindowSeconds {
                    existing.count += 1
                    existing.lastSeenAt = sanitized.timestamp
                    coalesceMap[key] = existing
                    return false
                }
            }
            coalesceMap[key] = CoalesceRecord(
                windowStart: entryDate,
                firstSeenAt: sanitized.timestamp,
                lastSeenAt: sanitized.timestamp,
                count: 1
            )
            return true
        }

        guard shouldWriteToDisk else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var lineData = try? encoder.encode(sanitized) else { return }
        lineData.append(0x0A) // '\n'

        let fileURL = targetDir.appendingPathComponent(sanitized.source.fileName)
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: targetDir.path) {
                try fm.createDirectory(
                    at: targetDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }
        } catch {
            return
        }

        withCrossProcessLock(for: fileURL, exclusive: true, createIfMissing: true) {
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
                    if faber_log_rotate_v1(Int64(currentSize), lineData.count, Int64(maxFileBytes)) {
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
        requestId: String? = nil,
        message: String,
        remediation: String? = nil,
        profile: FaberRuntimeProfile = .current,
        directory: URL? = nil,
        maxFileBytes: Int = defaultMaxFileBytes,
        maxBackups: Int = defaultMaxBackups,
        coalesceWindowSeconds: TimeInterval = defaultCoalesceWindowSeconds
    ) {
        let entry = FaberLogEntry(
            level: level,
            source: source,
            component: component,
            platform: platform,
            sessionId: sessionId,
            rpcMethod: rpcMethod,
            errorCode: errorCode,
            requestId: requestId,
            message: message,
            remediation: remediation,
            profile: profile.kind.rawValue
        )
        append(
            entry,
            directory: directory,
            maxFileBytes: maxFileBytes,
            maxBackups: maxBackups,
            coalesceWindowSeconds: coalesceWindowSeconds
        )
    }

    /// Reads structured log entries across rotated backups (newest -> oldest tail chunks),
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
        let minRank = level?.rank ?? 0
        let sinceEpoch = since?.timeIntervalSince1970 ?? -.infinity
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
            guard fm.fileExists(atPath: targetDir.path) else { continue }
            withCrossProcessLock(for: baseURL, exclusive: false, createIfMissing: false) {
                var filesNewestFirst: [URL] = []
                if fm.fileExists(atPath: baseURL.path) {
                    filesNewestFirst.append(baseURL)
                }
                if maxBackups > 0 {
                    for backupIndex in 1...maxBackups {
                        let backupURL = URL(fileURLWithPath: baseURL.path + ".\(backupIndex)")
                        if fm.fileExists(atPath: backupURL.path) {
                            filesNewestFirst.append(backupURL)
                        }
                    }
                }

                var srcMatches: [IndexedEntry] = []
                for (fileIdx, file) in filesNewestFirst.enumerated() {
                    if srcMatches.count >= limit { break }
                    if let since, fileIdx > 0,
                       let mtime = (try? fm.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date,
                       mtime < since.addingTimeInterval(-1) {
                        continue
                    }
                    let remaining = limit == .max ? Int.max : (limit - srcMatches.count)
                    let fileEntries = readFileBackwards(
                        url: file,
                        minRank: minRank,
                        sinceEpoch: sinceEpoch,
                        limit: remaining,
                        decoder: decoder
                    )
                    for item in fileEntries {
                        seq += 1
                        srcMatches.append(IndexedEntry(entry: item.entry, date: item.date, sequence: seq))
                    }
                }
                collected.append(contentsOf: srcMatches)
            }
        }

        collected.sort { lhs, rhs in
            faber_log_before_v1(
                lhs.date.timeIntervalSince1970, Int64(lhs.sequence),
                rhs.date.timeIntervalSince1970, Int64(rhs.sequence)
            )
        }

        return collected.suffix(limit).map { $0.entry.sanitized }
    }

    private static func readFileBackwards(
        url: URL,
        minRank: UInt8,
        sinceEpoch: TimeInterval,
        limit: Int,
        decoder: JSONDecoder
    ) -> [(entry: FaberLogEntry, date: Date)] {
        guard limit > 0, let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), fileSize > 0 else { return [] }

        var offset = fileSize
        var trailingCarry = Data()
        var matchesNewestFirst: [(entry: FaberLogEntry, date: Date)] = []
        var consecutiveOlder = 0
        let stopOnOlder = sinceEpoch.isFinite

        while offset > 0 && matchesNewestFirst.count < limit {
            let chunkLen = min(UInt64(tailReadChunkBytes), offset)
            offset -= chunkLen
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let chunk = try? handle.read(upToCount: Int(chunkLen)),
                  !chunk.isEmpty else {
                break
            }

            var combined = chunk
            if !trailingCarry.isEmpty {
                combined.append(trailingCarry)
                trailingCarry.removeAll(keepingCapacity: true)
            }

            var lineEnd = combined.endIndex
            if offset > 0 {
                // Keep the partial leading line for the next older chunk.
                if let firstNewline = combined.firstIndex(of: 0x0A) {
                    trailingCarry = Data(combined[combined.startIndex..<firstNewline])
                    let bodyStart = combined.index(after: firstNewline)
                    var idx = lineEnd
                    while idx > bodyStart {
                        let searchRange = bodyStart..<idx
                        let nl = combined[searchRange].lastIndex(of: 0x0A)
                        let lineStart = nl.map { combined.index(after: $0) } ?? bodyStart
                        if lineStart < idx {
                            let slice = combined[lineStart..<idx]
                            if let entry = try? decoder.decode(FaberLogEntry.self, from: slice) {
                                let date = parseTimestamp(entry.timestamp) ?? .distantPast
                                let epoch = date.timeIntervalSince1970
                                if faber_log_keep_v1(entry.level.rank, minRank, epoch, sinceEpoch) {
                                    matchesNewestFirst.append((entry, date))
                                    consecutiveOlder = 0
                                    if matchesNewestFirst.count >= limit { break }
                                } else if stopOnOlder && epoch < sinceEpoch {
                                    consecutiveOlder += 1
                                    if consecutiveOlder >= 32 { return matchesNewestFirst }
                                }
                            }
                        }
                        idx = nl ?? bodyStart
                    }
                    lineEnd = bodyStart
                } else {
                    trailingCarry = combined
                    continue
                }
            } else {
                var idx = lineEnd
                while idx > combined.startIndex {
                    let searchRange = combined.startIndex..<idx
                    let nl = combined[searchRange].lastIndex(of: 0x0A)
                    let lineStart = nl.map { combined.index(after: $0) } ?? combined.startIndex
                    if lineStart < idx {
                        let slice = combined[lineStart..<idx]
                        if let entry = try? decoder.decode(FaberLogEntry.self, from: slice) {
                            let date = parseTimestamp(entry.timestamp) ?? .distantPast
                            let epoch = date.timeIntervalSince1970
                            if faber_log_keep_v1(entry.level.rank, minRank, epoch, sinceEpoch) {
                                matchesNewestFirst.append((entry, date))
                                consecutiveOlder = 0
                                if matchesNewestFirst.count >= limit { break }
                            } else if stopOnOlder && epoch < sinceEpoch {
                                consecutiveOlder += 1
                                if consecutiveOlder >= 32 { return matchesNewestFirst }
                            }
                        }
                    }
                    idx = nl ?? combined.startIndex
                }
            }
        }

        if !trailingCarry.isEmpty && matchesNewestFirst.count < limit {
            if let entry = try? decoder.decode(FaberLogEntry.self, from: trailingCarry) {
                let date = parseTimestamp(entry.timestamp) ?? .distantPast
                if faber_log_keep_v1(entry.level.rank, minRank, date.timeIntervalSince1970, sinceEpoch) {
                    matchesNewestFirst.append((entry, date))
                }
            }
        }

        return matchesNewestFirst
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
            let window = faber_log_window_v1()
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
