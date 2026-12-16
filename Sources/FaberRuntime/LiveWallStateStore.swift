import Darwin
import Foundation

// MARK: - CLI-to-Studio Live Wall Sync State

/// Latest captured PNG frame and outcome for a single platform, shared between `faber` CLI and `Faber.app`.
public struct LiveWallCapturedFrame: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let path: String
    public let routeId: String?
    public let theme: LiveTheme?
    public let fixture: String?
    public let bytes: Int
    public let capturedAt: String
    public let source: String
    public let error: String?

    public init(
        platform: LivePlatform,
        path: String,
        routeId: String? = nil,
        theme: LiveTheme? = nil,
        fixture: String? = nil,
        bytes: Int = 0,
        capturedAt: String = ISO8601DateFormatter().string(from: Date()),
        source: String = "cli",
        error: String? = nil
    ) {
        self.platform = platform
        self.path = path
        self.routeId = routeId
        self.theme = theme
        self.fixture = fixture
        self.bytes = bytes
        self.capturedAt = capturedAt
        self.source = source
        self.error = error
    }
}

/// Top-level banner error persisted alongside per-platform card errors in `live-wall-state.json`.
public struct LiveBannerError: Codable, Equatable, Hashable, Sendable {
    public let message: String
    public let platform: LivePlatform?
    public let source: String
    public let action: String?
    public let timestamp: String

    public init(
        message: String,
        platform: LivePlatform? = nil,
        source: String = "cli",
        action: String? = nil,
        timestamp: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.message = message
        self.platform = platform
        self.source = source
        self.action = action
        self.timestamp = timestamp
    }
}

/// Bounded historical error entry persisted in `live-wall-state.json` (`errorHistory`).
public struct LiveErrorHistoryEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let timestamp: String
    public let platform: LivePlatform?
    public let source: String
    public let action: String
    public let message: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        timestamp: String = ISO8601DateFormatter().string(from: Date()),
        platform: LivePlatform? = nil,
        source: String = "cli",
        action: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.platform = platform
        self.source = source
        self.action = action
        self.message = message
    }
}

/// Active error state for a single platform card in `live-wall-state.json`.
public struct LiveWallActivePlatformError: Codable, Equatable, Hashable, Sendable {
    public let platform: LivePlatform
    public let message: String
    public let capturedAt: String
    public let routeId: String?
    public let source: String

    public init(
        platform: LivePlatform,
        message: String,
        capturedAt: String,
        routeId: String? = nil,
        source: String = "cli"
    ) {
        self.platform = platform
        self.message = message
        self.capturedAt = capturedAt
        self.routeId = routeId
        self.source = source
    }
}

/// Machine-readable report returned by `faber live errors [--json]` and embedded inside `faber live status --json`.
public struct LiveWallErrorsReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let stateFilePath: String
    public let updatedAt: String?
    public let activeErrorCount: Int
    public let lastErrorMessage: String?
    public let lastBannerError: LiveBannerError?
    public let platformErrors: [LiveWallActivePlatformError]
    public let errorHistory: [LiveErrorHistoryEntry]
    public let cleared: Bool

    public init(
        ok: Bool,
        stateFilePath: String,
        updatedAt: String? = nil,
        activeErrorCount: Int,
        lastErrorMessage: String? = nil,
        lastBannerError: LiveBannerError? = nil,
        platformErrors: [LiveWallActivePlatformError] = [],
        errorHistory: [LiveErrorHistoryEntry] = [],
        cleared: Bool = false
    ) {
        self.ok = ok
        self.stateFilePath = stateFilePath
        self.updatedAt = updatedAt
        self.activeErrorCount = activeErrorCount
        self.lastErrorMessage = lastErrorMessage
        self.lastBannerError = lastBannerError
        self.platformErrors = platformErrors
        self.errorHistory = errorHistory
        self.cleared = cleared
    }

    public static func empty(stateFilePath: String = LiveWallStateStore.defaultFileURL.path) -> LiveWallErrorsReport {
        LiveWallErrorsReport(
            ok: true,
            stateFilePath: stateFilePath,
            updatedAt: nil,
            activeErrorCount: 0,
            lastErrorMessage: nil,
            lastBannerError: nil,
            platformErrors: [],
            errorHistory: [],
            cleared: false
        )
    }
}

