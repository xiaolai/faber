import CryptoKit
import Darwin
import FaberCore
import FaberRust
import Foundation

/// Errors thrown by the canonical `IconStudioEditEngine` (shared by CLI, plugin, and `faber.icon-asset` blade).
public enum IconStudioEditError: Error, Equatable, LocalizedError, Sendable {
    case usage(String)
    case validationFailed([String])
    case conflict(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .usage(let msg), .conflict(let msg), .notFound(let msg): msg
        case .validationFailed(let issues): issues.joined(separator: "; ")
        }
    }
}

/// Deterministic edit result supporting dry-run preview (`mutatedSource: false`) and atomic apply.
public struct IconStudioEditResult: Equatable, Sendable {
    public var ok: Bool
    public var dryRun: Bool
    public var mutatedSource: Bool
    public var sourceFormat: String // "faber.json" | "apple.icon"
    public var baseDigest: String
    public var candidateDigest: String
    public var beforeText: String
    public var afterText: String
    public var summary: String

    public init(
        ok: Bool = true,
        dryRun: Bool,
        mutatedSource: Bool,
        sourceFormat: String,
        baseDigest: String,
        candidateDigest: String,
        beforeText: String,
        afterText: String,
        summary: String
    ) {
        self.ok = ok
        self.dryRun = dryRun
        self.mutatedSource = mutatedSource
        self.sourceFormat = sourceFormat
        self.baseDigest = baseDigest
        self.candidateDigest = candidateDigest
        self.beforeText = beforeText
        self.afterText = afterText
        self.summary = summary
    }
}

/// Single authoritative edit engine for BOTH `faber.json` (`IconProject`) and Apple `.icon`/`icon.json`
/// (`AppleIconManifest`), routed through the Rust `core/icon` `faber_icon_command_v1` kernel.
public enum IconStudioEditEngine {
    public struct ColorInput: Decodable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double
        public let alpha: Double?

        public init(red: Double, green: Double, blue: Double, alpha: Double? = 1.0) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        public init(_ srgb: SRGBColor) {
            self.red = srgb.red
            self.green = srgb.green
            self.blue = srgb.blue
            self.alpha = srgb.alpha
        }

