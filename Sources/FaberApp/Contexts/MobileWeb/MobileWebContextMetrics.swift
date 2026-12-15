import CoreGraphics
import SwiftUI

/// Centralized layout, geometry, typography, and surface tokens for Mobile & Web Context views.
/// Keeps all numeric constants out of SwiftUI view bodies for `--strict-tokens` compliance.
enum MobileWebMetrics {
    // MARK: - Shared Layout
    static let stageMaxWidth: CGFloat = 740
    static let controlBarSpacing: CGFloat = 12
    static let sectionGap: CGFloat = 18
    static let cardPadding: CGFloat = 16
    static let compactPadding: CGFloat = 10
    static let microPadding: CGFloat = 6
    static let tinyPadding: CGFloat = 3
    static let hairlineStroke: CGFloat = 0.5
    static let subtleStroke: CGFloat = 1.0
    static let accentStroke: CGFloat = 1.5

    // MARK: - iOS Context Dimensions
    static let iosDeviceWidth: CGFloat = 316
    static let iosDeviceHeight: CGFloat = 446
    static let iosDeviceCornerRadius: CGFloat = 36
    static let iosDynamicIslandWidth: CGFloat = 76
    static let iosDynamicIslandHeight: CGFloat = 20
    static let iosStatusBarFontSize: CGFloat = 11
    static let iosStatusIconSize: CGFloat = 10
    static let iosHomeGridSpacingX: CGFloat = 16
    static let iosHomeGridSpacingY: CGFloat = 14
    static let iosAppIconSize: CGFloat = 60
    static let iosAppLabelFontSize: CGFloat = 10
    static let iosAppLabelMaxWidth: CGFloat = 64
    static let iosBadgeDiameter: CGFloat = 20
    static let iosBadgeFontSize: CGFloat = 11
    static let iosBadgeOffsetX: CGFloat = 6
    static let iosBadgeOffsetY: CGFloat = -6
    static let iosDockHeight: CGFloat = 72
    static let iosDockCornerRadius: CGFloat = 24
    static let iosDockIconSize: CGFloat = 48
    static let iosHomeIndicatorWidth: CGFloat = 108
    static let iosHomeIndicatorHeight: CGFloat = 4

    // MARK: - iOS Small Context Strip (Settings 29pt & Notification 20pt)
    static let iosCompanionWidth: CGFloat = 296
    static let iosSettingsIconSize: CGFloat = 29
    static let iosSettingsIconRadiusRatio: CGFloat = 0.2237
    static let iosNotificationIconSize: CGFloat = 20
    static let iosNotificationIconRadiusRatio: CGFloat = 0.2237
    static let iosCalendarDayFontSize: CGFloat = 9
    static let iosCalendarDateFontSize: CGFloat = 24
    static let iosNeighborGlyphSize: CGFloat = 26
    static let iosPhotosPetalWidth: CGFloat = 12
    static let iosPhotosPetalHeight: CGFloat = 20
    static let iosPhotosPetalOffset: CGFloat = 9
    static let iosNotesHeaderHeight: CGFloat = 16
    static let iosNotesLineSpacing: CGFloat = 8

    // MARK: - Android / HarmonyOS Context Dimensions
    static let androidDeviceWidth: CGFloat = 316
    static let androidDeviceHeight: CGFloat = 446
    static let androidDeviceCornerRadius: CGFloat = 28
    static let androidSearchPillHeight: CGFloat = 34
    static let androidIconSize: CGFloat = 56
    static let androidGridSpacingX: CGFloat = 16
    static let androidGridSpacingY: CGFloat = 16
    static let androidInspectorWidth: CGFloat = 286
    static let androidInspectorIconSize: CGFloat = 108
    static let androidSafeZoneRatio: CGFloat = 66.0 / 108.0
    static let androidRoundedSquareRatio: CGFloat = 0.22
    static let androidTeardropTightCornerRatio: CGFloat = 0.10
    static let androidTeardropLargeCornerRatio: CGFloat = 0.50
    static let androidMaterialYouGlyphRatio: CGFloat = 0.54
    static let harmonyForegroundOffsetY: CGFloat = -2
    static let harmonyForegroundShadowRadius: CGFloat = 4
    static let harmonyForegroundShadowY: CGFloat = 3
    static let safeZoneDashLength: CGFloat = 4
    static let safeZoneDashGap: CGFloat = 3
    static let modePillHorizontalPadding: CGFloat = 10
    static let modePillVerticalPadding: CGFloat = 5
    static let androidNeighborGlyphSize: CGFloat = 22

