import FaberRust
import Foundation

/// Appearance variants supported by Apple macOS 26/27 & iOS 26/27 icons.
public enum IconAppearance: String, Codable, CaseIterable, Sendable, Hashable {
    case defaultLight = "default-light"
    case dark
    case clear
    case tinted
}

/// Normalized sRGB color (`0.0...1.0` per channel) with Apple Icon Composer string formatting.
public struct SRGBColor: Codable, Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
        self.alpha = Self.clamp(alpha)
    }

    /// Formats as `"srgb:0.96078,0.95686,0.93333,1.00000"`, matching Xcode 26/27 `icon.json`.
    public var appleSRGBString: String {
        String(
            format: "srgb:%.5f,%.5f,%.5f,%.5f",
            locale: Locale(identifier: "en_US_POSIX"),
            red, green, blue, alpha
        )
    }

    /// Parses an Apple `"srgb:r,g,b,a"` (or `"extended-srgb:r,g,b,a"`) color string.
    public init?(appleSRGBString: String) {
        let input = Array(appleSRGBString.utf8)
        var rgba = [Double](repeating: 0, count: 4)
        guard faber_icon_srgb_v1(input, input.count, &rgba) else { return nil }
        self.init(red: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3])
    }

    private static func clamp(_ value: Double) -> Double {
        faber_icon_clamp_v1(0, value)
    }

    public var isValid: Bool {
        [red, green, blue, alpha].allSatisfy { faber_icon_valid_v1(0, $0) }
    }

    /// Returns a copy with all channels clamped to `0.0...1.0` (non-finite values become `0.0`).
    public var clamped: SRGBColor {
        SRGBColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    public static let editorialPaperBase = SRGBColor(red: 0.96078, green: 0.95686, blue: 0.93333, alpha: 1.0)
    public static let crispWhiteBase = SRGBColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    public static let obsidianBase = SRGBColor(red: 0.06667, green: 0.07451, blue: 0.09412, alpha: 1.0)
    public static let emeraldBase = SRGBColor(red: 0.02353, green: 0.30588, blue: 0.23137, alpha: 1.0)
}

/// Fill geometry for icon background gradients.
public enum GradientKind: String, Codable, CaseIterable, Sendable, Hashable {
    case linear
    case radial
}

/// Gradient specification for icon backgrounds (linear or radial).
public struct GradientSpec: Codable, Equatable, Hashable, Sendable {
    public var startColor: SRGBColor
    public var endColor: SRGBColor
    /// Angle in degrees (`0` = top-to-bottom, `45` = top-left to bottom-right, `90` = left-to-right).
    public var angleDegrees: Double
    /// Linear vs radial gradient geometry (defaults to `.linear` for backward compatibility).
    public var kind: GradientKind

    public init(
        startColor: SRGBColor,
        endColor: SRGBColor,
        angleDegrees: Double = 180.0,
        kind: GradientKind = .linear
    ) {
        self.startColor = startColor
        self.endColor = endColor
        self.angleDegrees = angleDegrees
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey {
        case startColor
        case endColor
        case angleDegrees
        case kind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.startColor = try container.decode(SRGBColor.self, forKey: .startColor)
        self.endColor = try container.decode(SRGBColor.self, forKey: .endColor)
        self.angleDegrees = try container.decode(Double.self, forKey: .angleDegrees)
        self.kind = try container.decodeIfPresent(GradientKind.self, forKey: .kind) ?? .linear
    }
}

/// Built-in procedural full-bleed `1024×1024` material presets.
public enum MaterialPresetID: String, Codable, CaseIterable, Sendable, Hashable {
    case editorialPaper = "editorial-paper"
    case liquidGlassCeramic = "liquid-glass-ceramic"
    case obsidian
    case emeraldGlow = "emerald-glow"
    case crispWhite = "crisp-white"
    case brushedTitanium = "brushed-titanium"

    public var displayName: String {
        switch self {
        case .editorialPaper: return "Editorial Paper"
        case .liquidGlassCeramic: return "Liquid Glass Ceramic"
        case .obsidian: return "Obsidian"
        case .emeraldGlow: return "Emerald Glow"
        case .crispWhite: return "Crisp White"
        case .brushedTitanium: return "Brushed Titanium"
        }
    }

    /// Default fallback solid fill color for Apple `icon.json` `"fill.solid"`.
    public var fallbackFillColor: SRGBColor {
        BackgroundSpec.proceduralMaterial(self).fallbackFillColor
    }

    /// Default PNG filename when exported into an Apple `.icon/Assets/` directory.
    public var defaultAssetName: String {
        "bg_\(rawValue.replacingOccurrences(of: "-", with: "_")).png"
    }
}

/// Composable background texture overlay kinds rendered above any base fill.
public enum BackgroundTextureKind: String, Codable, CaseIterable, Sendable, Hashable {
    case paperGrain = "paper-grain"
    case frostedCeramic = "frosted-ceramic"
    case brushedTitanium = "brushed-titanium"
    case customImage = "custom-image"

