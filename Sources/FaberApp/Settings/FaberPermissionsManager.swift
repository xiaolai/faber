import AppKit
import ApplicationServices
import CoreGraphics
import FaberProtocol
import Foundation
import Observation

// MARK: - macOS System Permission Model (Direct Host-Window Mode)

enum FaberSystemPermissionID: String, CaseIterable, Identifiable, Sendable, Hashable {
    case accessibility
    case screenRecording

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen Recording"
        }
    }

    var benefitCopy: String {
        switch self {
        case .accessibility:
            "Inspect macOS app element hierarchies and measure hit targets in Host-Window Mode."
        case .screenRecording:
            "Capture live macOS host windows for Focus, Compare, and Review diffs."
        }
    }

    var symbolName: String {
        switch self {
        case .accessibility: "accessibility"
        case .screenRecording: "rectangle.dashed.badge.record"
        }
    }

    var systemSettingsURLString: String {
        switch self {
        case .accessibility:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        }
    }
}

enum FaberPermissionStatus: String, Equatable, Sendable {
    case granted
    case notGranted
    case notApplicableInSandbox

    var displayLabel: String {
        switch self {
        case .granted: "Granted"
        case .notGranted: "Not Granted"
        case .notApplicableInSandbox: "N/A (App Sandbox)"
        }
    }

    var isGranted: Bool {
        self == .granted
    }
}

// MARK: - Persisted Project Folder Bookmark Entry

struct GrantedProjectFolder: Identifiable, Equatable, Sendable {
    let id: String
    let path: String
    let displayName: String
    let isReadable: Bool
    let isStale: Bool
    let addedAt: Date
}

private struct StoredFolderBookmark: Codable, Equatable {
    let id: String
    let path: String
    let displayName: String
    let bookmarkData: Data
    let addedAt: Date
}

// MARK: - Companion Runtime Status

enum CompanionRuntimeStatus: Equatable, Sendable {
    case unknown
    case checking
    case connected(version: String?, activeSessions: Int)
    case offline(detail: String)
    case sandboxedGuidance

