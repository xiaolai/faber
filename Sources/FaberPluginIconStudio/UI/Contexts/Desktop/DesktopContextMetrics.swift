import FaberIconCore
import CoreGraphics
import Foundation
import SwiftUI

/// Layout, sizing, typography, material, and surface tokens for desktop OS context previews
/// (`macOS`, `Windows 11`, and `Linux GNOME`).
/// Keeping all numeric constants here enforces zero magic numbers across SwiftUI views.
enum DesktopContextMetrics {
    // MARK: - Shared Desktop Viewport
    static let desktopViewportMaxWidth: CGFloat = 780
    static let desktopViewportHeight: CGFloat = 464
    static let viewportCornerRadius: CGFloat = 16
    static let viewportBorderWidth: CGFloat = 1
    static let viewportBorderOpacity: Double = 0.45
    static let viewportShadowRadius: CGFloat = 18
    static let viewportShadowOffsetY: CGFloat = 8
    static let viewportShadowOpacity: Double = 0.22
    static let hairlineWidth: CGFloat = 0.5
    static let specularRimWidth: CGFloat = 0.75
    static let systemIconRenderPixels: Int = 256

    // MARK: - macOS Menu Bar & Liquid Glass Dock
    static let macMenuBarHeight: CGFloat = 26
    static let macMenuBarFontSize: CGFloat = 12
    static let macMenuBarSymbolSize: CGFloat = 12
    static let macMenuBarItemSpacing: CGFloat = 14
    static let macMenuBarStatusSpacing: CGFloat = 10
    static let macMenuBarHorizontalPadding: CGFloat = 14
    static let macMenuBarDarkTintOpacity: Double = 0.24
    static let macMenuBarLightTintOpacity: Double = 0.42
    static let macMenuBarInkLightOpacity: Double = 0.88
    static let macMenuBarItemSecondaryOpacity: Double = 0.92
    static let macMenuBarHairlineDarkOpacity: Double = 0.14
    static let macMenuBarHairlineLightOpacity: Double = 0.10

    static let macDockCornerRadius: CGFloat = 22
    static let macDockBottomPadding: CGFloat = 10
    static let macDockDotSpacing: CGFloat = 2
    static let macDockSeparatorWidth: CGFloat = 1
    static let macDockSeparatorHeight: CGFloat = 38
    static let macDockSeparatorHorizontalPadding: CGFloat = 4
    static let macDockSeparatorDarkOpacity: Double = 0.28
    static let macDockSeparatorLightOpacity: Double = 0.18
    static let macDockSpecularTopOpacity: Double = 0.48
    static let macDockSpecularBottomOpacity: Double = 0.10
    static let macDockShadowRadius: CGFloat = 14
    static let macDockShadowOffsetY: CGFloat = 6
    static let macDockShadowDarkOpacity: Double = 0.36
    static let macDockShadowLightOpacity: Double = 0.18
    static let macDockRunningDotDarkOpacity: Double = 0.88
    static let macDockRunningDotLightOpacity: Double = 0.75
    static let macDockHoverScale: CGFloat = 1.10
    static let macDockHoverDuration: Double = 0.16

    // MARK: - Windows 11 48px Fluent 2 Mica Taskbar & DPI Strip
    static let winTaskbarHeight: CGFloat = 48
    static let winTaskbarHorizontalPadding: CGFloat = 14
    static let winTaskbarIconSize: CGFloat = 24
    static let winTaskbarIconCornerRadius: CGFloat = 4
    static let winTaskbarButtonSize: CGFloat = 40
    static let winTaskbarButtonRadius: CGFloat = 6
    static let winTaskbarItemSpacing: CGFloat = 4
    static let winActivePillWidth: CGFloat = 16
    static let winActivePillHeight: CGFloat = 3
    static let winActivePillRadius: CGFloat = 1.5
    static let winActivePillBottomInset: CGFloat = 2
    static let winTrayIconSize: CGFloat = 16
    static let winTrayStatusSymbolSize: CGFloat = 11
    static let winTrayClockFontSize: CGFloat = 10
    static let winTraySpacing: CGFloat = 8
    static let winTrayClockSpacing: CGFloat = 1
    static let winTaskbarInkLightOpacity: Double = 0.86
    static let winTaskbarSecondaryInkOpacity: Double = 0.85
    static let winActiveTileDarkOpacity: Double = 0.11
    static let winActiveTileLightOpacity: Double = 0.65
    static let winActiveTileRimDarkOpacity: Double = 0.14
    static let winActiveTileRimLightOpacity: Double = 0.50
    static let winMicaDarkOpacity: Double = 0.82
    static let winMicaLightOpacity: Double = 0.80
    static let winTaskbarBorderDarkOpacity: Double = 0.12
    static let winTaskbarBorderLightOpacity: Double = 0.08

    static let winMicaDarkSurface = Color(red: 0.110, green: 0.118, blue: 0.141)
    static let winMicaLightSurface = Color(red: 0.953, green: 0.965, blue: 0.980)
    static let winAccentDark = Color(red: 0.380, green: 0.800, blue: 1.000)
    static let winAccentLight = Color(red: 0.000, green: 0.420, blue: 0.820)