    public var displayName: String {
        switch self {
        case .paperGrain: return "Editorial Paper Grain"
        case .frostedCeramic: return "Frosted Ceramic"
        case .brushedTitanium: return "Brushed Titanium"
        case .customImage: return "Custom Image"
        }
    }

    public var shortLabel: String {
        switch self {
        case .paperGrain: return "Paper"
        case .frostedCeramic: return "Ceramic"
        case .brushedTitanium: return "Titanium"
        case .customImage: return "Custom"
        }
    }

    var rustKind: UInt8 {
        switch self {
        case .paperGrain: 1
        case .frostedCeramic: 2
        case .brushedTitanium: 3
        case .customImage: 4
        }
    }
}

/// Optional texture overlay specification composed over any `BackgroundSpec`.
public struct BackgroundTextureSpec: Codable, Equatable, Hashable, Sendable {
    public static let validIntensityRange: ClosedRange<Double> = 0.0...1.0
    public static let defaultIntensity: Double = 0.45

    public var kind: BackgroundTextureKind
    /// Overlay strength in `0.0...1.0` (`0.0` is an exact no-op).
    public var intensity: Double
    /// Required only when `kind == .customImage`; validated via `AppleIconBundleCodec.isSafeAssetName`.
    public var assetPath: String?
    /// Optional deterministic seed override (`nil` uses the preset default seed).
    public var seed: UInt64?

    public init(
        kind: BackgroundTextureKind,
        intensity: Double = Self.defaultIntensity,
        assetPath: String? = nil,
        seed: UInt64? = nil
    ) {
        self.kind = kind
        self.intensity = intensity
        self.assetPath = assetPath
        self.seed = seed
    }
}

/// Full-bleed background specification for an `IconProject`.
public enum BackgroundSpec: Codable, Equatable, Hashable, Sendable {
    case solid(SRGBColor)
    case gradient(GradientSpec)
    case proceduralMaterial(MaterialPresetID)
    case fullBleedImage(assetPath: String)

    /// Promotes a legacy `.proceduralMaterial` preset to its pass-0 base fill plus equivalent texture overlay.
    public func decomposedBaseAndTexture() -> (base: BackgroundSpec, texture: BackgroundTextureSpec?) {
        switch self {
        case .solid, .gradient, .fullBleedImage:
            return (self, nil)
        case .proceduralMaterial(let preset):
            switch preset {
            case .editorialPaper:
                return (
                    .gradient(GradientSpec(
                        startColor: SRGBColor(red: 0.972, green: 0.968, blue: 0.949),
                        endColor: SRGBColor(red: 0.945, green: 0.937, blue: 0.906),
                        angleDegrees: 45.0,
                        kind: .linear
                    )),
                    BackgroundTextureSpec(kind: .paperGrain, intensity: BackgroundTextureSpec.defaultIntensity)
                )
            case .liquidGlassCeramic:
                return (
                    .gradient(GradientSpec(
                        startColor: SRGBColor(red: 0.968, green: 0.976, blue: 0.992),
                        endColor: SRGBColor(red: 0.847, green: 0.875, blue: 0.922),
                        angleDegrees: 45.0,
                        kind: .linear
                    )),
                    nil
                )
            case .obsidian:
                return (
                    .gradient(GradientSpec(
                        startColor: SRGBColor(red: 0.114, green: 0.125, blue: 0.157),
                        endColor: SRGBColor(red: 0.031, green: 0.035, blue: 0.047),
                        angleDegrees: 0.0,
                        kind: .linear
                    )),
                    nil
                )
            case .emeraldGlow:
                return (
                    .gradient(GradientSpec(
                        startColor: SRGBColor(red: 0.024, green: 0.306, blue: 0.231),
                        endColor: SRGBColor(red: 0.008, green: 0.173, blue: 0.133),
                        angleDegrees: 0.0,
                        kind: .linear
                    )),
                    nil
                )
            case .crispWhite:
                return (
                    .gradient(GradientSpec(
                        startColor: SRGBColor(red: 1.0, green: 1.0, blue: 1.0),
                        endColor: SRGBColor(red: 0.969, green: 0.973, blue: 0.980),
                        angleDegrees: 0.0,
                        kind: .linear
                    )),
                    nil
                )
            case .brushedTitanium:
                return (
                    .gradient(GradientSpec(
                        startColor: SRGBColor(red: 0.835, green: 0.851, blue: 0.875),
                        endColor: SRGBColor(red: 0.588, green: 0.612, blue: 0.647),
                        angleDegrees: 45.0,
                        kind: .linear
                    )),
                    BackgroundTextureSpec(kind: .brushedTitanium, intensity: BackgroundTextureSpec.defaultIntensity)
                )
            }
        }
    }

