import CoreGraphics
import Foundation

/// Centralized layout, spacing, corner radius, and opacity tokens for Live Wall views.
/// Ensures zero hand-rolled magic numbers under `audit_apple.py --strict-tokens`.
enum LiveWallMetrics {
    // MARK: - Pane Dimensions
    static let sidebarWidth: CGFloat = 304
    static let inspectorWidth: CGFloat = 296
    static let topClearance: CGFloat = 56
    static let sectionSpacing: CGFloat = 18

    // MARK: - Spacing (4pt micro-grid)
    static let spaceXXS: CGFloat = 2
    static let spaceXS: CGFloat = 4
    static let spaceSMTight: CGFloat = 6
    static let spaceSM: CGFloat = 8
    static let spaceMD: CGFloat = 12
    static let spaceLG: CGFloat = 16
    static let spaceXL: CGFloat = 20

    // MARK: - Sidebar Controls & Rows
    static let fixtureGridColumns: Int = 2
    static let fixtureOptionMinHeight: CGFloat = 26
    static let routeRowPaddingV: CGFloat = 6
    static let routeAccentBarWidth: CGFloat = 3
    static let routeAccentBarHeight: CGFloat = 20
    static let countPillPaddingH: CGFloat = 6
    static let countPillPaddingV: CGFloat = 2
    static let selectionBorderOpacity: Double = 0.32

    // MARK: - Corner Radii
    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10
    static let radiusLG: CGFloat = 14

    // MARK: - Surface Cards & Grid
    static let gridMinCardWidth: CGFloat = 320
    static let gridSpacing: CGFloat = 14
    static let surfaceFrameHeight: CGFloat = 500
    static let surfaceFrameHeightOneCol: CGFloat = 620
    static let surfaceFrameMinHeightTab: CGFloat = 460
    static let statusDotSize: CGFloat = 8
    static let tabDotSize: CGFloat = 6
    static let pinMarkerSize: CGFloat = 22
    static let pinBorderWidth: CGFloat = 2
    static let tapRippleDotSize: CGFloat = 10
    static let tapRippleRingSize: CGFloat = 28
    static let tapRippleBorderWidth: CGFloat = 2
    static let inputPopoverWidth: CGFloat = 300
    static let inputPopoverHeight: CGFloat = 96
    static let jsonPreviewMaxHeight: CGFloat = 180
    static let flowBadgePaddingH: CGFloat = 6
    static let flowBadgePaddingV: CGFloat = 2
    static let controlMinHeight: CGFloat = 28
    static let badgePaddingH: CGFloat = 8
    static let badgePaddingV: CGFloat = 3

    // MARK: - Opacities & Timings
    static let columnSeparatorOpacity: Double = 0.08
    static let cardBorderOpacity: Double = 0.12
    static let cardFillOpacity: Double = 0.04
    static let selectionFillOpacity: Double = 0.12
    static let badgeFillOpacity: Double = 0.14
    static let pinOverlayTintOpacity: Double = 0.04
    static let tapRippleFillOpacity: Double = 0.24
    static let pinShadowOpacity: Double = 0.28
    static let pinShadowRadius: CGFloat = 3
    static let codeBlockFillOpacity: Double = 0.06
    static let mutedTextOpacity: Double = 0.72
    static let errorFillOpacity: Double = 0.10
    static let errorBorderOpacity: Double = 0.35
    static let errorBannerBackdropOpacity: Double = 0.88
    static let applyingScrimOpacity: Double = 0.22
    static let asleepScrimOpacity: Double = 0.42
    static let overlayTintOpacity: Double = 0.22
    static let errorIconSize: CGFloat = 24
    static let offlineCardMaxWidth: CGFloat = 340
    static let remediationLineLimit: Int = 3
    static let tapSettleNanoseconds: UInt64 = 350_000_000
    static let mediaFrameMaxBufferDepth: Int = 2
    static let mediaRetryDelayNanoseconds: UInt64 = 250_000_000
}
