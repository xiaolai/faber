import FaberProtocol
import Foundation

/// Platform-independent window or screen rectangle in macOS screen coordinates
/// (`minX` is the left edge, `maxX = x + width` is the right edge).
public struct FaberWindowRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
}

/// Which sidebar edge is expanding or collapsing outward from the center stage.
public enum FaberSidebarEdge: String, CaseIterable, Sendable {
    case leading
    case trailing
}

/// Persisted `UserDefaults` / `@AppStorage` contract for Faber's left sidebar and right inspector visibility.
/// Fresh launches default to both collapsed (`false` / `false`) so Faber opens as a pure 16:9 stage window.
public enum FaberSidebarPreferences {
    public static let leftSidebarVisibleKey = "faber.ui.leftSidebarVisible"
    public static let rightInspectorVisibleKey = "faber.ui.rightInspectorVisible"
    public static let defaultLeftSidebarVisible = false
    public static let defaultRightInspectorVisible = false

    public static func loadLeftSidebarVisible(from defaults: UserDefaults = FaberEnvironment.defaultUserDefaults) -> Bool {
        guard defaults.object(forKey: leftSidebarVisibleKey) != nil else {
            return defaultLeftSidebarVisible
        }
        return defaults.bool(forKey: leftSidebarVisibleKey)
    }

    public static func loadRightInspectorVisible(from defaults: UserDefaults = FaberEnvironment.defaultUserDefaults) -> Bool {
        guard defaults.object(forKey: rightInspectorVisibleKey) != nil else {
            return defaultRightInspectorVisible
        }
        return defaults.bool(forKey: rightInspectorVisibleKey)
    }

    public static func save(
        leftSidebarVisible: Bool,
        rightInspectorVisible: Bool,
        to defaults: UserDefaults = FaberEnvironment.defaultUserDefaults
    ) {
        defaults.set(leftSidebarVisible, forKey: leftSidebarVisibleKey)
        defaults.set(rightInspectorVisible, forKey: rightInspectorVisibleKey)
    }
}

/// Recorded horizontal window-frame delta applied when expanding a sidebar outward,
/// reversed when collapsing so the window restores its pre-expand geometry cleanly.
public struct FaberSidebarFrameDelta: Equatable, Sendable {
    public static let zero = FaberSidebarFrameDelta(originXDelta: 0, widthDelta: 0)

    public let originXDelta: Double
    public let widthDelta: Double

    public var isZero: Bool {
        abs(originXDelta) < 0.0001 && abs(widthDelta) < 0.0001
    }
}

/// Configurable duration presets for the frame-locked macOS sidebar expand/collapse animation.
public enum FaberSidebarAnimationDuration: Sendable {
    public static let defaultSeconds: Double = 1.0
    public static let minSeconds: Double = 0.0
    public static let maxSeconds: Double = 2.0

    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return defaultSeconds }
        return min(max(value, minSeconds), maxSeconds)
    }
}

/// Single frame-locked animation sample binding an exact `NSWindow` rectangle and revealed sidebar slot width.
public struct FaberSidebarAnimationSample: Equatable, Sendable {
    public let windowFrame: FaberWindowRect
    public let paneWidth: Double
    public let progress: Double
}

/// Planned frame transition for expanding a leading or trailing sidebar outward.
public struct FaberSidebarExpandPlan: Equatable, Sendable {
    public let edge: FaberSidebarEdge
    public let targetFrame: FaberWindowRect
    public let appliedDelta: FaberSidebarFrameDelta
    public let didExpandOutward: Bool
    public let targetSlotWidth: Double
}

/// Planned frame transition for collapsing a leading or trailing sidebar back inward.
public struct FaberSidebarCollapsePlan: Equatable, Sendable {
    public let edge: FaberSidebarEdge
    public let targetFrame: FaberWindowRect
    public let didCollapseInward: Bool
}

/// Pure geometry calculator for macOS outward-expanding left & right sidebar transitions.
///
/// Mirrors Mochie's exact zero-jitter `CADisplayLink` quantization for both edges:
/// - **Right (`.trailing`)**: grows `NSWindow` rightward (`origin.x` anchored), preserving center stage width and screen position.
/// - **Left (`.leading`)**: grows `NSWindow` leftward (`maxX` anchored; `origin.x` moves left by exact `paneStep` while `width` grows by exact `paneStep`), preserving center stage width and screen position with 0pt drift.
/// - Clamps safely to `screen.visibleFrame` near either screen edge and reverses accumulated deltas on collapse.
/// - Skips window frame mutation in fullscreen, zoomed, maximized, or non-resizable windows and falls back gracefully to an in-place slide.
public enum FaberSidebarWindowCalculator {
    public static let defaultMaximizedTolerance: Double = 2