    /// Fallback sRGB color for Apple `icon.json`'s top-level `"fill.solid"`.
    public var fallbackFillColor: SRGBColor {
        let kind: UInt8
        var preset: UInt8 = 0
        var solid = SRGBColor.crispWhiteBase
        var gradient = SRGBColor.crispWhiteBase
        switch self {
        case .solid(let color): kind = 1; solid = color
        case .gradient(let spec): kind = 2; gradient = spec.startColor
        case .proceduralMaterial(let material):
            kind = 3
            preset = switch material {
            case .editorialPaper: 0
            case .liquidGlassCeramic: 1
            case .obsidian: 2
            case .emeraldGlow: 3
            case .crispWhite: 4
            case .brushedTitanium: 5
            }
        case .fullBleedImage: kind = 4
        }
        return SRGBColor(red: faber_icon_color_v1(kind, preset, 0, solid.red, gradient.red),
                         green: faber_icon_color_v1(kind, preset, 1, solid.green, gradient.green),
                         blue: faber_icon_color_v1(kind, preset, 2, solid.blue, gradient.blue),
                         alpha: faber_icon_color_v1(kind, preset, 3, solid.alpha, gradient.alpha))
    }
}

/// Shadow kind matching Apple Icon Composer `icon.json`.
public enum ShadowKind: String, Codable, CaseIterable, Sendable, Hashable {
    case none
    case neutral
    case chromatic
}

/// Contact shadow configuration for a foreground layer group.
public struct ShadowSpec: Codable, Equatable, Hashable, Sendable {
    public var kind: ShadowKind
    public var opacity: Double

    public init(kind: ShadowKind = .neutral, opacity: Double = 0.3) {
        self.kind = kind
        self.opacity = faber_icon_clamp_v1(1, opacity)
    }

    public static let none = ShadowSpec(kind: .none, opacity: 0.0)
    public static let defaultContact = ShadowSpec(kind: .neutral, opacity: 0.3)
}

/// Translucency configuration matching Apple Icon Composer `icon.json`.
public struct TranslucencySpec: Codable, Equatable, Hashable, Sendable {
    public var enabled: Bool
    public var value: Double

    public init(enabled: Bool = false, value: Double = 0.5) {
        self.enabled = enabled
        self.value = faber_icon_clamp_v1(1, value)
    }

    public static let disabled = TranslucencySpec(enabled: false, value: 0.0)
}

/// Optional per-platform override for a foreground layer's geometry.
/// Any `nil` field inherits the layer's base `scale` / `offsetX` / `offsetY`.
public struct LayerTransformOverride: Codable, Equatable, Hashable, Sendable {
    public var scale: Double?
    public var offsetX: Double?
    public var offsetY: Double?

    public init(scale: Double? = nil, offsetX: Double? = nil, offsetY: Double? = nil) {
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    public var isEmpty: Bool {
        scale == nil && offsetX == nil && offsetY == nil
    }
}

/// Foreground artwork layer placed above the full-bleed background.
public struct ForegroundLayer: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let validScaleRange: ClosedRange<Double> = faber_icon_bound_v1(4, false)...faber_icon_bound_v1(4, true)

    public var id: UUID
    public var name: String
    /// Relative asset filename inside `Assets/` (e.g. `"fg_mark.png"`). Path traversal is forbidden.
    public var assetPath: String
    /// Scale factor in `0.0...1.5` where `1.0` equals edge-to-edge normalized width.
    public var scale: Double
    /// Horizontal offset in icon points (`-512...512` typical).
    public var offsetX: Double
    /// Vertical offset in icon points (`-512...512` typical).
    public var offsetY: Double
    /// Rotation angle in degrees.
    public var rotationDegrees: Double
    /// Opacity in `0.0...1.0`.
    public var opacity: Double
    /// Enables Apple Liquid Glass material treatment on this layer.
    public var glass: Bool
    /// Enables Liquid Glass specular rim highlights on the layer's group.
    public var specular: Bool
    /// Translucency configuration for the layer's group.
    public var translucency: TranslucencySpec
    /// Contact shadow cast onto underlying layers.
    public var contactShadow: ShadowSpec
    /// Optional appearance filter; `nil` applies across all appearances.
    public var appearances: [IconAppearance]?
    /// Optional per-platform overrides keyed by `PlatformTarget`.
    /// Omitted from JSON when `nil` or empty so existing `faber.json` files stay byte-identical.
    public var platformTransforms: [PlatformTarget: LayerTransformOverride]?
    /// Optional layer visibility flag; `nil` (default) means visible and is omitted from JSON
    /// so existing `faber.json` files remain byte-identical.
    public var visible: Bool?

