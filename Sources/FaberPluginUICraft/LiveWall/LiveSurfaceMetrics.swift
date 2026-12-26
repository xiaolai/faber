import CoreGraphics
import Foundation

/// Minimal layout, sizing, and opacity tokens shared by `MediaSocketFrameView` and `AppDaemonBridge`.
enum LiveSurfaceMetrics {
    static let spaceXXS: CGFloat = 2
    static let spaceXS: CGFloat = 4
    static let spaceSM: CGFloat = 8
    static let spaceMD: CGFloat = 12
    static let radiusMD: CGFloat = 10
    static let pinMarkerSize: CGFloat = 22
    static let pinBorderWidth: CGFloat = 2
    static let badgePaddingH: CGFloat = 8
    static let badgePaddingV: CGFloat = 3
    static let pinOverlayTintOpacity: Double = 0.04
    static let applyingScrimOpacity: Double = 0.22
    static let asleepScrimOpacity: Double = 0.42
    static let offlineCardMaxWidth: CGFloat = 340
    static let remediationLineLimit: Int = 3
    static let mediaFrameMaxBufferDepth: Int = 2
}
