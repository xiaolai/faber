import Darwin
import FaberProtocol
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

/// Export format for pinned visual issues.
public enum LivePinnedIssueExportFormat: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case json
    case markdown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .json: "JSON"
        case .markdown: "Markdown"
        }
    }
}

/// Normalized `[0, 1]` point on a live surface frame.
public struct LiveNormalizedPoint: Codable, Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
    }

    public var formattedLabel: String {
        String(format: "(%.2f, %.2f)", x, y)
    }
}

/// Visual defect or review annotation pinned onto a live platform surface (shared across CLI & Studio).
public struct LivePinnedIssue: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let routeId: String
    public let platform: LivePlatform
    public let fixture: String
    public let theme: LiveTheme
    public let posture: DevicePosture
    public let normalizedPoint: LiveNormalizedPoint
    public var note: String
    public let createdAt: String

    public init(
        id: UUID = UUID(),
        routeId: String,
        platform: LivePlatform,
        fixture: String,
        theme: LiveTheme,
        posture: DevicePosture,
        normalizedPoint: LiveNormalizedPoint,
        note: String,
        createdAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.routeId = routeId
        self.platform = platform
        self.fixture = fixture
        self.theme = theme
        self.posture = posture
        self.normalizedPoint = normalizedPoint
        self.note = note
        self.createdAt = createdAt
    }
}

/// Structured JSON payload exported by `faber live pins export` / Studio "Export Pinned Issues".
public struct LivePinnedIssuesExportBundle: Codable, Equatable, Sendable {
    public let app: String
    public let exportedAt: String
    public let issueCount: Int
    public let issues: [LivePinnedIssue]

    public init(
        app: String,
        exportedAt: String = ISO8601DateFormatter().string(from: Date()),
        issueCount: Int? = nil,
        issues: [LivePinnedIssue]
    ) {
        self.app = app
        self.exportedAt = exportedAt
        self.issueCount = issueCount ?? issues.count
        self.issues = issues
    }
}

/// Machine-readable report returned by `faber live pins list|add|clear [--json]`.
public struct LivePinsReport: Codable, Equatable, Hashable, Sendable {
    public let readError: String?
    public let ok: Bool
    public let action: String
    public let stateFilePath: String
    public let issueCount: Int
    public let issues: [LivePinnedIssue]

    public init(
        ok: Bool = true,
        action: String,
        stateFilePath: String,
        issues: [LivePinnedIssue],
        readError: String? = nil
    ) {
        self.readError = readError
        self.ok = ok
        self.action = action
        self.stateFilePath = stateFilePath
        self.issueCount = issues.count
        self.issues = issues
    }
}