    public init(
        id: UUID = UUID(),
        name: String,
        assetPath: String,
        scale: Double = 0.78,
        offsetX: Double = 0.0,
        offsetY: Double = 0.0,
        rotationDegrees: Double = 0.0,
        opacity: Double = 1.0,
        glass: Bool = true,
        specular: Bool = false,
        translucency: TranslucencySpec = TranslucencySpec(enabled: false, value: 0.5),
        contactShadow: ShadowSpec = .defaultContact,
        appearances: [IconAppearance]? = nil,
        platformTransforms: [PlatformTarget: LayerTransformOverride]? = nil,
        visible: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.assetPath = assetPath
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.rotationDegrees = rotationDegrees
        self.opacity = opacity
        self.glass = glass
        self.specular = specular
        self.translucency = translucency
        self.contactShadow = contactShadow
        self.appearances = appearances
        let cleaned = platformTransforms?.filter { !$0.value.isEmpty }
        self.platformTransforms = cleaned?.isEmpty == true ? nil : cleaned
        self.visible = visible == false ? false : nil
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case assetPath
        case scale
        case offsetX
        case offsetY
        case rotationDegrees
        case opacity
        case glass
        case specular
        case translucency
        case contactShadow
        case appearances
        case platformTransforms
        case visible
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.assetPath = try container.decode(String.self, forKey: .assetPath)
        self.scale = try container.decode(Double.self, forKey: .scale)
        self.offsetX = try container.decode(Double.self, forKey: .offsetX)
        self.offsetY = try container.decode(Double.self, forKey: .offsetY)
        self.rotationDegrees = try container.decode(Double.self, forKey: .rotationDegrees)
        self.opacity = try container.decode(Double.self, forKey: .opacity)
        self.glass = try container.decode(Bool.self, forKey: .glass)
        self.specular = try container.decode(Bool.self, forKey: .specular)
        self.translucency = try container.decode(TranslucencySpec.self, forKey: .translucency)
        self.contactShadow = try container.decode(ShadowSpec.self, forKey: .contactShadow)
        self.appearances = try container.decodeIfPresent([IconAppearance].self, forKey: .appearances)
        if container.contains(.platformTransforms) {
            let nested = try container.nestedContainer(keyedBy: PlatformTransformKey.self, forKey: .platformTransforms)
            var decoded: [PlatformTarget: LayerTransformOverride] = [:]
            for key in nested.allKeys {
                guard let target = PlatformTarget(rawValue: key.stringValue) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: key,
                        in: nested,
                        debugDescription: "Unknown platform key '\(key.stringValue)' in platformTransforms."
                    )
                }
                let ov = try nested.decode(LayerTransformOverride.self, forKey: key)
                if !ov.isEmpty {
                    decoded[target] = ov
                }
            }
            self.platformTransforms = decoded.isEmpty ? nil : decoded
        } else {
            self.platformTransforms = nil
        }
        let decodedVisible = try container.decodeIfPresent(Bool.self, forKey: .visible)
        self.visible = decodedVisible == false ? false : nil
    }

    private struct PlatformTransformKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(assetPath, forKey: .assetPath)
        try container.encode(scale, forKey: .scale)
        try container.encode(offsetX, forKey: .offsetX)
        try container.encode(offsetY, forKey: .offsetY)
        try container.encode(rotationDegrees, forKey: .rotationDegrees)
        try container.encode(opacity, forKey: .opacity)
        try container.encode(glass, forKey: .glass)
        try container.encode(specular, forKey: .specular)
        try container.encode(translucency, forKey: .translucency)
        try container.encode(contactShadow, forKey: .contactShadow)
        try container.encodeIfPresent(appearances, forKey: .appearances)
        if let cleaned = platformTransforms?.filter({ !$0.value.isEmpty }), !cleaned.isEmpty {
            // Encode explicitly as a sorted JSON object (PlatformTarget lacks CodingKeyRepresentable).
            var nested = container.nestedContainer(keyedBy: PlatformTransformKey.self, forKey: .platformTransforms)
            for (target, ov) in cleaned.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                guard let key = PlatformTransformKey(stringValue: target.rawValue) else { continue }
                try nested.encode(ov, forKey: key)
            }
        }
        if visible == false {
            try container.encode(false, forKey: .visible)
        }
    }

    /// Returns a copy with `target`'s non-nil override fields applied and `platformTransforms` cleared.
    public func resolved(for target: PlatformTarget) -> ForegroundLayer {
        guard let ov = platformTransforms?[target], !ov.isEmpty else { return self }
        var copy = self
        if let scale = ov.scale { copy.scale = scale }
        if let offsetX = ov.offsetX { copy.offsetX = offsetX }
        if let offsetY = ov.offsetY { copy.offsetY = offsetY }
        copy.platformTransforms = nil
        return copy
    }

    /// Returns `true` when this layer has a non-empty transform override for `target`.
    public func hasPlatformTransformOverride(for target: PlatformTarget) -> Bool {
        guard let ov = platformTransforms?[target] else { return false }
        return !ov.isEmpty
    }

    /// Updates or removes a per-platform override, pruning empty entries and collapsing an empty map to `nil`.
    public mutating func setPlatformTransform(_ override: LayerTransformOverride?, for target: PlatformTarget) {
        var map = platformTransforms ?? [:]
        if let override, !override.isEmpty {
            map[target] = override
        } else {
            map.removeValue(forKey: target)
        }
        platformTransforms = map.isEmpty ? nil : map
    }
}

