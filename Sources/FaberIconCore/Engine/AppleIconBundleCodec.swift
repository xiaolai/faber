import FaberCore
import FaberRust
import CoreGraphics
import Foundation

/// Top-level `fill` entry in Apple Icon Composer `icon.json`.
public struct AppleIconFill: Codable, Equatable, Hashable, Sendable {
    public var solid: String?
    public var linearGradient: [String]?

    enum CodingKeys: String, CodingKey {
        case solid
        case linearGradient = "linear-gradient"
    }

    public init(solid: String? = nil, linearGradient: [String]? = nil) {
        self.solid = solid
        self.linearGradient = linearGradient
    }

    public init(color: SRGBColor) {
        self.solid = color.appleSRGBString
        self.linearGradient = nil
    }
}

/// Appearance-specific `fill-specializations` entry in Apple Icon Composer `icon.json`.
public struct AppleIconFillSpecialization: Codable, Equatable, Hashable, Sendable {
    public var appearance: String
    public var value: AppleIconFill

    public init(appearance: String, value: AppleIconFill) {
        self.appearance = appearance
        self.value = value
    }
}

/// Appearance-specific boolean specialization (e.g. `hidden-specializations`) in Apple Icon Composer `icon.json`.
/// Omit `appearance` (`nil`) to specify the default value across all appearances.
public struct AppleIconBoolSpecialization: Codable, Equatable, Hashable, Sendable {
    public var appearance: String?
    public var value: Bool

    public init(appearance: String? = nil, value: Bool) {
        self.appearance = appearance
        self.value = value
    }
}

/// Layer transform in Apple Icon Composer `icon.json`.
public struct AppleIconPosition: Codable, Equatable, Hashable, Sendable {
    public var scale: Double
    public var translationInPoints: [Double]

    enum CodingKeys: String, CodingKey {
        case scale
        case translationInPoints = "translation-in-points"
    }

    public init(scale: Double = 1.0, translationX: Double = 0.0, translationY: Double = 0.0) {
        self.scale = scale
        self.translationInPoints = [translationX, translationY]
    }
}

/// Individual layer inside a group in Apple Icon Composer `icon.json`.
public struct AppleIconLayer: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var imageName: String
    public var glass: Bool
    public var position: AppleIconPosition?
    public var opacity: Double?

    enum CodingKeys: String, CodingKey {
        case name
        case imageName = "image-name"
        case glass
        case position
        case opacity
    }

    public init(
        name: String,
        imageName: String,
        glass: Bool,
        position: AppleIconPosition? = nil,
        opacity: Double? = nil
    ) {
        self.name = name
        self.imageName = imageName
        self.glass = glass
        self.position = position
        self.opacity = opacity
    }
}

/// Group shadow configuration in Apple Icon Composer `icon.json`.
public struct AppleIconShadow: Codable, Equatable, Hashable, Sendable {
    public var kind: ShadowKind
    public var opacity: Double

    public init(kind: ShadowKind = .none, opacity: Double = 0.0) {
        self.kind = kind
        self.opacity = opacity
    }

    public init(spec: ShadowSpec) {
        self.kind = spec.kind
        self.opacity = spec.opacity
    }
}

/// Group translucency configuration in Apple Icon Composer `icon.json`.
public struct AppleIconTranslucency: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    public var value: Double

    public init(enabled: Bool = false, value: Double = 0.0) {
        self.enabled = enabled
        self.value = value
    }

    public init(spec: TranslucencySpec) {
        self.enabled = spec.enabled
        self.value = spec.value
    }
}

/// Layer group in Apple Icon Composer `icon.json`.
/// `groups[0]` is the frontmost foreground group; the last group is the full-bleed background.
public struct AppleIconGroup: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var layers: [AppleIconLayer]
    public var specular: Bool
    public var shadow: AppleIconShadow
    public var translucency: AppleIconTranslucency
    public var hidden: Bool?
    public var hiddenSpecializations: [AppleIconBoolSpecialization]?

    enum CodingKeys: String, CodingKey {
        case name
        case layers
        case specular
        case shadow
        case translucency
        case hidden
        case hiddenSpecializations = "hidden-specializations"
    }

    public init(
        name: String,
        layers: [AppleIconLayer],
        specular: Bool = false,
        shadow: AppleIconShadow = AppleIconShadow(),
        translucency: AppleIconTranslucency = AppleIconTranslucency(),
        hidden: Bool? = nil,
        hiddenSpecializations: [AppleIconBoolSpecialization]? = nil
    ) {
        self.name = name
        self.layers = layers
        self.specular = specular
        self.shadow = shadow
        self.translucency = translucency
        self.hidden = hidden
        self.hiddenSpecializations = hiddenSpecializations
    }
}

