import CoreGraphics
import FaberProtocol
import FaberRust
import Foundation
import SwiftUI

/// Centralized layout, sizing, corner-radius, opacity, and typography metrics for Faber Operate Workbench views.
/// Keeping all numeric literals inside `*Metrics.swift` enforces zero hand-rolled magic numbers
/// (`audit_apple.py --strict-tokens` / `APPLE-MAGIC-NUMBER`).
public enum WorkbenchMetrics {
    // MARK: - Window & Pane Sizing
    public static let windowDefaultWidth: CGFloat = 1312
    public static let windowDefaultHeight: CGFloat = 889
    public static let windowMinWidth: CGFloat = 1080
    public static let windowMinHeight: CGFloat = 640
    public static let sidebarWidth: CGFloat = 304
    public static let sidebarMinWidth: CGFloat = 260
    public static let sidebarMaxWidth: CGFloat = 360
    public static let inspectorWidth: CGFloat = 312
    public static let inspectorMinWidth: CGFloat = 296
    public static let inspectorMaxWidth: CGFloat = 360
    public static let compareOverflowWidth: CGFloat = 760
    public static let compareOverflowHeight: CGFloat = 680
    public static let atlasDefaultWidth: CGFloat = 1180
    public static let atlasDefaultHeight: CGFloat = 780
    public static let atlasMinWidth: CGFloat = 860
    public static let atlasMinHeight: CGFloat = 580
    public static let atlasSidebarWidth: CGFloat = 264
    public static let atlasPlatformIconSize: CGFloat = 24
    public static let atlasPlatformIconFillOpacity: Double = 0.14
    public static let atlasBadgeCornerRadius: CGFloat = 6
    public static let atlasRuleBadgeHorizontalPadding: CGFloat = 7
    public static let atlasRuleBadgeVerticalPadding: CGFloat = 3
    public static let atlasRuleBadgeSpacing: CGFloat = 6
    public static let atlasCardRowSpacing: CGFloat = 6

    // MARK: - Spacing & Padding (4pt micro-grid)
    public static let spaceXXS: CGFloat = 2
    public static let spaceXS: CGFloat = 4
    public static let spaceSMTight: CGFloat = 6
    public static let spaceSM: CGFloat = 8
    public static let spaceMD: CGFloat = 12
    public static let spaceLG: CGFloat = 16
    public static let spaceXL: CGFloat = 20
    public static let spaceXXL: CGFloat = 24
    public static let sectionSpacing: CGFloat = 18

    // MARK: - Corner Radii
    public static let radiusXS: CGFloat = 4
    public static let radiusSM: CGFloat = 6
    public static let radiusMD: CGFloat = 10
    public static let radiusLG: CGFloat = 14
    public static let radiusPill: CGFloat = 999

    // MARK: - Surface & Card Styling
    public static let cardFillOpacity: Double = 0.04
    public static let cardBorderOpacity: Double = 0.10
    public static let selectionFillOpacity: Double = 0.12
    public static let selectionBorderOpacity: Double = 0.34
    public static let badgeFillOpacity: Double = 0.14
    public static let warningFillOpacity: Double = 0.12
    public static let errorFillOpacity: Double = 0.10
    public static let errorBorderOpacity: Double = 0.35
    public static let applyingScrimOpacity: Double = 0.24
    public static let asleepScrimOpacity: Double = 0.42
    public static let glassContainerSpacing: CGFloat = 10
    public static let statusDotSize: CGFloat = 8
    public static let hairlineWidth: CGFloat = 0.5
    public static let borderWidth: CGFloat = 1
    public static let highlightStrokeWidth: CGFloat = 2

    // MARK: - Focus, Filmstrip, Compare & Review Sizing
    public static let filmstripHeight: CGFloat = 112
    public static let filmstripTileWidth: CGFloat = 152
    public static let filmstripTileHeight: CGFloat = 84
    public static let focusStageMinHeight: CGFloat = 360
    public static let compareColumnMinWidth: CGFloat = 240
    public static let compareColumnFlexibleMinWidth: CGFloat = 0
    public static let reviewFilterPickerWidth: CGFloat = 140
    public static let scrollWheelCanvasExtent: CGFloat = 65536
    public static let compareMaxInlineColumns = Int(faber_compare_columns_v1())
    public static let reviewCellMinWidth: CGFloat = 216
    public static let reviewCellPreviewHeight: CGFloat = 132
    public static let badgeHorizontalPadding: CGFloat = 8
    public static let badgeVerticalPadding: CGFloat = 3
    public static let headerHeight: CGFloat = 32
    public static let stageHUDHeight: CGFloat = 36
    public static let stageHUDReservedHeight: CGFloat = 52
    public static let hudDividerHeight: CGFloat = 18
    public static let hudQuietFillOpacity: Double = 0.14
    public static let hudAccentFillOpacity: Double = 0.24
    public static let iconButtonSize: CGFloat = 28
    public static let wakeIconSize: CGFloat = 24
    public static let projectIconThumbSize: CGFloat = 34
    public static let projectIconCornerRadius: CGFloat = 8
    public static let targetIconWidth: CGFloat = 16
    public static let iconLensHeaderHeight: CGFloat = 40
    public static let compareDevicePickerWidth: CGFloat = 152
    public static let compareSegmentPickerWidth: CGFloat = 236
    public static let scalePickerWidth: CGFloat = 96
    public static let browserComparePickerWidth: CGFloat = 176
    public static let browserColumnMinWidth: CGFloat = 212
    public static let browserViewportMinHeight: CGFloat = 216
    public static let browserScrollSliderWidth: CGFloat = 124
    public static let browserNoteEditorHeight: CGFloat = 88
    public static let browserModePickerWidth: CGFloat = 236
    public static let compactLineLimit: Int = 2
    public static let detailLineLimit: Int = 4

