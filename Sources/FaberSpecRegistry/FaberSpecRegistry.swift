import Foundation

/// Central Layer 0 registry of versioned 7-platform OS/HIG icon & UI specs and exact mask geometries.
public struct FaberSpecRegistry: Sendable {
    /// Apple continuous-corner squircle radius ratio (`r = 0.2237` of icon side length).
    public static let appleSquircleCornerRadiusRatio: Double = 0.2237
    /// Apple continuous squircle superellipse exponent.
    public static let appleSquircleSuperellipseExponent: Double = 5.0
    /// Android Adaptive Icon 108dp canvas / 72dp visible viewport -> `18/108` bleed trim per edge.
    public static let androidBleedTrimFraction: Double = 18.0 / 108.0
    /// Android Adaptive Icon 66dp guaranteed circular safe zone inside 108dp canvas (`66/108`).
    public static let androidSafeZoneRatio: Double = 66.0 / 108.0
    /// Web PWA maskable icon safe circle diameter (`80%`).
    public static let webMaskableSafeCircleRatio: Double = 0.80

    public static let shared = FaberSpecRegistry()

    public let registryVersion: String = "2026.1"

    private let iconSpecsByPlatform: [PlatformID: IconSpecRecord]
    private let uiSpecsByPlatform: [PlatformID: UISpecRecord]
    private let masksByID: [String: MaskGeometrySpec]

    public init() {
        let icons = Self.buildIconSpecs()
        let uis = Self.buildUISpecs()
        var iconMap: [PlatformID: IconSpecRecord] = [:]
        var maskMap: [String: MaskGeometrySpec] = [:]
        for spec in icons {
            iconMap[spec.platform] = spec
            for mask in spec.allMasks {
                maskMap[mask.id] = mask
            }
        }
        var uiMap: [PlatformID: UISpecRecord] = [:]
        for ui in uis {
            uiMap[ui.platform] = ui
        }
        self.iconSpecsByPlatform = iconMap
        self.uiSpecsByPlatform = uiMap
        self.masksByID = maskMap
    }

    /// All 7 supported platforms in canonical order.
    public var allPlatforms: [PlatformID] {
        PlatformID.allCases
    }

    /// All 7 versioned icon specs in canonical platform order.
    public var allIconSpecs: [IconSpecRecord] {
        PlatformID.allCases.compactMap { iconSpecsByPlatform[$0] }
    }

    /// All 7 versioned UI specs in canonical platform order.
    public var allUISpecs: [UISpecRecord] {
        PlatformID.allCases.compactMap { uiSpecsByPlatform[$0] }
    }

    /// Returns the authoritative icon spec for a platform.
    public func iconSpec(for platform: PlatformID) -> IconSpecRecord {
        iconSpecsByPlatform[platform]!
    }

    /// Returns the authoritative UI spec for a platform.
    public func uiSpec(for platform: PlatformID) -> UISpecRecord {
        uiSpecsByPlatform[platform]!
    }

    /// Returns the primary OS mask geometry for a platform.
    public func maskGeometry(for platform: PlatformID) -> MaskGeometrySpec {
        iconSpec(for: platform).primaryMask
    }

    /// Returns all mask geometries (primary + alternates) for a platform.
    public func allMaskGeometries(for platform: PlatformID) -> [MaskGeometrySpec] {
        iconSpec(for: platform).allMasks
    }

    /// Looks up any mask geometry across all 7 platforms by its canonical ID.
    public func maskGeometry(id: String) -> MaskGeometrySpec? {
        masksByID[id]
    }

    /// Loads all 7 platform cartridges from a `stacks/` directory on disk.
    public func loadCartridges(from stacksRootURL: URL) throws -> [PlatformID: LoadedPlatformCartridge] {
        try CartridgeLoader().loadAll(stacksRootURL: stacksRootURL)
    }

    // MARK: - Canonical 7-Platform Definitions

