import FaberIconCore
import CoreGraphics
import Foundation
import FaberCore
import SwiftUI

/// Centralized layout, sizing, typography, and slider metrics for FaberApp.
/// Keeping all numeric constants here enforces zero hand-rolled magic numbers across SwiftUI views.
enum StudioMetrics {
    // MARK: - Window & Pane Dimensions
    static let windowDefaultWidth: CGFloat = 1312
    static let windowDefaultHeight: CGFloat = 889
    static let windowMinWidth: CGFloat = 1080
    static let windowMinHeight: CGFloat = 640

    static let sidebarWidth: CGFloat = 304
    static let sidebarMinWidth: CGFloat = 260
    static let sidebarMaxWidth: CGFloat = 360
    static let inspectorWidth: CGFloat = 272
    static let inspectorMinWidth: CGFloat = 240
    static let inspectorMaxWidth: CGFloat = 340
    static let sidebarCollapsedMinWindowWidth: CGFloat = 640
    static let sidebarMinCenterWidth: CGFloat = 480
    static let sidebarDividerWidth: CGFloat = 1
    static let sidebarGutterHitWidth: CGFloat = 10
    static let sidebarRevealFadeSpan: CGFloat = 72
    static let sidebarGutterHoverOpacity: Double = 0.55
    static let sidebarAnimationDuration: Double = 1.0
    static let sidebarResetTapCount: Int = 2
    static let trafficLightClearance: CGFloat = 52
    static let inspectorTopPadding: CGFloat = 16
    static let stageEnvironmentBarHeight: CGFloat = 36
    static let stageEnvironmentSeparatorOpacity: Double = 0.08
    static let topChromeMaskHeight: CGFloat = 56
    static let topChromeMaskOpacity: Double = 0.68
    static let topChromeMaskSolidStop: Double = 0.58
    static let topChromeTintOpacity: Double = 0.12
    static let footerHeight: CGFloat = 56
    static let inspectorScrollBottomPadding: CGFloat = 28
    static let sectionSpacing: CGFloat = 18
    static let columnSeparatorOpacity: Double = 0.08

    // MARK: - Export Sheet Dimensions
    static let exportSheetMinWidth: CGFloat = 480
    static let exportSheetIdealWidth: CGFloat = 520
    static let exportSheetMinHeight: CGFloat = 440
    static let exportSheetIdealHeight: CGFloat = 500

    // MARK: - Spacing & Padding (4pt micro-grid)
    static let spaceXXS: CGFloat = 2
    static let spaceXS: CGFloat = 4
    static let spaceSMTight: CGFloat = 6
    static let spaceSM: CGFloat = 8
    static let spaceMD: CGFloat = 12
    static let spaceLG: CGFloat = 16
    static let spaceXL: CGFloat = 20
    static let spaceXXL: CGFloat = 24

    // MARK: - Corner Radii
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10
    static let radiusLG: CGFloat = 14
    static let radiusXL: CGFloat = 20
    static let radiusDockTray: CGFloat = 20
    static let radiusIOSIconRatio: CGFloat = 0.2237

    // MARK: - Canvas & Stage Sizing
    static let canvasHeroSize: CGFloat = 384
    /// True visual squircle dimension on the Studio stage (`824/1024 * 384pt ≈ 310pt`, zero baked Dock padding).
    static let canvasHeroSquircleSize: CGFloat = 310
    static let studioHeroShadowOpacity: Double = 0.14
    static let studioHeroShadowRadius: CGFloat = 22
    static let studioHeroShadowOffsetY: CGFloat = 12
    static let studioHeroHairlineWidth: CGFloat = 0.5
    static let studioHeroHairlineOpacity: Double = 0.06
    static let checkerboardTileSize: CGFloat = 10
    static let checkerboardLightTileOpacity: Double = 0.03
    static let checkerboardDarkTileOpacity: Double = 0.09
    static let studioMatPadding: CGFloat = 14
    static let studioMatBorderOpacity: Double = 0.10
    static let splitWipeCornerTrimOpacity: Double = 0.18
    static let splitWipeCornerStrokeOpacity: Double = 0.55
    static let splitWipeBadgeEdgeFadeThreshold: Double = 0.25
    static let splitWipeBadgeDimmedOpacity: Double = 0.35
    static let xRayBleedTrimFillOpacity: Double = 0.32
    static let xRayBleedHatchSpacing: CGFloat = 10
    static let xRayBleedHatchOpacity: Double = 0.30
    static let opticalTileShadowOpacity: Double = 0.10
    static let opticalTileShadowRadius: CGFloat = 6
    static let opticalTileShadowOffsetY: CGFloat = 3
    static let opticalShadowThresholdPx: Int = 64
    static let canvasKeylineSafeRatio: CGFloat = 0.80
    static let canvasKeylineCircleRatio: CGFloat = 0.68
    static let canvasSquircleInsetRatio: CGFloat = 100.0 / 1024.0
    static let canvasSquircleBoxRatio: CGFloat = 824.0 / 1024.0
    static let keylineDashLength: CGFloat = 5
    static let keylineDashGap: CGFloat = 4