/// Platform compatibility block in Apple Icon Composer `icon.json`.
public struct AppleIconSupportedPlatforms: Codable, Equatable, Hashable, Sendable {
    public var circles: [String]
    public var squares: String

    public init(circles: [String] = ["watchOS"], squares: String = "shared") {
        self.circles = circles
        self.squares = squares
    }
}

/// Exact `icon.json` manifest schema compatible with Xcode 26/27 `xcrun actool` and `ictool`.
public struct AppleIconManifest: Codable, Equatable, Hashable, Sendable {
    public var fill: AppleIconFill?
    public var fillSpecializations: [AppleIconFillSpecialization]?
    /// Ordered top-to-bottom: `groups[0]` = frontmost foreground, last group = full-bleed background.
    public var groups: [AppleIconGroup]
    public var supportedPlatforms: AppleIconSupportedPlatforms

    enum CodingKeys: String, CodingKey {
        case fill
        case fillSpecializations = "fill-specializations"
        case groups
        case supportedPlatforms = "supported-platforms"
    }

    public init(
        fill: AppleIconFill? = nil,
        fillSpecializations: [AppleIconFillSpecialization]? = nil,
        groups: [AppleIconGroup],
        supportedPlatforms: AppleIconSupportedPlatforms = AppleIconSupportedPlatforms()
    ) {
        self.fill = fill
        self.fillSpecializations = fillSpecializations
        self.groups = groups
        self.supportedPlatforms = supportedPlatforms
    }
}

/// In-memory representation of a complete Apple `.icon` bundle (`icon.json` + `Assets/`).
public struct AppleIconBundle: Equatable, Sendable {
    public var manifest: AppleIconManifest
    /// Map of relative asset filename (inside `Assets/`) to raw PNG/SVG bytes.
    public var assets: [String: Data]

    public init(manifest: AppleIconManifest, assets: [String: Data]) {
        self.manifest = manifest
        self.assets = assets
    }
}

/// Validation and I/O errors for Apple `.icon` bundles.
public enum AppleIconBundleError: Error, Equatable, LocalizedError, Sendable {
    case emptyGroups
    case emptyLayers(groupName: String)
    case unsafeAssetName(String)
    case missingAsset(String)
    case emptyAssetData(String)
    case invalidAssetPayload(String)
    case invalidSize(assetName: String, width: Int, height: Int)
    case nonSquareAsset(assetName: String, width: Int, height: Int)
    case invalidPosition(layerName: String, reason: String)
    case invalidProject([String])
    case missingManifest(String)
    case malformedManifest(String)

    public var errorDescription: String? {
        switch self {
        case .emptyGroups:
            return "Apple .icon manifest must contain at least one layer group."
        case .emptyLayers(let groupName):
            return "Layer group '\(groupName)' must contain at least one layer."
        case .unsafeAssetName(let name):
            return "Asset name '\(name)' is invalid or attempts path traversal."
        case .missingAsset(let name):
            return "Referenced asset '\(name)' is missing from Assets/."
        case .emptyAssetData(let name):
            return "Asset '\(name)' contains zero bytes."
        case .invalidAssetPayload(let name):
            return "Asset '\(name)' is neither a valid raster image nor a valid SVG document."
        case .invalidSize(let name, let width, let height):
            return "Asset '\(name)' has non-positive dimensions (\(width)×\(height))."
        case .nonSquareAsset(let name, let width, let height):
            return "Asset '\(name)' must be square, got \(width)×\(height)."
        case .invalidPosition(let layerName, let reason):
            return "Layer '\(layerName)' has invalid position: \(reason)."
        case .invalidProject(let issues):
            return "IconProject validation failed: \(issues.joined(separator: "; "))."
        case .missingManifest(let path):
            return "Missing icon.json at '\(path)'."
        case .malformedManifest(let detail):
            return "Malformed icon.json: \(detail)."
        }
    }
}

/// Reads, validates, constructs, and writes native Apple Icon Composer `.icon` bundles.
public enum AppleIconBundleCodec {
    public static let manifestFilename = "icon.json"
    public static let assetsDirectoryName = "Assets"