    /// Smooth ease-in-out cubic curve mapping normalized time `t ∈ [0, 1]` to `[0, 1]`.
    public static func easeInOutCubic(_ t: Double) -> Double {
        guard t.isFinite else { return 0 }
        let clamped = min(max(t, 0), 1)
        if clamped < 0.5 {
            return 4 * clamped * clamped * clamped
        }
        let factor = -2 * clamped + 2
        return 1 - (factor * factor * factor) / 2
    }

    /// Returns true when the window should skip outward frame resizing and animate in-place.
    public static func shouldUseInPlaceSplit(
        frame: FaberWindowRect,
        visibleScreen: FaberWindowRect?,
        isFullScreen: Bool,
        isZoomed: Bool,
        isResizable: Bool = true,
        tolerance: Double = defaultMaximizedTolerance
    ) -> Bool {
        if isFullScreen || isZoomed || !isResizable {
            return true
        }
        guard let visibleScreen, visibleScreen.width.isFinite, visibleScreen.width > 0 else {
            return false
        }
        return frame.width >= visibleScreen.width - max(0, tolerance)
    }

    /// Plans an outward `NSWindow` expansion for either `.leading` (leftward) or `.trailing` (rightward).
    public static func planExpand(
        edge: FaberSidebarEdge,
        from frame: FaberWindowRect,
        sidebarWidth: Double,
        dividerWidth: Double = 1,
        visibleScreen: FaberWindowRect?,
        isFullScreen: Bool = false,
        isZoomed: Bool = false,
        isResizable: Bool = true
    ) -> FaberSidebarExpandPlan {
        let safeDivider = dividerWidth.isFinite ? max(0, dividerWidth) : 1
        let safeSidebar = sidebarWidth.isFinite ? max(0, sidebarWidth) : 0
        let desiredSlot = (safeSidebar + safeDivider).rounded()

        guard desiredSlot > 0 else {
            return FaberSidebarExpandPlan(
                edge: edge,
                targetFrame: frame,
                appliedDelta: .zero,
                didExpandOutward: false,
                targetSlotWidth: 0
            )
        }

        if shouldUseInPlaceSplit(
            frame: frame,
            visibleScreen: visibleScreen,
            isFullScreen: isFullScreen,
            isZoomed: isZoomed,
            isResizable: isResizable
        ) {
            return FaberSidebarExpandPlan(
                edge: edge,
                targetFrame: frame,
                appliedDelta: .zero,
                didExpandOutward: false,
                targetSlotWidth: desiredSlot
            )
        }

        let desiredTotalWidth = (frame.width + desiredSlot).rounded()
        let targetWidth: Double
        let targetX: Double

        if let screen = visibleScreen, screen.width.isFinite, screen.width > 0 {
            let maxAllowedWidth = max(frame.width, screen.width)
            targetWidth = min(desiredTotalWidth, maxAllowedWidth).rounded()
            let maxOriginX = max(screen.minX, screen.maxX - targetWidth)

            switch edge {
            case .trailing:
                // Anchor origin.x unless expanding rightward would cross screen.maxX.
                targetX = min(maxOriginX, max(screen.minX, frame.x)).rounded()
            case .leading:
                // Anchor maxX (shift origin.x left by actual growth) unless it would cross screen.minX.
                let actualGrowth = targetWidth - frame.width
                let idealLeftX = (frame.x - actualGrowth).rounded()
                targetX = min(maxOriginX, max(screen.minX, idealLeftX)).rounded()
            }
        } else {
            targetWidth = desiredTotalWidth
            switch edge {
            case .trailing:
                targetX = frame.x.rounded()
            case .leading:
                targetX = (frame.x - desiredSlot).rounded()
            }
        }

        let targetFrame = FaberWindowRect(
            x: targetX,
            y: frame.y,
            width: targetWidth,
            height: frame.height
        )
        let delta = FaberSidebarFrameDelta(
            originXDelta: targetFrame.x - frame.x,
            widthDelta: targetFrame.width - frame.width
        )
        let didExpand = delta.widthDelta > 0.5

        return FaberSidebarExpandPlan(
            edge: edge,
            targetFrame: targetFrame,
            appliedDelta: didExpand ? delta : .zero,
            didExpandOutward: didExpand,
            targetSlotWidth: desiredSlot
        )
    }