    // MARK: - Diff & Overlays
    public static let diffDividerWidth: CGFloat = 2
    public static let diffHandleSize: CGFloat = 28
    public static let diffSliderWidth: CGFloat = 104
    public static let hoverMeasureMinHeight: CGFloat = 52
    public static let diffDefaultSplit: Double = 0.5
    public static let diffDefaultOnionOpacity: Double = 0.5
    public static let diffHeatmapOpacity: Double = 0.48
    public static let insetGuidePaddingRatio: CGFloat = 0.04
    public static let insetDashLength: CGFloat = 5
    public static let insetDashGap: CGFloat = 4
    public static let overlayHitOpacity: Double = 0.22
    public static let overlayTypeOpacity: Double = 0.20
    // MARK: - Smart Pin & Popover Sizing
    public static let consoleEditorHeight: CGFloat = 184
    public static let consoleNoteLines = 4
    public static let pinPopoverWidth: CGFloat = 360
    public static let pinPopoverHeight: CGFloat = 376
    public static let pinEditorMinHeight: CGFloat = 240
    public static let pinEditorIdealHeight: CGFloat = 280
    public static let screenSharingSheetMinWidth: CGFloat = 440
    public static let screenSharingSheetIdealWidth: CGFloat = 480
    public static let screenSharingSheetMinHeight: CGFloat = 360
    public static let screenSharingSheetIdealHeight: CGFloat = 440
    public static let pinPopoverAnchorMinX: Double = 0.2
    public static let pinPopoverAnchorMaxX: Double = 0.8
    public static let pinPopoverAnchorMinY: Double = 0.2
    public static let pinPopoverAnchorMaxY: Double = 0.45
    public static let pinPopoverAnchorDefaultX: Double = 0.5
    public static let pinPopoverAnchorDefaultY: Double = 0.35
    public static let pinMarkerSize: CGFloat = 22
    public static let pinCropThumbHeight: CGFloat = 72
    public static let shaPrefixLength: Int = 12
    public static let shaShardLength: Int = 2
    public static let shaFullLength: Int = 64
    public static let shaPathTrailCount: Int = 3
    public static let copyFeedbackTimeoutNs: UInt64 = 2_000_000_000
    public static let digestLineCount: Int = 3
    public static let nativeOSCount: Int = 7
    public static let postureDisclosureCount = Int(faber_posture_count_v1())

    // MARK: - Typography Display Sizes
    public static let microFontSize: CGFloat = 10
    public static let badgeFontSize: CGFloat = 11
    public static let atlasCardMinWidth: CGFloat = 340

    // Linux client dimensions in the Sway preview guest.
    public static let linuxDefaultViewport = ProjectTargetPolicy(platform: .linux, posture: nil, profiled: true).defaultViewport
    public static let linuxViewports = [linuxDefaultViewport, [1440, 900], [1280, 800], [800, 600]]
    public static func supportsLinuxViewport(_ size: [Int]) -> Bool {
        WorkbenchWorkflow.validViewport(size)
    }

    // MARK: - Type Scale Multipliers
    public static let typeScaleDefault: Double = 1.0
    public static let typeScaleLarge: Double = 1.2
    public static let typeScaleLarger: Double = 1.45

    // MARK: - Settings & Profile Chrome
    public static let settingsMinWidth: CGFloat = 600
    public static let settingsMinHeight: CGFloat = 540
    public static let settingsIconSlotWidth: CGFloat = 26
    public static let settingsIconSlotSmallWidth: CGFloat = 20
    public static let settingsPermissionIconWidth: CGFloat = 22
    public static let settingsSystemIconSize: CGFloat = 28
    public static let settingsStatusDotSize: CGFloat = 7
    public static let devBadgeStrokeWidth: CGFloat = 0.75
    public static let devBadgeFillOpacity: Double = 0.16
    public static let devBadgeStrokeOpacity: Double = 0.45

    // MARK: - Universal Artifact Reviewer
    public static let universalSheetMinWidth: CGFloat = 520
    public static let universalSheetIdealWidth: CGFloat = 600
    public static let universalSheetMinHeight: CGFloat = 380
    public static let universalSheetIdealHeight: CGFloat = 440
    public static let universalLaneHeight: CGFloat = 34
    public static let universalStaffRowHeight: CGFloat = 28
    public static let universalWaveformHeight: CGFloat = 96
    public static let universalWaveformBarWidth: CGFloat = 6
    public static let universalNoteEditorHeight: CGFloat = 76
    public static let universalClipMinWidth: CGFloat = 72
    public static let tracePopoverWidth: CGFloat = 460
    public static let tracePopoverHeight: CGFloat = 420
}
