import FaberCore
import Foundation
import FaberRust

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
        case existing, cleanPartialCar, appleReceipt, skippedCarReceipt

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
        let ids = unique.reversed().reduce(UInt64(0)) { $0 << 4 | UInt64(IconPolicy.platformID($1)) }
        var packed = faber_icon_export_plan_v1(ids, previews ? 1 : 0)
        while packed != 0 {
            guard let step = Effect(rawValue: packed & 15) else { throw CocoaError(.coderInvalidValue) }
            steps.append(step)
            packed >>= 4
        }
        guard steps.last == .publish else { throw CocoaError(.coderInvalidValue) }
        return steps
    }

    static func canPublish(requireCar: Bool, carFailed: Bool, failed: Bool) -> Bool {
        faber_icon_publish_v1(requireCar ? 1 : 0, carFailed ? 1 : 0, failed ? 1 : 0) == 1
    }

    private final class ExportPort {
        let execute: (Effect) throws -> Void
        var error: Error?
        init(_ execute: @escaping (Effect) throws -> Void) { self.execute = execute }

        func invoke(_ tag: UInt8) -> Bool {
            guard let effect = Effect(rawValue: UInt64(tag)) else { return false }
            do { try execute(effect); return true }
            catch { self.error = error; return false }
        }
    }

    public static func export(
        project rawProject: IconProject, assets rawAssets: [String: Data], targets: [PlatformTarget], to root: URL,
        assetsDirectory: URL? = nil, existingBundle: AppleIconBundle? = nil,
        requireCar: Bool = true, appearance: IconAppearance = .defaultLight, previews: [IconAppearance] = []
    ) throws -> IconExportResult {
        // Respect persisted `layer.visible == false` across CLI, MCP, and headless exports,
        // and prune unreferenced hidden assets so they can never be emitted or collide with backgrounds.
        let project = IconSession.visible(rawProject, hiding: [])
        let visibleAssetNames = Set(IconSession.referencedAssetNames(in: project))
        let assets = rawAssets.filter { visibleAssetNames.contains($0.key) }
        let ids = targets.map(IconPolicy.platformID)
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
        let port = ExportPort { step in
            switch step {
            case .existing:
                guard let existingBundle else { throw CocoaError(.coderInvalidValue) }
                try fm.createDirectory(at: apple, withIntermediateDirectories: false)
                try AppleIconBundleCodec.write(existingBundle, to: icon)
            case .icon:
                try fm.createDirectory(at: apple, withIntermediateDirectories: false)
                _ = try AppleIconCompiler.compileIconBundle(project: project, assets: assets, to: icon)
            case .car:
                do {
                    _ = try AppleIconCompiler.compileAssetsCar(iconBundleURL: icon, outputDir: apple, appIconName: "AppIcon")
                    guard fm.fileExists(atPath: apple.appendingPathComponent("Assets.car").path) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                } catch {
                    carError = error
                    throw error
                }
            case .cleanPartialCar:
                guard let carError else { throw CocoaError(.coderInvalidValue) }
                warnings.append("Assets.car compilation skipped: \(carError.localizedDescription)")
                for name in carOutputs {
                    let partial = apple.appendingPathComponent(name)
                    if fm.fileExists(atPath: partial.path) { try fm.removeItem(at: partial) }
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
            case .appleReceipt, .skippedCarReceipt:
                let (files, bytes) = try enumerateFiles(under: apple)
                outputs.insert(IconTargetOutput(target: "apple", outputDirectory: root.appendingPathComponent("apple").path,
                    fileCount: files.count, totalBytes: bytes, files: files, warnings: warnings), at: 0)
                paths += try fm.contentsOfDirectory(atPath: apple.path).sorted().map { "apple/" + $0 }
                if step == .skippedCarReceipt { paths += carOutputs.map { "apple/" + $0 } }
            case .publish:
                try publish(paths: paths, staging: staging, root: root, preserveBackup: &preserveBackup)
            default:
                guard let target = step.crossTarget, let source else { throw CocoaError(.coderInvalidValue) }
                let report = try CrossPlatformExporter.export(target: target, source: source.withForeground(for: target.platformTarget),
                    outputDirectory: staging.appendingPathComponent(target.rawValue, isDirectory: true))
                paths += report.generatedFiles.map { target.rawValue + "/" + $0 }
                outputs.append(IconTargetOutput(target: target.rawValue, outputDirectory: root.appendingPathComponent(target.rawValue).path,
                    fileCount: report.generatedFiles.count, totalBytes: report.totalBytes,
                    files: report.generatedFiles, warnings: report.warnings))
            }
        }
        let status = withExtendedLifetime(port) {
            ids.withUnsafeBufferPointer { ids in
                faber_icon_run_v1(ids.baseAddress, ids.count, !previews.isEmpty, requireCar, existingBundle != nil,
                    Unmanaged.passUnretained(port).toOpaque()) { context, tag in
                    guard let context else { return false }
                    return Unmanaged<ExportPort>.fromOpaque(context).takeUnretainedValue().invoke(tag)
                }
            }
        }
        guard status != 0 else { throw port.error ?? CocoaError(.fileWriteUnknown) }
        return IconExportResult(outputs: outputs,
            appID: try source?.appId ?? appID(bundle: project.bundleIdentifier, name: project.name),
            assetsCarCompiled: status == 2)
    }

    /// Replace only managed paths. Restore earlier replacements in reverse order on an I/O error.
    static func publish(paths: [String], staging: URL, root: URL, preserveBackup: inout Bool) throws {
        guard !paths.isEmpty else { return }
        for path in paths { _ = try SafeFileIO.validatedRelativeComponents(path) }
        let io = PublicationIO(paths: paths, staging: staging, root: root)
        let names = Array(paths.joined(separator: "\0").utf8)
        let result = withExtendedLifetime(io) {
            names.withUnsafeBufferPointer { bytes in
                faber_icon_commit_v1(bytes.baseAddress, bytes.count, Unmanaged.passUnretained(io).toOpaque()) {
                    context, index, effect in
                    guard let context else { return .max }
                    return Unmanaged<PublicationIO>.fromOpaque(context).takeUnretainedValue().apply(index, effect)
                }
            }
        }
        switch result {
        case 0: return
        case 1: throw CocoaError(.fileNoSuchFile)
        case 2: throw CocoaError(.fileWriteFileExists)
        case 4:
            preserveBackup = true
            throw SafeFileIOError.ioFailed("Export rollback incomplete. Recover backups in \(staging.path)")
        default: throw io.failure ?? CocoaError(.fileWriteUnknown)
        }
    }

    private final class PublicationIO {
        let paths: [String]
        let staging: URL
        let root: URL
        var failure: Error?

        init(paths: [String], staging: URL, root: URL) {
            self.paths = paths
            self.staging = staging
            self.root = root
        }

        func apply(_ index: Int, _ effect: UInt8) -> UInt8 {
            guard paths.indices.contains(index) else { return .max }
            let fm = FileManager.default
            let path = paths[index]
            let src = staging.appendingPathComponent(path)
            let dst = root.appendingPathComponent(path)
            let backup = staging.appendingPathComponent("backup-\(index)")
            do {
                try SafeFileIO.assertNoSymlinkPath(relativePath: path, under: root)
                try SafeFileIO.assertNoSymlinkPath(relativePath: path, under: staging)
                switch effect {
                case 0:
                    var directory: ObjCBool = false
                    let exists = fm.fileExists(atPath: dst.path, isDirectory: &directory)
                    let kind: UInt8 = exists ? (directory.boolValue ? 4 : 2) : 0
                    return kind | (fm.fileExists(atPath: src.path) ? 1 : 0)
                case 1: try fm.moveItem(at: dst, to: backup)
                case 2:
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: src, to: dst)
                case 3: try fm.moveItem(at: dst, to: src)
                case 4: try fm.moveItem(at: backup, to: dst)
                default: return .max
                }
                return 0
            } catch {
                if failure == nil { failure = error }
                return .max
            }
        }
    }

    static func appID(bundle: String?, name: String) throws -> String {
        let explicit = bundle ?? ""
        guard !explicit.utf8.contains(0) else { throw CocoaError(.coderInvalidValue) }
        let normalized = name.lowercased().filter { $0.isASCII }
        let input = Array((explicit + "\0" + normalized).utf8)
        var bytes = [UInt8](repeating: 0, count: max(3, input.count))
        let n = input.withUnsafeBufferPointer { source in
            bytes.withUnsafeMutableBufferPointer { target in
                faber_icon_app_id_v1(source.baseAddress, source.count, target.baseAddress, target.count)
            }
        }
        guard n > 0 else { throw CocoaError(.coderInvalidValue) }
        return String(decoding: bytes.prefix(n), as: UTF8.self)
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
