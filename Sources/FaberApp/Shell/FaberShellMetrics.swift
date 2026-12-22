import CoreGraphics
import Foundation

/// Host-shell layout constants used by `FaberSplitWorkspaceShell`, `FaberSidebarWindowCoordinator`,
/// and `FaberStageGeometryCalculator` (strictly independent of any plugin module).
enum FaberShellMetrics {
    static let windowDefaultWidth: CGFloat = 1312
    static let windowDefaultHeight: CGFloat = 889
    static let windowMinWidth: CGFloat = 1080
    static let windowMinHeight: CGFloat = 640

    static let sidebarWidth: CGFloat = 304
    static let sidebarMinWidth: CGFloat = 260
    static let sidebarMaxWidth: CGFloat = 360
    static let inspectorWidth: CGFloat = 272
    static let inspectorMinWidth: CGFloat = 240
    static let inspectorMaxWidth: CGFloat = 340
    static let sidebarCollapsedMinWindowWidth: CGFloat = 640
    static let sidebarMinCenterWidth: CGFloat = 480
    static let sidebarDividerWidth: CGFloat = 1
    static let sidebarGutterHitWidth: CGFloat = 10
    static let sidebarRevealFadeSpan: CGFloat = 72
    static let sidebarGutterHoverOpacity: Double = 0.55
    static let sidebarAnimationDuration: Double = 1.0
    static let sidebarResetTapCount: Int = 2
    static let trafficLightClearance: CGFloat = 52
}