        fileprivate func validatedSRGB(label: String) throws -> SRGBColor {
            let a = alpha ?? 1.0
            for (name, val) in [("red", red), ("green", green), ("blue", blue), ("alpha", a)] {
                guard val.isFinite, (0.0...1.0).contains(val) else {
                    throw IconStudioEditError.validationFailed(["\(label).\(name) (\(val)) must be finite and in 0.0...1.0."])
                }
            }
            return SRGBColor(red: red, green: green, blue: blue, alpha: a)
        }
    }

    public struct EditOperation: Decodable, Sendable {
        public enum Kind: String, Decodable, Sendable {
            case transform, reset, delete, move
            case background
            case backgroundTexture = "background-texture"
            case layerState = "layer-state"
            case platformBackground = "platform-background"
            case trayIcon = "tray-icon"
        }

        public let op: Kind
        public let id: UUID?
        public let layerName: String?
        public let destination: Int?
        public let scale, offsetX, offsetY, rotationDegrees, opacity: Double?
        public let enabled: Bool?
        public let kind: BackgroundTextureKind?
        public let intensity: Double?
        public let assetPath: String?
        public let seed: UInt64?
        public let appearance: IconAppearance?
        public let platform: String?
        public let resetPlatform: Bool?
        // Background fill fields (`op: "background"`)
        public let fillType: String?
        public let color: ColorInput?
        public let startColor: ColorInput?
        public let endColor: ColorInput?
        public let angleDegrees: Double?
        public let gradientKind: GradientKind?
        public let preset: MaterialPresetID?
        // Layer state fields (`op: "layer-state"`)
        public let visible: Bool?
        public let glass: Bool?
        public let specular: Bool?
        public let contactShadow: ShadowSpec?
        public let translucency: TranslucencySpec?
        // Per-platform background style (`op: "platform-background"`)
        public let backgroundStyle: PlatformBackgroundStyle?
        // Tray icon spec (`op: "tray-icon"`)
        public let traySource: String?
        public let alphaThreshold: Double?
        public let renderingMode: TrayRenderingMode?
        public let opticalFit: TrayOpticalFitMode?
        public let opticalWeightCompensation: Bool?
        public let opticalCentering: Bool?
        public let templateStyle: TrayTemplateStyle?
        public let resetTray: Bool?

        public init(
            op: Kind,
            id: UUID? = nil,
            layerName: String? = nil,
            destination: Int? = nil,
            scale: Double? = nil,
            offsetX: Double? = nil,
            offsetY: Double? = nil,
            rotationDegrees: Double? = nil,
            opacity: Double? = nil,
            enabled: Bool? = nil,
            kind: BackgroundTextureKind? = nil,
            intensity: Double? = nil,
            assetPath: String? = nil,
            seed: UInt64? = nil,
            appearance: IconAppearance? = nil,
            platform: String? = nil,
            resetPlatform: Bool? = nil,
            fillType: String? = nil,
            color: ColorInput? = nil,
            startColor: ColorInput? = nil,
            endColor: ColorInput? = nil,
            angleDegrees: Double? = nil,
            gradientKind: GradientKind? = nil,
            preset: MaterialPresetID? = nil,
            visible: Bool? = nil,
            glass: Bool? = nil,
            specular: Bool? = nil,
            contactShadow: ShadowSpec? = nil,
            translucency: TranslucencySpec? = nil,
            backgroundStyle: PlatformBackgroundStyle? = nil,
            traySource: String? = nil,
            alphaThreshold: Double? = nil,
            renderingMode: TrayRenderingMode? = nil,
            opticalFit: TrayOpticalFitMode? = nil,
            opticalWeightCompensation: Bool? = nil,
            opticalCentering: Bool? = nil,
            templateStyle: TrayTemplateStyle? = nil,
            resetTray: Bool? = nil
        ) {
            self.op = op
            self.id = id
            self.layerName = layerName
            self.destination = destination
            self.scale = scale
            self.offsetX = offsetX
            self.offsetY = offsetY
            self.rotationDegrees = rotationDegrees
            self.opacity = opacity
            self.enabled = enabled
            self.kind = kind
            self.intensity = intensity
            self.assetPath = assetPath
            self.seed = seed
            self.appearance = appearance
            self.platform = platform
            self.resetPlatform = resetPlatform
            self.fillType = fillType
            self.color = color
            self.startColor = startColor
            self.endColor = endColor
            self.angleDegrees = angleDegrees
            self.gradientKind = gradientKind
            self.preset = preset
            self.visible = visible
            self.glass = glass
            self.specular = specular
            self.contactShadow = contactShadow
            self.translucency = translucency
            self.backgroundStyle = backgroundStyle
            self.traySource = traySource
            self.alphaThreshold = alphaThreshold
            self.renderingMode = renderingMode
            self.opticalFit = opticalFit
            self.opticalWeightCompensation = opticalWeightCompensation
            self.opticalCentering = opticalCentering
            self.templateStyle = templateStyle
            self.resetTray = resetTray
        }
    }

    /// Pure in-memory mutation entry point shared by CLI, MCP, plugins, and `IconWorkspace` / `StudioViewModel`.
    public static func apply(to original: IconProject, operation edit: EditOperation) throws -> IconProject {
        let updated = try applyToIconProject(original, edit: edit)
        let issues = updated.validate()
        guard issues.isEmpty else {
            throw IconStudioEditError.validationFailed(issues)
        }
        return updated
    }

    public static func apply(
        path: String,
        operationJSON: String,
        write: Bool = false,
        expectedBaseDigest: String? = nil
    ) throws -> IconStudioEditResult {
        let decoder = JSONDecoder()
        guard let edit = try? decoder.decode(EditOperation.self, from: Data(operationJSON.utf8)) else {
            throw IconStudioEditError.usage("Invalid icon edit. See 'faber icon-edit --help'.")
        }
        guard !path.isEmpty, !path.utf8.contains(0) else {
            throw SafeFileIOError.unsafePath(path)
        }

        let inputURL = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDir) else {
            throw SafeFileIOError.ioFailed("Path does not exist: '\(path)'.")
        }

        let targetFileURL: URL
        if isDir.boolValue {
            let iconJSON = inputURL.appendingPathComponent("icon.json")
            let faberJSON = inputURL.appendingPathComponent("faber.json")
            if FileManager.default.fileExists(atPath: iconJSON.path) {
                targetFileURL = iconJSON
            } else if FileManager.default.fileExists(atPath: faberJSON.path) {
                targetFileURL = faberJSON
            } else {
                throw IconStudioEditError.notFound("Directory '\(path)' lacks icon.json or faber.json.")
            }
        } else {
            targetFileURL = inputURL
        }

        let parentPath = targetFileURL.deletingLastPathComponent().path
        let leafName = targetFileURL.lastPathComponent
        guard let resolvedParentPtr = realpath(parentPath, nil) else {
            throw SafeFileIOError.ioFailed("Cannot resolve parent directory '\(parentPath)': \(String(cString: strerror(errno)))")
        }
        defer { free(resolvedParentPtr) }
        let resolvedParentURL = URL(fileURLWithPath: String(cString: resolvedParentPtr), isDirectory: true)
        let bytes = try SafeFileIO.readRegularFile(relativePath: leafName, under: resolvedParentURL)
        let baseDigest = sha256Hex(bytes)

        if let expected = expectedBaseDigest, !expected.isEmpty, expected != baseDigest {
            throw IconStudioEditError.conflict("Stale baseDigest (\(expected.prefix(12)) != \(baseDigest.prefix(12))).")
        }

        var fileMode: mode_t = 0o644
        let canonicalTargetURL = resolvedParentURL.appendingPathComponent(leafName)
        if write {
            var st = stat()
            guard lstat(canonicalTargetURL.path, &st) == 0 else {
                throw SafeFileIOError.ioFailed("Cannot stat '\(canonicalTargetURL.path)': \(String(cString: strerror(errno)))")
            }
            guard (st.st_mode & S_IFMT) != S_IFLNK else {
                throw SafeFileIOError.symlinkDisallowed(canonicalTargetURL.path)
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw SafeFileIOError.notRegularFile(canonicalTargetURL.path)
            }
            fileMode = st.st_mode & 0o777
        }

        let beforeText = String(data: bytes, encoding: .utf8) ?? ""
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        // Route IconProject (`faber.json`) or Apple Icon Composer (`icon.json` / `.icon`).
        if let project = try? decoder.decode(IconProject.self, from: bytes) {
            let updated = try apply(to: project, operation: edit)
            let encodedData = try encoder.encode(updated)
            let afterText = (String(data: encodedData, encoding: .utf8) ?? "") + "\n"
            let afterBytes = Data(afterText.utf8)
            if write {
                try SafeFileIO.writeRegularFileAtomically(afterBytes, to: canonicalTargetURL, mode: fileMode)
            }
            return IconStudioEditResult(
                dryRun: !write,
                mutatedSource: write,
                sourceFormat: "faber.json",
                baseDigest: baseDigest,
                candidateDigest: sha256Hex(afterBytes),
                beforeText: beforeText,
                afterText: afterText,
                summary: "\(edit.op.rawValue) on faber.json\(edit.layerName.map { " '\($0)'" } ?? "")"
            )
        }

        if let manifest = try? AppleIconBundleCodec.decodeManifest(from: bytes) {
            let updated = try applyToAppleManifest(manifest, edit: edit)
            let afterBytes = try AppleIconBundleCodec.encodeManifest(updated)
            let afterText = (String(data: afterBytes, encoding: .utf8) ?? "")
            if write {
                try SafeFileIO.writeRegularFileAtomically(afterBytes, to: canonicalTargetURL, mode: fileMode)
            }
            return IconStudioEditResult(
                dryRun: !write,
                mutatedSource: write,
                sourceFormat: "apple.icon",
                baseDigest: baseDigest,
                candidateDigest: sha256Hex(afterBytes),
                beforeText: beforeText,
                afterText: afterText,
                summary: "\(edit.op.rawValue) on icon.json\(edit.layerName.map { " '\($0)'" } ?? "")"
            )
        }

        throw IconStudioEditError.validationFailed(["Target JSON is neither a valid IconProject (faber.json) nor an Apple Icon Composer manifest (icon.json)."])
    }

    private static func applyToIconProject(_ original: IconProject, edit: EditOperation) throws -> IconProject {
        var project = original
        switch edit.op {
        case .background:
            if edit.enabled == false {
                guard let appearance = edit.appearance else {
                    throw IconStudioEditError.usage("background with enabled=false requires 'appearance'.")
                }
                project.appearanceBackgrounds.removeValue(forKey: appearance)
                return project
            }
            guard let rawFillType = edit.fillType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !rawFillType.isEmpty else {
                throw IconStudioEditError.usage("background requires 'fillType' (solid, gradient, material, preset, or image).")
            }
            let spec: BackgroundSpec
            switch rawFillType {
            case "solid":
                guard let color = edit.color else {
                    throw IconStudioEditError.usage("background fillType='solid' requires 'color'.")
                }
                spec = .solid(try color.validatedSRGB(label: "color"))
            case "gradient":
                guard let start = edit.startColor, let end = edit.endColor else {
                    throw IconStudioEditError.usage("background fillType='gradient' requires 'startColor' and 'endColor'.")
                }
                let angle = edit.angleDegrees ?? 180.0
                guard angle.isFinite else {
                    throw IconStudioEditError.validationFailed(["background angleDegrees must be finite."])
                }
                spec = .gradient(GradientSpec(
                    startColor: try start.validatedSRGB(label: "startColor"),
                    endColor: try end.validatedSRGB(label: "endColor"),
                    angleDegrees: angle,
                    kind: edit.gradientKind ?? .linear
                ))
            case "material", "preset":
                guard let preset = edit.preset else {
                    throw IconStudioEditError.usage("background fillType='\(rawFillType)' requires 'preset' (\(MaterialPresetID.allCases.map(\.rawValue).joined(separator: ", "))).")
                }
                spec = .proceduralMaterial(preset)
            case "image":
                guard let assetPath = edit.assetPath, !assetPath.isEmpty else {
                    throw IconStudioEditError.usage("background fillType='image' requires 'assetPath'.")
                }
                guard AppleIconBundleCodec.isSafeAssetName(assetPath) else {
                    throw IconStudioEditError.validationFailed(["background assetPath '\(assetPath)' is invalid or contains path traversal."])
                }
                spec = .fullBleedImage(assetPath: assetPath)
            default:
                throw IconStudioEditError.usage("Unknown background fillType '\(rawFillType)'. Expected solid, gradient, material, preset, or image.")
            }
            if let appearance = edit.appearance {
                project.appearanceBackgrounds[appearance] = spec
            } else {
                project.background = spec
            }
            return project

        case .backgroundTexture:
            guard let enabled = edit.enabled else {
                throw IconStudioEditError.usage("background-texture requires boolean 'enabled'.")
            }
            if !enabled {
                if let appearance = edit.appearance {
                    var map = project.appearanceBackgroundTextures ?? [:]
                    map.removeValue(forKey: appearance)
                    project.appearanceBackgroundTextures = map.isEmpty ? nil : map
                } else {
                    project.backgroundTexture = nil
                }
            } else {
                let existing = edit.appearance.flatMap { project.appearanceBackgroundTextures?[$0] } ?? project.backgroundTexture
                guard let resolvedKind = edit.kind ?? existing?.kind else {
                    throw IconStudioEditError.usage("background-texture with enabled=true requires 'kind'.")
                }
                let resolvedIntensity = edit.intensity ?? existing?.intensity ?? BackgroundTextureSpec.defaultIntensity
                let resolvedAssetPath = edit.assetPath ?? (resolvedKind == .customImage ? existing?.assetPath : nil)
                let resolvedSeed = edit.seed ?? existing?.seed
                let spec = BackgroundTextureSpec(
                    kind: resolvedKind,
                    intensity: resolvedIntensity,
                    assetPath: resolvedAssetPath,
                    seed: resolvedSeed
                )
                if let appearance = edit.appearance {
                    var map = project.appearanceBackgroundTextures ?? [:]
                    map[appearance] = spec
                    project.appearanceBackgroundTextures = map
                } else {
                    project.backgroundTexture = spec
                }
            }
            return project

        case .platformBackground:
            guard let rawPlatform = edit.platform, let platform = PlatformTarget(rawValue: rawPlatform) else {
                throw IconStudioEditError.usage("platform-background requires valid 'platform' (\(PlatformTarget.allCases.map(\.rawValue).joined(separator: ", "))).")
            }
            guard let style = edit.backgroundStyle else {
                throw IconStudioEditError.usage("platform-background requires 'backgroundStyle' (\(PlatformBackgroundStyle.allCases.map(\.rawValue).joined(separator: ", "))).")
            }
            if style == .osDefault {
                project.platformBackgroundStyles.removeValue(forKey: platform)
            } else {
                project.platformBackgroundStyles[platform] = style
            }
            return project

        case .trayIcon:
            let hasAnyField = edit.resetTray == true || edit.traySource != nil || edit.assetPath != nil
                || edit.scale != nil || edit.alphaThreshold != nil || edit.renderingMode != nil
                || edit.opticalFit != nil || edit.opticalWeightCompensation != nil
                || edit.opticalCentering != nil || edit.templateStyle != nil
            guard hasAnyField else {
                throw IconStudioEditError.usage("tray-icon requires at least one tray field or resetTray=true.")
            }
            var tray = project.trayIcon
            if edit.resetTray == true {
                tray.source = .autoFromForeground
            } else if let rawSource = edit.traySource?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                switch rawSource {
                case "auto", "auto-from-foreground":
                    tray.source = .autoFromForeground
                case "custom", "custom-asset":
                    guard let assetPath = edit.assetPath, !assetPath.isEmpty else {
                        throw IconStudioEditError.usage("tray-icon with traySource='custom' requires 'assetPath'.")
                    }
                    guard AppleIconBundleCodec.isSafeAssetName(assetPath) else {
                        throw IconStudioEditError.validationFailed(["trayIcon assetPath '\(assetPath)' is invalid or contains path traversal."])
                    }
                    tray.source = .customAsset(assetPath: assetPath)
                default:
                    throw IconStudioEditError.usage("Unknown traySource '\(rawSource)'. Expected 'auto' or 'custom'.")
                }
            } else if let assetPath = edit.assetPath {
                guard AppleIconBundleCodec.isSafeAssetName(assetPath) else {
                    throw IconStudioEditError.validationFailed(["trayIcon assetPath '\(assetPath)' is invalid or contains path traversal."])
                }
                tray.source = .customAsset(assetPath: assetPath)
            }
            if let scale = edit.scale {
                guard scale.isFinite, TrayIconSpec.validScaleRange.contains(scale) else {
                    throw IconStudioEditError.validationFailed(["trayIcon.scale (\(scale)) must be in \(TrayIconSpec.validScaleRange)."])
                }
                tray.scale = scale
            }
            if let alpha = edit.alphaThreshold {
                guard alpha.isFinite, TrayIconSpec.validAlphaThresholdRange.contains(alpha) else {
                    throw IconStudioEditError.validationFailed(["trayIcon.alphaThreshold (\(alpha)) must be in \(TrayIconSpec.validAlphaThresholdRange)."])
                }
                tray.alphaThreshold = alpha
            }
            if let renderingMode = edit.renderingMode { tray.renderingMode = renderingMode }
            if let opticalFit = edit.opticalFit { tray.opticalFit = opticalFit }
            if let weight = edit.opticalWeightCompensation { tray.opticalWeightCompensation = weight }
            if let center = edit.opticalCentering { tray.opticalCentering = center }
            if let templateStyle = edit.templateStyle { tray.templateStyle = templateStyle }
            project.trayIcon = tray
            return project

        case .layerState, .transform, .reset, .delete, .move:
            break
        }

        let targetID: UUID
        if let explicitID = edit.id {
            targetID = explicitID
        } else if let name = edit.layerName, !name.isEmpty,
                  let matched = project.foregroundLayers.first(where: {
                      $0.name == name || $0.assetPath == name || URL(fileURLWithPath: $0.assetPath).lastPathComponent == name
                  }) {
            targetID = matched.id
        } else if edit.layerName == nil || edit.layerName?.isEmpty == true,
                  let first = project.foregroundLayers.first {
            targetID = first.id
        } else {
            throw IconStudioEditError.usage("Layer operation '\(edit.op.rawValue)' requires 'id' or matching 'layerName'.")
        }

        if edit.op == .layerState {
            guard edit.platform == nil else {
                throw IconStudioEditError.usage("'platform' is not supported on layer-state operations.")
            }
            guard edit.visible != nil || edit.glass != nil || edit.specular != nil
                    || edit.contactShadow != nil || edit.translucency != nil else {
                throw IconStudioEditError.usage("layer-state requires at least one of visible, glass, specular, contactShadow, or translucency.")
            }
            guard let idx = project.foregroundLayers.firstIndex(where: { $0.id == targetID }) else {
                throw IconStudioEditError.validationFailed(["Unknown layer ID."])
            }
            if let visible = edit.visible {
                project.foregroundLayers[idx].visible = visible ? nil : false
            }
            if let glass = edit.glass {
                project.foregroundLayers[idx].glass = glass
            }
            if let specular = edit.specular {
                project.foregroundLayers[idx].specular = specular
            }
            if let shadow = edit.contactShadow {
                guard shadow.opacity.isFinite, (0.0...1.0).contains(shadow.opacity) else {
                    throw IconStudioEditError.validationFailed(["contactShadow.opacity (\(shadow.opacity)) must be finite and in 0.0...1.0."])
                }
                project.foregroundLayers[idx].contactShadow = shadow
            }
            if let translucency = edit.translucency {
                guard translucency.value.isFinite, (0.0...1.0).contains(translucency.value) else {
                    throw IconStudioEditError.validationFailed(["translucency.value (\(translucency.value)) must be finite and in 0.0...1.0."])
                }
                project.foregroundLayers[idx].translucency = translucency
            }
            return project
        }

        if let rawPlatform = edit.platform {
            guard let platform = PlatformTarget(rawValue: rawPlatform) else {
                throw IconStudioEditError.usage("Unknown platform '\(rawPlatform)'. Expected one of: \(PlatformTarget.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            guard edit.op == .transform || edit.op == .reset else {
                throw IconStudioEditError.usage("'platform' is only supported for 'transform' and 'reset' operations.")
            }
            if edit.rotationDegrees != nil || edit.opacity != nil {
                throw IconStudioEditError.usage("Only 'scale', 'offsetX', and 'offsetY' can be overridden per platform (not rotationDegrees or opacity).")
            }
            guard let idx = project.foregroundLayers.firstIndex(where: { $0.id == targetID }) else {
                throw IconStudioEditError.validationFailed(["Unknown layer ID."])
            }
            if edit.op == .reset || edit.resetPlatform == true {
                project.foregroundLayers[idx].setPlatformTransform(nil, for: platform)
            } else {
                guard edit.scale != nil || edit.offsetX != nil || edit.offsetY != nil else {
                    throw IconStudioEditError.usage("Per-platform transform requires at least one of scale, offsetX, offsetY, or resetPlatform: true.")
                }
                var ov = project.foregroundLayers[idx].platformTransforms?[platform] ?? LayerTransformOverride()
                if let scale = edit.scale {
                    guard scale.isFinite, ForegroundLayer.validScaleRange.contains(scale) else {
                        throw IconStudioEditError.validationFailed(["Per-platform scale (\(scale)) must be in \(ForegroundLayer.validScaleRange)."])
                    }
                    ov.scale = scale
                }
                if let offsetX = edit.offsetX {
                    guard offsetX.isFinite else {
                        throw IconStudioEditError.validationFailed(["Per-platform offsetX must be finite."])
                    }
                    ov.offsetX = offsetX
                }
                if let offsetY = edit.offsetY {
                    guard offsetY.isFinite else {
                        throw IconStudioEditError.validationFailed(["Per-platform offsetY must be finite."])
                    }
                    ov.offsetY = offsetY
                }
                project.foregroundLayers[idx].setPlatformTransform(ov, for: platform)
            }
            return project
        }

        let op: UInt8 = switch edit.op {
        case .transform: 1
        case .reset: 2
        case .delete: 3
        case .move: 4
        case .background, .backgroundTexture, .layerState, .platformBackground, .trayIcon: 0
        }
        let layers = project.foregroundLayers
        var rows = layers.enumerated().map { i, layer in
            FaberEditRow(
                id: layer.id.uuid,
                values: (layer.scale, layer.offsetX, layer.offsetY, layer.rotationDegrees, layer.opacity),
                slot: i
            )
        }
        let fields = [edit.scale, edit.offsetX, edit.offsetY, edit.rotationDegrees, edit.opacity]
        let mask = fields.enumerated().reduce(UInt8(0)) { bits, pair in
            pair.element == nil ? bits : bits | (1 << pair.offset)
        }
        let request = FaberEditRow(
            id: targetID.uuid,
            values: (edit.scale ?? 0, edit.offsetX ?? 0, edit.offsetY ?? 0, edit.rotationDegrees ?? 0, edit.opacity ?? 0),
            slot: 0
        )
        let gap = edit.destination.flatMap { UInt64(exactly: $0) } ?? .max
        switch faber_icon_command_v1(&rows, layers.count, op, gap, mask, request) {
        case 0: break
        case 1: throw IconStudioEditError.validationFailed(["Unknown layer ID."])
        case 2: throw IconStudioEditError.usage("Transform requires at least one transform field.")
        case 3: throw IconStudioEditError.usage("Move requires a valid destination.")
        case 5: throw IconStudioEditError.validationFailed(["Invalid layer transform."])
        default: throw IconStudioEditError.validationFailed(["Cannot apply layer edit."])
        }
        project.foregroundLayers = rows.compactMap { row in
            guard row.slot != layers.count else { return nil }
            var layer = layers[row.slot]
            (layer.scale, layer.offsetX, layer.offsetY, layer.rotationDegrees, layer.opacity) = rows[row.slot].values
            return layer
        }
        return project
    }

    private static func applyToAppleManifest(_ original: AppleIconManifest, edit: EditOperation) throws -> AppleIconManifest {
        guard edit.op == .transform || edit.op == .reset || edit.op == .delete else {
            throw IconStudioEditError.usage("Operation '\(edit.op.rawValue)' is not supported directly on Apple icon.json manifests.")
        }
        guard edit.id == nil else {
            throw IconStudioEditError.usage("Apple icon.json layers do not have UUIDs; select layers by 'layerName' instead of 'id'.")
        }
        var manifest = original
        // Flatten layers into deterministic index table so `faber_icon_command_v1` enforces exact bounds.
        var refs: [(groupIndex: Int, layerIndex: Int, id: UUID)] = []
        var rows: [FaberEditRow] = []
        var targetUUID: UUID?
        var slotCounter = 0

        for gi in manifest.groups.indices {
            for li in manifest.groups[gi].layers.indices {
                let layer = manifest.groups[gi].layers[li]
                let syntheticID = UUID()
                let pos = layer.position ?? AppleIconPosition(scale: 1.0, translationX: 0.0, translationY: 0.0)
                let tx = pos.translationInPoints.count > 0 ? pos.translationInPoints[0] : 0.0
                let ty = pos.translationInPoints.count > 1 ? pos.translationInPoints[1] : 0.0
                let opacity = layer.opacity ?? 1.0
                rows.append(FaberEditRow(id: syntheticID.uuid, values: (pos.scale, tx, ty, 0.0, opacity), slot: slotCounter))
                refs.append((gi, li, syntheticID))
                if targetUUID == nil {
                    if let requested = edit.layerName, !requested.isEmpty {
                        if layer.name == requested || layer.imageName == requested {
                            targetUUID = syntheticID
                        }
                    } else {
                        targetUUID = syntheticID
                    }
                }
                slotCounter += 1
            }
        }

        guard let targetID = targetUUID else {
            throw IconStudioEditError.notFound("No matching layer '\(edit.layerName ?? "")' in icon.json.")
        }

        let op: UInt8 = switch edit.op {
        case .transform: 1
        case .reset: 2
        case .delete: 3
        default: 0
        }
        let fields = [edit.scale, edit.offsetX, edit.offsetY, edit.rotationDegrees, edit.opacity]
        let mask = fields.enumerated().reduce(UInt8(0)) { bits, pair in
            pair.element == nil ? bits : bits | (1 << pair.offset)
        }
        let request = FaberEditRow(
            id: targetID.uuid,
            values: (edit.scale ?? 0, edit.offsetX ?? 0, edit.offsetY ?? 0, edit.rotationDegrees ?? 0, edit.opacity ?? 0),
            slot: 0
        )
        switch faber_icon_command_v1(&rows, rows.count, op, .max, mask, request) {
        case 0: break
        case 1: throw IconStudioEditError.notFound("Unknown layer.")
        case 2: throw IconStudioEditError.usage("Transform requires at least one transform field.")
        case 5: throw IconStudioEditError.validationFailed(["Invalid layer transform."])
        default: throw IconStudioEditError.validationFailed(["Cannot apply layer edit."])
        }

        // Write updated transforms (or deletions) back onto the manifest groups.
        let survivingSlots = Set(rows.compactMap { $0.slot == refs.count ? nil : $0.slot })
        for (slot, ref) in refs.enumerated().reversed() {
            if !survivingSlots.contains(slot) {
                manifest.groups[ref.groupIndex].layers.remove(at: ref.layerIndex)
            } else {
                let updated = rows[slot].values
                manifest.groups[ref.groupIndex].layers[ref.layerIndex].position = AppleIconPosition(
                    scale: updated.0,
                    translationX: updated.1,
                    translationY: updated.2
                )
                if edit.opacity != nil || edit.op == .reset {
                    manifest.groups[ref.groupIndex].layers[ref.layerIndex].opacity = updated.4
                }
            }
        }
        return manifest
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
