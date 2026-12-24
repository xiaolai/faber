import Darwin
import FaberProtocol
import Foundation

public struct WorkbenchStateRecord: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var seq: UInt64
    public var manifestPath: String
    public var projectId: String?
    public var projectName: String?
    public var workspace: String?
    public var lens: String?
    public var updatedAt: String
    public var source: String
    public var requestId: String

    public init(
        schemaVersion: Int = 1,
        seq: UInt64,
        manifestPath: String,
        projectId: String? = nil,
        projectName: String? = nil,
        workspace: String? = nil,
        lens: String? = nil,
        updatedAt: String = ISO8601DateFormatter().string(from: Date()),
        source: String,
        requestId: String = UUID().uuidString
    ) {
        self.schemaVersion = schemaVersion
        self.seq = seq
        self.manifestPath = manifestPath
        self.projectId = projectId
        self.projectName = projectName
        self.workspace = workspace
        self.lens = lens
        self.updatedAt = updatedAt
        self.source = source
        self.requestId = requestId
    }
}

public enum WorkbenchStateStoreError: Error, LocalizedError, Equatable, Sendable {
    case invalidWorkspace(String)
    case invalidLens(String)
    case invalidManifestPath(String)
    case tempManifestDisallowed(String)
    case corruptState(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidWorkspace(let value):
            return "Invalid workspace '\(value)'. Expected: workbench or designAtlas."
        case .invalidLens(let value):
            return "Invalid lens '\(value)'. Expected: focus, compare, review, or icon."
        case .invalidManifestPath(let value):
            return "Invalid manifest path '\(value)'."
        case .tempManifestDisallowed(let value):
            return "Refused to write temporary directory manifest '\(value)' into workbench-state.json."
        case .corruptState(let detail):
            return "Corrupt workbench state: \(detail)"
        case .ioFailed(let detail):
            return "Workbench state I/O failed: \(detail)"
        }
    }
}

/// Identifies which layer requested a `workbench-state.json` mutation to keep the
/// single-writer `faberd` ownership contract explicit across CLI, daemon, and GUI.
public enum WorkbenchStateWriteOwner: String, Sendable {
    case daemon
    case statelessFallback = "stateless-fallback"
    case guiLocal = "gui-local"
}

/// Profile-isolated atomic store backing live Workbench project switching across CLI, MCP, daemon, and GUI.
public enum WorkbenchStateStore {
    @TaskLocal public static var profileStateOverrideURL: URL?

    public static let fileName = "workbench-state.json"
    public static let lockFileName = "workbench-state.lock"
    public static let validWorkspaces: Set<String> = ["workbench", "designAtlas"]
    public static let validLenses: Set<String> = ["focus", "compare", "review", "icon"]

    public static var defaultURL: URL {
        if let profileStateOverrideURL {
            return profileStateOverrideURL
        }
        return FaberRuntimeProfile.current.dataDir.appendingPathComponent(fileName, isDirectory: false)
    }

    public static func withProfileStateOverride<T>(_ url: URL, _ body: () throws -> T) rethrows -> T {
        try $profileStateOverrideURL.withValue(url, operation: body)
    }

