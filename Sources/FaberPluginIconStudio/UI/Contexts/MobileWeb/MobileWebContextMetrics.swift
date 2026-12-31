import FaberIconCore
import CoreGraphics
import SwiftUI

/// Centralized layout, geometry, typography, and surface tokens for Mobile & Web Context views.
/// Keeps all numeric constants out of SwiftUI view bodies for `--strict-tokens` compliance.
enum MobileWebMetrics {
    // MARK: - Shared Layout
    static let stageMaxWidth: CGFloat = 760
    static let controlBarSpacing: CGFloat = 12
    static let sectionGap: CGFloat = 18
    static let cardPadding: CGFloat = 16
    static let compactPadding: CGFloat = 10
    static let microPadding: CGFloat = 6
    static let tinyPadding: CGFloat = 3
    static let zeroSpacing: CGFloat = 0
    static let hairlineStroke: CGFloat = 0.5
    static let rimStroke: CGFloat = 0.75
    static let subtleStroke: CGFloat = 1.0
    static let accentStroke: CGFloat = 1.5
    static let statusScrimHeight: CGFloat = 58

    // MARK: - iOS Context Dimensions (Mounted inside HardwareDeviceFrame .iPhoneDuoFolded 298×656pt)
    static let iosStatusBarTopPadding: CGFloat = 15
    static let iosStatusBarHorizontalPadding: CGFloat = 22
    static let iosStatusBarFontSize: CGFloat = 11.5
    static let iosStatusIconSize: CGFloat = 10
    static let iosTopBreathingRoom: CGFloat = 34
    static let iosHomeGridSpacingX: CGFloat = 12
    static let iosHomeGridSpacingY: CGFloat = 18
    static let iosHomeGridHorizontalPadding: CGFloat = 11
    static let iosAppIconSize: CGFloat = 60
    static let iosAppLabelFontSize: CGFloat = 11
    static let iosAppLabelMaxWidth: CGFloat = 66
    static let iosLabelShadowRadius: CGFloat = 2
    static let iosLabelShadowOffsetY: CGFloat = 1
    static let iosBadgeDiameter: CGFloat = 20
    static let iosBadgeFontSize: CGFloat = 11
    static let iosBadgeOffsetX: CGFloat = 6
    static let iosBadgeOffsetY: CGFloat = -6
    static let iosSearchPillWidth: CGFloat = 84
    static let iosSearchPillHeight: CGFloat = 26
    static let iosSearchPillFontSize: CGFloat = 11
    static let iosSearchPillBottomPadding: CGFloat = 14
    static let iosDockHeight: CGFloat = 76
    static let iosDockCornerRadius: CGFloat = 28
    static let iosDockIconSize: CGFloat = 54
    static let iosDockIconSpacing: CGFloat = 12
    static let iosDockHorizontalInset: CGFloat = 10
    static let iosDockBottomPadding: CGFloat = 12
    static let iosHomeIndicatorWidth: CGFloat = 108
    static let iosHomeIndicatorHeight: CGFloat = 4
    static let iosHomeIndicatorBottomPadding: CGFloat = 8

    // MARK: - iOS Appearance Adaptation Tokens
    static let iosDarkSaturation: Double = 1.15
    static let iosDarkBrightness: Double = -0.12
    static let iosDarkVignetteOpacity: Double = 0.24
    static let iosClearIconOpacity: Double = 0.78
    static let iosTintedIconOpacity: Double = 0.88
    static let iosTintedWallpaperOverlayOpacity: Double = 0.16

    // MARK: - iOS Small Context Strip (Settings 29pt & Notification 20pt)
    static let iosCompanionWidth: CGFloat = 264
    static let iosSettingsIconSize: CGFloat = 29
    static let iosSettingsIconRadiusRatio: CGFloat = 0.2237
    static let iosSettingsDividerLeading: CGFloat = 53
    static let iosNotificationIconSize: CGFloat = 20
    static let iosNotificationIconRadiusRatio: CGFloat = 0.2237
    static let iosNotificationIconCornerRadius: CGFloat = 5
    static let iosNotificationWallpaperBlur: CGFloat = 14
    static let iosNotificationBellGlyphSize: CGFloat = 15
    static let iosCalendarDayFontSize: CGFloat = 9

