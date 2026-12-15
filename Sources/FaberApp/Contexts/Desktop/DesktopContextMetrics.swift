import CoreGraphics
import Foundation

/// Layout, sizing, typography, and wallpaper tokens for desktop OS context previews
/// (`macOS`, `Windows 11`, and `Linux GNOME`).
/// Keeping all numeric constants here preserves zero magic numbers across SwiftUI views.
enum DesktopContextMetrics {
    // MARK: - Shared Desktop Viewport
    static let viewportCornerRadius: CGFloat = 18
    static let viewportBorderWidth: CGFloat = 1
    static let controlsPickerWidth: CGFloat = 148
    static let systemIconRenderPixels: Int = 256

    // MARK: - macOS Menu Bar & Dock
    static let macMenuBarHeight: CGFloat = 28
    static let macMenuBarFontSize: CGFloat = 12
    static let macMenuBarSymbolSize: CGFloat = 12
    static let macMenuBarItemSpacing: CGFloat = 14
    static let macMenuBarStatusSpacing: CGFloat = 10
    static let macMenuBarHorizontalPadding: CGFloat = 14
    static let macDockBottomPadding: CGFloat = 10
    static let macDockDotSpacing: CGFloat = 2
    static let macDockSeparatorWidth: CGFloat = 1
    static let macDockSeparatorHeight: CGFloat = 36
    static let macDockSeparatorHorizontalPadding: CGFloat = 4
    static let macDockShadowRadius: CGFloat = 8
    static let macDockShadowOffsetY: CGFloat = 4

    // MARK: - Windows 11 Taskbar & System Tray
    static let winTaskbarHeight: CGFloat = 46
    static let winTaskbarHorizontalPadding: CGFloat = 14
    static let winTaskbarIconSize: CGFloat = 24
    static let winTaskbarIconCornerRadius: CGFloat = 4
    static let winTaskbarButtonSize: CGFloat = 38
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
    static let winStartPaneSize: CGFloat = 9.5
    static let winStartPaneGap: CGFloat = 1.5
    static let winStartPaneRadius: CGFloat = 1.5
    static let winVectorBadgeRadius: CGFloat = 5
    static let winVectorSymbolSize: CGFloat = 14
    static let winFolderTabWidth: CGFloat = 10
    static let winFolderTabHeight: CGFloat = 4
    static let winFolderBodyHeight: CGFloat = 16
    static let winFolderCornerRadius: CGFloat = 3
    static let winTerminalFontSize: CGFloat = 11

    // MARK: - Linux GNOME Top Panel & Dash
    static let gnomeTopBarHeight: CGFloat = 28
    static let gnomeTopBarFontSize: CGFloat = 12
    static let gnomeTopBarSymbolSize: CGFloat = 12
    static let gnomeTopBarHorizontalPadding: CGFloat = 12
    static let gnomeTopBarStatusSpacing: CGFloat = 10
    static let gnomeActivitiesDotWidth: CGFloat = 18
    static let gnomeActivitiesDotHeight: CGFloat = 6
    static let gnomeActivitiesSecondaryDotSize: CGFloat = 6
    static let gnomeActivitiesDotSpacing: CGFloat = 4
    static let gnomeActivitiesPillHorizontalPadding: CGFloat = 8
    static let gnomeActivitiesPillVerticalPadding: CGFloat = 4
    static let gnomeDashIconSize: CGFloat = 48
    static let gnomeDashIconRadius: CGFloat = 12
    static let gnomeDashVectorSymbolSize: CGFloat = 22
    static let gnomeDashTerminalFontSize: CGFloat = 18
    static let gnomeDashItemSpacing: CGFloat = 12
    static let gnomeDashHorizontalPadding: CGFloat = 16
    static let gnomeDashVerticalPadding: CGFloat = 10
    static let gnomeDashCornerRadius: CGFloat = 20
    static let gnomeDashBottomPadding: CGFloat = 12
    static let gnomeDashDotSize: CGFloat = 5
    static let gnomeDashDotSpacing: CGFloat = 4

    // MARK: - Rich Multi-Stop Wallpaper Geometry
    static let wallpaperOrbLarge: CGFloat = 420
    static let wallpaperOrbMedium: CGFloat = 320
    static let wallpaperOrbSmall: CGFloat = 240
    static let wallpaperBlurLarge: CGFloat = 48
    static let wallpaperBlurMedium: CGFloat = 32
    static let wallpaperOffsetNear: CGFloat = 120
    static let wallpaperOffsetMid: CGFloat = 180
    static let wallpaperOffsetFar: CGFloat = 220
    static let wallpaperOffsetVertical: CGFloat = 80
    static let bloomPetalWidth: CGFloat = 280
    static let bloomPetalHeight: CGFloat = 150
    static let bloomPetalAngleA: Double = -28
    static let bloomPetalAngleB: Double = 22
    static let bloomPetalAngleC: Double = -8
    static let adwaitaRibbonWidth: CGFloat = 640
    static let adwaitaRibbonHeight: CGFloat = 180
    static let adwaitaRibbonAngleA: Double = -18
    static let adwaitaRibbonAngleB: Double = 14
}
