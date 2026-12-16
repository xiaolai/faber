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

/// Shared workspace and capture state persisted at `~/.faber/live-wall-state.json`.
/// Enables AI agents driving `faber live ...` CLI commands to synchronize repo, route,
/// base URL, bundle ID, active platforms, and live PNG frames into Faber Studio's Live Wall
/// with zero manual typing or clicking (Decision #221).
public struct LiveWallState: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = "1.0"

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
    public var remoteHost: String?
    public var activePlatforms: [LivePlatform]?
    public var capturedFrames: [String: LiveWallCapturedFrame]
    public var lastActionMessage: String?
    public var lastErrorMessage: String?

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
        remoteHost: String? = nil,
        activePlatforms: [LivePlatform]? = nil,
        capturedFrames: [String: LiveWallCapturedFrame] = [:],
        lastActionMessage: String? = nil,
        lastErrorMessage: String? = nil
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
        self.remoteHost = remoteHost
        self.activePlatforms = activePlatforms
        self.capturedFrames = capturedFrames
        self.lastActionMessage = lastActionMessage
        self.lastErrorMessage = lastErrorMessage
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