/// Source artwork for Tray / Menu Bar icon generation.
public enum TrayIconSource: Codable, Equatable, Hashable, Sendable {
    case autoFromForeground
    case customAsset(assetPath: String)
}

/// Rendering mode for Tray / Menu Bar icons.
public enum TrayRenderingMode: String, Codable, CaseIterable, Sendable, Hashable {
    case templateMonochrome = "template-monochrome"
    case fullColor = "full-color"

    public var displayName: String {
        switch self {
        case .templateMonochrome: return "Template"
        case .fullColor: return "Full Color"
        }
    }
}

/// Optical fitting mode for Tray / Menu Bar / Symbolic icon rendering.
public enum TrayOpticalFitMode: String, Codable, CaseIterable, Sendable, Hashable {
    case trimmedInk = "trimmed-ink"
    case canvasBounds = "canvas-bounds"

    public var displayName: String {
        switch self {
        case .trimmedInk: return "Trimmed Ink"
        case .canvasBounds: return "Canvas Bounds"
        }
    }
}

/// How monochrome Template tray icons extract shapes from full-color foreground artwork.
public enum TrayTemplateStyle: String, Codable, CaseIterable, Sendable, Hashable {
    /// Automatically detects high-contrast interior features (e.g. eyes, glyphs, strokes)
    /// and punches them out cleanly so filled icons never collapse into featureless blobs.
    case detailCutout = "detail-cutout"
    /// Pure alpha silhouette flattening all opaque pixels regardless of interior contrast.
    case silhouette = "silhouette"
    /// Crisp monochrome contour tracing outer boundary and interior feature edges.
    case contour = "contour"

    public var displayName: String {
        switch self {
        case .detailCutout: return "Detail Cutout"
        case .silhouette: return "Silhouette"
        case .contour: return "Contour"
        }
    }
}

/// First-class Tray / Menu Bar / Symbolic icon configuration for an `IconProject`.
public struct TrayIconSpec: Codable, Equatable, Hashable, Sendable {
    public static let validScaleRange: ClosedRange<Double> = faber_icon_bound_v1(2, false)...faber_icon_bound_v1(2, true)
    public static let validAlphaThresholdRange: ClosedRange<Double> = faber_icon_bound_v1(3, false)...faber_icon_bound_v1(3, true)

    public var source: TrayIconSource
    /// Optical scale within the tray canvas (`0.50...0.96`, default `0.80` calibrated for trimmed ink).
    public var scale: Double
    /// Alpha threshold cutoff for crisp monochrome template edges (`0.0...0.9`, default `0.15`).
    public var alphaThreshold: Double
    /// Template monochrome silhouette vs full-color tray icon.
    public var renderingMode: TrayRenderingMode
    /// Trims transparent source padding before scaling (`.trimmedInk`, default) vs legacy full-canvas scaling.
    public var opticalFit: TrayOpticalFitMode
    /// Applies deterministic shape-factor overshoot (+0–8% for circles/organic/thin glyphs) for visual weight parity.
    public var opticalWeightCompensation: Bool
    /// Applies damped alpha-weighted centroid alignment so asymmetric glyphs sit optically centered.
    public var opticalCentering: Bool
    /// How monochrome Template mode handles interior features (`.detailCutout` default, `.silhouette`, `.contour`).
    public var templateStyle: TrayTemplateStyle

    public init(
        source: TrayIconSource = .autoFromForeground,
        scale: Double = 0.80,
        alphaThreshold: Double = 0.15,
        renderingMode: TrayRenderingMode = .templateMonochrome,
        opticalFit: TrayOpticalFitMode = .trimmedInk,
        opticalWeightCompensation: Bool = true,
        opticalCentering: Bool = true,
        templateStyle: TrayTemplateStyle = .detailCutout
    ) {
        self.source = source
        self.scale = faber_icon_clamp_v1(2, scale)
        self.alphaThreshold = faber_icon_clamp_v1(3, alphaThreshold)
        self.renderingMode = renderingMode
        self.opticalFit = opticalFit
        self.opticalWeightCompensation = opticalWeightCompensation
        self.opticalCentering = opticalCentering
        self.templateStyle = templateStyle
    }

