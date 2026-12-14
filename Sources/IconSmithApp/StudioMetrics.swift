import CoreGraphics
import Foundation

/// Centralized layout, sizing, typography, and slider metrics for IconSmithApp.
/// Keeping all numeric constants here enforces zero hand-rolled magic numbers across SwiftUI views.
enum StudioMetrics {
    // MARK: - Window & Pane Dimensions
    static let windowDefaultWidth: CGFloat = 1120
    static let windowDefaultHeight: CGFloat = 740
    static let windowMinWidth: CGFloat = 920
    static let windowMinHeight: CGFloat = 600

    static let sidebarMinWidth: CGFloat = 248
    static let sidebarIdealWidth: CGFloat = 272
    static let sidebarMaxWidth: CGFloat = 320

    static let inspectorMinWidth: CGFloat = 264
    static let inspectorIdealWidth: CGFloat = 288
    static let inspectorMaxWidth: CGFloat = 340

    // MARK: - Export Sheet Dimensions
    static let exportSheetMinWidth: CGFloat = 480
    static let exportSheetIdealWidth: CGFloat = 520
    static let exportSheetMinHeight: CGFloat = 440
    static let exportSheetIdealHeight: CGFloat = 500

    // MARK: - Spacing & Padding (4pt micro-grid)
    static let spaceXS: CGFloat = 4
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
    static let radiusDockTray: CGFloat = 22
    static let radiusIOSIconRatio: CGFloat = 0.2237

    // MARK: - Canvas & Stage Sizing
    static let canvasHeroSize: CGFloat = 384
    static let canvasKeylineSafeRatio: CGFloat = 0.80
    static let canvasKeylineCircleRatio: CGFloat = 0.68
    static let canvasSquircleInsetRatio: CGFloat = 100.0 / 1024.0
    static let canvasSquircleBoxRatio: CGFloat = 824.0 / 1024.0
    static let keylineDashLength: CGFloat = 5
    static let keylineDashGap: CGFloat = 4

    // MARK: - Dock & iOS Context Wall Sizing
    static let dockWallpaperHeight: CGFloat = 320
    static let dockWallpaperMaxWidth: CGFloat = 640
    static let dockIconSize: CGFloat = 68
    static let dockIconSpacing: CGFloat = 10
    static let dockDotSize: CGFloat = 4
    static let dockTrayHorizontalPadding: CGFloat = 16
    static let dockTrayVerticalPadding: CGFloat = 10

    static let iosScreenWidth: CGFloat = 320
    static let iosScreenHeight: CGFloat = 460
    static let iosIconSize: CGFloat = 60
    static let iosGridSpacing: CGFloat = 20
    static let iosBadgeSize: CGFloat = 20
    static let iosBadgeOffset: CGFloat = 6
    static let iosIconLabelSize: CGFloat = 11

    // MARK: - Optical Sizes Ladder
    static let opticalSizes: [Int] = [16, 32, 64, 128, 256, 512]
    static let opticalTileMaxDisplay: CGFloat = 256

    // MARK: - Swatches & Thumbnails
    static let presetSwatchSize: CGFloat = 26
    static let layerThumbSize: CGFloat = 30
    static let controlIconWidth: CGFloat = 22
    static let statusDotSize: CGFloat = 8
    static let dropZoneMinHeight: CGFloat = 56
    static let contextPickerWidth: CGFloat = 360

    // MARK: - Slider Ranges & Presets
    static let defaultLayerScale: Double = 0.74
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
    static let dockIconCanvasSize: Int = 512
    static let ictoolRenderSize: Int = 1024
    static let dockAppIconPoints: CGFloat = 128
}