    var badgeLabel: String {
        switch self {
        case .unknown: "Not Checked"
        case .checking: "Checking…"
        case .connected: "Connected"
        case .offline: "Offline"
        case .sandboxedGuidance: "Companion CLI"
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

// MARK: - Faber Permissions & Security-Scoped Bookmark Manager

@Observable
@MainActor
final class FaberPermissionsManager {
    static let folderBookmarksStorageKey = "faber.permissions.projectFolderBookmarks"

    private(set) var grantedFolders: [GrantedProjectFolder] = []
    private(set) var systemPermissions: [FaberSystemPermissionID: FaberPermissionStatus] = [:]
    private(set) var isRefreshingPermissions: Bool = false
    private(set) var lastErrorMessage: String?
    private(set) var companionStatus: CompanionRuntimeStatus = WorkbenchMode.isAppStoreBuild ? .sandboxedGuidance : .unknown

    private let userDefaults: UserDefaults
    private var activeSecurityScopedURLs: [String: URL] = [:]

    /// Optional status probe overrides for deterministic unit tests.
    private let accessibilityStatusProvider: @Sendable () -> Bool
    private let screenRecordingStatusProvider: @Sendable () -> Bool

    init(
        userDefaults: UserDefaults = .standard,
        accessibilityStatusProvider: (@Sendable () -> Bool)? = nil,
        screenRecordingStatusProvider: (@Sendable () -> Bool)? = nil
    ) {
        self.userDefaults = userDefaults
        self.accessibilityStatusProvider = accessibilityStatusProvider ?? { AXIsProcessTrusted() }
        self.screenRecordingStatusProvider = screenRecordingStatusProvider ?? { CGPreflightScreenCaptureAccess() }

        for perm in FaberSystemPermissionID.allCases {
            systemPermissions[perm] = WorkbenchMode.isAppStoreBuild ? .notApplicableInSandbox : .notGranted
        }

        restoreGrantedFolders()
        refreshSystemPermissions()
    }

    // MARK: - Project Folder Access (Security-Scoped Bookmarks)

    /// Persists a security-scoped bookmark for `url` (directory) and keeps security-scoped access active.
    @discardableResult
    func grantFolderAccess(for url: URL) -> GrantedProjectFolder? {
        lastErrorMessage = nil
        let folderURL = Self.resolveDirectoryURL(from: url)
        let standardizedPath = folderURL.standardizedFileURL.path

        let accessed = folderURL.startAccessingSecurityScopedResource()
        if accessed {
            activeSecurityScopedURLs[standardizedPath] = folderURL
        }

        let bookmarkData: Data
        do {
            bookmarkData = try folderURL.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            // Fallback to standard bookmark when running outside an entitled app bundle (e.g. `swift test`).
            do {
                bookmarkData = try folderURL.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                let msg = "Could not persist bookmark for \(folderURL.lastPathComponent): \(error.localizedDescription)"
                lastErrorMessage = msg
                FaberErrorLog.log(
                    level: .warn,
                    source: .app,
                    component: "permissions",
                    message: msg
                )
                return nil
            }
        }

        var stored = loadStoredBookmarks()
        stored.removeAll { $0.path == standardizedPath }
        let entry = StoredFolderBookmark(
            id: standardizedPath,
            path: standardizedPath,
            displayName: folderURL.lastPathComponent.isEmpty ? standardizedPath : folderURL.lastPathComponent,
            bookmarkData: bookmarkData,
            addedAt: Date()
        )
        stored.insert(entry, at: 0)
        saveStoredBookmarks(stored)
        restoreGrantedFolders()
        return grantedFolders.first(where: { $0.path == standardizedPath })
    }

    /// Resolves and activates the persisted bookmark for `path` (if any), returning the accessible URL.
    func resolveBookmarkedURL(for path: String) -> URL? {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        if let active = activeSecurityScopedURLs[normalized] {
            return active
        }
        let stored = loadStoredBookmarks()
        guard let match = stored.first(where: { $0.path == normalized }) else {
            return nil
        }
        var isStale = false
        guard let resolved = (try? URL(
            resolvingBookmarkData: match.bookmarkData,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )) ?? (try? URL(
            resolvingBookmarkData: match.bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )) else {
            return nil
        }
        if resolved.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs[normalized] = resolved
        }
        if isStale {
            _ = grantFolderAccess(for: resolved)
        }
        return resolved
    }

    /// Revokes access and removes the persisted security-scoped bookmark for `folderID` (standardized path).
    func revokeFolderAccess(id folderID: String) {
        if let active = activeSecurityScopedURLs.removeValue(forKey: folderID) {
            active.stopAccessingSecurityScopedResource()
        }
        var stored = loadStoredBookmarks()
        stored.removeAll { $0.id == folderID || $0.path == folderID }
        saveStoredBookmarks(stored)
        restoreGrantedFolders()
    }

    /// Re-validates all persisted security-scoped bookmarks and updates live readable status.
    func restoreGrantedFolders() {
        let stored = loadStoredBookmarks()
        var refreshedStored: [StoredFolderBookmark] = []
        var items: [GrantedProjectFolder] = []
        var needsSave = false

        for entry in stored {
            var isStale = false
            var resolvedURL: URL?
            if let scoped = try? URL(
                resolvingBookmarkData: entry.bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                resolvedURL = scoped
            } else if let plain = try? URL(
                resolvingBookmarkData: entry.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                resolvedURL = plain
            }

            let targetURL = resolvedURL ?? URL(fileURLWithPath: entry.path, isDirectory: true)
            let path = targetURL.standardizedFileURL.path
            if activeSecurityScopedURLs[path] == nil, targetURL.startAccessingSecurityScopedResource() {
                activeSecurityScopedURLs[path] = targetURL
            }

            var isDir: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            let readable = exists && FileManager.default.isReadableFile(atPath: path)

            var updatedEntry = entry
            if isStale, let freshData = try? targetURL.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                updatedEntry = StoredFolderBookmark(
                    id: path,
                    path: path,
                    displayName: targetURL.lastPathComponent.isEmpty ? path : targetURL.lastPathComponent,
                    bookmarkData: freshData,
                    addedAt: entry.addedAt
                )
                needsSave = true
            }
            refreshedStored.append(updatedEntry)
            items.append(
                GrantedProjectFolder(
                    id: updatedEntry.id,
                    path: path,
                    displayName: updatedEntry.displayName,
                    isReadable: readable,
                    isStale: isStale,
                    addedAt: updatedEntry.addedAt
                )
            )
        }

        if needsSave {
            saveStoredBookmarks(refreshedStored)
        }
        grantedFolders = items
    }

    /// Presents a native `NSOpenPanel` to grant folder access and persist its security-scoped bookmark.
    @discardableResult
    func presentAddFolderPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Grant Project Folder Access"
        panel.message = "Choose a project folder containing faber.yaml so Faber Review can audit design tokens, assets, and review artifacts."
        panel.prompt = "Grant Access"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else {
            return nil
        }
        _ = grantFolderAccess(for: url)
        return url
    }