    /// Returns `true` iff `name` is a safe single-component filename with no path traversal or separators.
    public static func isSafeAssetName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        let control = name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        return faber_icon_filename_v1(bytes, bytes.count, control)
    }

    /// Validates an `AppleIconManifest` and its accompanying asset payload map.
    /// Rejects empty groups/layers, unsafe asset names (path traversal), missing assets,
    /// and non-positive or non-square raster dimensions.
    public static func validate(
        manifest: AppleIconManifest,
        assets: [String: Data]? = nil,
        explicitDimensions: [String: CGSize]? = nil
    ) throws {
        guard !manifest.groups.isEmpty else {
            throw AppleIconBundleError.emptyGroups
        }

        for group in manifest.groups {
            guard !group.layers.isEmpty else {
                throw AppleIconBundleError.emptyLayers(groupName: group.name)
            }

            for layer in group.layers {
                guard isSafeAssetName(layer.imageName) else {
                    throw AppleIconBundleError.unsafeAssetName(layer.imageName)
                }

                if let position = layer.position {
                    let xy = position.translationInPoints
                    let issue = faber_icon_geometry_v1(position.scale, xy.count, xy.first ?? .nan, xy.last ?? .nan)
                    if issue == 1 {
                        throw AppleIconBundleError.invalidPosition(
                            layerName: layer.name,
                            reason: "scale \(position.scale) outside \(ForegroundLayer.validScaleRange)"
                        )
                    }
                    if issue == 2 {
                        throw AppleIconBundleError.invalidPosition(
                            layerName: layer.name,
                            reason: "translation-in-points must contain exactly 2 finite numbers"
                        )
                    }
                }

                if let explicitSize = explicitDimensions?[layer.imageName] {
                    try validateSquareSize(explicitSize, assetName: layer.imageName)
                }

                if let assets {
                    guard let data = assets[layer.imageName] else {
                        throw AppleIconBundleError.missingAsset(layer.imageName)
                    }
                    guard !data.isEmpty else {
                        throw AppleIconBundleError.emptyAssetData(layer.imageName)
                    }
                    if let rasterSize = LayerNormalizer.rasterDimensions(from: data) {
                        try validateSquareSize(rasterSize, assetName: layer.imageName)
                    } else if !SafeFileIO.isValidSVGData(data) {
                        throw AppleIconBundleError.invalidAssetPayload(layer.imageName)
                    }
                }
            }
        }

        if let assets {
            for assetName in assets.keys where !isSafeAssetName(assetName) {
                throw AppleIconBundleError.unsafeAssetName(assetName)
            }
        }
    }

    /// Validates an `AppleIconBundle` in full.
    public static func validate(_ bundle: AppleIconBundle) throws {
        try validate(manifest: bundle.manifest, assets: bundle.assets)
    }

    /// Encodes `AppleIconManifest` to deterministic, sorted-keys pretty-printed JSON.
    public static func encodeManifest(_ manifest: AppleIconManifest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(manifest)
    }

    /// Decodes `AppleIconManifest` from `icon.json` data.
    public static func decodeManifest(from data: Data) throws -> AppleIconManifest {
        do {
            return try JSONDecoder().decode(AppleIconManifest.self, from: data)
        } catch {
            throw AppleIconBundleError.malformedManifest(error.localizedDescription)
        }
    }

    /// Converts an `IconProject` + foreground/background asset map into a validated `AppleIconBundle`.
    /// Preserves exact top-to-bottom ordering: `groups[0]` = frontmost foreground, last group = full-bleed background.
    public static func makeBundle(
        from project: IconProject,
        assets: [String: Data] = [:]
    ) throws -> AppleIconBundle {
        let issues = project.validate()
        guard issues.isEmpty else {
            throw AppleIconBundleError.invalidProject(issues)
        }

        var resolvedAssets = assets
        var groups: [AppleIconGroup] = []
        let foregroundAssetNamesLower = Set(project.foregroundLayers.map { $0.assetPath.lowercased() })

        // Foreground groups first: groups[0] is frontmost.
        for (index, rawFG) in project.foregroundLayers.enumerated() {
            let fg = rawFG.resolved(for: .apple)
            var layerImageName = fg.assetPath
            var effectiveScale = fg.scale
            // Bake rotationDegrees into a bundle-local rotated PNG since Apple icon.json has no rotation field.
            if faber_icon_bake_v1(fg.rotationDegrees) {
                guard let sourceData = resolvedAssets[fg.assetPath] else {
                    throw AppleIconBundleError.missingAsset(fg.assetPath)
                }
                let sourceImage = try LayerNormalizer.cgImage(from: sourceData)
                let (rotatedImage, scale) = try renderRotatedSquare(sourceImage, degrees: fg.rotationDegrees, scale: fg.scale)
                let rotatedPNG = try LayerNormalizer.pngData(from: rotatedImage)
                let baseStem = (fg.assetPath as NSString).deletingPathExtension
                let uniqueName = Self.uniqueAssetName(
                    preferred: "__faber_rot_\(index)_\(baseStem).png",
                    avoiding: Set(resolvedAssets.keys)
                )
                resolvedAssets[uniqueName] = rotatedPNG
                layerImageName = uniqueName
                effectiveScale = scale
            }

            let layer = AppleIconLayer(
                name: fg.name,
                imageName: layerImageName,
                glass: fg.glass,
                position: AppleIconPosition(
                    scale: effectiveScale,
                    translationX: fg.offsetX,
                    translationY: fg.offsetY
                ),
                opacity: fg.opacity < 1.0 ? fg.opacity : nil
            )
            let group = AppleIconGroup(
                name: fg.name,
                layers: [layer],
                specular: fg.specular,
                shadow: AppleIconShadow(spec: fg.contactShadow),
                translucency: AppleIconTranslucency(spec: fg.translucency)
            )
            groups.append(group)
        }

        // Full-bleed background group ALWAYS last.
        // Never allow a colliding foreground asset name (including case-insensitive matches) to replace a generated background.
        // Hide the light background plate in Dark / Tinted renditions so Apple's `ictool`
        // and macOS 26/27 Liquid Glass reveal the baked dark plate or native glass translucency.
        // Note: Xcode 26/27 `actool`/`ictool` rejects `"appearance": "clear"` in `hidden-specializations`
        // and uses `{ "value": true }` (omitted `appearance`) as the default for dark-only groups.
        let hasActiveTexture = (project.backgroundTexture?.intensity ?? 0) > 0
            || (project.appearanceBackgroundTextures?[.dark].map { $0.intensity > 0 } ?? false)
        let hasDarkOverride = project.appearanceBackgrounds[.dark] != nil
            || project.appearanceBackgroundTextures?[.dark] != nil
        let needsDarkBakedPlate = hasActiveTexture || hasDarkOverride
        let backgroundHiddenSpecializations = [
            AppleIconBoolSpecialization(appearance: "dark", value: true),
            AppleIconBoolSpecialization(appearance: "tinted", value: true),
        ]
        let backgroundGroup: AppleIconGroup
        func reservation(_ preferred: String, preset: Bool = false) -> UInt8 {
            let name = preferred.lowercased()
            let occupied = preset ? resolvedAssets[preferred] != nil : resolvedAssets.keys.contains { $0.lowercased() == name }
            return faber_icon_reserve_v1(preset, foregroundAssetNamesLower.contains(name), occupied)
        }
        if needsDarkBakedPlate {
            let darkSpec = project.appearanceBackgrounds[.dark] ?? project.background
            let darkTex = project.effectiveBackgroundTexture(for: .dark)
            let rawDarkImage = try MaterialPresets.renderBackground(
                spec: darkSpec,
                texture: darkTex,
                assets: resolvedAssets,
                canvasSize: project.canvasSize
            )
            let darkImage = project.appearanceBackgrounds[.dark] != nil
                ? rawDarkImage
                : try IconCompositor.applyDarkBackgroundTreatment(to: rawDarkImage, canvasSize: project.canvasSize)
            let darkPreferred = "__faber_bg_dark.png"
            let darkName = reservation(darkPreferred) == 2
                ? Self.uniqueAssetName(preferred: "__faber_bg_dark.png", avoiding: Set(resolvedAssets.keys))
                : darkPreferred
            resolvedAssets[darkName] = try LayerNormalizer.pngData(from: darkImage)
            let darkGroup = AppleIconGroup(
                name: "Background (Dark)",
                layers: [
                    AppleIconLayer(name: "Dark Background", imageName: darkName, glass: false)
                ],
                specular: false,
                shadow: AppleIconShadow(kind: .none, opacity: 0.0),
                translucency: AppleIconTranslucency(enabled: false, value: 0.0),
                hiddenSpecializations: [
                    AppleIconBoolSpecialization(appearance: nil, value: true),
                    AppleIconBoolSpecialization(appearance: "dark", value: false),
                ]
            )
            groups.append(darkGroup)
        }
        switch project.background {
        case .proceduralMaterial(let preset):
            let preferredName = preset.defaultAssetName
            let action = reservation(preferredName, preset: true)
            let hasActivePrimaryTexture = (project.backgroundTexture?.intensity ?? 0) > 0
            let collides = action == 2 || (hasActivePrimaryTexture && action == 0)
            let assetName = collides
                ? Self.uniqueAssetName(preferred: "__faber_\(preferredName)", avoiding: Set(resolvedAssets.keys))
                : preferredName
            if hasActivePrimaryTexture || action != 0 {
                let image = try MaterialPresets.renderBackground(
                    spec: project.background,
                    texture: hasActivePrimaryTexture ? project.backgroundTexture : nil,
                    assets: resolvedAssets,
                    canvasSize: project.canvasSize
                )
                resolvedAssets[assetName] = try LayerNormalizer.pngData(from: image)
            }
            backgroundGroup = AppleIconGroup(
                name: "Background",
                layers: [
                    AppleIconLayer(name: preset.displayName, imageName: assetName, glass: false)
                ],
                specular: false,
                shadow: AppleIconShadow(kind: .none, opacity: 0.0),
                translucency: AppleIconTranslucency(enabled: false, value: 0.0),
                hiddenSpecializations: backgroundHiddenSpecializations
            )

        case .gradient:
            let preferredName = "bg_gradient.png"
            let collides = reservation(preferredName) == 2
            let assetName = collides
                ? Self.uniqueAssetName(preferred: "__faber_bg_gradient.png", avoiding: Set(resolvedAssets.keys))
                : preferredName
            let image = try MaterialPresets.renderBackground(
                spec: project.background,
                texture: project.backgroundTexture,
                assets: resolvedAssets,
                canvasSize: project.canvasSize
            )
            resolvedAssets[assetName] = try LayerNormalizer.pngData(from: image)
            backgroundGroup = AppleIconGroup(
                name: "Background",
                layers: [
                    AppleIconLayer(name: "Gradient Background", imageName: assetName, glass: false)
                ],
                specular: false,
                shadow: AppleIconShadow(kind: .none, opacity: 0.0),
                translucency: AppleIconTranslucency(enabled: false, value: 0.0),
                hiddenSpecializations: backgroundHiddenSpecializations
            )

        case .solid:
            let preferredName = "bg_solid.png"
            let collides = reservation(preferredName) == 2
            let assetName = collides
                ? Self.uniqueAssetName(preferred: "__faber_bg_solid.png", avoiding: Set(resolvedAssets.keys))
                : preferredName
            let image = try MaterialPresets.renderBackground(
                spec: project.background,
                texture: project.backgroundTexture,
                assets: resolvedAssets,
                canvasSize: project.canvasSize
            )
            resolvedAssets[assetName] = try LayerNormalizer.pngData(from: image)
            backgroundGroup = AppleIconGroup(
                name: "Background",
                layers: [
                    AppleIconLayer(name: "Solid Background", imageName: assetName, glass: false)
                ],
                specular: false,
                shadow: AppleIconShadow(kind: .none, opacity: 0.0),
                translucency: AppleIconTranslucency(enabled: false, value: 0.0),
                hiddenSpecializations: backgroundHiddenSpecializations
            )

        case .fullBleedImage(let assetPath):
            let resolvedLayerAsset: String
            if let texture = project.backgroundTexture, texture.intensity > 0 {
                let preferredName = "__faber_bg_light.png"
                resolvedLayerAsset = reservation(preferredName) == 2
                    ? Self.uniqueAssetName(preferred: "__faber_bg_light.png", avoiding: Set(resolvedAssets.keys))
                    : preferredName
                let image = try MaterialPresets.renderBackground(
                    spec: project.background,
                    texture: texture,
                    assets: resolvedAssets,
                    canvasSize: project.canvasSize
                )
                resolvedAssets[resolvedLayerAsset] = try LayerNormalizer.pngData(from: image)
            } else {
                resolvedLayerAsset = assetPath
            }
            backgroundGroup = AppleIconGroup(
                name: "Background",
                layers: [
                    AppleIconLayer(name: "Background Image", imageName: resolvedLayerAsset, glass: false)
                ],
                specular: false,
                shadow: AppleIconShadow(kind: .none, opacity: 0.0),
                translucency: AppleIconTranslucency(enabled: false, value: 0.0),
                hiddenSpecializations: backgroundHiddenSpecializations
            )
        }
        groups.append(backgroundGroup)

        let darkFillSpec = AppleIconFillSpecialization(
            appearance: "dark",
            value: AppleIconFill(
                linearGradient: [
                    SRGBColor(red: 0.13, green: 0.14, blue: 0.18, alpha: 1.0).appleSRGBString,
                    SRGBColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0).appleSRGBString,
                ]
            )
        )

        let manifest = AppleIconManifest(
            fill: AppleIconFill(color: project.background.fallbackFillColor),
            fillSpecializations: [darkFillSpec],
            groups: groups,
            supportedPlatforms: AppleIconSupportedPlatforms(circles: ["watchOS"], squares: "shared")
        )
        let bundle = AppleIconBundle(manifest: manifest, assets: resolvedAssets)
        try validate(bundle)
        return bundle
    }

    /// Writes a validated `.icon` bundle directory (`icon.json` + `Assets/<file>`) safely without following symlinks.
    public static func write(_ bundle: AppleIconBundle, to bundleURL: URL) throws {
        try validate(bundle)

        let manifestData = try encodeManifest(bundle.manifest)
        _ = try SafeFileIO.writeFile(manifestData, relativePath: manifestFilename, under: bundleURL)

        for name in bundle.assets.keys.sorted() {
            guard isSafeAssetName(name), let data = bundle.assets[name] else {
                throw AppleIconBundleError.unsafeAssetName(name)
            }
            _ = try SafeFileIO.writeFile(data, relativePath: "\(assetsDirectoryName)/\(name)", under: bundleURL)
        }
    }

    /// Reads and validates an Apple `.icon` bundle directory (`icon.json` + `Assets/`) without following symlinks.
    public static func read(from bundleURL: URL) throws -> AppleIconBundle {
        let manifestURL = bundleURL.appendingPathComponent(manifestFilename, isDirectory: false)
        let manifestData: Data
        do {
            manifestData = try SafeFileIO.readRegularFile(relativePath: manifestFilename, under: bundleURL)
        } catch let error as SafeFileIOError {
            if case .ioFailed = error {
                throw AppleIconBundleError.missingManifest(manifestURL.path)
            }
            throw error
        }
        let manifest = try decodeManifest(from: manifestData)

        // Pre-validate manifest structure & asset name safety BEFORE touching filesystem paths.
        try validate(manifest: manifest, assets: nil)

        var loadedAssets: [String: Data] = [:]

        for group in manifest.groups {
            for layer in group.layers {
                let assetName = layer.imageName
                guard isSafeAssetName(assetName) else {
                    throw AppleIconBundleError.unsafeAssetName(assetName)
                }
                if loadedAssets[assetName] != nil { continue }

                do {
                    loadedAssets[assetName] = try SafeFileIO.readRegularFile(
                        relativePath: "\(assetsDirectoryName)/\(assetName)",
                        under: bundleURL
                    )
                } catch let error as SafeFileIOError {
                    if case .ioFailed = error {
                        throw AppleIconBundleError.missingAsset(assetName)
                    }
                    throw error
                }
            }
        }

        let bundle = AppleIconBundle(manifest: manifest, assets: loadedAssets)
        try validate(bundle)
        return bundle
    }

    /// Reconstructs an `IconProject` from a validated `AppleIconBundle` while preserving
    /// top-level manifest fill and ordered layer stack. Promotes the final group to a
    /// full-bleed background only when it is unambiguously a single-layer background group.
    public static func reconstructProject(
        from bundle: AppleIconBundle,
        name: String = "Icon",
        canvasSize: Int = IconProject.defaultCanvasSize
    ) -> IconProject {
        let groups = bundle.manifest.groups
        let fallbackColor = bundle.manifest.fill?.solid.flatMap(SRGBColor.init(appleSRGBString:)) ?? .crispWhiteBase

        let backgroundSpec: BackgroundSpec
        let foregroundGroups: ArraySlice<AppleIconGroup>
        if let lastGroup = groups.last,
           lastGroup.layers.count == 1,
           let bgLayer = lastGroup.layers.first,
           Self.isExplicitBackgroundGroup(lastGroup, totalGroupCount: groups.count) {
            backgroundSpec = .fullBleedImage(assetPath: bgLayer.imageName)
            foregroundGroups = groups.dropLast()
        } else {
            backgroundSpec = .solid(fallbackColor)
            foregroundGroups = groups[...]
        }

        var appearanceBackgrounds: [IconAppearance: BackgroundSpec] = [:]
        var foregroundLayers: [ForegroundLayer] = []
        for group in foregroundGroups {
            if group.name == "Background (Dark)", group.layers.count == 1,
               let darkLayer = group.layers.first,
               group.hidden == true || group.hiddenSpecializations?.contains(where: { $0.appearance == nil && $0.value == true }) == true {
                appearanceBackgrounds[.dark] = .fullBleedImage(assetPath: darkLayer.imageName)
                continue
            }
            for layer in group.layers {
                let translation = layer.position?.translationInPoints ?? []
                let pose = faber_icon_loader_pose_v1(translation.count, translation.first ?? 0,
                    translation.dropFirst().first ?? 0, layer.position != nil, layer.position?.scale ?? 0,
                    layer.opacity != nil, layer.opacity ?? 0)
                foregroundLayers.append(
                    ForegroundLayer(
                        name: layer.name,
                        assetPath: layer.imageName,
                        scale: pose.scale,
                        offsetX: pose.x,
                        offsetY: pose.y,
                        rotationDegrees: 0.0,
                        opacity: pose.opacity,
                        glass: layer.glass,
                        specular: group.specular,
                        translucency: TranslucencySpec(enabled: group.translucency.enabled, value: group.translucency.value),
                        contactShadow: ShadowSpec(kind: group.shadow.kind, opacity: group.shadow.opacity)
                    )
                )
            }
        }

        return IconProject(
            name: name,
            canvasSize: canvasSize,
            background: backgroundSpec,
            foregroundLayers: foregroundLayers,
            appearanceBackgrounds: appearanceBackgrounds
        )
    }

    private static func isExplicitBackgroundGroup(_ group: AppleIconGroup, totalGroupCount: Int) -> Bool {
        guard let layer = group.layers.first else { return false }
        let name = group.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let label = layer.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return faber_icon_bg_group_v1(group.layers.count, totalGroupCount, layer.position != nil,
            layer.glass, group.specular, layer.opacity ?? 1, name == "background" || label.contains("background"))
    }

    private static func uniqueAssetName(preferred: String, avoiding existing: Set<String>) -> String {
        let name = Array(preferred.utf8)
        let keys = Array(existing.joined(separator: "\0").utf8)
        let count = faber_icon_unique_v1(name, name.count, keys, keys.count, nil, 0)
        var output = [UInt8](repeating: 0, count: count)
        _ = faber_icon_unique_v1(name, name.count, keys, keys.count, &output, count)
        return String(decoding: output, as: UTF8.self)
    }

    private static func renderRotatedSquare(_ image: CGImage, degrees: Double, scale: Double) throws -> (CGImage, Double) {
        let rotation = faber_icon_rotation_v1(image.width, image.height, degrees, scale)
        let size = rotation.size
        guard size > 0 else { throw LayerNormalizerError.invalidCanvasSize(max(image.width, image.height)) }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }
        let s = CGFloat(size)
        context.clear(CGRect(x: 0, y: 0, width: s, height: s))
        context.interpolationQuality = .high
        context.translateBy(x: s * 0.5, y: s * 0.5)
        context.rotate(by: rotation.radians)
        let drawW = CGFloat(image.width)
        let drawH = CGFloat(image.height)
        context.draw(image, in: CGRect(x: -drawW * 0.5, y: -drawH * 0.5, width: drawW, height: drawH))
        guard let result = context.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return (result, rotation.scale)
    }

    private static func validateSquareSize(_ size: CGSize, assetName: String) throws {
        let width = Int(exactly: size.width.rounded()) ?? 0
        let height = Int(exactly: size.height.rounded()) ?? 0
        let issue = faber_icon_manifest_size_v1(UInt64(clamping: width), UInt64(clamping: height))
        if issue == 1 {
            throw AppleIconBundleError.invalidSize(assetName: assetName, width: width, height: height)
        }
        if issue == 2 {
            throw AppleIconBundleError.nonSquareAsset(assetName: assetName, width: width, height: height)
        }
    }
}