    // MARK: - Web Context Dimensions
    static let browserMaxWidth: CGFloat = 720
    static let browserCornerRadius: CGFloat = 14
    static let browserTabHeight: CGFloat = 32
    static let browserTabCornerRadius: CGFloat = 8
    static let browserTabMaxWidth: CGFloat = 210
    static let browserInactiveTabWidth: CGFloat = 148
    static let browserFaviconSize: CGFloat = 16
    static let browserFaviconRadius: CGFloat = 3
    static let browserLoupeSize: CGFloat = 64
    static let browserLoupeCornerRadius: CGFloat = 10
    static let browserUrlBarHeight: CGFloat = 30
    static let browserBookmarkPillRadius: CGFloat = 6
    static let browserWindowDotSize: CGFloat = 10
    static let webClipCardHeight: CGFloat = 148
    static let webClipWallpaperSize: CGFloat = 112
    static let webClipIconSize: CGFloat = 60
    static let pwaManifestIconSize: CGFloat = 52
    static let pwaManifestIconRadius: CGFloat = 12
    static let browserTabFontSize: CGFloat = 11
    static let browserUrlFontSize: CGFloat = 12

    // MARK: - Simulated OS Surface Colors (strictly inside mock device/browser frames)
    static let iosLightWallpaperTop = Color(red: 0.78, green: 0.88, blue: 0.99)
    static let iosLightWallpaperMid = Color(red: 0.90, green: 0.85, blue: 0.98)
    static let iosLightWallpaperBottom = Color(red: 0.98, green: 0.90, blue: 0.86)

    static let iosDarkWallpaperTop = Color(red: 0.08, green: 0.11, blue: 0.22)
    static let iosDarkWallpaperMid = Color(red: 0.15, green: 0.12, blue: 0.28)
    static let iosDarkWallpaperBottom = Color(red: 0.06, green: 0.14, blue: 0.20)

    static let iosDarkIconPlate = Color(red: 0.15, green: 0.16, blue: 0.19)
    static let iosTintedAccent = Color(red: 0.45, green: 0.72, blue: 0.98)
    static let iosTintedPlate = Color(red: 0.13, green: 0.18, blue: 0.24)
    static let iosClearPlateOpacity: Double = 0.28
    static let iosClearRimOpacity: Double = 0.55

    static let androidLightWallpaperTop = Color(red: 0.89, green: 0.93, blue: 0.86)
    static let androidLightWallpaperBottom = Color(red: 0.82, green: 0.89, blue: 0.94)
    static let androidDarkWallpaperTop = Color(red: 0.10, green: 0.14, blue: 0.13)
    static let androidDarkWallpaperBottom = Color(red: 0.13, green: 0.11, blue: 0.19)

    static let materialYouLightContainer = Color(red: 0.82, green: 0.91, blue: 0.84)
    static let materialYouDarkContainer = Color(red: 0.19, green: 0.30, blue: 0.24)
    static let materialYouLightGlyph = Color(red: 0.08, green: 0.28, blue: 0.18)
    static let materialYouDarkGlyph = Color(red: 0.76, green: 0.94, blue: 0.82)

    static let browserLightChrome = Color(red: 0.92, green: 0.93, blue: 0.95)
    static let browserLightActiveTab = Color(red: 0.99, green: 0.99, blue: 1.00)
    static let browserLightUrlField = Color(red: 0.94, green: 0.95, blue: 0.97)
    static let browserLightText = Color(red: 0.14, green: 0.15, blue: 0.18)
    static let browserLightSecondary = Color(red: 0.42, green: 0.45, blue: 0.50)

    static let browserDarkChrome = Color(red: 0.13, green: 0.14, blue: 0.16)
    static let browserDarkActiveTab = Color(red: 0.21, green: 0.22, blue: 0.25)
    static let browserDarkUrlField = Color(red: 0.16, green: 0.17, blue: 0.20)
    static let browserDarkText = Color(red: 0.93, green: 0.94, blue: 0.96)
    static let browserDarkSecondary = Color(red: 0.62, green: 0.65, blue: 0.70)

    static let subtleSurfaceOpacity: Double = 0.35
    static let dimSurfaceOpacity: Double = 0.18
    static let shadowOpacity: Double = 0.18
    static let dockGlassOpacity: Double = 0.24
    static let notificationBannerOpacity: Double = 0.82
}