/// Pure deterministic formatter for exporting Pinned Issues as JSON or Markdown fix briefs.
public enum LivePinnedIssueExporter {
    public static func exportJSON(app: String, issues: [LivePinnedIssue]) -> String {
        let bundle = LivePinnedIssuesExportBundle(
            app: app,
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            issueCount: issues.count,
            issues: issues
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(bundle),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    public static func exportMarkdown(app: String, issues: [LivePinnedIssue]) -> String {
        var lines: [String] = [
            "# Faber Live Wall Fix Brief — \(app)",
            "",
            "- Pinned issues: \(issues.count)",
            "",
        ]
        if issues.isEmpty {
            lines.append("_No pinned issues recorded._")
            return lines.joined(separator: "\n")
        }

        for (index, issue) in issues.enumerated() {
            let num = index + 1
            let noteText = issue.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "(no note)"
                : issue.note.trimmingCharacters(in: .whitespacesAndNewlines)
            lines.append("## #\(num) `\(issue.routeId)` on `\(issue.platform.rawValue)`")
            lines.append("- **Fixture:** \(issue.fixture)")
            lines.append("- **Theme:** \(issue.theme.rawValue)")
            lines.append("- **Posture:** \(issue.posture.rawValue)")
            lines.append("- **Normalized Point:** \(issue.normalizedPoint.formattedLabel)")
            lines.append("- **Note:** \(noteText)")
            lines.append("")
        }
        return lines.joined(separator: "\n")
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
public struct WorkbenchDiagnostics: Codable, Equatable, Hashable, Sendable {
    // A log query cannot certify that a route can be opened or rendered.
    public let verification: String
    public let since: String
    public let errorCount: Int
    public let warningCount: Int
    public let recent: [FaberLogEntry]

    public init(directory: URL, platform: LivePlatform? = nil, limit: Int = 20) {
        let cutoff = Date().addingTimeInterval(-3600)
        let entries = FaberErrorLog.read(level: .warn, since: cutoff, limit: .max, directory: directory).filter { entry in
            guard let platform else { return true }
            let id = (entry.platform ?? entry.sessionId ?? "").lowercased()
            return id == platform.rawValue || id.hasPrefix(platform.rawValue + "-")
        }
        verification = "notRun"
        since = FaberErrorLog.formatTimestamp(cutoff)
        errorCount = entries.filter { $0.level == .error }.count
        warningCount = entries.count - errorCount
        recent = Array(entries.suffix(max(0, limit)))
    }
}

public struct LiveWallErrorsReport: Codable, Equatable, Hashable, Sendable {
    public let workbench: WorkbenchDiagnostics?
    public let readError: String?
    public let ok: Bool
    public let stateFilePath: String
    public let updatedAt: String?
    public let activeErrorCount: Int
    public let recentErrorCount1h: Int
    public let recentWarningCount1h: Int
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
        recentErrorCount1h: Int? = nil,
        recentWarningCount1h: Int? = nil,
        lastErrorMessage: String? = nil,
        lastBannerError: LiveBannerError? = nil,
        platformErrors: [LiveWallActivePlatformError] = [],
        errorHistory: [LiveErrorHistoryEntry] = [],
        cleared: Bool = false,
        workbench: WorkbenchDiagnostics? = nil,
        readError: String? = nil
    ) {
        self.readError = readError
        self.workbench = workbench
        self.recentErrorCount1h = recentErrorCount1h ?? workbench?.errorCount ?? 0
        self.recentWarningCount1h = recentWarningCount1h ?? workbench?.warningCount ?? 0
        self.ok = ok && (workbench?.errorCount ?? 0) == 0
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
    public let readError: String?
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
        activeErrorCount: Int,
        readError: String? = nil
    ) {
        self.readError = readError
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
    public static let maxErrorHistoryCount = LiveWallPolicy.history(.max)

    public var schemaVersion: String
    public var updatedAt: String
    public var repoPath: String?
    public var manifestPath: String?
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
    public var activeGUIErrors: [String: LiveBannerError]?
    public var errorHistory: [LiveErrorHistoryEntry]?
    public var pinnedIssues: [LivePinnedIssue]?
    public var runtimeCapabilities: [String: RuntimeCapability]?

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
        errorHistory: [LiveErrorHistoryEntry]? = nil,
        pinnedIssues: [LivePinnedIssue]? = nil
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
        self.pinnedIssues = pinnedIssues
    }

    func matchesManifest(root: URL, source: URL) -> Bool {
        AdapterWorkflow.manifestMatch(root: repoPath == root.path, saved: manifestPath != nil,
            exact: manifestPath == source.path, standard: source.path == RouteManifest.manifestURL(inRepo: root).path)
    }

    mutating func bindManifest(at path: String?) {
        guard let path = LiveSessionStore.normalizedOptional(path) else { return }
        let location = LiveWallPolicy.location(URL(fileURLWithPath: path))
        switch AdapterWorkflow.manifestBind(provided: true, direct: location.source != nil,
                                            same: repoPath == location.root.path) {
        case .retain: return
        case .direct, .directory:
            repoPath = location.root.path
            manifestPath = location.source?.path
        }
    }

    public func normalizedPinnedIssues(platform filter: LivePlatform? = nil) -> [LivePinnedIssue] {
        (pinnedIssues ?? []).filter { LiveWallPolicy.matches(filter, $0.platform) }
    }

    public mutating func addPinnedIssue(_ issue: LivePinnedIssue) {
        var list = pinnedIssues ?? []
        list.append(issue)
        pinnedIssues = list
        ensurePlatformVisible(issue.platform)
    }

    public mutating func clearPinnedIssues(platform filter: LivePlatform? = nil) {
        pinnedIssues = (pinnedIssues ?? []).filter { !LiveWallPolicy.matches(filter, $0.platform) }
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
            guard LiveWallPolicy.matches(filter, p) else { return nil }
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
        Array((errorHistory ?? []).reversed().lazy
            .filter { LiveWallPolicy.matches(filter, $0.platform) }
            .prefix(LiveWallPolicy.history(limit)))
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
        let effect = LiveWallPolicy.record(trimmed, platform: platform != nil, frame: updateFrameError)
        guard effect != .ignore else { return }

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
        errorHistory = Array(history.suffix(LiveWallPolicy.history(history.count)))

        if effect == .frame, let platform {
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

    private mutating func clearFrames(platform: LivePlatform?, explicit: Bool) {
        for (key, existing) in capturedFrames where LiveWallPolicy.matches(platform?.rawValue, key) {
            switch LiveWallPolicy.clearFrame(failed: existing.error != nil, path: existing.path,
                                             bytes: existing.bytes, explicit: explicit) {
            case .keep: continue
            case .restore:
                capturedFrames[key] = LiveWallCapturedFrame(
                    platform: existing.platform, path: existing.path, routeId: existing.routeId,
                    theme: existing.theme, fixture: existing.fixture, bytes: existing.bytes,
                    capturedAt: existing.capturedAt, source: existing.source)
            case .remove:
                capturedFrames.removeValue(forKey: key)
            }
        }
    }

    public mutating func clearPlatformError(_ platform: LivePlatform, actionMessage: String? = nil) {
        clearFrames(platform: platform, explicit: false)
        clearBannerErrorIfMatching(platform: platform)
        if let actionMessage { lastActionMessage = actionMessage }
    }

    public mutating func clearBannerErrorIfMatching(platform: LivePlatform?) {
        guard LiveWallPolicy.dismiss(platform: platform?.rawValue, structured: lastBannerError != nil,
            same: lastBannerError?.platform == platform, empty: activePlatformErrors().isEmpty,
            legacy: lastErrorMessage) else { return }
        lastBannerError = nil
        lastErrorMessage = nil
    }

    public mutating func clearErrors(platform filter: LivePlatform? = nil) {
        clearFrames(platform: filter, explicit: filter != nil)
        clearBannerErrorIfMatching(platform: filter)
        errorHistory = (errorHistory ?? []).filter { !LiveWallPolicy.matches(filter, $0.platform) }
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
        FaberPaths.liveWallStateFileURL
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

    /// A failed adapter acknowledgement must be visible to CLI readers even when the transport succeeded.
    func acknowledge(_ receipt: LiveActionReceipt, source: String) throws -> AdapterWorkflow.EffectStatus {
        let effect = AdapterWorkflow.effectStatus(ok: receipt.ok, studio: source == "studio")
        if effect == .report {
            try update { state in
                state.recordError(platform: receipt.platform, source: source, action: receipt.action,
                                  message: receipt.detail.isEmpty ? "Action was not acknowledged." : receipt.detail)
            }
        }
        return effect
    }

    public func readIfPresent() throws -> LiveWallState? {
        lock.lock()
        defer { lock.unlock() }
        return try withFileLock(exclusive: false) { try loadUnlockedIfExists() }
    }

    public func loadIfExists() -> LiveWallState? {
        try? readIfPresent()
    }

    public func load() -> LiveWallState {
        loadIfExists() ?? LiveWallState()
    }

    public func save(_ state: LiveWallState) throws {
        lock.lock()
        defer { lock.unlock() }
        try withFileLock(exclusive: true) {
            _ = try loadUnlockedIfExists()
            try saveUnlocked(state)
        }
    }

    @discardableResult
    public func update(_ mutate: (inout LiveWallState) throws -> Void) throws -> LiveWallState {
        lock.lock()
        defer { lock.unlock() }
        return try withFileLock(exclusive: true) {
            var state = try loadUnlockedIfExists() ?? LiveWallState()
            let priorRoot = state.repoPath
            let priorSource = state.manifestPath
            try mutate(&state)
            if priorRoot != state.repoPath, priorSource == state.manifestPath { state.manifestPath = nil }
            state.updatedAt = ISO8601DateFormatter().string(from: Date())
            try saveUnlocked(state)
            return state
        }
    }

    /// Reads the shared Live Wall state immediately from local disk with zero SSH or adapter probes.
    public func stateReport() -> LiveWallStateReport {
        do {
            let existing = try readIfPresent()
            let state = existing ?? LiveWallState()
            let count = LiveWallPolicy.activeErrors(platforms: state.activePlatformErrors().count,
                banner: state.lastBannerError != nil, legacy: state.lastErrorMessage)
            return LiveWallStateReport(ok: true, exists: existing != nil,
                stateFilePath: fileURL.path, state: state, activeErrorCount: count)
        } catch {
            let message = error.localizedDescription
            return LiveWallStateReport(ok: false, exists: FileManager.default.fileExists(atPath: fileURL.path),
                stateFilePath: fileURL.path, state: LiveWallState(lastErrorMessage: message),
                activeErrorCount: 1, readError: message)
        }
    }

    /// Reads (or clears) active per-platform errors, top-level banner error, and recent error history from disk.
    public func errorsReport(
        platform filter: LivePlatform? = nil,
        limit: Int = LiveWallState.maxErrorHistoryCount,
        clear: Bool = false
    ) throws -> LiveWallErrorsReport {
        // Custom wall paths represent a separate store. Never mix an isolated
        // project or test with unrelated diagnostics from the default profile.
        let logs = fileURL.deletingLastPathComponent().appendingPathComponent("logs")
        let diagnostics = WorkbenchDiagnostics(directory: logs, platform: filter, limit: limit)
        let state: LiveWallState
        do {
            if clear {
                state = try update { $0.clearErrors(platform: filter) }
            } else if let existing = try readIfPresent() {
                state = existing
            } else {
                return LiveWallErrorsReport(ok: true, stateFilePath: fileURL.path,
                    activeErrorCount: 0, workbench: diagnostics)
            }
        } catch {
            return LiveWallErrorsReport(ok: false, stateFilePath: fileURL.path, activeErrorCount: 1,
                lastErrorMessage: error.localizedDescription, workbench: diagnostics, readError: error.localizedDescription)
        }
        let active = state.activePlatformErrors(platform: filter)
        let history = state.normalizedErrorHistory(platform: filter, limit: limit)
        let banner: LiveBannerError? = {
            guard let b = state.lastBannerError else { return nil }
            guard LiveWallPolicy.matches(filter, b.platform) else { return nil }
            return b
        }()
        let topErr: String? = {
            if let banner { return banner.message }
            guard let err = state.lastErrorMessage, !err.isEmpty else { return nil }
            guard LiveWallPolicy.dismiss(platform: filter?.rawValue, structured: false, same: false,
                empty: false, legacy: err) else { return nil }
            return err
        }()
        let count = LiveWallPolicy.activeErrors(platforms: active.count, banner: banner != nil, legacy: topErr)
        return LiveWallErrorsReport(
            ok: count == 0,
            stateFilePath: fileURL.path,
            updatedAt: state.updatedAt,
            activeErrorCount: count,
            lastErrorMessage: topErr,
            lastBannerError: banner,
            platformErrors: active,
            errorHistory: history,
            cleared: clear,
            workbench: diagnostics
        )
    }

    /// Reads ONLY active errors from `live-wall-state.json` without scanning JSONL logs on disk.
    /// Used by O(1) hot paths such as `daemon.health` and `faber status`.
    public func activeErrorsOnly(platform filter: LivePlatform? = nil, limit: Int = 10) -> LiveWallErrorsReport {
        let state: LiveWallState
        do {
            if let existing = try readIfPresent() {
                state = existing
            } else {
                return LiveWallErrorsReport(ok: true, stateFilePath: fileURL.path, activeErrorCount: 0)
            }
        } catch {
            return LiveWallErrorsReport(
                ok: false,
                stateFilePath: fileURL.path,
                activeErrorCount: 1,
                lastErrorMessage: error.localizedDescription,
                readError: error.localizedDescription
            )
        }
        let active = state.activePlatformErrors(platform: filter)
        let history = state.normalizedErrorHistory(platform: filter, limit: limit)
        let banner: LiveBannerError? = {
            guard let b = state.lastBannerError else { return nil }
            guard LiveWallPolicy.matches(filter, b.platform) else { return nil }
            return b
        }()
        let topErr: String? = {
            if let banner { return banner.message }
            guard let err = state.lastErrorMessage, !err.isEmpty else { return nil }
            guard LiveWallPolicy.dismiss(platform: filter?.rawValue, structured: false, same: false,
                empty: false, legacy: err) else { return nil }
            return err
        }()
        let count = LiveWallPolicy.activeErrors(platforms: active.count, banner: banner != nil, legacy: topErr)
        return LiveWallErrorsReport(
            ok: count == 0,
            stateFilePath: fileURL.path,
            updatedAt: state.updatedAt,
            activeErrorCount: count,
            lastErrorMessage: topErr,
            lastBannerError: banner,
            platformErrors: active,
            errorHistory: history,
            cleared: false,
            workbench: nil
        )
    }

    /// Reads pinned visual issues from `live-wall-state.json`.
    public func pinsReport(platform filter: LivePlatform? = nil) -> LivePinsReport {
        do {
            let issues = try readIfPresent()?.normalizedPinnedIssues(platform: filter) ?? []
            return LivePinsReport(ok: true, action: "list", stateFilePath: fileURL.path, issues: issues)
        } catch {
            return LivePinsReport(ok: false, action: "list", stateFilePath: fileURL.path,
                                  issues: [], readError: error.localizedDescription)
        }
    }

    /// Persists a newly pinned visual issue into `live-wall-state.json`.
    @discardableResult
    public func addPinnedIssue(_ issue: LivePinnedIssue) throws -> LivePinsReport {
        let updated = try update { state in
            state.addPinnedIssue(issue)
            state.lastActionMessage = "Pinned issue on \(issue.platform.rawValue) (\(issue.routeId))"
        }
        return LivePinsReport(
            ok: true,
            action: "add",
            stateFilePath: fileURL.path,
            issues: updated.normalizedPinnedIssues(platform: nil)
        )
    }

    /// Clears pinned issues (all or filtered by platform) in `live-wall-state.json`.
    @discardableResult
    public func clearPinnedIssues(platform filter: LivePlatform? = nil) throws -> LivePinsReport {
        let updated = try update { state in
            state.clearPinnedIssues(platform: filter)
            state.lastActionMessage = filter.map { "Cleared pinned issues on \($0.rawValue)" } ?? "Cleared all pinned issues"
        }
        return LivePinsReport(
            ok: true,
            action: "clear",
            stateFilePath: fileURL.path,
            issues: updated.normalizedPinnedIssues(platform: nil)
        )
    }

    // MARK: - Private File Locking & Atomic Persistence

    private var atomicStore: AtomicLockedJSONStore<LiveWallState> {
        AtomicLockedJSONStore<LiveWallState>(
            fileURL: fileURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
    }

    private func loadUnlockedIfExists() throws -> LiveWallState? {
        let data: Data?
        do {
            data = try atomicStore.readDataUnlocked()
        } catch AtomicStoreError.symlinkDisallowed(let path) {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError, userInfo: [
                NSLocalizedDescriptionKey: "Symbolic link disallowed at Live Wall state '\(path)'."
            ])
        } catch AtomicStoreError.notRegularFile(let path) {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError, userInfo: [
                NSLocalizedDescriptionKey: "Live Wall state '\(path)' is not a regular file."
            ])
        }
        let decoded = data.flatMap { try? JSONDecoder().decode(LiveWallState.self, from: $0) }
        switch LiveWallPolicy.read(absent: data == nil, decoded: decoded != nil,
                                   supported: decoded?.schemaVersion == LiveWallState.currentSchemaVersion) {
        case .missing: return nil
        case .existing: return decoded
        case .reject:
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError, userInfo: [
                NSLocalizedDescriptionKey: "Invalid or unsupported Live Wall state at \(fileURL.path). The file was preserved."
            ])
        }
    }

    private func saveUnlocked(_ state: LiveWallState) throws {
        try atomicStore.writeUnlocked(state)
    }

    private func withFileLock<T>(exclusive: Bool, _ body: () throws -> T) throws -> T {
        try atomicStore.withLock(exclusive: exclusive, body)
    }

    // MARK: - GUI Error Mirroring (No Test Pollution)

    /// Returns the default `LiveWallStateStore` for GUI error mirroring, or `nil` inside test runs
    /// unless `FABER_HOME` is explicitly isolated so tests never pollute `~/.faber/live-wall-state.json`.
    public static func defaultForGUIErrorMirror() -> LiveWallStateStore? {
        if FaberEnvironment.isTestProcess {
            let envHome = ProcessInfo.processInfo.environment["FABER_HOME"]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !envHome.isEmpty else { return nil }
        }
        return LiveWallStateStore(fileURL: defaultFileURL)
    }

    /// Mirrors an active GUI error message into `live-wall-state.json` (or clears the matching GUI error).
    /// Retains active GUI errors per action so clearing one action restores any other unresolved GUI error.
    /// Never overwrites CLI errors.
    @discardableResult
    public func mirrorGUIError(action: String, message: String?) -> Bool {
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let trimmed, !trimmed.isEmpty {
                if let existing = loadIfExists(),
                   existing.activeGUIErrors?[action]?.message == trimmed,
                   existing.lastBannerError?.source == "gui",
                   existing.lastBannerError?.action == action,
                   existing.lastBannerError?.message == trimmed {
                    return true
                }
                _ = try update { state in
                    let now = ISO8601DateFormatter().string(from: Date())
                    var guiErrors = state.activeGUIErrors ?? [:]
                    let banner = LiveBannerError(
                        message: trimmed,
                        platform: nil,
                        source: "gui",
                        action: action,
                        timestamp: now
                    )
                    guiErrors[action] = banner
                    state.activeGUIErrors = guiErrors
                    if let current = state.lastBannerError, current.source != "gui" {
                        // Preserve an unresolved CLI banner; still record the GUI error in activeGUIErrors + history.
                        var history = state.errorHistory ?? []
                        history.append(LiveErrorHistoryEntry(
                            timestamp: now,
                            platform: nil,
                            source: "gui",
                            action: action,
                            message: trimmed
                        ))
                        state.errorHistory = Array(history.suffix(LiveWallPolicy.history(history.count)))
                    } else {
                        state.recordError(
                            platform: nil,
                            source: "gui",
                            action: action,
                            message: trimmed,
                            updateFrameError: false,
                            timestamp: now
                        )
                    }
                }
            } else {
                guard let existing = loadIfExists(),
                      (existing.activeGUIErrors?[action] != nil
                       || (existing.lastBannerError?.source == "gui" && existing.lastBannerError?.action == action)) else {
                    return true
                }
                _ = try update { state in
                    var guiErrors = state.activeGUIErrors ?? [:]
                    guiErrors.removeValue(forKey: action)
                    state.activeGUIErrors = guiErrors.isEmpty ? nil : guiErrors
                    if state.lastBannerError?.source == "gui", state.lastBannerError?.action == action {
                        if let historyMatch = (state.errorHistory ?? []).reversed().first(where: {
                            $0.source == "gui" && guiErrors[$0.action] != nil
                        }), let remaining = guiErrors[historyMatch.action] {
                            state.lastBannerError = remaining
                            state.lastErrorMessage = remaining.message
                        } else if let remaining = guiErrors.values.sorted(by: { $0.timestamp > $1.timestamp }).first {
                            state.lastBannerError = remaining
                            state.lastErrorMessage = remaining.message
                        } else {
                            state.lastBannerError = nil
                            state.lastErrorMessage = nil
                        }
                    }
                }
            }
            return true
        } catch {
            return false
        }
    }
}
