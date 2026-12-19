import Foundation
#if FABER_RUST_CORE
import FaberRust
#endif

public struct IconTargetOutput: Codable, Sendable {
    public let target: String
    public let outputDirectory: String
    public let fileCount: Int
    public let totalBytes: Int
    public let files: [String]
    public let warnings: [String]
}

public struct IconExportResult: Sendable {
    public let outputs: [IconTargetOutput]
    public let appID: String
    public let assetsCarCompiled: Bool
    public var totalFiles: Int { outputs.reduce(0) { $0 + $1.fileCount } }
    public var totalBytes: Int { outputs.reduce(0) { $0 + $1.totalBytes } }
}

/// The CLI and native Studio consume the same ordered effects and receipts.
/// Host-specific codecs write into a private tree on the destination volume.
public enum IconExportWorkflow {
    private static let carOutputs = ["Assets.car", "assetcatalog_generated_info.plist"]

    enum Effect: UInt64 {
        case icon = 1, car, appSet, legacy, menu, previews, source, traySource
        case android, windows, linux, harmony, web, publish

        var crossTarget: ExportTarget? {
            switch self {
            case .android: .android
            case .windows: .windows
            case .linux: .linux
            case .harmony: .harmony
            case .web: .web
            default: nil
            }
        }
    }

    static func plan(_ targets: [PlatformTarget], previews: Bool) throws -> [Effect] {
        var seen = Set<PlatformTarget>()
        let unique = targets.filter { seen.insert($0).inserted }
        var steps: [Effect] = []
        #if FABER_RUST_CORE
        let ids = unique.reversed().reduce(UInt64(0)) { $0 << 4 | UInt64(IconPolicy.platformID($1)) }
        var packed = faber_icon_export_plan_v1(ids, previews ? 1 : 0)
        while packed != 0 {
            guard let step = Effect(rawValue: packed & 15) else { throw CocoaError(.coderInvalidValue) }
            steps.append(step)
            packed >>= 4
        }
        guard steps.last == .publish else { throw CocoaError(.coderInvalidValue) }
        #else
        if unique.contains(.apple) {
            steps = [.icon, .car, .appSet, .legacy, .menu]
            if previews { steps.append(.previews) }
        }
        let cross = unique.compactMap(ExportTarget.init(platformTarget:))
        if !cross.isEmpty {
            steps.append(cross.contains(.linux) || cross.contains(.windows) ? .traySource : .source)
            for platform in cross {
                switch platform {
                case .android: steps.append(.android)
                case .windows: steps.append(.windows)
                case .linux: steps.append(.linux)
                case .harmony: steps.append(.harmony)
                case .web: steps.append(.web)
                }
            }
        }
        steps.append(.publish)
        #endif
        return steps
    }

    static func canPublish(requireCar: Bool, carFailed: Bool, failed: Bool) -> Bool {
        #if FABER_RUST_CORE
        faber_icon_publish_v1(requireCar ? 1 : 0, carFailed ? 1 : 0, failed ? 1 : 0) == 1
        #else
        !failed && !(requireCar && carFailed)
        #endif
    }

