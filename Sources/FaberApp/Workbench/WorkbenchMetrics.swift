import FaberProtocol
import FaberCore
import CoreGraphics
import Foundation
import SwiftUI

/// Centralized layout, sizing, corner-radius, opacity, and typography metrics for Faber Operate Workbench views.
/// Keeping all numeric literals inside `*Metrics.swift` enforces zero hand-rolled magic numbers
/// (`audit_apple.py --strict-tokens` / `APPLE-MAGIC-NUMBER`).
enum WorkbenchMetrics {
    // MARK: - Window & Pane Sizing
    static let windowDefaultWidth: CGFloat = 1312
    static let windowDefaultHeight: CGFloat = 889
    static let windowMinWidth: CGFloat = 1080
    static let windowMinHeight: CGFloat = 640
    static let sidebarWidth: CGFloat = 304
    static let sidebarMinWidth: CGFloat = 260
    static let sidebarMaxWidth: CGFloat = 360
    static let inspectorWidth: CGFloat = 312
    static let inspectorMinWidth: CGFloat = 296
    static let inspectorMaxWidth: CGFloat = 360
    static let compareOverflowWidth: CGFloat = 760
    static let compareOverflowHeight: CGFloat = 680
    static let atlasDefaultWidth: CGFloat = 1180
    static let atlasDefaultHeight: CGFloat = 780
    static let atlasMinWidth: CGFloat = 860
    static let atlasMinHeight: CGFloat = 580
    static let atlasSidebarWidth: CGFloat = 264
    static let atlasPlatformIconSize: CGFloat = 24
    static let atlasPlatformIconFillOpacity: Double = 0.14
    static let atlasBadgeCornerRadius: CGFloat = 6
    static let atlasRuleBadgeHorizontalPadding: CGFloat = 7
    static let atlasRuleBadgeVerticalPadding: CGFloat = 3
    static let atlasRuleBadgeSpacing: CGFloat = 6
    static let atlasCardRowSpacing: CGFloat = 6

    // MARK: - Spacing & Padding (4pt micro-grid)
    static let spaceXXS: CGFloat = 2
    static let spaceXS: CGFloat = 4
    static let spaceSMTight: CGFloat = 6
    static let spaceSM: CGFloat = 8
    static let spaceMD: CGFloat = 12
    static let spaceLG: CGFloat = 16
    static let spaceXL: CGFloat = 20
    static let spaceXXL: CGFloat = 24
    static let sectionSpacing: CGFloat = 18

    // MARK: - Corner Radii
    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10
    static let radiusLG: CGFloat = 14
    static let radiusPill: CGFloat = 999

    // MARK: - Surface & Card Styling
    static let cardFillOpacity: Double = 0.04
    static let cardBorderOpacity: Double = 0.10
    static let selectionFillOpacity: Double = 0.12
    static let selectionBorderOpacity: Double = 0.34
    static let badgeFillOpacity: Double = 0.14
    static let warningFillOpacity: Double = 0.12
    static let errorFillOpacity: Double = 0.10
    static let errorBorderOpacity: Double = 0.35
    static let applyingScrimOpacity: Double = 0.24
    static let asleepScrimOpacity: Double = 0.42
    static let glassContainerSpacing: CGFloat = 10
    static let statusDotSize: CGFloat = 8
    static let hairlineWidth: CGFloat = 0.5
    static let borderWidth: CGFloat = 1
    static let highlightStrokeWidth: CGFloat = 2

