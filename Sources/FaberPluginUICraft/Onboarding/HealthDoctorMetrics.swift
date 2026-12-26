import CoreGraphics
import Foundation

/// Centralized layout, spacing, corner-radius, opacity, and sizing metrics for Faber Onboarding
/// and the unified 5-tab Health & Doctor panel.
/// Keeping all numeric literals here guarantees zero `APPLE-MAGIC-NUMBER` findings under
/// `audit_apple.py --strict-tokens`.
public enum HealthDoctorMetrics {
    // MARK: - Sheet & Card Sizing
    public static let sheetMinWidth: CGFloat = 860
    public static let sheetIdealWidth: CGFloat = 940
    public static let sheetMinHeight: CGFloat = 580
    public static let sheetIdealHeight: CGFloat = 650
    public static let sidebarWidth: CGFloat = 196

    public static let getStartedMaxWidth: CGFloat = 540
    public static let getStartedEmblemSize: CGFloat = 52
    public static let getStartedEmblemCornerRadius: CGFloat = 14
    public static let getStartedEmblemFontSize: CGFloat = 24

    public static let metricTileMinWidth: CGFloat = 152
    public static let statusDotSize: CGFloat = 8
    public static let platformIconSize: CGFloat = 28
    public static let smallIconWidth: CGFloat = 18
    public static let rowMinHeight: CGFloat = 44
    public static let progressBarWidth: CGFloat = 120
    public static let formFieldLabelWidth: CGFloat = 112
    public static let modePickerWidth: CGFloat = 212
    public static let machinePickerWidth: CGFloat = 160
    public static let subkindPickerWidth: CGFloat = 200
    public static let provisionLabelWidth: CGFloat = 148
    public static let provisionNumberFieldWidth: CGFloat = 72
    public static let platformChipColumns: Int = 4
    public static let diffPaneMinHeight: CGFloat = 170
    public static let diffPaneMaxHeight: CGFloat = 240
    public static let daemonGridColumns: Int = 3
    public static let sectionMinSpacer: CGFloat = 8
    public static let toolbarBadgeSpacing: CGFloat = 4
    public static let hostSafetyPillHeight: CGFloat = 20

    // MARK: - Spacing & Padding (4pt micro-grid)
    public static let spaceXXS: CGFloat = 2
    public static let spaceXS: CGFloat = 4
    public static let spaceSMTight: CGFloat = 6
    public static let spaceSM: CGFloat = 8
    public static let spaceMD: CGFloat = 12
    public static let spaceLG: CGFloat = 16
    public static let spaceXL: CGFloat = 20
    public static let spaceXXL: CGFloat = 28

    // MARK: - Corner Radii
    public static let radiusXS: CGFloat = 4
    public static let radiusSM: CGFloat = 6
    public static let radiusMD: CGFloat = 10
    public static let radiusLG: CGFloat = 14
    public static let radiusXL: CGFloat = 18

    // MARK: - Strokes & Opacities
    public static let hairlineWidth: CGFloat = 0.5
    public static let borderWidth: CGFloat = 1
    public static let cardFillOpacity: Double = 0.04
    public static let cardStrongFillOpacity: Double = 0.08
    public static let cardBorderOpacity: Double = 0.12
    public static let pillFillOpacity: Double = 0.14
    public static let pillBorderOpacity: Double = 0.35
    public static let warningBannerOpacity: Double = 0.12
    public static let errorBannerOpacity: Double = 0.10
    public static let glassSpacing: CGFloat = 10

    // MARK: - Line Limits & Timeouts
    public static let singleLine: Int = 1
    public static let compactLineLimit: Int = 2
    public static let detailLineLimit: Int = 4
    public static let bytesPerGiB: Double = 1_073_741_824
    public static let bytesPerMiB: Double = 1_048_576
    public static let maxDiffLinesShown: Int = 200
    public static let copyFeedbackDurationNs: UInt64 = 2_000_000_000
    public static let bonjourTimeoutSeconds: TimeInterval = 2.5
    public static let cliTimeoutSeconds: TimeInterval = 20
}