    private static func buildIconSpecs() -> [IconSpecRecord] {
        // 1. macOS 26/27 HIG
        let macOSSquircle = MaskGeometrySpec(
            id: "macos.continuous-squircle",
            platform: .macos,
            shape: .continuousSquircle,
            displayName: "macOS Continuous Squircle",
            cornerRadiusRatio: appleSquircleCornerRadiusRatio,
            superellipseExponent: appleSquircleSuperellipseExponent,
            safeZone: .centered(ratio: 0.78),
            bleedTrimFraction: 0.0,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "macOS 26/27 .icon bundle requires full-bleed 1024×1024 layers; OS applies continuous-corner squircle (r=0.2237) and Liquid Glass specular treatment."
        )
        let macOS = IconSpecRecord(
            id: "spec.icon.macos.v26",
            platform: .macos,
            specVersion: "macOS 26/27 HIG (.icon + Liquid Glass)",
            canvasSizePx: 1024,
            requiredSizesPx: [16, 32, 64, 128, 256, 512, 1024],
            primaryMask: macOSSquircle,
            alternateMasks: [],
            supportsLayeredIcon: true,
            supportsLiquidGlass: true,
            appearanceVariants: ["light", "dark", "clear", "tinted"],
            packagingFormats: [".icon", "Assets.car", ".appiconset", ".icns"],
            safeZonePercentage: 78.0,
            opticalKeylineNotes: "Keep foreground glyph centered inside 78% optical keyline safe zone; never bake outer squircle alpha or drop shadows into full-bleed layers."
        )

        // 2. iOS / iPadOS 26/27 HIG
        let iosSquircle = MaskGeometrySpec(
            id: "ios.continuous-squircle",
            platform: .ios,
            shape: .continuousSquircle,
            displayName: "iOS / iPadOS Continuous Squircle",
            cornerRadiusRatio: appleSquircleCornerRadiusRatio,
            superellipseExponent: appleSquircleSuperellipseExponent,
            safeZone: .centered(ratio: 0.76),
            bleedTrimFraction: 0.0,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "iOS/iPadOS 26/27 applies continuous-corner squircle (r=0.2237) across Home Screen, App Library, and Spotlight; layers must be full-bleed."
        )
        let ios = IconSpecRecord(
            id: "spec.icon.ios.v26",
            platform: .ios,
            specVersion: "iOS/iPadOS 26/27 HIG (.icon + Liquid Glass)",
            canvasSizePx: 1024,
            requiredSizesPx: [40, 60, 76, 80, 120, 152, 167, 180, 1024],
            primaryMask: iosSquircle,
            alternateMasks: [],
            supportsLayeredIcon: true,
            supportsLiquidGlass: true,
            appearanceVariants: ["light", "dark", "clear", "tinted"],
            packagingFormats: [".icon", "Assets.car", ".appiconset"],
            safeZonePercentage: 76.0,
            opticalKeylineNotes: "Full-bleed 1024×1024 opaque background; foreground mark stays within 76% optical keyline safe zone."
        )

        // 3. Android 16/17 M3E Adaptive Icons (all 6 canonical launcher masks)
        let androidSafe = SafeZoneRect.centered(
            ratio: androidSafeZoneRatio,
            circularDiameterRatio: androidSafeZoneRatio
        )
        let androidCircle = MaskGeometrySpec(
            id: "android.adaptive-circle",
            platform: .android,
            shape: .adaptiveCircle,
            displayName: "Android Circle",
            cornerRadiusRatio: 0.5,
            superellipseExponent: 2.0,
            safeZone: androidSafe,
            bleedTrimFraction: androidBleedTrimFraction,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "108×108dp adaptive canvas masked to 72×72dp circle; keep critical foreground inside 66dp diameter safe zone."
        )
        let androidSquircle = MaskGeometrySpec(
            id: "android.adaptive-squircle",
            platform: .android,
            shape: .adaptiveSquircle,
            displayName: "Android Squircle",
            cornerRadiusRatio: 0.28,
            superellipseExponent: 4.0,
            safeZone: androidSafe,
            bleedTrimFraction: androidBleedTrimFraction,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "Android OEM squircle adaptive mask over 72×72dp visible viewport with 18dp parallax bleed."
        )
        let androidRoundedSquare = MaskGeometrySpec(
            id: "android.adaptive-rounded-square",
            platform: .android,
            shape: .adaptiveRoundedSquare,
            displayName: "Android Rounded Square",
            cornerRadiusRatio: 0.18,
            superellipseExponent: 6.0,
            safeZone: androidSafe,
            bleedTrimFraction: androidBleedTrimFraction,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "Android rounded-square adaptive launcher mask over 72×72dp viewport."
        )
        let androidTeardrop = MaskGeometrySpec(
            id: "android.adaptive-teardrop",
            platform: .android,
            shape: .adaptiveTeardrop,
            displayName: "Android Teardrop",
            cornerRadiusRatio: 0.5,
            superellipseExponent: nil,
            safeZone: androidSafe,
            bleedTrimFraction: androidBleedTrimFraction,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "Android teardrop adaptive mask (three circular quadrants + tightened bottom-right corner)."
        )
        let androidCylinder = MaskGeometrySpec(
            id: "android.adaptive-cylinder",
            platform: .android,
            shape: .adaptiveCylinder,
            displayName: "Android Cylinder",
            cornerRadiusRatio: 0.34,
            superellipseExponent: 3.2,
            safeZone: androidSafe,
            bleedTrimFraction: androidBleedTrimFraction,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "Android cylinder adaptive launcher mask variant inside 72×72dp viewport."
        )
        let androidPebble = MaskGeometrySpec(
            id: "android.adaptive-pebble",
            platform: .android,
            shape: .adaptivePebble,
            displayName: "Android Pebble",
            cornerRadiusRatio: 0.36,
            superellipseExponent: nil,
            safeZone: androidSafe,
            bleedTrimFraction: androidBleedTrimFraction,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "Android organic pebble adaptive launcher mask variant; safe zone remains 66dp centered circle."
        )
        let android = IconSpecRecord(
            id: "spec.icon.android.v16",
            platform: .android,
            specVersion: "Android 16/17 M3E Adaptive Icons",
            canvasSizePx: 432,
            requiredSizesPx: [48, 72, 96, 108, 144, 192, 432, 512],
            primaryMask: androidCircle,
            alternateMasks: [
                androidSquircle,
                androidRoundedSquare,
                androidTeardrop,
                androidCylinder,
                androidPebble,
            ],
            supportsLayeredIcon: true,
            supportsLiquidGlass: false,
            appearanceVariants: ["default", "monochrome"],
            packagingFormats: ["mipmap-anydpi-v26", "PNG", "VectorDrawable", "PlayStore-512"],
            safeZonePercentage: 61.11,
            opticalKeylineNotes: "108dp canvas with 18dp per-side bleed for launcher parallax; foreground subject must fit inside 66dp diameter safe circle."
        )

        // 4. Windows 11 Fluent 2 / MSIX (Plated + Unplated)
        let windowsUnplated = MaskGeometrySpec(
            id: "windows.unplated-transparent",
            platform: .windows,
            shape: .unplatedTransparent,
            displayName: "Windows 11 Unplated (Taskbar / Start)",
            cornerRadiusRatio: 0.0,
            superellipseExponent: nil,
            safeZone: .centered(ratio: 0.875),
            bleedTrimFraction: 0.0,
            requiresFullBleedCanvas: false,
            forbidsBakedShadows: false,
            notes: "Windows 11 taskbar and Start menu prefer unplated transparent-background icons (targetsize-*_altform-unplated) with light/dark theme variants."
        )
        let windowsPlated = MaskGeometrySpec(
            id: "windows.plated-square",
            platform: .windows,
            shape: .platedSquare,
            displayName: "Windows MSIX Plated Tile",
            cornerRadiusRatio: 0.08,
            superellipseExponent: nil,
            safeZone: .centered(ratio: 0.75),
            bleedTrimFraction: 0.0,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "Plated MSIX tile / Microsoft Store badge with subtle Fluent 2 corner radius and centered glyph safe zone."
        )
        let windows = IconSpecRecord(
            id: "spec.icon.windows.v11",
            platform: .windows,
            specVersion: "Windows 11 Fluent 2 / MSIX",
            canvasSizePx: 512,
            requiredSizesPx: [16, 24, 32, 44, 48, 64, 150, 256, 512],
            primaryMask: windowsUnplated,
            alternateMasks: [windowsPlated],
            supportsLayeredIcon: false,
            supportsLiquidGlass: false,
            appearanceVariants: ["unplated-light", "unplated-dark", "plated"],
            packagingFormats: [".ico", "MSIX-Square44x44Logo", "MSIX-StoreLogo"],
            safeZonePercentage: 87.5,
            opticalKeylineNotes: "Default app.ico and MSIX unplated light/dark assets to a freeform transparent-background foreground subject (87.5% optical fill); reserve plated square backgrounds strictly for explicit overrides or legacy tiles."
        )

        // 5. Linux Freedesktop Hicolor + GNOME HIG
        let linuxHicolor = MaskGeometrySpec(
            id: "linux.freeform-hicolor",
            platform: .linux,
            shape: .freeformHicolor,
            displayName: "Linux Freedesktop Hicolor",
            cornerRadiusRatio: 0.0,
            superellipseExponent: nil,
            safeZone: .centered(ratio: 0.875),
            bleedTrimFraction: 0.0,
            requiresFullBleedCanvas: false,
            forbidsBakedShadows: false,
            notes: "Freedesktop hicolor theme and GNOME HIG allow freeform silhouettes inside a 128×128 optical grid (8px margin) plus scalable SVG."
        )
        let linux = IconSpecRecord(
            id: "spec.icon.linux.freedesktop",
            platform: .linux,
            specVersion: "Freedesktop Icon Theme 0.13 + GNOME HIG",
            canvasSizePx: 512,
            requiredSizesPx: [16, 24, 32, 48, 64, 128, 256, 512],
            primaryMask: linuxHicolor,
            alternateMasks: [],
            supportsLayeredIcon: false,
            supportsLiquidGlass: false,
            appearanceVariants: ["default", "symbolic"],
            packagingFormats: ["hicolor-PNG", "scalable-SVG", "symbolic-SVG"],
            safeZonePercentage: 87.5,
            opticalKeylineNotes: "Default hicolor PNGs (16–512px) to a freeform transparent-background foreground subject inside the GNOME 128px optical grid (8px margin); align crisp strokes at 16–48px and ship symbolic SVG."
        )

        // 6. HarmonyOS NEXT API 12+
        let harmonyRoundedSquare = MaskGeometrySpec(
            id: "harmonyos.rounded-square",
            platform: .harmonyos,
            shape: .harmonyRoundedSquare,
            displayName: "HarmonyOS NEXT Rounded Square",
            cornerRadiusRatio: 0.22,
            superellipseExponent: 4.8,
            safeZone: .centered(ratio: 0.76),
            bleedTrimFraction: 0.0,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "HarmonyOS NEXT layered icons use full-bleed 1024×1024 foreground/background layers clipped by the OS rounded-square mask (r≈0.22)."
        )
        let harmonyos = IconSpecRecord(
            id: "spec.icon.harmonyos.api12",
            platform: .harmonyos,
            specVersion: "HarmonyOS NEXT API 12+ UX",
            canvasSizePx: 1024,
            requiredSizesPx: [192, 256, 512, 1024],
            primaryMask: harmonyRoundedSquare,
            alternateMasks: [],
            supportsLayeredIcon: true,
            supportsLiquidGlass: false,
            appearanceVariants: ["light", "dark"],
            packagingFormats: ["layered_image.json", "foreground.png", "background.png"],
            safeZonePercentage: 76.0,
            opticalKeylineNotes: "Provide separate 1024×1024 transparent foreground and full-bleed opaque background referenced by layered_image.json."
        )

        // 7. Web / PWA (Maskable 80% + Any)
        let webMaskable = MaskGeometrySpec(
            id: "web.maskable-circle",
            platform: .web,
            shape: .webMaskableCircle,
            displayName: "Web PWA Maskable (80% Safe Circle)",
            cornerRadiusRatio: 0.5,
            superellipseExponent: 2.0,
            safeZone: .centered(ratio: webMaskableSafeCircleRatio, circularDiameterRatio: webMaskableSafeCircleRatio),
            bleedTrimFraction: 0.10,
            requiresFullBleedCanvas: true,
            forbidsBakedShadows: true,
            notes: "W3C Web App Manifest maskable icons guarantee visibility only inside a centered circle of diameter 80% (radius 40%); fill entire 512×512 square."
        )
        let webAny = MaskGeometrySpec(
            id: "web.any-square",
            platform: .web,
            shape: .webAnySquare,
            displayName: "Web Standard Favicon / Apple Touch Icon",
            cornerRadiusRatio: 0.0,
            superellipseExponent: nil,
            safeZone: .centered(ratio: 0.86),
            bleedTrimFraction: 0.0,
            requiresFullBleedCanvas: false,
            forbidsBakedShadows: false,
            notes: "Standard purpose='any' PWA icon, favicon.ico (16/32/48), and 180×180 apple-touch-icon."
        )
        let web = IconSpecRecord(
            id: "spec.icon.web.pwa",
            platform: .web,
            specVersion: "W3C Web App Manifest / PWA",
            canvasSizePx: 512,
            requiredSizesPx: [16, 32, 48, 180, 192, 512],
            primaryMask: webMaskable,
            alternateMasks: [webAny],
            supportsLayeredIcon: false,
            supportsLiquidGlass: false,
            appearanceVariants: ["maskable", "any", "monochrome"],
            packagingFormats: ["favicon.ico", "favicon.svg", "apple-touch-icon.png", "manifest.webmanifest"],
            safeZonePercentage: 80.0,
            opticalKeylineNotes: "Maskable icons must keep subject within the 80% centered safe circle (10% inset on every side)."
        )

        return [macOS, ios, android, windows, linux, harmonyos, web]
    }

