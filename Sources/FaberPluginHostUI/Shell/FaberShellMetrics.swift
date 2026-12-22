import CoreGraphics
import Foundation

/// Host-shell layout constants used by `FaberSplitWorkspaceShell`, `FaberSidebarWindowCoordinator`,
/// and `FaberStageGeometryCalculator` (strictly independent of any plugin module).
public enum FaberShellMetrics {
    public static let windowDefaultWidth: CGFloat = 1312
    public static let windowDefaultHeight: CGFloat = 889
    public static let windowMinWidth: CGFloat = 1080
    public static let windowMinHeight: CGFloat = 640

    public static let sidebarWidth: CGFloat = 304
    public static let sidebarMinWidth: CGFloat = 260
    public static let sidebarMaxWidth: CGFloat = 360
    public static let inspectorWidth: CGFloat = 272
    public static let inspectorMinWidth: CGFloat = 240
    public static let inspectorMaxWidth: CGFloat = 340
    public static let sidebarCollapsedMinWindowWidth: CGFloat = 640
    public static let sidebarMinCenterWidth: CGFloat = 480
    public static let sidebarDividerWidth: CGFloat = 1
    public static let sidebarGutterHitWidth: CGFloat = 10
    public static let sidebarRevealFadeSpan: CGFloat = 72
    public static let sidebarGutterHoverOpacity: Double = 0.55
    public static let sidebarAnimationDuration: Double = 1.0
    public static let sidebarResetTapCount: Int = 2
    public static let trafficLightClearance: CGFloat = 52
}
