import Foundation
import ImageIO
#if FABER_RUST_CORE
import FaberRust
#endif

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

    private static func referencedAssetNames(in project: IconProject) -> [String] {
        var names: Set<String> = []
        for layer in project.foregroundLayers {
            names.insert(layer.assetPath)
        }
        if case .fullBleedImage(let bgPath) = project.background {
            names.insert(bgPath)
        }
        for bgSpec in project.appearanceBackgrounds.values {
            if case .fullBleedImage(let bgPath) = bgSpec {
                names.insert(bgPath)
            }
        }
        if case .customAsset(let trayPath) = project.trayIcon.source {
            names.insert(trayPath)
        }
        return names.sorted()
    }

    public static func shouldRegisterUndo(from previous: BackgroundSpec, to next: BackgroundSpec, modeChanged: Bool) -> Bool {
        #if FABER_RUST_CORE
        faber_icon_undo_v1(previous != next ? 1 : 0, modeChanged ? 1 : 0) == 1
        #else
        previous != next || modeChanged
        #endif
    }

    public static func visible(_ project: IconProject, hiding hidden: Set<UUID>) -> IconProject {
        var result = project
        result.foregroundLayers.removeAll { hidden.contains($0.id) }
        return result
    }

    public static func save(project: IconProject, assets: [String: Data], hidden: Set<UUID>,
                            recovery: Bool, exporting: Bool, to directory: URL) throws {
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: directory.path)
        #if FABER_RUST_CORE
        let decision = faber_icon_save_v1(recovery ? 1 : 0, exporting ? 1 : 0, exists ? 1 : 0)
        #else
        let decision = !recovery ? 1 : exporting ? 3 : exists ? 4 : 2
        #endif
        let live: Bool
        switch decision {
        case 1: live = true
        case 2: live = false
        case 3: throw UpdateRestartPreconditionError.exportInProgress
        case 4: throw UpdateRestartPreconditionError.unrecoveredPreviousSnapshot(directory.path)
        default: throw CocoaError(.coderInvalidValue)
        }
        let document = live ? visible(project, hiding: hidden) : project
        let parent = live ? directory : directory.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".studio-stage-\(UUID().uuidString)", isDirectory: true)
        try SafeFileIO.assertNoSymlinkPath(relativePath: staging.lastPathComponent, under: parent)
        let assetRoot = AppleIconBundleCodec.assetsDirectoryName
        let assetsDir = staging.appendingPathComponent(assetRoot)
        var preserve = false
        defer { if !preserve { try? fm.removeItem(at: staging) } }
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        var paths = [String]()
        for name in referencedAssetNames(in: document) {
            guard AppleIconBundleCodec.isSafeAssetName(name), let bytes = assets[name], !bytes.isEmpty else {
                throw UpdateRestartPreconditionError.missingReferencedAsset(name)
            }
            try bytes.write(to: assetsDir.appendingPathComponent(name), options: .atomic)
            paths.append(assetRoot + "/" + name)
        }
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
        if live {
            try IconExportWorkflow.publish(paths: paths + ["faber.json"], staging: staging, root: directory, preserveBackup: &preserve)
        } else {
            try fm.moveItem(at: staging, to: directory)
        }
    }

    /// The caller acknowledges recovery only after installing the complete result.
    public static func restore(from directory: URL, allowSamePIDForTesting: Bool = false) throws
        -> (project: IconProject, hidden: Set<UUID>, assets: [String: Data])? {
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        let data = try SafeFileIO.readRegularFile(relativePath: "faber.json", under: directory)
        let snapshot = try JSONDecoder().decode(PendingUpdateStudioSnapshot.self, from: data)
        let same = snapshot.savedByPID == ProcessInfo.processInfo.processIdentifier
        #if FABER_RUST_CORE
        guard faber_icon_restore_v1(same ? 1 : 0, allowSamePIDForTesting ? 1 : 0) == 5 else { return nil }
        #else
        guard allowSamePIDForTesting || !same else { return nil }
        #endif
        var assets: [String: Data] = [:]
        for name in referencedAssetNames(in: snapshot.project) {
            guard AppleIconBundleCodec.isSafeAssetName(name) else { throw SafeFileIOError.unsafePath(name) }
            let path = AppleIconBundleCodec.assetsDirectoryName + "/" + name
            let bytes = try SafeFileIO.readRegularFile(relativePath: path, under: directory)
            if name.lowercased().hasSuffix(".svg") {
                guard SafeFileIO.isValidSVGData(bytes) else { throw CocoaError(.fileReadCorruptFile) }
            } else {
                guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                      CGImageSourceGetCount(source) > 0,
                      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw CocoaError(.fileReadCorruptFile) }
            }
            assets[name] = bytes
        }
        return (snapshot.project, Set(snapshot.hiddenLayerIDs), assets)
    }
}

/// Serialize writes from successive debounced previews. A cancelled task that is
/// still queued must never overwrite a newer document.
public actor IconAutosave {
    public init() {}

    public func write(project: IconProject, assets: [String: Data], hidden: Set<UUID>, to directory: URL) throws {
        try Task.checkCancellation()
        try IconSession.save(project: project, assets: assets, hidden: hidden, recovery: false, exporting: false, to: directory)
    }
}
