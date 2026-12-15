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

        if isDir.boolValue {
            let iconManifestURL = url.appendingPathComponent(AppleIconBundleCodec.manifestFilename, isDirectory: false)
            let projectJSONURL = url.appendingPathComponent(projectFilename, isDirectory: false)
            let legacyJSONURL = url.appendingPathComponent(legacyProjectFilename, isDirectory: false)

            if url.pathExtension.lowercased() == "icon" || fm.fileExists(atPath: iconManifestURL.path) {
                return try loadAppleIconBundle(at: url)
            }
            if fm.fileExists(atPath: projectJSONURL.path) {
                return try loadProjectJSON(at: projectJSONURL, requireTrayAsset: requireTrayAsset)
            }
            if fm.fileExists(atPath: legacyJSONURL.path) {
                return try loadProjectJSON(at: legacyJSONURL, requireTrayAsset: requireTrayAsset)
            }
            throw CLIError.validationFailed([
                "Directory '\(url.path)' contains neither '\(projectFilename)' nor '\(AppleIconBundleCodec.manifestFilename)'."
            ])
        }

        if url.lastPathComponent == AppleIconBundleCodec.manifestFilename {
            return try loadAppleIconBundle(at: url.deletingLastPathComponent())
        }

        return try loadProjectJSON(at: url, requireTrayAsset: requireTrayAsset)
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

        // Collect all referenced asset names (preserving order, deduplicated).
        var referencedAssets: [String] = []
        var seen: Set<String> = []
        func registerAsset(_ name: String) {
            if seen.insert(name).inserted {
                referencedAssets.append(name)
            }
        }

        for layer in project.foregroundLayers {
            registerAsset(layer.assetPath)
        }
        if case .fullBleedImage(let bgPath) = project.background {
            registerAsset(bgPath)
        }
        for appearance in IconAppearance.allCases {
            if case .fullBleedImage(let bgPath) = project.appearanceBackgrounds[appearance] {
                registerAsset(bgPath)
            }
        }
        if requireTrayAsset, case .customAsset(let trayPath) = project.trayIcon.source {
            registerAsset(trayPath)
        }

        for assetName in referencedAssets {
            // Unsafe names are already reported by project.validate(); skip filesystem access for safety.
            guard AppleIconBundleCodec.isSafeAssetName(assetName) else {
                continue
            }

            let assetURL = assetsDir.appendingPathComponent(assetName, isDirectory: false)
            do {
                let assetData = try SafeFileIO.readRegularFile(relativePath: assetName, under: assetsDir)
                if assetData.isEmpty {
                    issues.append("Referenced asset '\(assetName)' is empty (0 bytes)")
                    continue
                }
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
        let projectName = rawName.isEmpty ? "AppIcon" : rawName
        return AppleIconBundleCodec.reconstructProject(
            from: bundle,
            name: projectName,
            canvasSize: IconProject.defaultCanvasSize
        )
    }

    private static func validateAssetPayload(data: Data, assetName: String) -> String? {
        if assetName.lowercased().hasSuffix(".svg") {
            guard SafeFileIO.isValidSVGData(data) else {
                return "Asset '\(assetName)' is not a valid SVG document"
            }
            return nil
        }

        guard let size = LayerNormalizer.rasterDimensions(from: data) else {
            return "Asset '\(assetName)' could not be decoded as a valid image"
        }
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0 else {
            return "Asset '\(assetName)' has non-positive dimensions (\(width)x\(height))"
        }
        guard width == height else {
            return "Asset '\(assetName)' must be square, got \(width)x\(height)"
        }
        // Also ensure full decoding succeeds so corrupt images fail early.
        do {
            _ = try LayerNormalizer.cgImage(from: data)
        } catch {
            return "Asset '\(assetName)' failed image decoding: \(error.localizedDescription)"
        }
        return nil
    }
}