    public static func lockURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(lockFileName, isDirectory: false)
    }

    public static func validate(workspace: String?, lens: String?) throws {
        if let workspace, !validWorkspaces.contains(workspace) {
            throw WorkbenchStateStoreError.invalidWorkspace(workspace)
        }
        if let lens, !validLenses.contains(lens) {
            throw WorkbenchStateStoreError.invalidLens(lens)
        }
    }

    /// Returns `true` when `path` resides under a temporary directory (`/var/folders/.../T/`, `/tmp/`, etc.).
    public static func isTempManifestPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        let prefixes = ["/tmp/", "/private/tmp/"]
        if prefixes.contains(where: { standardized.hasPrefix($0) }) || standardized == "/tmp" || standardized == "/private/tmp" {
            return true
        }
        if (standardized.hasPrefix("/var/folders/") || standardized.hasPrefix("/private/var/folders/")),
           standardized.contains("/T/") {
            return true
        }
        let nsTemp = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path
        if !nsTemp.isEmpty {
            let normalizedTemp = nsTemp.hasSuffix("/") ? nsTemp : nsTemp + "/"
            if standardized.hasPrefix(normalizedTemp) {
                return true
            }
        }
        return false
    }

    private static func isUnisolatedRealDefaultURL(_ url: URL) -> Bool {
        if profileStateOverrideURL != nil { return false }
        if let envHome = ProcessInfo.processInfo.environment["FABER_HOME"],
           !envHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        let realDefault = FaberRuntimeProfile.current.dataDir
            .appendingPathComponent(fileName, isDirectory: false)
            .standardizedFileURL.path
        return url.standardizedFileURL.path == realDefault
    }

    /// Startup guard: returns `nil` and discards the persisted record cleanly if it points
    /// to a temporary directory or a missing manifest path (unless `FABER_ALLOW_TEMP_MANIFEST=1`).
    /// Startup guard: returns `nil` and discards the persisted record cleanly if it points
    /// to a temporary directory or a missing manifest path (unless `allowTemp` or `FABER_ALLOW_TEMP_MANIFEST=1`).
    public static func readValidForStartup(
        from url: URL = defaultURL,
        source: FaberLogSource = .app,
        discardStale: Bool = false,
        allowTemp: Bool? = nil
    ) -> WorkbenchStateRecord? {
        guard let record = try? readIfPresent(from: url) else {
            return nil
        }
        let permitTemp = allowTemp ?? (ProcessInfo.processInfo.environment["FABER_ALLOW_TEMP_MANIFEST"] == "1")
        let isTemp = !permitTemp && isTempManifestPath(record.manifestPath)
        let exists = FileManager.default.fileExists(atPath: record.manifestPath)
        if isTemp || !exists {
            FaberErrorLog.log(
                level: .warn,
                source: source,
                component: "workbench.state",
                message: "Discarded stale workbench-state record (temp=\(isTemp), exists=\(exists)): \(record.manifestPath)"
            )
            if discardStale {
                try? FileManager.default.removeItem(at: url)
            }
            return nil
        }
        return record
    }

    /// Reads the state record fail-closed on symlinks or corrupt JSON; returns `nil` only on `ENOENT`.
    public static func readIfPresent(from url: URL = defaultURL) throws -> WorkbenchStateRecord? {
        let rawPath = url.path
        guard !rawPath.isEmpty, !rawPath.utf8.contains(0) else {
            throw WorkbenchStateStoreError.invalidManifestPath(rawPath)
        }
        var st = stat()
        if lstat(rawPath, &st) != 0 {
            let err = errno
            if err == ENOENT { return nil }
            throw WorkbenchStateStoreError.ioFailed("Cannot stat '\(rawPath)': \(String(cString: strerror(err)))")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw SafeFileIOError.symlinkDisallowed(rawPath)
        }
        if (st.st_mode & S_IFMT) != S_IFREG {
            throw SafeFileIOError.notRegularFile(rawPath)
        }
        let parent = url.deletingLastPathComponent()
        guard let resolvedParentPtr = realpath(parent.path, nil) else {
            throw WorkbenchStateStoreError.ioFailed("Cannot resolve parent directory '\(parent.path)'")
        }
        defer { free(resolvedParentPtr) }
        let resolvedParentURL = URL(fileURLWithPath: String(cString: resolvedParentPtr), isDirectory: true)
        let data = try SafeFileIO.readRegularFile(relativePath: url.lastPathComponent, under: resolvedParentURL)
        do {
            let record = try JSONDecoder().decode(WorkbenchStateRecord.self, from: data)
            guard record.schemaVersion == 1, !record.manifestPath.isEmpty else {
                throw WorkbenchStateStoreError.corruptState("unsupported schemaVersion \(record.schemaVersion)")
            }
            try validate(workspace: record.workspace, lens: record.lens)
            return record
        } catch let error as WorkbenchStateStoreError {
            throw error
        } catch {
            throw WorkbenchStateStoreError.corruptState(error.localizedDescription)
        }
    }

    /// Acquires an exclusive `flock` on the sibling lock file, increments `seq`, and atomically writes mode `0o600`.
    @discardableResult
    public static func publish(
        manifestPath: String,
        workspace: String? = nil,
        lens: String? = nil,
        source: String,
        requestId: String? = nil,
        projectId: String? = nil,
        projectName: String? = nil,
        owner: WorkbenchStateWriteOwner = .daemon,
        to url: URL = defaultURL
    ) throws -> WorkbenchStateRecord {
        let trimmed = manifestPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else {
            throw WorkbenchStateStoreError.invalidManifestPath(manifestPath)
        }
        try validate(workspace: workspace, lens: lens)
        if isUnisolatedRealDefaultURL(url),
           ProcessInfo.processInfo.environment["FABER_ALLOW_TEMP_MANIFEST"] != "1",
           isTempManifestPath(trimmed) {
            throw WorkbenchStateStoreError.tempManifestDisallowed(trimmed)
        }
        _ = owner

        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }

        let lockPath = lockURL(for: url).path
        let lockFD = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        if lockFD < 0 {
            let err = errno
            if err == ELOOP {
                throw SafeFileIOError.symlinkDisallowed(lockPath)
            }
            throw WorkbenchStateStoreError.ioFailed("Cannot open lock file '\(lockPath)': \(String(cString: strerror(err)))")
        }
        defer { close(lockFD) }

        while flock(lockFD, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw WorkbenchStateStoreError.ioFailed("flock failed for '\(lockPath)': \(String(cString: strerror(errno)))")
        }
        defer { _ = flock(lockFD, LOCK_UN) }

        let currentSeq = try readIfPresent(from: url)?.seq ?? 0
        let nextSeq = currentSeq == UInt64.max ? UInt64.max : currentSeq + 1
        let record = WorkbenchStateRecord(
            schemaVersion: 1,
            seq: nextSeq,
            manifestPath: trimmed,
            projectId: projectId,
            projectName: projectName,
            workspace: workspace,
            lens: lens,
            updatedAt: ISO8601DateFormatter().string(from: Date()),
            source: source,
            requestId: requestId ?? UUID().uuidString
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        try SafeFileIO.writeRegularFileAtomically(data, to: url, mode: 0o600)
        return record
    }
}
