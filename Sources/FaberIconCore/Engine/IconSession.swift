import FaberCore
import Darwin
import Foundation
import ImageIO
import FaberRust

/// Snapshot policy and host file operations shared by document clients.
public enum IconSession {
    private struct PendingUpdateStudioSnapshot: Codable {
        let savedByPID: Int32
        let project: IconProject
        let hiddenLayerIDs: [UUID]
    }

    public enum UpdateRestartPreconditionError: LocalizedError, Equatable {
        case exportInProgress
        case missingReferencedAsset(String)
        case unrecoveredPreviousSnapshot(String)

        public var errorDescription: String? {
            switch self {
            case .exportInProgress:
                return "Finish the active Icon Studio export before installing the update and restarting."
            case .missingReferencedAsset(let name):
                return "Cannot preserve Icon Studio project before restart: missing asset '\(name)'."
            case .unrecoveredPreviousSnapshot(let path):
                return "An unrecovered Studio backup still exists at \(path). Inspect or clear it before starting another update."
            }
        }
    }

    static func referencedAssetNames(in project: IconProject) -> [String] {
        var names: [String] = []
        for layer in project.foregroundLayers {
            names.append(layer.assetPath)
        }
        if case .fullBleedImage(let bgPath) = project.background {
            names.append(bgPath)
        }
        for bgSpec in project.appearanceBackgrounds.values {
            if case .fullBleedImage(let bgPath) = bgSpec {
                names.append(bgPath)
            }
        }
        if let tex = project.backgroundTexture, tex.kind == .customImage, let texPath = tex.assetPath {
            names.append(texPath)
        }
        for (_, tex) in (project.appearanceBackgroundTextures ?? [:]).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if tex.kind == .customImage, let texPath = tex.assetPath {
                names.append(texPath)
            }
        }
        if case .customAsset(let trayPath) = project.trayIcon.source {
            names.append(trayPath)
        }
        return IconFixturePolicy.assets(names)
    }

    public static func shouldRegisterUndo(from previous: BackgroundSpec, to next: BackgroundSpec, modeChanged: Bool) -> Bool {
        faber_icon_undo_v1(previous != next ? 1 : 0, modeChanged ? 1 : 0) == 1
    }

    public static func visible(_ project: IconProject, hiding hidden: Set<UUID>) -> IconProject {
        var result = project
        var focus: UUID?
        var mask = hidden
        for layer in result.foregroundLayers where layer.visible == false {
            mask.insert(layer.id)
        }
        result.applyLayers(.visible, selection: &focus, hidden: &mask)
        return result
    }

    /// Preserves layers carrying explicit persisted `visible == false` during live autosave so
    /// CLI/MCP/Studio hide operations remain reversible across save/reload while honoring the
    /// legacy transient `hidden` set contract for layers without persisted `visible == false`.
    private static func livePersistable(_ project: IconProject, hiding hidden: Set<UUID>) -> IconProject {
        let transientOnly = Set(project.foregroundLayers.compactMap { layer in
            (hidden.contains(layer.id) && layer.visible != false) ? layer.id : nil
        })
        guard !transientOnly.isEmpty else { return project }
        var result = project
        var focus: UUID?
        var mask = transientOnly
        result.applyLayers(.visible, selection: &focus, hidden: &mask)
        return result
    }

    private static func resolveRealDirectory(_ directory: URL) throws -> URL {
        guard let ptr = realpath(directory.path, nil) else {
            let err = errno
            throw SafeFileIOError.ioFailed("Cannot resolve directory '\(directory.path)': \(String(cString: strerror(err)))")
        }
        defer { free(ptr) }
        return URL(fileURLWithPath: String(cString: ptr), isDirectory: true)
    }

    private static func digestComponents(manifestName: String, manifestBytes: Data, assets: [(name: String, bytes: Data)]) -> String {
        var hasher = Data()
        hasher.append(contentsOf: manifestName.utf8)
        hasher.append(0)
        hasher.append(contentsOf: SafeFileIO.sha256Hex(manifestBytes).utf8)
        for entry in assets.sorted(by: { $0.name < $1.name }) {
            hasher.append(0)
            hasher.append(contentsOf: entry.name.utf8)
            hasher.append(0)
            hasher.append(contentsOf: SafeFileIO.sha256Hex(entry.bytes).utf8)
        }
        return SafeFileIO.sha256Hex(hasher)
    }

    /// Computes the exact content digest that `save(..., recovery: false)` will publish for a live `faber.json` session.
    public static func prepareLiveDigest(project: IconProject, assets: [String: Data], hidden: Set<UUID>) throws -> String {
        let document = livePersistable(project, hiding: hidden)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestBytes = try encoder.encode(document)
        var entries: [(name: String, bytes: Data)] = []
        for name in referencedAssetNames(in: document) {
            guard IconFixturePolicy.assetPlan(name, available: assets[name]?.isEmpty == false) != 0,
                  let bytes = assets[name] else {
                throw UpdateRestartPreconditionError.missingReferencedAsset(name)
            }
            entries.append((name: name, bytes: bytes))
        }
        return digestComponents(manifestName: "faber.json", manifestBytes: manifestBytes, assets: entries)
    }

    /// Computes a canonical content digest over `manifestName` (`faber.json` or `icon.json`) and its assets.
    /// Fails closed on symlinks, non-regular files, missing referenced assets, or corrupt `faber.json`.
    public static func bundleContentDigest(directory: URL, manifestName: String) throws -> String {
        let resolvedDir = try resolveRealDirectory(directory)
        let manifestBytes = try SafeFileIO.readRegularFile(relativePath: manifestName, under: resolvedDir)
        if manifestName == "faber.json" {
            let project = try JSONDecoder().decode(IconProject.self, from: manifestBytes)
            guard project.schemaVersion == IconProject.currentSchemaVersion,
                  project.validate().isEmpty,
                  Set(project.foregroundLayers.map(\.id)).count == project.foregroundLayers.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var entries: [(name: String, bytes: Data)] = []
            for name in referencedAssetNames(in: project) {
                guard IconFixturePolicy.assetPlan(name) != 0 else {
                    throw SafeFileIOError.unsafePath(name)
                }
                let bytes = try SafeFileIO.readRegularFile(
                    relativePath: AppleIconBundleCodec.assetsDirectoryName + "/" + name,
                    under: resolvedDir
                )
                entries.append((name: name, bytes: bytes))
            }
            return digestComponents(manifestName: manifestName, manifestBytes: manifestBytes, assets: entries)
        }

        // Apple .icon bundle or custom manifest: hash all sorted regular files inside Assets/.
        var entries: [(name: String, bytes: Data)] = []
        let assetsURL = resolvedDir.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        var st = stat()
        if lstat(assetsURL.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw SafeFileIOError.symlinkDisallowed(assetsURL.path)
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw SafeFileIOError.unsafePath(AppleIconBundleCodec.assetsDirectoryName)
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: assetsURL.path)
                .filter { !$0.hasPrefix(".") }
                .sorted()
            for name in names {
                let itemURL = assetsURL.appendingPathComponent(name)
                var itemSt = stat()
                guard lstat(itemURL.path, &itemSt) == 0 else { continue }
                if (itemSt.st_mode & S_IFMT) == S_IFLNK {
                    throw SafeFileIOError.symlinkDisallowed(itemURL.path)
                }
                guard (itemSt.st_mode & S_IFMT) == S_IFREG else { continue }
                let bytes = try SafeFileIO.readRegularFile(
                    relativePath: AppleIconBundleCodec.assetsDirectoryName + "/" + name,
                    under: resolvedDir
                )
                entries.append((name: name, bytes: bytes))
            }
        }
        return digestComponents(manifestName: manifestName, manifestBytes: manifestBytes, assets: entries)
    }

    public static func save(project: IconProject, assets: [String: Data], hidden: Set<UUID>,
                            recovery: Bool, exporting: Bool, to directory: URL) throws {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: directory.path)
        let decision = faber_icon_save_v1(recovery ? 1 : 0, exporting ? 1 : 0, exists ? 1 : 0)
        let live: Bool
        switch decision {
        case 1: live = true
        case 2: live = false
        case 3: throw UpdateRestartPreconditionError.exportInProgress
        case 4: throw UpdateRestartPreconditionError.unrecoveredPreviousSnapshot(directory.path)
        default: throw CocoaError(.coderInvalidValue)
        }
        let document = live ? livePersistable(project, hiding: hidden) : project
        let parent = live ? directory : directory.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".studio-stage-\(UUID().uuidString)", isDirectory: true)
        try SafeFileIO.assertNoSymlinkPath(relativePath: staging.lastPathComponent, under: parent)
        let assetRoot = AppleIconBundleCodec.assetsDirectoryName
        let assetsDir = staging.appendingPathComponent(assetRoot)
        var preserve = false
        var paths = [String]()
        let port = SnapshotPort { effect in
            switch effect {
            case 1:
                try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            case 2:
                for name in referencedAssetNames(in: document) {
                    guard IconFixturePolicy.assetPlan(name, available: assets[name]?.isEmpty == false) != 0, let bytes = assets[name] else {
                        throw UpdateRestartPreconditionError.missingReferencedAsset(name)
                    }
                    try bytes.write(to: assetsDir.appendingPathComponent(name), options: .atomic)
                    paths.append(assetRoot + "/" + name)
                }
            case 3:
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let json: Data
                if live {
                    json = try encoder.encode(document)
                } else {
                    let snapshot = PendingUpdateStudioSnapshot(savedByPID: ProcessInfo.processInfo.processIdentifier,
                        project: document, hiddenLayerIDs: hidden.sorted { $0.uuidString < $1.uuidString })
                    json = try encoder.encode(snapshot)
                }
                try json.write(to: staging.appendingPathComponent("faber.json"), options: .atomic)
            case 4:
                try IconExportWorkflow.publish(paths: paths + ["faber.json"], staging: staging, root: directory, preserveBackup: &preserve)
                try? fm.removeItem(at: staging)
            case 5:
                try fm.moveItem(at: staging, to: directory)
            case 6:
                if !preserve { try? fm.removeItem(at: staging) }
            default: throw CocoaError(.coderInvalidValue)
            }
        }
        let ok = withExtendedLifetime(port) {
            faber_icon_snapshot_v1(live, Unmanaged.passUnretained(port).toOpaque()) { ctx, effect in
                guard let ctx else { return false }
                let port = Unmanaged<SnapshotPort>.fromOpaque(ctx).takeUnretainedValue()
                do {
                    try port.perform(effect)
                    return true
                } catch {
                    port.error = error
                    return false
                }
            }
        }
        if let error = port.error { throw error }
        guard ok else { throw CocoaError(.fileWriteUnknown) }
    }

    private final class SnapshotPort {
        let perform: (UInt8) throws -> Void
        var error: Error?
        init(_ perform: @escaping (UInt8) throws -> Void) { self.perform = perform }
    }

    /// The caller acknowledges recovery only after installing the complete result.
    public static func restore(from directory: URL, allowSamePIDForTesting: Bool = false) throws
        -> (project: IconProject, hidden: Set<UUID>, assets: [String: Data])? {
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        let data = try SafeFileIO.readRegularFile(relativePath: "faber.json", under: directory)
        let snapshot = try JSONDecoder().decode(PendingUpdateStudioSnapshot.self, from: data)
        let same = snapshot.savedByPID == ProcessInfo.processInfo.processIdentifier
        guard faber_icon_restore_v1(same ? 1 : 0, allowSamePIDForTesting ? 1 : 0) == 5 else { return nil }
        return (snapshot.project, Set(snapshot.hiddenLayerIDs), try readAssets(snapshot.project, from: directory))
    }

    /// Live autosave is a plain project, unlike the wrapped pre-update backup.
    /// Only ENOENT means a first launch. A dangling link or failed read must
    /// never grant permission to replace an existing document.
    static func liveDocument(from directory: URL) throws -> (project: IconProject, assets: [String: Data])? {
        try rejectDanglingAncestorSymlinks(of: directory)
        let url = directory.appendingPathComponent("faber.json")
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            let code = errno
            if code == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw SafeFileIOError.unsafePath(directory.lastPathComponent) }
        if lstat(url.path, &info) != 0 {
            let code = errno
            if code == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw SafeFileIOError.notRegularFile(url.lastPathComponent) }
        let bytes = try SafeFileIO.readRegularFile(relativePath: "faber.json", under: directory)
        let project = try JSONDecoder().decode(IconProject.self, from: bytes)
        guard project.schemaVersion == IconProject.currentSchemaVersion,
              project.validate().isEmpty,
              Set(project.foregroundLayers.map(\.id)).count == project.foregroundLayers.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (project, try readAssets(project, from: directory))
    }

    private static func rejectDanglingAncestorSymlinks(of directory: URL) throws {
        var current = directory.standardizedFileURL
        while true {
            var linkInfo = stat()
            if lstat(current.path, &linkInfo) == 0 {
                if linkInfo.st_mode & S_IFMT == S_IFLNK {
                    var targetInfo = stat()
                    if stat(current.path, &targetInfo) != 0 || (targetInfo.st_mode & S_IFMT) != S_IFDIR {
                        throw SafeFileIOError.unsafePath(current.lastPathComponent)
                    }
                }
            }
            if current.path == "/" || current.path.isEmpty { break }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
    }

    private static func readAssets(_ project: IconProject, from directory: URL) throws -> [String: Data] {
        var assets: [String: Data] = [:]
        for name in referencedAssetNames(in: project) {
            let plan = IconFixturePolicy.assetPlan(name)
            guard plan != 0 else { throw SafeFileIOError.unsafePath(name) }
            let path = AppleIconBundleCodec.assetsDirectoryName + "/" + name
            let bytes = try SafeFileIO.readRegularFile(relativePath: path, under: directory)
            if plan == 1 {
                guard SafeFileIO.isValidSVGData(bytes) else { throw CocoaError(.fileReadCorruptFile) }
            } else {
                guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                      CGImageSourceGetCount(source) > 0,
                      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw CocoaError(.fileReadCorruptFile) }
            }
            assets[name] = bytes
        }
        return assets
    }
}

/// Serialize writes from successive debounced previews. A cancelled task that is
/// still queued must never overwrite a newer document.
public actor IconAutosave {
    public init() {}

    public func write(
        project: IconProject,
        assets: [String: Data],
        hidden: Set<UUID>,
        to directory: URL,
        onWillWriteDigest: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        try Task.checkCancellation()
        let expectedDigest = try IconSession.prepareLiveDigest(project: project, assets: assets, hidden: hidden)
        if let onWillWriteDigest {
            await onWillWriteDigest(expectedDigest)
        }
        try Task.checkCancellation()
        try IconSession.save(project: project, assets: assets, hidden: hidden, recovery: false, exporting: false, to: directory)
        return expectedDigest
    }
}