/// Machine-readable report returned by `faber live state [--json]`.
public struct LiveWallStateReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let exists: Bool
    public let stateFilePath: String
    public let state: LiveWallState
    public let activeErrorCount: Int

    public init(
        ok: Bool = true,
        exists: Bool,
        stateFilePath: String,
        state: LiveWallState,
        activeErrorCount: Int
    ) {
        self.ok = ok
        self.exists = exists
        self.stateFilePath = stateFilePath
        self.state = state
        self.activeErrorCount = activeErrorCount
    }
}

/// Shared workspace and capture state persisted at `~/.faber/live-wall-state.json`.
/// Enables AI agents driving `faber live ...` CLI commands to synchronize repo, route,
/// base URL, bundle ID, active platforms, and live PNG frames into Faber Studio's Live Wall
/// with zero manual typing or clicking (Decision #221).
public struct LiveWallState: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = "1.0"
    public static let maxErrorHistoryCount = 20

    public var schemaVersion: String
    public var updatedAt: String
    public var repoPath: String?
    public var selectedRouteId: String?
    public var selectedFlowId: String?
    public var appearance: LiveTheme?
    public var fixture: String?
    public var posture: DevicePosture?
    public var webBaseURL: String?
    public var targetBundleId: String?
    public var allowHostWindow: Bool?
    public var remoteHost: String?
    public var activePlatforms: [LivePlatform]?
    public var capturedFrames: [String: LiveWallCapturedFrame]
    public var lastActionMessage: String?
    public var lastErrorMessage: String?
    public var lastBannerError: LiveBannerError?
    public var errorHistory: [LiveErrorHistoryEntry]?

    public init(
        schemaVersion: String = LiveWallState.currentSchemaVersion,
        updatedAt: String = ISO8601DateFormatter().string(from: Date()),
        repoPath: String? = nil,
        selectedRouteId: String? = nil,
        selectedFlowId: String? = nil,
        appearance: LiveTheme? = nil,
        fixture: String? = nil,
        posture: DevicePosture? = nil,
        webBaseURL: String? = nil,
        targetBundleId: String? = nil,
        allowHostWindow: Bool? = nil,
        remoteHost: String? = nil,
        activePlatforms: [LivePlatform]? = nil,
        capturedFrames: [String: LiveWallCapturedFrame] = [:],
        lastActionMessage: String? = nil,
        lastErrorMessage: String? = nil,
        lastBannerError: LiveBannerError? = nil,
        errorHistory: [LiveErrorHistoryEntry]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.repoPath = repoPath
        self.selectedRouteId = selectedRouteId
        self.selectedFlowId = selectedFlowId
        self.appearance = appearance
        self.fixture = fixture
        self.posture = posture
        self.webBaseURL = webBaseURL
        self.targetBundleId = targetBundleId
        self.allowHostWindow = allowHostWindow
        self.remoteHost = remoteHost
        self.activePlatforms = activePlatforms
        self.capturedFrames = capturedFrames
        self.lastActionMessage = lastActionMessage
        self.lastErrorMessage = lastErrorMessage
        self.lastBannerError = lastBannerError
        self.errorHistory = errorHistory
    }

    public mutating func ensurePlatformVisible(_ platform: LivePlatform) {
        var list = activePlatforms ?? []
        if !list.contains(platform) {
            list.append(platform)
        }
        activePlatforms = list
    }

    public func frame(for platform: LivePlatform) -> LiveWallCapturedFrame? {
        capturedFrames[platform.rawValue]
    }

    public func activePlatformErrors(platform filter: LivePlatform? = nil) -> [LiveWallActivePlatformError] {
        LivePlatform.allCases.compactMap { p in
            if let filter, filter != p { return nil }
            guard let frame = capturedFrames[p.rawValue],
                  let err = frame.error?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !err.isEmpty else {
                return nil
            }
            return LiveWallActivePlatformError(
                platform: p,
                message: err,
                capturedAt: frame.capturedAt,
                routeId: frame.routeId,
                source: frame.source
            )
        }
    }

    public func normalizedErrorHistory(platform filter: LivePlatform? = nil, limit: Int = maxErrorHistoryCount) -> [LiveErrorHistoryEntry] {
        let clampedLimit = max(0, limit)
        guard clampedLimit > 0 else { return [] }
        let entries = (errorHistory ?? []).filter { entry in
            if let filter {
                return entry.platform == filter
            }
            return true
        }
        return Array(entries.reversed().prefix(clampedLimit))
    }

    public mutating func recordError(
        platform: LivePlatform?,
        source: String,
        action: String,
        message: String,
        routeId: String? = nil,
        theme: LiveTheme? = nil,
        fixture: String? = nil,
        updateFrameError: Bool = true,
        timestamp: String = ISO8601DateFormatter().string(from: Date())
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let platform {
            lastErrorMessage = "[\(platform.rawValue)] \(trimmed)"
        } else {
            lastErrorMessage = trimmed
        }
        lastBannerError = LiveBannerError(
            message: trimmed,
            platform: platform,
            source: source,
            action: action,
            timestamp: timestamp
        )

        var history = errorHistory ?? []
        history.append(LiveErrorHistoryEntry(
            timestamp: timestamp,
            platform: platform,
            source: source,
            action: action,
            message: trimmed
        ))
        if history.count > Self.maxErrorHistoryCount {
            history.removeFirst(history.count - Self.maxErrorHistoryCount)
        }
        errorHistory = history

        if updateFrameError, let platform {
            ensurePlatformVisible(platform)
            let prev = capturedFrames[platform.rawValue]
            capturedFrames[platform.rawValue] = LiveWallCapturedFrame(
                platform: platform,
                path: prev?.path ?? "",
                routeId: routeId ?? prev?.routeId ?? selectedRouteId,
                theme: theme ?? prev?.theme ?? appearance,
                fixture: fixture ?? prev?.fixture ?? self.fixture,
                bytes: 0,
                capturedAt: timestamp,
                source: source,
                error: trimmed
            )
        }
    }

    public mutating func recordCapturedFrame(
        _ frame: LiveWallCapturedFrame,
        actionMessage: String? = nil
    ) {
        ensurePlatformVisible(frame.platform)
        capturedFrames[frame.platform.rawValue] = frame
        clearBannerErrorIfMatching(platform: frame.platform)
        if let actionMessage {
            lastActionMessage = actionMessage
        }
    }

    public mutating func clearPlatformError(_ platform: LivePlatform, actionMessage: String? = nil) {
        if let existing = capturedFrames[platform.rawValue] {
            if !existing.path.isEmpty && existing.bytes > 0 {
                capturedFrames[platform.rawValue] = LiveWallCapturedFrame(
                    platform: existing.platform,
                    path: existing.path,
                    routeId: existing.routeId,
                    theme: existing.theme,
                    fixture: existing.fixture,
                    bytes: existing.bytes,
                    capturedAt: existing.capturedAt,
                    source: existing.source,
                    error: nil
                )
            } else if existing.error != nil {
                capturedFrames.removeValue(forKey: platform.rawValue)
            }
        }
        clearBannerErrorIfMatching(platform: platform)
        if let actionMessage {
            lastActionMessage = actionMessage
        }
    }

    public mutating func clearBannerErrorIfMatching(platform: LivePlatform?) {
        if let platform {
            if lastBannerError?.platform == platform || (lastBannerError == nil && activePlatformErrors().isEmpty) {
                lastBannerError = nil
                lastErrorMessage = nil
            } else if lastBannerError == nil,
                      let lastErr = lastErrorMessage,
                      lastErr.lowercased().hasPrefix("[\(platform.rawValue)]") {
                lastErrorMessage = nil
            }
        } else {
            lastBannerError = nil
            lastErrorMessage = nil
        }
    }

    public mutating func clearErrors(platform filter: LivePlatform? = nil) {
        if let filter {
            if let existing = capturedFrames[filter.rawValue] {
                if !existing.path.isEmpty && existing.bytes > 0 {
                    capturedFrames[filter.rawValue] = LiveWallCapturedFrame(
                        platform: existing.platform,
                        path: existing.path,
                        routeId: existing.routeId,
                        theme: existing.theme,
                        fixture: existing.fixture,
                        bytes: existing.bytes,
                        capturedAt: existing.capturedAt,
                        source: existing.source,
                        error: nil
                    )
                } else {
                    capturedFrames.removeValue(forKey: filter.rawValue)
                }
            }
            clearBannerErrorIfMatching(platform: filter)
            if let history = errorHistory {
                errorHistory = history.filter { $0.platform != filter }
            }
        } else {
            for (key, existing) in capturedFrames where existing.error != nil {
                if !existing.path.isEmpty && existing.bytes > 0 {
                    capturedFrames[key] = LiveWallCapturedFrame(
                        platform: existing.platform,
                        path: existing.path,
                        routeId: existing.routeId,
                        theme: existing.theme,
                        fixture: existing.fixture,
                        bytes: existing.bytes,
                        capturedAt: existing.capturedAt,
                        source: existing.source,
                        error: nil
                    )
                } else {
                    capturedFrames.removeValue(forKey: key)
                }
            }
            lastBannerError = nil
            lastErrorMessage = nil
            errorHistory = []
        }
    }
}