    // MARK: - Android / HarmonyOS Context Dimensions (Mounted inside HardwareDeviceFrame .pixel12 294×660pt)
    static let androidStatusBarTopPadding: CGFloat = 12
    static let androidStatusBarHorizontalPadding: CGFloat = 20
    static let androidAtAGlanceTopPadding: CGFloat = 28
    static let androidAtAGlanceHorizontalPadding: CGFloat = 20
    static let androidAtAGlanceDateFontSize: CGFloat = 17
    static let androidAtAGlanceWeatherFontSize: CGFloat = 13
    static let harmonyClockFontSize: CGFloat = 36
    static let harmonyDateFontSize: CGFloat = 12
    static let androidIconSize: CGFloat = 56
    static let androidGridSpacingX: CGFloat = 14
    static let androidGridSpacingY: CGFloat = 18
    static let androidGridHorizontalPadding: CGFloat = 14
    static let androidSearchPillHeight: CGFloat = 40
    static let androidSearchPillHorizontalInset: CGFloat = 16
    static let androidSearchPillBottomPadding: CGFloat = 16
    static let androidSearchBadgeSize: CGFloat = 20
    static let androidSearchBadgeFontSize: CGFloat = 12
    static let androidInspectorWidth: CGFloat = 268
    static let androidInspectorIconSize: CGFloat = 120
    static let androidSafeZoneRatio: CGFloat = 66.0 / 108.0
    static let androidRoundedSquareRatio: CGFloat = 0.22
    static let androidTeardropTightCornerRatio: CGFloat = 0.10
    static let androidTeardropLargeCornerRatio: CGFloat = 0.50
    static let androidMaterialYouGlyphRatio: CGFloat = 0.56
    static let androidParallaxMaxOffset: CGFloat = 18
    static let androidParallaxBackgroundFactor: CGFloat = 0.30
    static let androidParallaxBackgroundScale: CGFloat = 1.14
    static let androidParallaxSpringResponse: Double = 0.34
    static let androidParallaxSpringDamping: Double = 0.72
    static let harmonyForegroundOffsetY: CGFloat = -2
    static let harmonyForegroundShadowRadius: CGFloat = 6
    static let harmonyForegroundShadowY: CGFloat = 4
    static let harmonySpecularMaxOpacity: Double = 0.30
    static let safeZoneDashLength: CGFloat = 4
    static let safeZoneDashGap: CGFloat = 3
    static let modePillHorizontalPadding: CGFloat = 8
    static let modePillVerticalPadding: CGFloat = 5
    static let androidMaskPillColumns: Int = 3

    // MARK: - Web Context Dimensions
    static let browserMaxWidth: CGFloat = 740
    static let browserCornerRadius: CGFloat = 14
    static let browserTabHeight: CGFloat = 32
    static let browserSafariToolbarHeight: CGFloat = 38
    static let browserSafariTabBarHeight: CGFloat = 28
    static let browserTabCornerRadius: CGFloat = 10
    static let browserChromeFilletRadius: CGFloat = 8
    static let browserTabMaxWidth: CGFloat = 216
    static let browserInactiveTabWidth: CGFloat = 150
    static let browserFaviconSize: CGFloat = 16
    static let browserFaviconRadius: CGFloat = 3
    static let browserLoupeSize: CGFloat = 64
    static let browserLoupeCornerRadius: CGFloat = 10
    static let browserLoupeCardWidth: CGFloat = 132
    static let browserUrlBarHeight: CGFloat = 28
    static let browserSafariUrlWidth: CGFloat = 264
    static let browserBookmarkPillRadius: CGFloat = 6
    static let browserWindowDotSize: CGFloat = 10
    static let browserWindowDotSpacing: CGFloat = 7
    static let browserTabDividerHeight: CGFloat = 14
    static let browserTabFontSize: CGFloat = 11
    static let browserUrlFontSize: CGFloat = 12
    static let webClipCardHeight: CGFloat = 160
    static let webClipWallpaperSize: CGFloat = 116
    static let webClipIconSize: CGFloat = 60
    static let pwaManifestIconSize: CGFloat = 60
    static let pwaManifestIconRadius: CGFloat = 14
    static let webMaskableSafeZoneRatio: CGFloat = 0.56
    static let webMaskablePreviewSize: CGFloat = 64