    // MARK: - Dock & iOS Context Wall Sizing
    static let dockWallpaperHeight: CGFloat = 320
    static let dockWallpaperMaxWidth: CGFloat = 620
    /// Visible squircle dimension for every icon in the simulated macOS Dock (52×52 pt).
    static let dockIconSize: CGFloat = 52
    /// Outer 1024-equivalent frame size so an 824/1024 Dock-fitted image renders at exact 52×52 pt.
    static let dockTileFrameSize: CGFloat = dockIconSize / canvasSquircleBoxRatio
    static let dockIconSpacing: CGFloat = 4
    static let dockDotSize: CGFloat = 4
    static let dockTrayHorizontalPadding: CGFloat = 14
    static let dockTrayVerticalPadding: CGFloat = 10

    static let iosScreenWidth: CGFloat = 320
    static let iosScreenHeight: CGFloat = 460
    static let iosIconSize: CGFloat = 60
    static let iosGridSpacing: CGFloat = 20
    static let iosBadgeSize: CGFloat = 20
    static let iosBadgeOffset: CGFloat = 6
    static let iosIconLabelSize: CGFloat = 11

    // MARK: - Optical Sizes Ladder
    static let opticalSmallSizes: [Int] = [16, 32, 64, 128]
    static let opticalLargeSizes: [Int] = [256, 512]
    static let trayOpticalSizes: [Int] = [16, 18, 22, 24, 32]
    static let opticalTileMinWidth: CGFloat = 76
    static let trayOpticalTileMinWidth: CGFloat = 68
    static let opticalLargeDisplay256: CGFloat = 184
    static let opticalLargeDisplay512: CGFloat = 248
    static let opticalLargeThreshold: Int = 512

    // MARK: - Tray / Menu Bar Sizing & Preview
    static let trayPreview18Size: CGFloat = 18
    static let trayPreview22Size: CGFloat = 22
    static let trayLoupeSize: CGFloat = 36
    static let trayPillWidth: CGFloat = 38
    static let trayPillHeight: CGFloat = 28
    static let trayRenderPixels: Int = 72
    static let trayScaleRange: ClosedRange<Double> = 0.50...1.0
    static let trayAlphaThresholdRange: ClosedRange<Double> = 0.0...0.9

    // MARK: - Context Navigator & Viewport Sizing
    static let contextNavPillHorizontalPadding: CGFloat = 10
    static let contextNavPillVerticalPadding: CGFloat = 5
    static let contextViewportMaxWidth: CGFloat = 740
    static let contextViewportHeight: CGFloat = 440

    // MARK: - Swatches & Thumbnails
    static let presetSwatchSize: CGFloat = 22
    static let fillSwatchGridColumns: Int = 6
    static let fillTextureGridColumns: Int = 3
    static let fillSwatchHeight: CGFloat = 24
    static let fillTextureSwatchHeight: CGFloat = 28
    static let texturePercentageMinWidth: CGFloat = 34
    static let fillSwatchSelectionRingWidth: CGFloat = 2
    static let fillSwatchSelectionRingInset: CGFloat = -2
    static let fillSwatchStrokeOpacity: Double = 0.16
    static let fillSwatchInnerBorderWidth: CGFloat = 0.5
    static let layerThumbSize: CGFloat = 28
    static let layerDragHandleWidth: CGFloat = 14
    static let layerDragOpacity: Double = 0.45
    static let layerDropIndicatorHeight: CGFloat = 2
    static let layerDropIndicatorDotSize: CGFloat = 6
    static let controlIconWidth: CGFloat = 20
    static let statusDotSize: CGFloat = 8
    static let dropZoneMinHeight: CGFloat = 48
    static let toolbarPickerWidth: CGFloat = 340

    // MARK: - Multi-Icon Comparison Grid
    static let compareCompactIconSize: CGFloat = 72
    static let compareCompactMinColumnWidth: CGFloat = 144
    static let compareComfortableIconSize: CGFloat = 108
    static let compareComfortableMinColumnWidth: CGFloat = 168
    static let compareLargeIconSize: CGFloat = 152
    static let compareLargeMinColumnWidth: CGFloat = 216
    static let compareCardPadding: CGFloat = 12
    static let compareCardFillOpacity: Double = 0.04
    static let compareCardBorderOpacity: Double = 0.12
    static let compareCardSelectedBorderWidth: CGFloat = 1.5
    static let compareMatInset: CGFloat = 10

