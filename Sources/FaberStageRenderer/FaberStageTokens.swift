import CoreGraphics
import SwiftUI

/// Centralized design tokens for Faber Stage native macOS 26/27 SwiftUI rendering.
/// All spacing, radii, typography sizes, and layout metrics live here to satisfy
/// `APPLE-MAGIC-NUMBER` strict token enforcement.
public enum FaberStageTokens {
    // Spacing & padding (4pt micro-grid)
    public static let spaceXXS: CGFloat = 4
    public static let spaceXS: CGFloat = 6
    public static let spaceSM: CGFloat = 8
    public static let spaceMD: CGFloat = 12
    public static let spaceLG: CGFloat = 16
    public static let spaceXL: CGFloat = 20
    public static let spaceXXL: CGFloat = 24
    public static let spaceHero: CGFloat = 32

    // Corner radii
    public static let radiusXS: CGFloat = 6
    public static let radiusSM: CGFloat = 8
    public static let radiusMD: CGFloat = 12
    public static let radiusLG: CGFloat = 16
    public static let radiusXL: CGFloat = 20
    public static let radiusPill: CGFloat = 999

    // Column & pane widths
    public static let sidebarMinWidth: CGFloat = 196
    public static let sidebarIdealWidth: CGFloat = 216
    public static let sidebarMaxWidth: CGFloat = 260
    public static let inspectorMinWidth: CGFloat = 264
    public static let inspectorIdealWidth: CGFloat = 296
    public static let inspectorMaxWidth: CGFloat = 336
    public static let floatingInspectorWidth: CGFloat = 304
    public static let focusedMaxWidth: CGFloat = 760
    public static let defaultWindowWidth: CGFloat = 1120
    public static let defaultWindowHeight: CGFloat = 720
    public static let embeddedPreviewMinWidth: CGFloat = defaultWindowWidth
    public static let metricCardMinWidth: CGFloat = 148
    public static let metricValueMinScaleFactor: CGFloat = 0.72
    public static let controlMinHeight: CGFloat = 28

    // Icon & badge sizing
    public static let badgeDotSize: CGFloat = 8
    public static let symbolSmall: CGFloat = 12
    public static let symbolMedium: CGFloat = 15
    public static let symbolLarge: CGFloat = 20
    public static let symbolHero: CGFloat = 28

    // Typography sizes
    public static let fontMetricValue: CGFloat = 26
    public static let fontHeroTitle: CGFloat = 22
    public static let fontCardTitle: CGFloat = 14
    public static let fontBody: CGFloat = 13
    public static let fontSubheadline: CGFloat = 12
    public static let fontCaption: CGFloat = 11
    public static let fontMicro: CGFloat = 10

    // Border, material & shadow opacities
    public static let microGap: CGFloat = 1.5
    public static let listDividerLeading: CGFloat = 36
    public static let compactControlMinHeight: CGFloat = 20
    public static let switchTrackHeight: CGFloat = 18
    public static let toggleRowCornerRadius: CGFloat = 10
    public static let strokeOpacityLight: Double = 0.14
    public static let strokeOpacityDark: Double = 0.24
    public static let badgeFillOpacity: Double = 0.15
    public static let bannerFillOpacity: Double = 0.12
    public static let glassTintOpacity: Double = 0.08
    public static let glassFallbackFillLight: Double = 0.78
    public static let glassFallbackFillDark: Double = 0.68
    public static let glassHighlightLight: Double = 0.65
    public static let glassHighlightDark: Double = 0.20
    public static let ambientShadowOpacity: Double = 0.10
    public static let ambientShadowRadius: CGFloat = 14
    public static let ambientShadowOffsetY: CGFloat = 6
    public static let gradientWashOpacityLight: Double = 0.10
    public static let gradientWashOpacityDark: Double = 0.18
    public static let sidebarRowOpacity: Double = 0.14
    public static let windowCornerRadius: CGFloat = 14
    public static let strokeWidth: CGFloat = 1
    public static let hairlineWidth: CGFloat = 0.5
    public static let zero: CGFloat = 0
}