    // MARK: - Simulated OS Surface Colors (strictly inside mock device/browser frames)
    static let iosLightText = Color(red: 0.10, green: 0.11, blue: 0.14)
    static let iosDarkIconPlate = Color(red: 0.110, green: 0.110, blue: 0.118)
    static let iosTintedAccent = Color(red: 0.451, green: 0.722, blue: 0.980)
    static let iosTintedPlate = Color(red: 0.094, green: 0.133, blue: 0.176)
    static let iosSettingsBellRed = Color(red: 0.96, green: 0.26, blue: 0.23)
    static let iosClearPlateOpacity: Double = 0.26
    static let iosClearRimOpacity: Double = 0.55
    static let iosClearRimTailOpacity: Double = 0.12
    static let iosSearchPillLightOpacity: Double = 0.36
    static let iosSearchPillDarkOpacity: Double = 0.24
    static let iosLabelDarkShadowOpacity: Double = 0.42
    static let iosLabelLightShadowOpacity: Double = 0.14
    static let iosStatusScrimOpacity: Double = 0.28

    static let androidLightText = Color(red: 0.11, green: 0.14, blue: 0.12)
    static let androidSearchPillLightOpacity: Double = 0.84
    static let androidSearchPillDarkOpacity: Double = 0.22
    static let androidClockHandDark = Color(red: 0.12, green: 0.18, blue: 0.30)
    static let androidClockPlateTop = Color(red: 0.24, green: 0.50, blue: 0.94)
    static let androidClockPlateBottom = Color(red: 0.14, green: 0.34, blue: 0.78)
    static let androidClockAccent = Color(red: 0.96, green: 0.44, blue: 0.26)

    static let materialYouLightContainer = Color(red: 0.824, green: 0.894, blue: 0.835)
    static let materialYouDarkContainer = Color(red: 0.176, green: 0.282, blue: 0.224)
    static let materialYouLightGlyph = Color(red: 0.102, green: 0.278, blue: 0.192)
    static let materialYouDarkGlyph = Color(red: 0.769, green: 0.925, blue: 0.820)

    static let browserTrafficRed = Color(red: 1.00, green: 0.373, blue: 0.341)
    static let browserTrafficYellow = Color(red: 0.996, green: 0.737, blue: 0.180)
    static let browserTrafficGreen = Color(red: 0.157, green: 0.784, blue: 0.251)

    static let browserLightChrome = Color(red: 0.910, green: 0.922, blue: 0.945)
    static let browserLightActiveTab = Color(red: 0.992, green: 0.994, blue: 1.000)
    static let browserLightUrlField = Color(red: 0.937, green: 0.945, blue: 0.961)
    static let browserLightSafariTab = Color(red: 0.863, green: 0.875, blue: 0.902)
    static let browserLightText = Color(red: 0.133, green: 0.145, blue: 0.173)
    static let browserLightSecondary = Color(red: 0.420, green: 0.447, blue: 0.498)

    static let browserDarkChrome = Color(red: 0.125, green: 0.133, blue: 0.153)
    static let browserDarkActiveTab = Color(red: 0.204, green: 0.216, blue: 0.243)
    static let browserDarkUrlField = Color(red: 0.153, green: 0.165, blue: 0.192)
    static let browserDarkSafariTab = Color(red: 0.165, green: 0.173, blue: 0.196)
    static let browserDarkText = Color(red: 0.929, green: 0.937, blue: 0.961)
    static let browserDarkSecondary = Color(red: 0.620, green: 0.647, blue: 0.698)

