import FaberCore
import SwiftUI

/// Active fill-type mode for the compact left-sidebar Background Fill Studio.
enum BackgroundFillMode: String, CaseIterable, Identifiable, Sendable {
    case solid
    case gradient
    case texture

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .solid: return "Solid"
        case .gradient: return "Gradient"
        case .texture: return "Texture"
        }
    }
}

/// Native direction & geometry options for 2-stop background gradients.
enum GradientDirectionPreset: String, CaseIterable, Identifiable, Sendable {
    case topToBottom
    case diagonal
    case radial

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .topToBottom: return "Vertical"
        case .diagonal: return "Diagonal"
        case .radial: return "Radial"
        }
    }

    var symbolName: String {
        switch self {
        case .topToBottom: return "arrow.down"
        case .diagonal: return "arrow.down.right"
        case .radial: return "circle.inset.filled"
        }
    }

    var tooltip: String {
        switch self {
        case .topToBottom: return "Top → Bottom Linear Gradient"
        case .diagonal: return "Diagonal Linear Gradient (45°)"
        case .radial: return "Centered Radial Gradient"
        }
    }

    var kind: GradientKind {
        self == .radial ? .radial : .linear
    }

    var angleDegrees: Double {
        switch self {
        case .topToBottom: return 0.0
        case .diagonal: return 45.0
        case .radial: return 0.0
        }
    }

    static func matching(_ spec: GradientSpec) -> GradientDirectionPreset {
        if spec.kind == .radial {
            return .radial
        }
        let normalized = spec.angleDegrees.truncatingRemainder(dividingBy: 360.0)
        let positive = normalized < 0 ? normalized + 360.0 : normalized
        if abs(positive - 45.0) <= 22.5 || abs(positive - 135.0) <= 22.5 || abs(positive - 225.0) <= 22.5 || abs(positive - 315.0) <= 22.5 {
            return .diagonal
        }
        return .topToBottom
    }
}

/// Curated Apple / Studio solid color swatch.
struct SolidSwatchPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let srgb: SRGBColor

    var color: Color {
        Color(red: srgb.red, green: srgb.green, blue: srgb.blue)
    }
}

/// Curated Apple-grade 2-stop gradient swatch.
struct GradientSwatchPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let spec: GradientSpec

    var startColor: Color {
        Color(red: spec.startColor.red, green: spec.startColor.green, blue: spec.startColor.blue)
    }

    var endColor: Color {
        Color(red: spec.endColor.red, green: spec.endColor.green, blue: spec.endColor.blue)
    }

    var direction: GradientDirectionPreset {
        GradientDirectionPreset.matching(spec)
    }
}

/// Compact procedural material / texture swatch.
struct TextureSwatchPreset: Identifiable, Equatable, Sendable {
    let id: MaterialPresetID
    let shortLabel: String
    let tooltip: String
    let previewTop: SRGBColor
    let previewBottom: SRGBColor

    var topColor: Color {
        Color(red: previewTop.red, green: previewTop.green, blue: previewTop.blue)
    }

    var bottomColor: Color {
        Color(red: previewBottom.red, green: previewBottom.green, blue: previewBottom.blue)
    }
}

/// Curated Apple Icon Composer / Figma-grade fill studio palettes (12 solids, 12 gradients, 3 textures).
enum BackgroundFillPalette {
    static let solidSwatches: [SolidSwatchPreset] = [
        SolidSwatchPreset(id: "editorial-paper", name: "Editorial Paper", srgb: .editorialPaperBase),
        SolidSwatchPreset(id: "liquid-glass-ceramic", name: "Liquid Glass Ceramic", srgb: SRGBColor(red: 0.937, green: 0.949, blue: 0.969)),
        SolidSwatchPreset(id: "pure-white", name: "Pure White", srgb: .crispWhiteBase),
        SolidSwatchPreset(id: "cool-mist", name: "Cool Mist", srgb: SRGBColor(red: 0.863, green: 0.898, blue: 0.949)),
        SolidSwatchPreset(id: "titanium", name: "Titanium", srgb: SRGBColor(red: 0.557, green: 0.573, blue: 0.600)),
        SolidSwatchPreset(id: "obsidian", name: "Obsidian", srgb: .obsidianBase),
        SolidSwatchPreset(id: "midnight", name: "Midnight", srgb: SRGBColor(red: 0.086, green: 0.129, blue: 0.243)),
        SolidSwatchPreset(id: "cobalt", name: "Cobalt", srgb: SRGBColor(red: 0.118, green: 0.369, blue: 1.000)),
        SolidSwatchPreset(id: "indigo", name: "Indigo", srgb: SRGBColor(red: 0.310, green: 0.275, blue: 0.898)),
        SolidSwatchPreset(id: "emerald", name: "Emerald", srgb: SRGBColor(red: 0.020, green: 0.588, blue: 0.412)),
        SolidSwatchPreset(id: "terracotta", name: "Terracotta", srgb: SRGBColor(red: 0.784, green: 0.353, blue: 0.196)),
        SolidSwatchPreset(id: "coral", name: "Coral", srgb: SRGBColor(red: 1.000, green: 0.369, blue: 0.341)),
    ]