    // MARK: - Focus, Filmstrip, Compare & Review Sizing
    static let filmstripHeight: CGFloat = 112
    static let filmstripTileWidth: CGFloat = 152
    static let filmstripTileHeight: CGFloat = 84
    static let focusStageMinHeight: CGFloat = 360
    static let compareColumnMinWidth: CGFloat = 240
    static let compareMaxInlineColumns = WorkbenchPolicy.inlineColumns
    static let reviewCellMinWidth: CGFloat = 216
    static let reviewCellPreviewHeight: CGFloat = 132
    static let badgeHorizontalPadding: CGFloat = 8
    static let badgeVerticalPadding: CGFloat = 3
    static let headerHeight: CGFloat = 32
    static let stageHUDHeight: CGFloat = 36
    static let stageHUDReservedHeight: CGFloat = 52
    static let iconButtonSize: CGFloat = 28
    static let wakeIconSize: CGFloat = 24
    static let projectIconThumbSize: CGFloat = 34
    static let projectIconCornerRadius: CGFloat = 8
    static let targetIconWidth: CGFloat = 16
    static let iconLensHeaderHeight: CGFloat = 40
    static let compareDevicePickerWidth: CGFloat = 152
    static let browserComparePickerWidth: CGFloat = 176
    static let browserColumnMinWidth: CGFloat = 212
    static let browserViewportMinHeight: CGFloat = 216
    static let browserScrollSliderWidth: CGFloat = 124
    static let browserNoteEditorHeight: CGFloat = 88
    static let browserModePickerWidth: CGFloat = 236
    static let compactLineLimit: Int = 2
    static let detailLineLimit: Int = 4

    // MARK: - Diff & Overlays
    static let diffDividerWidth: CGFloat = 2
    static let diffHandleSize: CGFloat = 28
    static let diffSliderWidth: CGFloat = 104
    static let hoverMeasureMinHeight: CGFloat = 52
    static let diffDefaultSplit: Double = 0.5
    static let diffDefaultOnionOpacity: Double = 0.5
    static let diffHeatmapOpacity: Double = 0.48
    static let insetGuidePaddingRatio: CGFloat = 0.04
    static let insetDashLength: CGFloat = 5
    static let insetDashGap: CGFloat = 4
    static let overlayHitOpacity: Double = 0.22
    static let overlayTypeOpacity: Double = 0.20
    // MARK: - Smart Pin & Popover Sizing
    static let consoleEditorHeight: CGFloat = 184
    static let consoleNoteLines = 4
    static let pinPopoverWidth: CGFloat = 360
    static let pinPopoverHeight: CGFloat = 376
    static let pinPopoverAnchorMinX: Double = 0.2
    static let pinPopoverAnchorMaxX: Double = 0.8
    static let pinPopoverAnchorMinY: Double = 0.2
    static let pinPopoverAnchorMaxY: Double = 0.45
    static let pinPopoverAnchorDefaultX: Double = 0.5
    static let pinPopoverAnchorDefaultY: Double = 0.35
    static let pinMarkerSize: CGFloat = 22
    static let pinCropThumbHeight: CGFloat = 72
    static let shaPrefixLength: Int = 12
    static let shaShardLength: Int = 2
    static let shaFullLength: Int = 64
    static let shaPathTrailCount: Int = 3
    static let copyFeedbackTimeoutNs: UInt64 = 2_000_000_000
    static let digestLineCount: Int = 3
    static let nativeOSCount: Int = 7
    static let postureDisclosureCount = WorkbenchPolicy.fullPostureCount

    // MARK: - Typography Display Sizes
    static let microFontSize: CGFloat = 10
    static let badgeFontSize: CGFloat = 11
    static let atlasCardMinWidth: CGFloat = 340

    // Linux client dimensions in the Sway preview guest.
    static let linuxDefaultViewport = ProjectTargetPolicy(platform: .linux, posture: nil, profiled: true).defaultViewport
    static let linuxViewports = [linuxDefaultViewport, [1440, 900], [1280, 800], [800, 600]]
    static func supportsLinuxViewport(_ size: [Int]) -> Bool {
        WorkbenchWorkflow.validViewport(size)
    }

    // MARK: - Type Scale Multipliers
    static let typeScaleDefault: Double = 1.0
    static let typeScaleLarge: Double = 1.2
    static let typeScaleLarger: Double = 1.45

    // MARK: - Universal Artifact Reviewer
    static let universalSheetMinWidth: CGFloat = 520
    static let universalSheetIdealWidth: CGFloat = 600
    static let universalSheetMinHeight: CGFloat = 380
    static let universalSheetIdealHeight: CGFloat = 440
    static let universalLaneHeight: CGFloat = 34
    static let universalStaffRowHeight: CGFloat = 28
    static let universalWaveformHeight: CGFloat = 96
    static let universalWaveformBarWidth: CGFloat = 6
    static let universalNoteEditorHeight: CGFloat = 76
    static let universalClipMinWidth: CGFloat = 72
}