/// Machine-readable receipt returned by `faber live open --json`.
public struct LiveOpenWorkspaceReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let repoPath: String
    public let manifestPath: String
    public let app: String
    public let stateFilePath: String
    public let selectedRouteId: String?
    public let webBaseURL: String?
    public let targetBundleId: String?
    public let platforms: [LivePlatform]

    public init(
        ok: Bool = true,
        repoPath: String,
        manifestPath: String,
        app: String,
        stateFilePath: String,
        selectedRouteId: String?,
        webBaseURL: String?,
        targetBundleId: String?,
        platforms: [LivePlatform]
    ) {
        self.ok = ok
        self.repoPath = repoPath
        self.manifestPath = manifestPath
        self.app = app
        self.stateFilePath = stateFilePath
        self.selectedRouteId = selectedRouteId
        self.webBaseURL = webBaseURL
        self.targetBundleId = targetBundleId
        self.platforms = platforms
    }
}

/// Multi-process-safe atomic JSON persistence for `LiveWallState` (`~/.faber/live-wall-state.json`).
public final class LiveWallStateStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public static var defaultFileURL: URL {
        if let envPath = ProcessInfo.processInfo.environment["FABER_LIVE_WALL_STATE_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envPath.isEmpty {
            return URL(fileURLWithPath: envPath).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".faber", isDirectory: true)
            .appendingPathComponent("live-wall-state.json", isDirectory: false)
    }

    public init(fileURL: URL? = nil) {
        self.fileURL = (fileURL ?? Self.defaultFileURL).standardizedFileURL
    }

    public func modificationToken() -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path) else {
            return nil
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        return "\(mtime):\(size)"
    }

    public func loadIfExists() -> LiveWallState? {
        lock.lock()
        defer { lock.unlock() }
        return (try? withFileLock(exclusive: false) { loadUnlockedIfExists() }) ?? loadUnlockedIfExists()
    }

    public func load() -> LiveWallState {
        loadIfExists() ?? LiveWallState()
    }

    public func save(_ state: LiveWallState) throws {
        lock.lock()
        defer { lock.unlock() }
        try withFileLock(exclusive: true) {
            try saveUnlocked(state)
        }
    }

    @discardableResult
    public func update(_ mutate: (inout LiveWallState) -> Void) throws -> LiveWallState {
        lock.lock()
        defer { lock.unlock() }
        return try withFileLock(exclusive: true) {
            var state = loadUnlockedIfExists() ?? LiveWallState()
            mutate(&state)
            state.updatedAt = ISO8601DateFormatter().string(from: Date())
            try saveUnlocked(state)
            return state
        }
    }

    /// Reads the shared Live Wall state immediately from local disk with zero SSH or adapter probes.
    public func stateReport() -> LiveWallStateReport {
        let existing = loadIfExists()
        let state = existing ?? LiveWallState()
        let activeCount = state.activePlatformErrors().count + ((state.lastBannerError != nil || !(state.lastErrorMessage?.isEmpty ?? true)) ? 1 : 0)
        return LiveWallStateReport(
            ok: true,
            exists: existing != nil,
            stateFilePath: fileURL.path,
            state: state,
            activeErrorCount: state.activePlatformErrors().isEmpty && state.lastBannerError == nil && (state.lastErrorMessage?.isEmpty ?? true)
                ? 0
                : max(state.activePlatformErrors().count, min(activeCount, 1))
        )
    }

    /// Reads (or clears) active per-platform errors, top-level banner error, and recent error history from disk.
    public func errorsReport(
        platform filter: LivePlatform? = nil,
        limit: Int = LiveWallState.maxErrorHistoryCount,
        clear: Bool = false
    ) throws -> LiveWallErrorsReport {
        if clear {
            let updated = try update { state in
                state.clearErrors(platform: filter)
            }
            let active = updated.activePlatformErrors(platform: filter)
            let history = updated.normalizedErrorHistory(platform: filter, limit: limit)
            let banner: LiveBannerError? = {
                guard let b = updated.lastBannerError else { return nil }
                if let filter, b.platform != filter { return nil }
                return b
            }()
            let topErr: String? = {
                if let banner { return banner.message }
                guard let err = updated.lastErrorMessage, !err.isEmpty else { return nil }
                if let filter, !err.lowercased().hasPrefix("[\(filter.rawValue)]") { return nil }
                return err
            }()
            let count = active.isEmpty ? ((banner != nil || topErr != nil) ? 1 : 0) : active.count
            return LiveWallErrorsReport(
                ok: count == 0,
                stateFilePath: fileURL.path,
                updatedAt: updated.updatedAt,
                activeErrorCount: count,
                lastErrorMessage: topErr,
                lastBannerError: banner,
                platformErrors: active,
                errorHistory: history,
                cleared: true
            )
        }

        let existing = loadIfExists()
        guard let state = existing else {
            return LiveWallErrorsReport.empty(stateFilePath: fileURL.path)
        }
        let active = state.activePlatformErrors(platform: filter)
        let history = state.normalizedErrorHistory(platform: filter, limit: limit)
        let banner: LiveBannerError? = {
            guard let b = state.lastBannerError else { return nil }
            if let filter, b.platform != filter { return nil }
            return b
        }()
        let topErr: String? = {
            if let banner { return banner.message }
            guard let err = state.lastErrorMessage, !err.isEmpty else { return nil }
            if let filter, !err.lowercased().hasPrefix("[\(filter.rawValue)]") { return nil }
            return err
        }()
        let count = active.isEmpty ? ((banner != nil || topErr != nil) ? 1 : 0) : active.count
        return LiveWallErrorsReport(
            ok: count == 0,
            stateFilePath: fileURL.path,
            updatedAt: state.updatedAt,
            activeErrorCount: count,
            lastErrorMessage: topErr,
            lastBannerError: banner,
            platformErrors: active,
            errorHistory: history,
            cleared: false
        )
    }

    // MARK: - Private File Locking & Atomic Persistence

    private func loadUnlockedIfExists() -> LiveWallState? {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(LiveWallState.self, from: data) else {
            return nil
        }
        return decoded
    }

    private func saveUnlocked(_ state: LiveWallState) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: .atomic)
    }

    private func withFileLock<T>(exclusive: Bool, _ body: () throws -> T) throws -> T {
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lockPath = fileURL.path + ".lock"
        let fd = open(lockPath, O_CREAT | O_RDWR, mode_t(0o600))
        guard fd >= 0 else {
            return try body()
        }
        defer { _ = close(fd) }
        let lockOp = exclusive ? LOCK_EX : LOCK_SH
        while flock(fd, lockOp) != 0 {
            if errno != EINTR { break }
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }
}