    static let gradientSwatches: [GradientSwatchPreset] = [
        GradientSwatchPreset(
            id: "macos-sapphire",
            name: "macOS Sapphire",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.176, green: 0.549, blue: 1.000),
                endColor: SRGBColor(red: 0.039, green: 0.239, blue: 0.569),
                angleDegrees: 45.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "sunset-coral",
            name: "Sunset Coral",
            spec: GradientSpec(
                startColor: SRGBColor(red: 1.000, green: 0.494, blue: 0.373),
                endColor: SRGBColor(red: 0.882, green: 0.235, blue: 0.424),
                angleDegrees: 45.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "emerald-glass",
            name: "Emerald Glass",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.204, green: 0.827, blue: 0.600),
                endColor: SRGBColor(red: 0.016, green: 0.306, blue: 0.231),
                angleDegrees: 0.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "obsidian-silk",
            name: "Obsidian Silk",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.165, green: 0.184, blue: 0.239),
                endColor: SRGBColor(red: 0.035, green: 0.043, blue: 0.063),
                angleDegrees: 0.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "warm-paper",
            name: "Warm Paper",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.980, green: 0.973, blue: 0.949),
                endColor: SRGBColor(red: 0.918, green: 0.894, blue: 0.827),
                angleDegrees: 0.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "midnight-indigo",
            name: "Midnight Indigo",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.231, green: 0.231, blue: 0.596),
                endColor: SRGBColor(red: 0.059, green: 0.090, blue: 0.165),
                angleDegrees: 45.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "titanium-mist",
            name: "Titanium Mist",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.886, green: 0.910, blue: 0.941),
                endColor: SRGBColor(red: 0.580, green: 0.639, blue: 0.722),
                angleDegrees: 0.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "aurora",
            name: "Aurora",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.220, green: 0.741, blue: 0.973),
                endColor: SRGBColor(red: 0.506, green: 0.549, blue: 0.973),
                angleDegrees: 45.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "violet-dusk",
            name: "Violet Dusk",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.659, green: 0.333, blue: 0.969),
                endColor: SRGBColor(red: 0.231, green: 0.027, blue: 0.392),
                angleDegrees: 45.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "amber-gold",
            name: "Amber Gold",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.984, green: 0.749, blue: 0.141),
                endColor: SRGBColor(red: 0.851, green: 0.467, blue: 0.024),
                angleDegrees: 45.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "rose-quartz",
            name: "Rose Quartz",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.976, green: 0.659, blue: 0.831),
                endColor: SRGBColor(red: 0.925, green: 0.282, blue: 0.600),
                angleDegrees: 45.0,
                kind: .linear
            )
        ),
        GradientSwatchPreset(
            id: "slate-steel",
            name: "Slate Steel",
            spec: GradientSpec(
                startColor: SRGBColor(red: 0.392, green: 0.455, blue: 0.545),
                endColor: SRGBColor(red: 0.118, green: 0.161, blue: 0.231),
                angleDegrees: 0.0,
                kind: .linear
            )
        ),
    ]

    static let textureSwatches: [TextureSwatchPreset] = [
        TextureSwatchPreset(
            id: .editorialPaper,
            shortLabel: "Paper",
            tooltip: "Editorial Paper Grain — Warm archival paper with subtle tactile grain",
            previewTop: SRGBColor(red: 0.972, green: 0.968, blue: 0.949),
            previewBottom: SRGBColor(red: 0.929, green: 0.918, blue: 0.882)
        ),
        TextureSwatchPreset(
            id: .liquidGlassCeramic,
            shortLabel: "Ceramic",
            tooltip: "Liquid Glass Ceramic — Pearlescent frosted ceramic finish",
            previewTop: SRGBColor(red: 0.968, green: 0.976, blue: 0.992),
            previewBottom: SRGBColor(red: 0.847, green: 0.875, blue: 0.922)
        ),
        TextureSwatchPreset(
            id: .brushedTitanium,
            shortLabel: "Titanium",
            tooltip: "Brushed Titanium — Satin metallic grain finish",
            previewTop: SRGBColor(red: 0.835, green: 0.851, blue: 0.875),
            previewBottom: SRGBColor(red: 0.588, green: 0.612, blue: 0.647)
        ),
    ]

    static let defaultSolidSwatch: SolidSwatchPreset = solidSwatches[0]
    static let defaultGradientSwatch: GradientSwatchPreset = gradientSwatches[0]
    static let defaultTexturePreset: MaterialPresetID = .editorialPaper

    static func color(from srgb: SRGBColor) -> Color {
        Color(red: srgb.red, green: srgb.green, blue: srgb.blue)
    }

    static func srgb(from color: Color) -> SRGBColor {
        let resolved = color.resolve(in: EnvironmentValues())
        return SRGBColor(
            red: Double(resolved.red),
            green: Double(resolved.green),
            blue: Double(resolved.blue),
            alpha: 1.0
        )
    }

    static func colorsApproximatelyEqual(_ lhs: SRGBColor, _ rhs: SRGBColor, tolerance: Double = 0.015) -> Bool {
        abs(lhs.red - rhs.red) <= tolerance
            && abs(lhs.green - rhs.green) <= tolerance
            && abs(lhs.blue - rhs.blue) <= tolerance
    }

    static func gradientsApproximatelyEqual(_ lhs: GradientSpec, _ rhs: GradientSpec) -> Bool {
        lhs.kind == rhs.kind
            && GradientDirectionPreset.matching(lhs) == GradientDirectionPreset.matching(rhs)
            && colorsApproximatelyEqual(lhs.startColor, rhs.startColor)
            && colorsApproximatelyEqual(lhs.endColor, rhs.endColor)
    }
}