    // MARK: - macOS System Permissions (Direct Host-Window Mode)

    func status(for id: FaberSystemPermissionID) -> FaberPermissionStatus {
        if WorkbenchMode.isAppStoreBuild {
            return .notApplicableInSandbox
        }
        return systemPermissions[id] ?? .notGranted
    }

    func refreshSystemPermissions() {
        isRefreshingPermissions = true
        defer { isRefreshingPermissions = false }

        if WorkbenchMode.isAppStoreBuild {
            for perm in FaberSystemPermissionID.allCases {
                systemPermissions[perm] = .notApplicableInSandbox
            }
            return
        }

        let axGranted = accessibilityStatusProvider()
        let screenGranted = screenRecordingStatusProvider()
        systemPermissions[.accessibility] = axGranted ? .granted : .notGranted
        systemPermissions[.screenRecording] = screenGranted ? .granted : .notGranted
    }

    func requestSystemPermission(_ id: FaberSystemPermissionID) {
        #if DirectStudio && !FABER_APP_STORE
        switch id {
        case .accessibility:
            let promptKey = "AXTrustedCheckOptionPrompt" as CFString
            let options = [promptKey: kCFBooleanTrue] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        }
        refreshSystemPermissions()
        #else
        // App Store sandbox builds never request host TCC permissions.
        _ = id
        #endif
    }

    func openSystemSettings(for id: FaberSystemPermissionID) {
        guard let url = URL(string: id.systemSettingsURLString) else { return }
        NSWorkspace.shared.open(url)
    }

    func revealAppInFinder(appBundleURL: URL = Bundle.main.bundleURL) {
        NSWorkspace.shared.activateFileViewerSelecting([appBundleURL])
    }

    func revealFolderInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Companion Runtime (`review.faber.daemon`)

    func refreshCompanionStatus(using daemonClient: any AppDaemonBridgeProtocol) async {
        if WorkbenchMode.isAppStoreBuild {
            companionStatus = .sandboxedGuidance
            return
        }
        companionStatus = .checking
        do {
            let health = try await daemonClient.health()
            companionStatus = .connected(
                version: health.version,
                activeSessions: health.sessionsCount ?? 0
            )
        } catch {
            companionStatus = .offline(detail: error.localizedDescription)
        }
    }

    // MARK: - Persistence Helpers

    private static func resolveDirectoryURL(from url: URL) -> URL {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return url.standardizedFileURL
        }
        if url.lastPathComponent == "faber.routes.json" {
            return url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
        }
        return url.deletingLastPathComponent().standardizedFileURL
    }

    private func loadStoredBookmarks() -> [StoredFolderBookmark] {
        guard let data = userDefaults.data(forKey: Self.folderBookmarksStorageKey),
              let decoded = try? JSONDecoder().decode([StoredFolderBookmark].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveStoredBookmarks(_ entries: [StoredFolderBookmark]) {
        if let encoded = try? JSONEncoder().encode(entries) {
            userDefaults.set(encoded, forKey: Self.folderBookmarksStorageKey)
        }
    }
}
