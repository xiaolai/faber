import FaberPluginIconStudio
import FaberRust
import CoreGraphics
import Foundation
import FaberCore

enum LoadedSourceKind: String, Codable, Sendable {
    case projectJSON = "project-json"
    case appleIconBundle = "apple-icon-bundle"
}

struct LoadedIconSource: Sendable {
    let inputURL: URL
    let kind: LoadedSourceKind
    let project: IconProject
    let assetsDirectory: URL
    let assets: [String: Data]
    let bundle: AppleIconBundle?
}

enum ProjectLoader {
    static let projectFilename = "faber.json"
    static let legacyProjectFilename = "icon-smith.json"

    /// Loads and validates either a `faber.json` project (file or containing directory)
    /// or a native Apple `.icon` bundle directory (`icon.json` + `Assets/`).
    static func loadAndValidate(from path: String, requireTrayAsset: Bool = true) throws -> LoadedIconSource {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path).standardizedFileURL

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw CLIError.validationFailed(["Input path does not exist: '\(url.path)'."])
        }

        let manifest = AppleIconBundleCodec.manifestFilename
        let projectURL = url.appendingPathComponent(projectFilename)
        let legacyURL = url.appendingPathComponent(legacyProjectFilename)
        let icon = isDir.boolValue
            ? url.pathExtension.lowercased() == "icon" || fm.fileExists(atPath: url.appendingPathComponent(manifest).path)
            : url.lastPathComponent == manifest
        switch faber_icon_loader_kind_v1(isDir.boolValue, icon, isDir.boolValue && fm.fileExists(atPath: projectURL.path),
                                       isDir.boolValue && fm.fileExists(atPath: legacyURL.path)) {
        case 1: return try loadAppleIconBundle(at: isDir.boolValue ? url : url.deletingLastPathComponent())
        case 2: return try loadProjectJSON(at: url, requireTrayAsset: requireTrayAsset)
        case 3: return try loadProjectJSON(at: projectURL, requireTrayAsset: requireTrayAsset)
        case 4: return try loadProjectJSON(at: legacyURL, requireTrayAsset: requireTrayAsset)
        default:
            throw CLIError.validationFailed([
                "Directory '\(url.path)' contains neither '\(projectFilename)' nor '\(manifest)'."
            ])
        }
    }

    // MARK: - faber.json Loader

    private static func loadProjectJSON(at jsonURL: URL, requireTrayAsset: Bool) throws -> LoadedIconSource {
        let data: Data
        do {
            data = try Data(contentsOf: jsonURL)
        } catch {
            throw CLIError.validationFailed(["Failed to read '\(jsonURL.path)': \(error.localizedDescription)"])
        }

        let project: IconProject
        do {
            project = try JSONDecoder().decode(IconProject.self, from: data)
        } catch {
            throw CLIError.validationFailed(["Failed to decode IconProject JSON at '\(jsonURL.path)': \(error.localizedDescription)"])
        }

        var issues = project.validate()
        let assetsDir = jsonURL.deletingLastPathComponent()
            .appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        var loadedAssets: [String: Data] = [:]

        let plannedAssets = assetPlan(project, requireTrayAsset: requireTrayAsset)
        for assetName in plannedAssets {
            let assetURL = assetsDir.appendingPathComponent(assetName, isDirectory: false)
            do {
                let assetData = try SafeFileIO.readRegularFile(relativePath: assetName, under: assetsDir)
                if let assetIssue = validateAssetPayload(data: assetData, assetName: assetName) {
                    issues.append(assetIssue)
                    continue
                }
                loadedAssets[assetName] = assetData
            } catch let error as SafeFileIOError {
                switch error {
                case .symlinkDisallowed:
                    issues.append("Referenced asset '\(assetName)' traverses or is a symbolic link (disallowed)")
                case .notRegularFile:
                    issues.append("Referenced asset '\(assetName)' is not a regular file")
                case .unsafePath:
                    issues.append("Referenced asset '\(assetName)' is invalid or contains path traversal")
                case .fileAlreadyExists, .ioFailed:
                    issues.append("Referenced asset '\(assetName)' not found or unreadable at '\(assetURL.path)'")
                }
            } catch {
                issues.append("Failed to read asset '\(assetName)': \(error.localizedDescription)")
            }
        }

        if !issues.isEmpty {
            throw CLIError.validationFailed(issues)
        }

        return LoadedIconSource(
            inputURL: jsonURL,
            kind: .projectJSON,
            project: project,
            assetsDirectory: assetsDir,
            assets: loadedAssets,
            bundle: nil
        )
    }

    /// Intern names with the same Unicode semantics as the decoded asset dictionary.
    static func assetPlan(_ project: IconProject, requireTrayAsset: Bool) -> [String] {
        var names: [String] = []
        var ids: [String: Int] = [:]
        var refs: [FaberIconAssetRef] = []
        func append(_ path: String, tray: Bool = false) {
            let id = ids[path] ?? ids.count
            ids[path] = id
            names.append(path)
            refs.append(.init(key: id, tray: tray, safe: AppleIconBundleCodec.isSafeAssetName(path)))
        }
        for layer in project.foregroundLayers { append(layer.assetPath) }
        if case .fullBleedImage(let path) = project.background { append(path) }
        for appearance in IconAppearance.allCases {
            if case .fullBleedImage(let path) = project.appearanceBackgrounds[appearance] { append(path) }
        }
        if let tex = project.backgroundTexture, tex.kind == .customImage, let path = tex.assetPath {
            append(path)
        }
        for appearance in IconAppearance.allCases {
            if let tex = project.appearanceBackgroundTextures?[appearance], tex.kind == .customImage, let path = tex.assetPath {
                append(path)
            }
        }
        if case .customAsset(let path) = project.trayIcon.source { append(path, tray: true) }
        var indices = [Int](repeating: 0, count: refs.count)
        let count = faber_icon_loader_references_v1(refs, refs.count, requireTrayAsset, &indices)
        return indices.prefix(count).map { names[$0] }
    }

    // MARK: - Apple .icon Bundle Loader

    private static func loadAppleIconBundle(at bundleURL: URL) throws -> LoadedIconSource {
        let bundle: AppleIconBundle
        do {
            bundle = try AppleIconBundleCodec.read(from: bundleURL)
        } catch {
            throw CLIError.validationFailed([error.localizedDescription])
        }

        // Verify every referenced asset is readable (either decodable raster or valid SVG).
        var issues: [String] = []
        for (name, data) in bundle.assets.sorted(by: { $0.key < $1.key }) {
            if let assetIssue = validateAssetPayload(data: data, assetName: name) {
                issues.append(assetIssue)
            }
        }
        if !issues.isEmpty {
            throw CLIError.validationFailed(issues)
        }

        let project = reconstructProject(from: bundle, bundleURL: bundleURL)
        let assetsDir = bundleURL.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        return LoadedIconSource(
            inputURL: bundleURL,
            kind: .appleIconBundle,
            project: project,
            assetsDirectory: assetsDir,
            assets: bundle.assets,
            bundle: bundle
        )
    }

    private static func reconstructProject(from bundle: AppleIconBundle, bundleURL: URL) -> IconProject {
        let rawName = bundleURL.deletingPathExtension().lastPathComponent
        let projectName = rawName.withCString { String(cString: faber_icon_loader_name_v1($0)) }
        return AppleIconBundleCodec.reconstructProject(
            from: bundle,
            name: projectName,
            canvasSize: IconProject.defaultCanvasSize
        )
    }

    private static func validateAssetPayload(data: Data, assetName: String) -> String? {
        let svg = assetName.lowercased().hasSuffix(".svg")
        switch faber_icon_loader_svg_v1(data.isEmpty, svg, svg && SafeFileIO.isValidSVGData(data)) {
        case 0: return nil
        case 1: return "Referenced asset '\(assetName)' is empty (0 bytes)"
        case 2: break
        default: return "Asset '\(assetName)' is not a valid SVG document"
        }
        let size = LayerNormalizer.rasterDimensions(from: data)
        let width = Int(size?.width.rounded() ?? 0)
        let height = Int(size?.height.rounded() ?? 0)
        let probe = faber_icon_loader_raster_v1(size != nil, width > 0 && height > 0, width == height, false)
        var failure: String?
        if probe == 4 {
            do { _ = try LayerNormalizer.cgImage(from: data) }
            catch { failure = error.localizedDescription }
        }
        switch faber_icon_loader_raster_v1(size != nil, width > 0 && height > 0, width == height, failure == nil) {
        case 0: return nil
        case 1: return "Asset '\(assetName)' could not be decoded as a valid image"
        case 2: return "Asset '\(assetName)' has non-positive dimensions (\(width)x\(height))"
        case 3: return "Asset '\(assetName)' must be square, got \(width)x\(height)"
        default: return "Asset '\(assetName)' failed image decoding: \(failure ?? "Unknown decoder error")"
        }
    }
}