    enum CodingKeys: String, CodingKey {
        case source
        case scale
        case alphaThreshold
        case renderingMode
        case opticalFit
        case opticalWeightCompensation
        case opticalCentering
        case templateStyle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSource = try container.decodeIfPresent(TrayIconSource.self, forKey: .source) ?? .autoFromForeground
        let decodedScale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 0.80
        let decodedAlpha = try container.decodeIfPresent(Double.self, forKey: .alphaThreshold) ?? 0.15
        let decodedMode = try container.decodeIfPresent(TrayRenderingMode.self, forKey: .renderingMode) ?? .templateMonochrome
        let decodedFit = try container.decodeIfPresent(TrayOpticalFitMode.self, forKey: .opticalFit) ?? .trimmedInk
        let decodedWeight = try container.decodeIfPresent(Bool.self, forKey: .opticalWeightCompensation) ?? true
        let decodedCenter = try container.decodeIfPresent(Bool.self, forKey: .opticalCentering) ?? true
        let decodedTemplateStyle = try container.decodeIfPresent(TrayTemplateStyle.self, forKey: .templateStyle) ?? .detailCutout
        self.init(
            source: decodedSource,
            scale: decodedScale,
            alphaThreshold: decodedAlpha,
            renderingMode: decodedMode,
            opticalFit: decodedFit,
            opticalWeightCompensation: decodedWeight,
            opticalCentering: decodedCenter,
            templateStyle: decodedTemplateStyle
        )
    }

    public static let `default` = TrayIconSpec(
        source: .autoFromForeground,
        scale: 0.80,
        alphaThreshold: 0.15,
        renderingMode: .templateMonochrome,
        opticalFit: .trimmedInk,
        opticalWeightCompensation: true,
        opticalCentering: true,
        templateStyle: .detailCutout
    )
}

/// Unified layer union representing either a foreground artwork layer or the full-bleed background.
public enum IconLayer: Codable, Equatable, Hashable, Sendable {
    case foreground(ForegroundLayer)
    case background(name: String, spec: BackgroundSpec)
}

/// Per-platform background plate policy for cross-platform icon rendering and export.
public enum PlatformBackgroundStyle: String, Codable, CaseIterable, Sendable, Hashable {
    case osDefault = "os-default"
    case freeformTransparent = "freeform-transparent"
    case platedBackground = "plated-background"

    public var displayName: String {
        switch self {
        case .osDefault: return "OS Default"
        case .freeformTransparent: return "Bare Subject"
        case .platedBackground: return "Containerized"
        }
    }
}

