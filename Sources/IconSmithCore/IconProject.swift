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
        let trimmed = appleSRGBString.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix: String
        if trimmed.hasPrefix("srgb:") {
            prefix = "srgb:"
        } else if trimmed.hasPrefix("extended-srgb:") {
            prefix = "extended-srgb:"
        } else {
            return nil
        }

        let parts = trimmed.dropFirst(prefix.count).split(separator: ",")
        guard parts.count == 4,
              let r = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let g = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              let b = Double(parts[2].trimmingCharacters(in: .whitespaces)),
              let a = Double(parts[3].trimmingCharacters(in: .whitespaces)),
              r.isFinite, g.isFinite, b.isFinite, a.isFinite
        else {
            return nil
        }

        self.init(red: r, green: g, blue: b, alpha: a)
    }

    private static func clamp(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }

    public static let editorialPaperBase = SRGBColor(red: 0.96078, green: 0.95686, blue: 0.93333, alpha: 1.0)
    public static let crispWhiteBase = SRGBColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    public static let obsidianBase = SRGBColor(red: 0.06667, green: 0.07451, blue: 0.09412, alpha: 1.0)
    public static let emeraldBase = SRGBColor(red: 0.02353, green: 0.30588, blue: 0.23137, alpha: 1.0)
}

/// Linear gradient specification for icon backgrounds.
public struct GradientSpec: Codable, Equatable, Hashable, Sendable {
    public var startColor: SRGBColor
    public var endColor: SRGBColor
    /// Angle in degrees (`0` = top-to-bottom, `90` = left-to-right, `135` = top-left to bottom-right).
    public var angleDegrees: Double

    public init(startColor: SRGBColor, endColor: SRGBColor, angleDegrees: Double = 180.0) {
        self.startColor = startColor
        self.endColor = endColor
        self.angleDegrees = angleDegrees
    }
}

/// Built-in procedural full-bleed `1024×1024` material presets.
public enum MaterialPresetID: String, Codable, CaseIterable, Sendable, Hashable {
    case editorialPaper = "editorial-paper"
    case liquidGlassCeramic = "liquid-glass-ceramic"
    case obsidian
    case emeraldGlow = "emerald-glow"
    case crispWhite = "crisp-white"

    public var displayName: String {
        switch self {
        case .editorialPaper: return "Editorial Paper"
        case .liquidGlassCeramic: return "Liquid Glass Ceramic"
        case .obsidian: return "Obsidian"
        case .emeraldGlow: return "Emerald Glow"
        case .crispWhite: return "Crisp White"
        }
    }

    /// Default fallback solid fill color for Apple `icon.json` `"fill.solid"`.
    public var fallbackFillColor: SRGBColor {
        switch self {
        case .editorialPaper: return .editorialPaperBase
        case .liquidGlassCeramic: return SRGBColor(red: 0.93725, green: 0.94902, blue: 0.96863, alpha: 1.0)
        case .obsidian: return .obsidianBase
        case .emeraldGlow: return .emeraldBase
        case .crispWhite: return .crispWhiteBase
        }
    }

    /// Default PNG filename when exported into an Apple `.icon/Assets/` directory.
    public var defaultAssetName: String {
        "bg_\(rawValue.replacingOccurrences(of: "-", with: "_")).png"
    }
}

/// Full-bleed background specification for an `IconProject`.
public enum BackgroundSpec: Codable, Equatable, Hashable, Sendable {
    case solid(SRGBColor)
    case gradient(GradientSpec)
    case proceduralMaterial(MaterialPresetID)
    case fullBleedImage(assetPath: String)

    /// Fallback sRGB color for Apple `icon.json`'s top-level `"fill.solid"`.
    public var fallbackFillColor: SRGBColor {
        switch self {
        case .solid(let color):
            return color
        case .gradient(let spec):
            return spec.startColor
        case .proceduralMaterial(let preset):
            return preset.fallbackFillColor
        case .fullBleedImage:
            return .crispWhiteBase
        }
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
        self.opacity = min(max(opacity, 0.0), 1.0)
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
        self.value = min(max(value, 0.0), 1.0)
    }

    public static let disabled = TranslucencySpec(enabled: false, value: 0.0)
}

/// Foreground artwork layer placed above the full-bleed background.
public struct ForegroundLayer: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let validScaleRange: ClosedRange<Double> = 0.0...1.5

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
        specular: Bool = true,
        translucency: TranslucencySpec = TranslucencySpec(enabled: false, value: 0.5),
        contactShadow: ShadowSpec = .defaultContact,
        appearances: [IconAppearance]? = nil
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
    }
}

/// Unified layer union representing either a foreground artwork layer or the full-bleed background.
public enum IconLayer: Codable, Equatable, Hashable, Sendable {
    case foreground(ForegroundLayer)
    case background(name: String, spec: BackgroundSpec)
}

/// Top-level Icon Smith project model (`icon-smith.json` + Apple `.icon` source of truth).
public struct IconProject: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let defaultCanvasSize = 1024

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

    public init(
        schemaVersion: Int = IconProject.currentSchemaVersion,
        name: String,
        bundleIdentifier: String? = nil,
        canvasSize: Int = IconProject.defaultCanvasSize,
        background: BackgroundSpec = .proceduralMaterial(.editorialPaper),
        foregroundLayers: [ForegroundLayer] = [],
        appearanceBackgrounds: [IconAppearance: BackgroundSpec] = [:],
        targets: [PlatformTarget] = PlatformTarget.allCases
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.canvasSize = canvasSize
        self.background = background
        self.foregroundLayers = foregroundLayers
        self.appearanceBackgrounds = appearanceBackgrounds
        self.targets = targets
    }

    /// Ordered top-to-bottom stack: all foreground layers (`0` = frontmost) followed by the background last.
    public var orderedLayers: [IconLayer] {
        var stack = foregroundLayers.map(IconLayer.foreground)
        stack.append(.background(name: "Background", spec: background))
        return stack
    }

    /// Validates project metadata, canvas size, layer scales, opacity, and asset path safety.
    public func validate() -> [String] {
        var issues: [String] = []
        if schemaVersion < 1 {
            issues.append("schemaVersion must be >= 1")
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append("name must not be empty")
        }
        if canvasSize <= 0 {
            issues.append("canvasSize must be > 0")
        }
        if targets.isEmpty {
            issues.append("at least one platform target is required")
        }
        if case .fullBleedImage(let bgPath) = background {
            if !AppleIconBundleCodec.isSafeAssetName(bgPath) {
                issues.append("background assetPath '\(bgPath)' is invalid or contains path traversal")
            }
        }
        for (index, layer) in foregroundLayers.enumerated() {
            if layer.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append("foregroundLayers[\(index)].name must not be empty")
            }
            if !AppleIconBundleCodec.isSafeAssetName(layer.assetPath) {
                issues.append("foregroundLayers[\(index)].assetPath '\(layer.assetPath)' is invalid or contains path traversal")
            }
            if !ForegroundLayer.validScaleRange.contains(layer.scale) || !layer.scale.isFinite {
                issues.append("foregroundLayers[\(index)].scale (\(layer.scale)) must be in \(ForegroundLayer.validScaleRange)")
            }
            if !(0.0...1.0).contains(layer.opacity) || !layer.opacity.isFinite {
                issues.append("foregroundLayers[\(index)].opacity (\(layer.opacity)) must be in 0.0...1.0")
            }
        }
        return issues
    }
}