    public static func export(
        project: IconProject, assets: [String: Data], targets: [PlatformTarget], to root: URL,
        assetsDirectory: URL? = nil, existingBundle: AppleIconBundle? = nil,
        requireCar: Bool = true, appearance: IconAppearance = .defaultLight, previews: [IconAppearance] = []
    ) throws -> IconExportResult {
        let steps = try plan(targets, previews: !previews.isEmpty)
        let fm = FileManager.default
        let staging = root.appendingPathComponent(".faber-stage-\(UUID().uuidString)", isDirectory: true)
        try SafeFileIO.assertNoSymlinkPath(relativePath: staging.lastPathComponent, under: root)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        var preserveBackup = false
        defer { if !preserveBackup { try? fm.removeItem(at: staging) } }
        let apple = staging.appendingPathComponent("apple", isDirectory: true)
        let icon = apple.appendingPathComponent("AppIcon.icon")
        var outputs = [IconTargetOutput]()
        var warnings = [String]()
        var carError: Error?
        var source: IconExportSource?
        var paths = [String]()
        for step in steps {
            switch step {
            case .icon:
                try fm.createDirectory(at: apple, withIntermediateDirectories: false)
                if let existingBundle {
                    try AppleIconBundleCodec.write(existingBundle, to: icon)
                } else {
                    _ = try AppleIconCompiler.compileIconBundle(project: project, assets: assets, to: icon)
                }
            case .car:
                do {
                    _ = try AppleIconCompiler.compileAssetsCar(iconBundleURL: icon, outputDir: apple, appIconName: "AppIcon")
                    guard fm.fileExists(atPath: apple.appendingPathComponent("Assets.car").path) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                } catch {
                    guard canPublish(requireCar: requireCar, carFailed: true, failed: false) else { throw error }
                    carError = error
                    warnings.append("Assets.car compilation skipped: \(error.localizedDescription)")
                    for name in carOutputs {
                        let partial = apple.appendingPathComponent(name)
                        if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
                    }
                }
            case .appSet:
                _ = try AppleIconCompiler.exportAppIconSet(project: project, assets: assets,
                    to: apple.appendingPathComponent("AppIcon.appiconset"), appearance: appearance)
            case .legacy:
                _ = try AppleIconCompiler.exportLegacyMacICNS(project: project, assets: assets,
                    to: apple.appendingPathComponent("AppIcon.icns"), appearance: appearance)
            case .menu:
                _ = try AppleIconCompiler.exportMenuBarTemplateSet(project: project, assets: assets,
                    to: apple.appendingPathComponent("MenuBarIcon.imageset"))
            case .previews:
                for preview in previews {
                    _ = try AppleIconCompiler.renderWithIctool(iconBundleURL: icon, appearance: preview,
                        outputPNG: apple.appendingPathComponent("AppIcon-\(preview.rawValue).png"))
                }
            case .source, .traySource:
                source = try IconExportSource(project: project, assetsDirectory: assetsDirectory,
                    assets: assets, canvasSize: project.canvasSize, resolveTrayAsset: step == .traySource)
            case .publish:
                if targets.contains(.apple) {
                    let (files, bytes) = try enumerateFiles(under: apple)
                    outputs.insert(IconTargetOutput(target: "apple", outputDirectory: root.appendingPathComponent("apple").path,
                        fileCount: files.count, totalBytes: bytes, files: files, warnings: warnings), at: 0)
                    paths += try fm.contentsOfDirectory(atPath: apple.path).sorted().map { "apple/" + $0 }
                    if carError != nil { paths += carOutputs.map { "apple/" + $0 } }
                }
                guard canPublish(requireCar: requireCar, carFailed: carError != nil, failed: false) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                try publish(paths: paths, staging: staging, root: root, preserveBackup: &preserveBackup)
            default:
                guard let target = step.crossTarget, let source else { throw CocoaError(.coderInvalidValue) }
                let report = try CrossPlatformExporter.export(target: target, source: source,
                    outputDirectory: staging.appendingPathComponent(target.rawValue, isDirectory: true))
                paths += report.generatedFiles.map { target.rawValue + "/" + $0 }
                outputs.append(IconTargetOutput(target: target.rawValue, outputDirectory: root.appendingPathComponent(target.rawValue).path,
                    fileCount: report.generatedFiles.count, totalBytes: report.totalBytes,
                    files: report.generatedFiles, warnings: report.warnings))
            }
        }
        return IconExportResult(outputs: outputs,
            appID: source?.appId ?? project.bundleIdentifier ?? deriveAppId(from: project.name),
            assetsCarCompiled: targets.contains(.apple) && carError == nil)
    }

    /// Replace only managed paths. Restore earlier replacements in reverse order on an I/O error.
    static func publish(paths: [String], staging: URL, root: URL, preserveBackup: inout Bool) throws {
        let fm = FileManager.default
        var journal: [(URL, URL?)] = []
        do {
            for (index, path) in paths.enumerated() {
                try SafeFileIO.assertNoSymlinkPath(relativePath: path, under: root)
                let src = staging.appendingPathComponent(path)
                let dst = root.appendingPathComponent(path)
                let hasSource = fm.fileExists(atPath: src.path)
                guard hasSource || carOutputs.contains(where: { path == "apple/" + $0 }) else { throw CocoaError(.fileNoSuchFile) }
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                var old: URL?
                var directory: ObjCBool = false
                if fm.fileExists(atPath: dst.path, isDirectory: &directory) {
                    if directory.boolValue && !["apple/AppIcon.icon", "apple/AppIcon.appiconset", "apple/MenuBarIcon.imageset"].contains(path) {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    let backup = staging.appendingPathComponent("backup-\(index)")
                    try fm.moveItem(at: dst, to: backup)
                    old = backup
                }
                journal.append((dst, old))
                if hasSource { try fm.moveItem(at: src, to: dst) }
            }
        } catch {
            for (dst, old) in journal.reversed() {
                do {
                    if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
                    if let old { try fm.moveItem(at: old, to: dst) }
                } catch { preserveBackup = true }
            }
            if preserveBackup { throw SafeFileIOError.ioFailed("Export rollback incomplete. Recover backups in \(staging.path)") }
            throw error
        }
    }

    private static func deriveAppId(from name: String) -> String {
        let slug = name
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_") }
        return slug.isEmpty ? "app" : slug
    }

    private static func enumerateFiles(under rootURL: URL) throws -> (files: [String], totalBytes: Int) {
        let fm = FileManager.default
        let resolvedRoot = rootURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"

        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], 0)
        }

        var files: [String] = []
        var totalBytes = 0
        for case let itemURL as URL in enumerator {
            let values = try itemURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            let resolvedPath = itemURL.resolvingSymlinksInPath().path
            let relative = resolvedPath.hasPrefix(rootPrefix)
                ? String(resolvedPath.dropFirst(rootPrefix.count))
                : itemURL.lastPathComponent
            files.append(relative)
            totalBytes += values.fileSize ?? 0
        }

        return (files.sorted(), totalBytes)
    }

}