    /// Plans an inward `NSWindow` collapse for either `.leading` (shrinking from left) or `.trailing` (shrinking from right).
    public static func planCollapse(
        edge: FaberSidebarEdge,
        from frame: FaberWindowRect,
        slotWidthToRemove: Double,
        appliedDelta: FaberSidebarFrameDelta,
        minWindowWidth: Double,
        visibleScreen: FaberWindowRect?,
        isFullScreen: Bool = false,
        isZoomed: Bool = false,
        isResizable: Bool = true
    ) -> FaberSidebarCollapsePlan {
        guard !isFullScreen,
              !isZoomed,
              isResizable,
              slotWidthToRemove.isFinite,
              slotWidthToRemove > 0.5 else {
            return FaberSidebarCollapsePlan(edge: edge, targetFrame: frame, didCollapseInward: false)
        }

        let floorWidth = minWindowWidth.isFinite ? max(0, minWindowWidth) : 0
        let desiredShrink = slotWidthToRemove.rounded()
        let desiredWidth = max(floorWidth, (frame.width - desiredShrink).rounded())
        let actualShrink = max(0, frame.width - desiredWidth)
        guard actualShrink > 0.5 else {
            return FaberSidebarCollapsePlan(edge: edge, targetFrame: frame, didCollapseInward: false)
        }

        let rawX: Double
        if !appliedDelta.isZero && appliedDelta.widthDelta > 0.5 {
            // Reverse the recorded expand delta proportionally so screen-edge clamps restore cleanly.
            let ratio = min(1.0, actualShrink / appliedDelta.widthDelta)
            rawX = (frame.x - (appliedDelta.originXDelta * ratio)).rounded()
        } else {
            // No prior expand delta (e.g. sidebar started open on launch):
            // trailing keeps origin.x anchored; leading shifts origin.x right by actualShrink so maxX stays anchored.
            switch edge {
            case .trailing:
                rawX = frame.x.rounded()
            case .leading:
                rawX = (frame.x + actualShrink).rounded()
            }
        }

        let targetX: Double
        if let screen = visibleScreen, screen.width.isFinite, screen.width > 0 {
            let maxOriginX = max(screen.minX, screen.maxX - desiredWidth)
            targetX = min(maxOriginX, max(screen.minX, rawX)).rounded()
        } else {
            targetX = rawX
        }

        let targetFrame = FaberWindowRect(
            x: targetX,
            y: frame.y,
            width: desiredWidth,
            height: frame.height
        )
        return FaberSidebarCollapsePlan(edge: edge, targetFrame: targetFrame, didCollapseInward: true)
    }

    /// Computes a single frame-locked `(windowFrame, paneWidth)` sample at normalized time `rawProgress ∈ [0, 1]`.
    ///
    /// Guarantees integer-quantized lockstep motion:
    /// - When `widthSpan == paneSpan`, both advance by the exact same rounded `paneStep` so
    ///   `windowFrame.width - paneWidth == constant` on every tick.
    /// - For `.leading` when `xSpan == -paneSpan` (unclamped leftward growth/collapse), `origin.x` advances
    ///   by exact `-paneStep` so `windowFrame.x + paneWidth == constant` and `windowFrame.maxX == constant`
    ///   on every tick — strictly 0pt center-stage shift or jitter.
    public static func interpolatedFrame(
        edge: FaberSidebarEdge,
        startFrame: FaberWindowRect,
        endFrame: FaberWindowRect,
        startPaneWidth: Double,
        endPaneWidth: Double,
        rawProgress: Double
    ) -> FaberSidebarAnimationSample {
        let p = easeInOutCubic(rawProgress)
        let paneSpan = endPaneWidth - startPaneWidth
        let widthSpan = endFrame.width - startFrame.width
        let xSpan = endFrame.x - startFrame.x

        let paneStep = (paneSpan * p).rounded()
        let nextPaneWidth = max(0, startPaneWidth + paneStep)

        let widthTracksPaneExactly = abs(widthSpan - paneSpan) < 0.0001
        let xIsPinned = abs(xSpan) < 0.0001
        let xMirrorsPaneExactly = (edge == .leading) && abs(xSpan + paneSpan) < 0.0001

        let nextWidth = widthTracksPaneExactly
            ? (startFrame.width + paneStep)
            : (startFrame.width + widthSpan * p).rounded()

        let nextX: Double
        if xIsPinned {
            nextX = startFrame.x
        } else if xMirrorsPaneExactly {
            nextX = startFrame.x - paneStep
        } else {
            nextX = (startFrame.x + xSpan * p).rounded()
        }

        let nextY = abs(endFrame.y - startFrame.y) < 0.0001
            ? startFrame.y
            : (startFrame.y + (endFrame.y - startFrame.y) * p).rounded()
        let nextHeight = abs(endFrame.height - startFrame.height) < 0.0001
            ? startFrame.height
            : (startFrame.height + (endFrame.height - startFrame.height) * p).rounded()

        return FaberSidebarAnimationSample(
            windowFrame: FaberWindowRect(x: nextX, y: nextY, width: nextWidth, height: nextHeight),
            paneWidth: nextPaneWidth,
            progress: p
        )
    }
}
