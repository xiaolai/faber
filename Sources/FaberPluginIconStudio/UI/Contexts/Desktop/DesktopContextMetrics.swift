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
}