    // MARK: - Slider Ranges & Presets
    static let defaultLayerScale: Double = ForegroundLayer.studioScale
    static let scaleRange: ClosedRange<Double> = 0.40...1.05
    static let scalePresets: [Double] = [0.65, 0.74, 0.90]
    static let offsetRange: ClosedRange<Double> = -256.0...256.0
    static let rotationRange: ClosedRange<Double> = -180.0...180.0
    static let opacityRange: ClosedRange<Double> = 0.0...1.0
    static let shadowOpacityRange: ClosedRange<Double> = 0.0...0.85

    // MARK: - Timing
    static let ictoolDebounceNanoseconds: UInt64 = 600_000_000

    // MARK: - Starter & Render Sizes
    static let livePreviewCanvasSize: Int = 512
    static let favicon16PixelSize: Int = 16
    static let dockIconCanvasSize: Int = 1024
    static let ictoolRenderSize: Int = 1024
    static let dockAppIconPoints: CGFloat = 128

    // MARK: - Wallpaper & Real System Icon Fidelity
    static let wallpaperMaxDesktopPixels: Int = 1600
    static let wallpaperFallbackWidth: Int = 640
    static let wallpaperFallbackHeight: Int = 400
    static let iosCropAntiFringePixels: CGFloat = 2
    static let iosIconDarkSaturation: Double = 1.15
    static let iosIconDarkBrightness: Double = -0.12
    static let iosIconClearOpacity: Double = 0.78
    static let iosIconSpecularLineWidth: CGFloat = 0.75
    static let stageDropBorderLineWidth: CGFloat = 2
    static let stageDropFillOpacity: Double = 0.08
    static let stageSwatchDarkOpacity: Double = 0.84
    static let stageTileBackgroundOpacity: Double = 0.45
    static let stageSelectionFillOpacity: Double = 0.12
    static let stagePresetSelectionOpacity: Double = 0.10
    static let stageHiddenLayerOpacity: Double = 0.40
    static let stageKeylineSquircleOpacity: Double = 0.75
    static let stageKeylineSafeOpacity: Double = 0.80
    static let stageKeylineCircleOpacity: Double = 0.85
    static let stageKeylineCrosshairOpacity: Double = 0.25
    static let stageMinShadowOpacity: Double = 0.30
    static let trayCustomCutoutCanvasSize: Int = 256
    static let wallpaperPickerMaxWidth: CGFloat = 180
    static let dpiPickerMaxWidth: CGFloat = 168
    static let themePickerMaxWidth: CGFloat = 120
    static let browserPickerMaxWidth: CGFloat = 136
    static let sidebarColumnFlexibleMinWidth: CGFloat = 0
    static let separatorHairlineHeight: CGFloat = 0.5
    static let axRouteHiddenFontSize: CGFloat = 1
    static let notifyPreviewGlyphSize: CGFloat = 20
    static let notifyPreviewTrayGlyphSize: CGFloat = 16
    static let notifyPreviewSlotSize: CGFloat = 30
    static let hardwareBadgeCornerOffset: CGFloat = -1
    static let compareLightBackdropColor = Color(red: 0.96, green: 0.96, blue: 0.97)

    // MARK: - Simulated Hardware Device Bezel Palette
    enum HardwareBezelPalette {
        static let titaniumStop0 = Color(red: 0.557, green: 0.565, blue: 0.588)
        static let titaniumStop1 = Color(red: 0.839, green: 0.847, blue: 0.871)
        static let titaniumStop2 = Color(red: 0.463, green: 0.471, blue: 0.494)
        static let titaniumStop3 = Color(red: 0.769, green: 0.776, blue: 0.800)
        static let titaniumStop4 = Color(red: 0.580, green: 0.588, blue: 0.612)

        static let pixelSatinStop0 = Color(red: 0.227, green: 0.235, blue: 0.251)
        static let pixelSatinStop1 = Color(red: 0.345, green: 0.357, blue: 0.384)
        static let pixelSatinStop2 = Color(red: 0.180, green: 0.188, blue: 0.204)
        static let pixelSatinStop3 = Color(red: 0.290, green: 0.302, blue: 0.329)

        static let obsidianBezel = Color(red: 0.039, green: 0.043, blue: 0.051)
        static let trueMatteBlack = Color(red: 0.020, green: 0.022, blue: 0.026)
        static let sapphireOuter = Color(red: 0.055, green: 0.082, blue: 0.165)
        static let sapphireCore = Color(red: 0.165, green: 0.278, blue: 0.545)
    }
}