    private static func buildUISpecs() -> [UISpecRecord] {
        let baseArchetypes = ["studio.three-pane", "list-detail", "settings.grouped"]
        return [
            UISpecRecord(
                id: "spec.ui.macos.v26",
                platform: .macos,
                designSystemName: "macOS 26/27 Liquid Glass (SwiftUI)",
                minOSVersion: "26.0",
                minTouchTargetPt: 28.0,
                defaultBodySizePt: 13.0,
                supportedArchetypes: baseArchetypes + ["utility.menu-bar"],
                tokenEcosystem: .swift,
                tokenFileName: TokenEcosystem.swift.fileName
            ),
            UISpecRecord(
                id: "spec.ui.ios.v26",
                platform: .ios,
                designSystemName: "iOS / iPadOS 26/27 Liquid Glass (SwiftUI)",
                minOSVersion: "26.0",
                minTouchTargetPt: 44.0,
                defaultBodySizePt: 17.0,
                supportedArchetypes: baseArchetypes,
                tokenEcosystem: .swift,
                tokenFileName: TokenEcosystem.swift.fileName
            ),
            UISpecRecord(
                id: "spec.ui.android.v16",
                platform: .android,
                designSystemName: "Android 16/17 Material 3 Expressive (Compose)",
                minOSVersion: "16 (API 36)",
                minTouchTargetPt: 48.0,
                defaultBodySizePt: 16.0,
                supportedArchetypes: baseArchetypes,
                tokenEcosystem: .kotlin,
                tokenFileName: TokenEcosystem.kotlin.fileName
            ),
            UISpecRecord(
                id: "spec.ui.windows.v11",
                platform: .windows,
                designSystemName: "Windows 11 Fluent Design 2 (WinUI 3)",
                minOSVersion: "10.0.22621",
                minTouchTargetPt: 40.0,
                defaultBodySizePt: 14.0,
                supportedArchetypes: baseArchetypes,
                tokenEcosystem: .xaml,
                tokenFileName: TokenEcosystem.xaml.fileName
            ),
            UISpecRecord(
                id: "spec.ui.linux.gtk4",
                platform: .linux,
                designSystemName: "GTK4 / Libadwaita 1.6+ (Rust)",
                minOSVersion: "GTK 4.16 / Libadwaita 1.6",
                minTouchTargetPt: 36.0,
                defaultBodySizePt: 15.0,
                supportedArchetypes: baseArchetypes,
                tokenEcosystem: .rust,
                tokenFileName: TokenEcosystem.rust.fileName
            ),
            UISpecRecord(
                id: "spec.ui.harmonyos.api12",
                platform: .harmonyos,
                designSystemName: "HarmonyOS NEXT ArkUI (API 12+)",
                minOSVersion: "API 12",
                minTouchTargetPt: 48.0,
                defaultBodySizePt: 16.0,
                supportedArchetypes: baseArchetypes,
                tokenEcosystem: .arkts,
                tokenFileName: TokenEcosystem.arkts.fileName
            ),
            UISpecRecord(
                id: "spec.ui.web.modern",
                platform: .web,
                designSystemName: "Modern Web (HTML5 / CSS Grid / @container)",
                minOSVersion: "Baseline 2025",
                minTouchTargetPt: 44.0,
                defaultBodySizePt: 16.0,
                supportedArchetypes: baseArchetypes,
                tokenEcosystem: .css,
                tokenFileName: TokenEcosystem.css.fileName
            ),
        ]
    }
}