/// Top-level Faber project model (`faber.json` + Apple `.icon` source of truth).
public struct IconProject: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let defaultCanvasSize = 1024
    /// Maximum supported square canvas dimension (4096×4096 RGBA = 64 MiB).
    public static let maxCanvasSize = IconPolicy.maximumCanvas

    public var schemaVersion: Int
    public var name: String
    public var bundleIdentifier: String?
    /// Canonical square icon canvas dimension in pixels (default `1024`).
    public var canvasSize: Int
    public var background: BackgroundSpec
    /// Ordered top-to-bottom: index `0` is the frontmost foreground layer.
    public var foregroundLayers: [ForegroundLayer]
    /// Optional per-appearance background overrides (`dark`, `clear`, `tinted`).
    public var appearanceBackgrounds: [IconAppearance: BackgroundSpec]
    public var targets: [PlatformTarget]
    /// First-class Tray / Menu Bar / Symbolic icon configuration.
    public var trayIcon: TrayIconSpec
    /// Optional per-platform background plate overrides (`os-default`, `freeform-transparent`, `plated-background`).
    /// Defaults to empty so every OS follows its official HIG (freeform transparent foreground on Windows & Linux;
    /// full-bleed background plate on Apple, Android Adaptive, HarmonyOS NEXT, and Web PWA).
    public var platformBackgroundStyles: [PlatformTarget: PlatformBackgroundStyle]
    /// Optional composable texture overlay applied above `background`.
    public var backgroundTexture: BackgroundTextureSpec?
    /// Optional per-appearance texture overlay overrides (e.g. `.dark`).
    public var appearanceBackgroundTextures: [IconAppearance: BackgroundTextureSpec]?

    public init(
        schemaVersion: Int = IconProject.currentSchemaVersion,
        name: String,
        bundleIdentifier: String? = nil,
        canvasSize: Int = IconProject.defaultCanvasSize,
        background: BackgroundSpec = .proceduralMaterial(.editorialPaper),
        foregroundLayers: [ForegroundLayer] = [],
        appearanceBackgrounds: [IconAppearance: BackgroundSpec] = [:],
        targets: [PlatformTarget] = PlatformTarget.allCases,
        trayIcon: TrayIconSpec = .default,
        platformBackgroundStyles: [PlatformTarget: PlatformBackgroundStyle] = [:],
        backgroundTexture: BackgroundTextureSpec? = nil,
        appearanceBackgroundTextures: [IconAppearance: BackgroundTextureSpec]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.canvasSize = canvasSize
        self.background = background
        self.foregroundLayers = foregroundLayers
        self.appearanceBackgrounds = appearanceBackgrounds
        self.targets = targets
        self.trayIcon = trayIcon
        self.platformBackgroundStyles = platformBackgroundStyles
        self.backgroundTexture = backgroundTexture
        self.appearanceBackgroundTextures = appearanceBackgroundTextures
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case name
        case bundleIdentifier
        case canvasSize
        case background
        case foregroundLayers
        case appearanceBackgrounds
        case targets
        case trayIcon
        case platformBackgroundStyles
        case backgroundTexture
        case appearanceBackgroundTextures
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        self.name = try container.decode(String.self, forKey: .name)
        self.bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        self.canvasSize = try container.decode(Int.self, forKey: .canvasSize)
        self.background = try container.decode(BackgroundSpec.self, forKey: .background)
        self.foregroundLayers = try container.decode([ForegroundLayer].self, forKey: .foregroundLayers)
        self.appearanceBackgrounds = try container.decode([IconAppearance: BackgroundSpec].self, forKey: .appearanceBackgrounds)
        self.targets = try container.decode([PlatformTarget].self, forKey: .targets)
        self.trayIcon = try container.decodeIfPresent(TrayIconSpec.self, forKey: .trayIcon) ?? .default
        self.platformBackgroundStyles = try container.decodeIfPresent(
            [PlatformTarget: PlatformBackgroundStyle].self,
            forKey: .platformBackgroundStyles
        ) ?? [:]
        self.backgroundTexture = try container.decodeIfPresent(BackgroundTextureSpec.self, forKey: .backgroundTexture)
        let decodedTextures = try container.decodeIfPresent(
            [IconAppearance: BackgroundTextureSpec].self,
            forKey: .appearanceBackgroundTextures
        )
        self.appearanceBackgroundTextures = decodedTextures?.isEmpty == true ? nil : decodedTextures
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
        try container.encode(canvasSize, forKey: .canvasSize)
        try container.encode(background, forKey: .background)
        try container.encode(foregroundLayers, forKey: .foregroundLayers)
        try container.encode(appearanceBackgrounds, forKey: .appearanceBackgrounds)
        try container.encode(targets, forKey: .targets)
        try container.encode(trayIcon, forKey: .trayIcon)
        try container.encode(platformBackgroundStyles, forKey: .platformBackgroundStyles)
        try container.encodeIfPresent(backgroundTexture, forKey: .backgroundTexture)
        if let appearanceBackgroundTextures, !appearanceBackgroundTextures.isEmpty {
            try container.encode(appearanceBackgroundTextures, forKey: .appearanceBackgroundTextures)
        }
    }

    /// Returns the effective composable background texture overlay for `appearance`.
    public func effectiveBackgroundTexture(for appearance: IconAppearance) -> BackgroundTextureSpec? {
        appearanceBackgroundTextures?[appearance] ?? backgroundTexture
    }

    /// Resolves whether `target` should bake an opaque background plate (`true`) or render as a
    /// freeform transparent-background foreground subject (`false`), honoring explicit overrides
    /// and falling back to each OS's official HIG default.
    public func usesBackgroundPlate(for target: PlatformTarget) -> Bool {
        IconPolicy.plate(for: target, style: platformBackgroundStyles[target] ?? .osDefault)
    }

    /// Ordered top-to-bottom stack: all foreground layers (`0` = frontmost) followed by the background last.
    public var orderedLayers: [IconLayer] {
        (0...foregroundLayers.count).map { slot in
            switch faber_icon_layer_role_v1(slot, foregroundLayers.count) {
            case 1: .foreground(foregroundLayers[slot])
            default: .background(name: "Background", spec: background)
            }
        }
    }

    /// Validates project metadata, canvas size, layer scales, opacity, and asset path safety.
    public func validate() -> [String] {
        var issues = IconPolicy.issues(schema: schemaVersion, name: name, targets: targets.count, canvas: canvasSize)
        var backgrounds = [("background", background)]
        for (appearance, spec) in appearanceBackgrounds.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            backgrounds.append(("appearanceBackgrounds.\(appearance.rawValue)", spec))
        }
        var inputs = backgrounds.map { Self.backgroundFacts($0.1) }
        for layer in foregroundLayers {
            inputs.append(FaberProjectCheck(
                scale: layer.scale, x: layer.offsetX, y: layer.offsetY,
                angle: layer.rotationDegrees, opacity: layer.opacity, kind: 4,
                first: !layer.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                second: AppleIconBundleCodec.isSafeAssetName(layer.assetPath)
            ))
        }
        let trayPath: String?
        if case .customAsset(let path) = trayIcon.source { trayPath = path } else { trayPath = nil }
        inputs.append(FaberProjectCheck(
            scale: trayIcon.scale, x: 0, y: 0, angle: 0, opacity: trayIcon.alphaThreshold,
            kind: 5, first: trayPath.map(AppleIconBundleCodec.isSafeAssetName) ?? true, second: false
        ))
        var results = [UInt8](repeating: 0, count: inputs.count)
        guard faber_icon_check_project_v1(inputs, inputs.count, &results), let tray = results.last else {
            return issues + ["Icon document validation failed"]
        }
        for ((label, spec), mask) in zip(backgrounds, results) where mask != 0 {
            Self.describeBackground(spec, label: label, mask: mask, issues: &issues)
        }
        for (index, layer) in foregroundLayers.enumerated() {
            let metadata = results[backgrounds.count + index]
            if metadata & 1 != 0 {
                issues.append("foregroundLayers[\(index)].name must not be empty")
            }
            if metadata & 2 != 0 {
                issues.append("foregroundLayers[\(index)].assetPath '\(layer.assetPath)' is invalid or contains path traversal")
            }
            let issuesMask = metadata >> 2
            if issuesMask & 1 != 0 {
                issues.append("foregroundLayers[\(index)].scale (\(layer.scale)) must be in \(ForegroundLayer.validScaleRange)")
            }
            if issuesMask & 4 != 0 {
                issues.append("foregroundLayers[\(index)] offsets and rotation must be finite")
            }
            if issuesMask & 2 != 0 {
                issues.append("foregroundLayers[\(index)].opacity (\(layer.opacity)) must be in 0.0...1.0")
            }
            if let overrides = layer.platformTransforms {
                for (target, ov) in overrides.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                    let prefix = "foregroundLayers[\(index)].platformTransforms.\(target.rawValue)"
                    if let s = ov.scale, (!s.isFinite || !ForegroundLayer.validScaleRange.contains(s)) {
                        issues.append("\(prefix).scale (\(s)) must be in \(ForegroundLayer.validScaleRange)")
                    }
                    if let x = ov.offsetX, !x.isFinite {
                        issues.append("\(prefix).offsetX (\(x)) must be finite")
                    }
                    if let y = ov.offsetY, !y.isFinite {
                        issues.append("\(prefix).offsetY (\(y)) must be finite")
                    }
                }
            }
        }
        if tray & 1 != 0, let trayAssetPath = trayPath {
            issues.append("trayIcon.source assetPath '\(trayAssetPath)' is invalid or contains path traversal")
        }
        if tray & 2 != 0 {
            issues.append("trayIcon.scale (\(trayIcon.scale)) must be in \(TrayIconSpec.validScaleRange)")
        }
        if tray & 4 != 0 {
            issues.append("trayIcon.alphaThreshold (\(trayIcon.alphaThreshold)) must be in \(TrayIconSpec.validAlphaThresholdRange)")
        }
        if let backgroundTexture {
            Self.validateTexture(backgroundTexture, label: "backgroundTexture", issues: &issues)
        }
        if let appearanceBackgroundTextures {
            for (appearance, spec) in appearanceBackgroundTextures.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                Self.validateTexture(spec, label: "appearanceBackgroundTextures.\(appearance.rawValue)", issues: &issues)
            }
        }
        return issues
    }

    private static func validateTexture(_ spec: BackgroundTextureSpec, label: String, issues: inout [String]) {
        let hasAsset = spec.assetPath != nil
        let safeAsset = spec.assetPath.map(AppleIconBundleCodec.isSafeAssetName) ?? true
        let mask = faber_icon_texture_validate_v1(spec.kind.rustKind, spec.intensity, hasAsset, safeAsset)
        if mask & 1 != 0 {
            issues.append("\(label).kind '\(spec.kind.rawValue)' is invalid")
        }
        if mask & 2 != 0 {
            issues.append("\(label).intensity (\(spec.intensity)) must be finite and in \(BackgroundTextureSpec.validIntensityRange)")
        }
        if mask & 4 != 0 {
            issues.append("\(label).assetPath is required for custom-image textures")
        }
        if mask & 8 != 0 {
            issues.append("\(label).assetPath '\(spec.assetPath ?? "")' is invalid or contains path traversal")
        }
    }

    private static func backgroundFacts(_ spec: BackgroundSpec) -> FaberProjectCheck {
        var input = FaberProjectCheck()
        switch spec {
        case .solid(let color):
            input.kind = 1
            input.first = color.isValid
        case .gradient(let gradient):
            input.kind = 2
            input.first = gradient.startColor.isValid
            input.second = gradient.endColor.isValid
            input.angle = gradient.angleDegrees
        case .proceduralMaterial:
            break
        case .fullBleedImage(let path):
            input.kind = 3
            input.first = AppleIconBundleCodec.isSafeAssetName(path)
        }
        return input
    }

    private static func describeBackground(_ spec: BackgroundSpec, label: String, mask: UInt8, issues: inout [String]) {
        switch spec {
        case .solid:
            issues.append("\(label) solid color channels must be finite and within 0.0...1.0")
        case .gradient:
            if mask & 1 != 0 {
                issues.append("\(label) gradient startColor channels must be finite and within 0.0...1.0")
            }
            if mask & 2 != 0 {
                issues.append("\(label) gradient endColor channels must be finite and within 0.0...1.0")
            }
            if mask & 8 != 0 {
                issues.append("\(label) gradient angleDegrees must be finite")
            }
        case .proceduralMaterial:
            break
        case .fullBleedImage(let bgPath):
            issues.append("\(label) assetPath '\(bgPath)' is invalid or contains path traversal")
        }
    }
}