    static let subtleSurfaceOpacity: Double = 0.35
    static let dimSurfaceOpacity: Double = 0.18
    static let shadowOpacity: Double = 0.20
    static let dockGlassOpacity: Double = 0.26
    static let notificationBannerOpacity: Double = 0.84
    static let iconDropShadowRadius: CGFloat = 4
    static let iconDropShadowOffsetY: CGFloat = 2

    // MARK: - Mobile & PWA Notification Badge Pills
    static let iosBadgeHorizontalPadding: CGFloat = 5
    static let harmonyBadgeFontSize: CGFloat = 10
    static let harmonyBadgeHorizontalPadding: CGFloat = 4.5
    static let pwaBadgeFontSize: CGFloat = 10
    static let pwaBadgeHorizontalPadding: CGFloat = 4.5
    static let androidNotifyStatusIconSize: CGFloat = 12
    static let harmonyBadgeMinSize: CGFloat = 16
    static let harmonyBadgeOffsetX: CGFloat = 4
    static let harmonyBadgeOffsetY: CGFloat = -4
    static let androidBadgeDotSize: CGFloat = 11
    static let androidBadgeDotOffsetX: CGFloat = 1
    static let androidBadgeDotOffsetY: CGFloat = -1
    static let androidPreviewGlyphSize: CGFloat = 16
    static let androidPreviewSlotSize: CGFloat = 26
    static let pwaBadgeMinSize: CGFloat = 16
    static let pwaBadgeOffsetY: CGFloat = -4
    static let pwaGridBadgeOffsetY: CGFloat = -5
    static let harmonyBadgeBackgroundColor = Color(red: 0.96, green: 0.24, blue: 0.24)

    // MARK: - Simulated Android Material You / Pixel Vector Icon Palette
    enum AndroidIconPalette {
        static let defaultMonochromeBackground = Color(red: 0.824, green: 0.894, blue: 0.835)
        static let defaultMonochromeForeground = Color(red: 0.125, green: 0.302, blue: 0.212)

        static let phoneBgTop = Color(red: 0.220, green: 0.784, blue: 0.431)
        static let phoneBgBottom = Color(red: 0.086, green: 0.620, blue: 0.322)

        static let messagesBgTop = Color(red: 0.259, green: 0.522, blue: 0.957)
        static let messagesBgBottom = Color(red: 0.118, green: 0.388, blue: 0.863)
        static let messagesSecondaryBubble = Color(red: 0.776, green: 0.875, blue: 1.000)

        static let chromeRed = Color(red: 0.918, green: 0.263, blue: 0.208)
        static let chromeYellow = Color(red: 0.984, green: 0.737, blue: 0.020)
        static let chromeGreen = Color(red: 0.204, green: 0.659, blue: 0.325)
        static let chromeBlue = Color(red: 0.259, green: 0.522, blue: 0.957)

        static let cameraBgTop = Color(red: 0.251, green: 0.267, blue: 0.298)
        static let cameraBgBottom = Color(red: 0.133, green: 0.145, blue: 0.169)
        static let cameraBezelSilver = Color(red: 0.788, green: 0.812, blue: 0.847)
        static let cameraGlassOuter = Color(red: 0.082, green: 0.122, blue: 0.227)
        static let cameraGlassInner = Color(red: 0.196, green: 0.420, blue: 0.788)
        static let cameraFlashWarm = Color(red: 0.992, green: 0.816, blue: 0.412)

        static let settingsBgTop = Color(red: 0.380, green: 0.471, blue: 0.588)
        static let settingsBgBottom = Color(red: 0.259, green: 0.337, blue: 0.443)

        static let galleryPlate = Color(red: 0.980, green: 0.984, blue: 0.988)
        static let galleryCoral = Color(red: 0.918, green: 0.263, blue: 0.208)
        static let galleryMarigold = Color(red: 0.984, green: 0.737, blue: 0.020)
        static let galleryEmerald = Color(red: 0.204, green: 0.659, blue: 0.325)
        static let galleryAzure = Color(red: 0.259, green: 0.522, blue: 0.957)
    }
}