    static let winDPIStripCornerRadius: CGFloat = 12
    static let winDPIStripHorizontalPadding: CGFloat = 16
    static let winDPIStripVerticalPadding: CGFloat = 10
    static let winDPIStripBackgroundOpacity: Double = 0.48
    static let winDPIStripBorderOpacity: Double = 0.12
    static let winDPIBadgeSlotSize: CGFloat = 44
    static let winDPIBadgeRadius: CGFloat = 8
    static let winDPIBadgeCornerScaleRatio: CGFloat = 4.0 / 24.0
    static let winTrayLoupeSize: CGFloat = 32
    static let winTrayLoupeBoxSize: CGFloat = 44
    static let winTrayLoupeRadius: CGFloat = 8
    static let winDPIActiveAccentOpacity: Double = 0.14
    static let winDPIActiveBorderOpacity: Double = 0.55

    // MARK: - Linux GNOME 47+ Top Bar & Adwaita Dark Pill Dash
    static let gnomeTopBarHeight: CGFloat = 28
    static let gnomeTopBarFontSize: CGFloat = 12
    static let gnomeTopBarSymbolSize: CGFloat = 12
    static let gnomeTopBarTraySize: CGFloat = 16
    static let gnomeTopBarHorizontalPadding: CGFloat = 12
    static let gnomeTopBarStatusSpacing: CGFloat = 10
    static let gnomeTopBarBackgroundOpacity: Double = 0.92
    static let gnomeTopBarColor = Color(red: 0.071, green: 0.071, blue: 0.078)
    static let gnomeActivitiesDotWidth: CGFloat = 18
    static let gnomeActivitiesDotHeight: CGFloat = 6
    static let gnomeActivitiesSecondaryDotSize: CGFloat = 6
    static let gnomeActivitiesDotSpacing: CGFloat = 4
    static let gnomeActivitiesPillHorizontalPadding: CGFloat = 8
    static let gnomeActivitiesPillVerticalPadding: CGFloat = 4
    static let gnomeActivitiesActiveOpacity: Double = 0.94
    static let gnomeActivitiesDimOpacity: Double = 0.45

    static let gnomeDashIconSize: CGFloat = 48
    static let gnomeDashAppIconScale: CGFloat = 104.0 / 128.0
    static let gnomeDashIconRadius: CGFloat = 12
    static let gnomeDashPlatedShadowOpacity: Double = 0.22
    static let gnomeDashPlatedShadowRadius: CGFloat = 2.5
    static let gnomeDashPlatedShadowOffsetY: CGFloat = 1.0
    static let gnomeDashItemSpacing: CGFloat = 12
    static let gnomeDashHorizontalPadding: CGFloat = 16
    static let gnomeDashVerticalPadding: CGFloat = 10
    static let gnomeDashCornerRadius: CGFloat = 22
    static let gnomeDashBottomPadding: CGFloat = 12
    static let gnomeDashDotSize: CGFloat = 5
    static let gnomeDashDotSpacing: CGFloat = 4
    static let gnomeDashBackgroundOpacity: Double = 0.86
    static let gnomeDashColor = Color(red: 0.118, green: 0.118, blue: 0.133)
    static let gnomeDashRimOpacity: Double = 0.14
    static let gnomeDashShadowRadius: CGFloat = 14
    static let gnomeDashShadowOffsetY: CGFloat = 6
    static let gnomeDashShadowOpacity: Double = 0.34
    static let gnomeDashDividerWidth: CGFloat = 1
    static let gnomeDashDividerHeight: CGFloat = 34
    static let gnomeDashDividerOpacity: Double = 0.18
    static let gnomeDashActiveDotColor = Color(red: 0.240, green: 0.660, blue: 0.980)
    static let gnomeShowAppsDotSize: CGFloat = 5
    static let gnomeShowAppsDotSpacing: CGFloat = 4
    static let gnomeShowAppsDotOpacity: Double = 0.88
    static let gnomeShowAppsGridRange: Range<Int> = 0..<3

    // MARK: - Desktop Notification Badge Pills
    static let macDockBadgeFontSize: CGFloat = 11
    static let macDockBadgeHorizontalPadding: CGFloat = 5
    static let gnomeBadgeFontSize: CGFloat = 10
    static let gnomeBadgeHorizontalPadding: CGFloat = 4.5
    static let winBadgeSingleFontSize: CGFloat = 8.5
    static let winBadgeMultiFontSize: CGFloat = 7.5
    static let winBadgeHorizontalPadding: CGFloat = 3
    static let gnomeBadgeMinSize: CGFloat = 16
    static let gnomeBadgeOffsetX: CGFloat = 4
    static let gnomeBadgeOffsetY: CGFloat = -4
    static let macDockBadgeMinSize: CGFloat = 18
    static let macDockBadgeOffsetX: CGFloat = -1
    static let macDockBadgeOffsetY: CGFloat = 1
    static let winBadgeMinSize: CGFloat = 14
    static let winBadgeOffsetX: CGFloat = 5
    static let winBadgeOffsetY: CGFloat = 4
    static let macDockBadgeBackgroundColor = Color(red: 1.0, green: 0.23, blue: 0.19)
    static let gnomeBadgeBackgroundColor = Color(red: 0.21, green: 0.52, blue: 0.89)

    // MARK: - Simulated GNOME 47 Adwaita Vector Icon Palette
    enum AdwaitaPalette {
        static let filesTop = Color(red: 0.208, green: 0.518, blue: 0.894)
        static let filesMid = Color(red: 0.110, green: 0.443, blue: 0.847)
        static let filesBevel = Color(red: 0.071, green: 0.282, blue: 0.573)
        static let filesDrawerInset = Color(red: 0.086, green: 0.357, blue: 0.718)
        static let filesHandleSilver = Color(red: 0.894, green: 0.922, blue: 0.961)

        static let firefoxGlobeTop = Color(red: 0.369, green: 0.314, blue: 0.855)
        static let firefoxGlobeBottom = Color(red: 0.149, green: 0.173, blue: 0.569)
        static let firefoxFlameBright = Color(red: 1.000, green: 0.808, blue: 0.220)
        static let firefoxFlameOrange = Color(red: 0.988, green: 0.427, blue: 0.125)
        static let firefoxFlameMagenta = Color(red: 0.875, green: 0.157, blue: 0.408)

        static let terminalFaceTop = Color(red: 0.239, green: 0.220, blue: 0.275)
        static let terminalFaceBottom = Color(red: 0.141, green: 0.122, blue: 0.192)
        static let terminalBevel = Color(red: 0.078, green: 0.067, blue: 0.114)
        static let terminalHeader = Color(red: 0.318, green: 0.302, blue: 0.357)
        static let terminalGlyph = Color(red: 0.945, green: 0.953, blue: 0.969)

        static let softwareBagTop = Color(red: 0.965, green: 0.961, blue: 0.957)
        static let softwareBagBottom = Color(red: 0.871, green: 0.867, blue: 0.855)
        static let softwareBagBevel = Color(red: 0.722, green: 0.714, blue: 0.702)
        static let softwareHandle = Color(red: 0.467, green: 0.463, blue: 0.482)
        static let softwareTileBlue = Color(red: 0.208, green: 0.518, blue: 0.894)
        static let softwareTileGreen = Color(red: 0.180, green: 0.761, blue: 0.494)
        static let softwareTileAmber = Color(red: 0.965, green: 0.714, blue: 0.180)

        static let settingsTop = Color(red: 0.753, green: 0.749, blue: 0.737)
        static let settingsMid = Color(red: 0.541, green: 0.537, blue: 0.529)
        static let settingsBevel = Color(red: 0.337, green: 0.333, blue: 0.333)
        static let settingsRingDark = Color(red: 0.216, green: 0.216, blue: 0.231)
        static let settingsCenterAzure = Color(red: 0.208, green: 0.518, blue: 0.894)
    }

    // MARK: - Simulated Windows 11 Fluent 2 Vector Icon Palette
    enum FluentPalette {
        static let startTopLeft = Color(red: 0.345, green: 0.808, blue: 0.996)
        static let startMid = Color(red: 0.090, green: 0.569, blue: 0.957)
        static let startBottomRight = Color(red: 0.000, green: 0.412, blue: 0.831)

        static let folderBackTop = Color(red: 0.878, green: 0.620, blue: 0.145)
        static let folderBackBottom = Color(red: 0.741, green: 0.486, blue: 0.082)
        static let folderPaper = Color(red: 0.969, green: 0.976, blue: 0.988)
        static let folderFrontTop = Color(red: 1.000, green: 0.855, blue: 0.353)
        static let folderFrontBottom = Color(red: 0.945, green: 0.706, blue: 0.169)
        static let folderDockBlue = Color(red: 0.075, green: 0.451, blue: 0.812)

        static let edgeDeepBlue = Color(red: 0.043, green: 0.314, blue: 0.686)
        static let edgeCobalt = Color(red: 0.067, green: 0.525, blue: 0.882)
        static let edgeTeal = Color(red: 0.078, green: 0.745, blue: 0.784)
        static let edgeEmerald = Color(red: 0.290, green: 0.855, blue: 0.576)

        static let terminalBodyTop = Color(red: 0.173, green: 0.184, blue: 0.212)
        static let terminalBodyBottom = Color(red: 0.098, green: 0.106, blue: 0.125)
        static let terminalHeader = Color(red: 0.275, green: 0.294, blue: 0.333)
        static let terminalPromptAccent = Color(red: 0.965, green: 0.976, blue: 0.992)
        static let terminalUnderscoreAccent = Color(red: 0.529, green: 0.784, blue: 0.988)

        static let gearMetalTop = Color(red: 0.761, green: 0.796, blue: 0.847)
        static let gearMetalMid = Color(red: 0.522, green: 0.569, blue: 0.635)
        static let gearMetalBottom = Color(red: 0.349, green: 0.392, blue: 0.455)
        static let gearHubBlue = Color(red: 0.118, green: 0.471, blue: 0.835)
        static let gearInnerRecess = Color(red: 0.165, green: 0.192, blue: 0.235)
    }
}
