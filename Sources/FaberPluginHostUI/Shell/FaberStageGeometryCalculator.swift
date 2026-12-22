import CoreGraphics
import Foundation

/// Pure, AppKit-free stage geometry calculator for Faber's 16:9 pro-tool center stage
/// and pixel-accurate Retina `1:1` / `Fit` viewport HUD metrics.
///
/// Mirrors `FaberSidebarWindowCalculator` so every screen-size permutation, clamping rule,
/// and Retina scaling formula is deterministically unit-testable without launching `NSWindow`.
public enum FaberStageGeometryCalculator {
    public static let targetAspectRatio: Double = 16.0 / 9.0
    public static let idealCanvasWidth: Double = 1280.0
    public static let idealCanvasHeight: Double = 720.0
    public static let screenWidthOccupancyCap: Double = 0.94
    public static let screenHeightOccupancyCap: Double = 0.92
    public static let defaultTitlebarHeight: Double = 52.0
    public static let minValidTitlebarHeight: Double = 20.0
    public static let maxValidTitlebarHeight: Double = 160.0
    public static let focusHorizontalInset: Double = Double(WorkbenchMetrics.spaceLG) * 2.0
    public static let focusVerticalChromeNoFilmstrip: Double =
        Double(WorkbenchMetrics.spaceLG)
        + Double(WorkbenchMetrics.headerHeight)
        + Double(WorkbenchMetrics.borderWidth)
        + Double(WorkbenchMetrics.spaceLG)
        + Double(WorkbenchMetrics.stageHUDReservedHeight)
    public static let focusVerticalChromeWithFilmstrip: Double =
        focusVerticalChromeNoFilmstrip
        + Double(WorkbenchMetrics.spaceMD)
        + Double(WorkbenchMetrics.filmstripHeight)

    /// Computes the default macOS window frame so the live Focus center canvas is exact 16:9
    /// for the given screen's `visibleFrame` and currently visible leading/trailing sidebar slots.
    public static func defaultWindowFrame(
        visibleScreen: FaberWindowRect,
        leadingSlotWidth: Double,
        trailingSlotWidth: Double,
        titlebarHeight: Double = defaultTitlebarHeight,
        includeFilmstrip: Bool = false,
        minWindowWidth: Double = Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
        minWindowHeight: Double = Double(WorkbenchMetrics.windowMinHeight)
    ) -> FaberWindowRect {
        let safeLeading = leadingSlotWidth.isFinite ? max(0, leadingSlotWidth) : 0
        let safeTrailing = trailingSlotWidth.isFinite ? max(0, trailingSlotWidth) : 0
        let safeTitlebar = (titlebarHeight.isFinite && titlebarHeight >= minValidTitlebarHeight && titlebarHeight <= maxValidTitlebarHeight)
            ? titlebarHeight
            : defaultTitlebarHeight
        let safeMinW = minWindowWidth.isFinite ? max(0, minWindowWidth) : Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth)
        let safeMinH = minWindowHeight.isFinite ? max(0, minWindowHeight) : Double(WorkbenchMetrics.windowMinHeight)

        let chromeW = safeLeading + safeTrailing + focusHorizontalInset
        let chromeH = safeTitlebar + (includeFilmstrip ? focusVerticalChromeWithFilmstrip : focusVerticalChromeNoFilmstrip)

        let screenW = visibleScreen.width.isFinite && visibleScreen.width > 0 ? visibleScreen.width : Double(WorkbenchMetrics.windowDefaultWidth)
        let screenH = visibleScreen.height.isFinite && visibleScreen.height > 0 ? visibleScreen.height : Double(WorkbenchMetrics.windowDefaultHeight)

        let maxWinW = (screenW * screenWidthOccupancyCap).rounded()
        let maxWinH = (screenH * screenHeightOccupancyCap).rounded()

        let minCanvasW = max(0, Double(FaberShellMetrics.sidebarMinCenterWidth) - focusHorizontalInset)
        let availCanvasW = max(minCanvasW, min(idealCanvasWidth, maxWinW - chromeW))
        let availCanvasH = max(Double(WorkbenchMetrics.focusStageMinHeight), maxWinH - chromeH)

        let canvasW = min(availCanvasW, availCanvasH * targetAspectRatio).rounded()
        let canvasH = (canvasW / targetAspectRatio).rounded()

        var winW = max(safeMinW, (canvasW + chromeW).rounded())
        var winH = max(safeMinH, (canvasH + chromeH).rounded())

        if visibleScreen.width.isFinite, visibleScreen.width > 0 {
            let maxFitW = max(safeMinW, visibleScreen.width.rounded())
            winW = min(winW, maxFitW)
        }
        if visibleScreen.height.isFinite, visibleScreen.height > 0 {
            let maxFitH = max(safeMinH, visibleScreen.height.rounded())
            winH = min(winH, maxFitH)
        }

        let centeredX = (visibleScreen.minX + (visibleScreen.width - winW) * 0.5).rounded()
        let centeredY = (visibleScreen.minY + (visibleScreen.height - winH) * 0.5).rounded()
        let maxOriginX = max(visibleScreen.minX, visibleScreen.maxX - winW)
        let maxOriginY = max(visibleScreen.minY, visibleScreen.maxY - winH)
        let originX = min(maxOriginX, max(visibleScreen.minX, centeredX)).rounded()
        let originY = min(maxOriginY, max(visibleScreen.minY, centeredY)).rounded()

        return FaberWindowRect(x: originX, y: originY, width: winW, height: winH)
    }

    /// Convenience overload computing the default 16:9 window frame from boolean sidebar visibility flags.
    public static func defaultWindowFrame(
        visibleScreen: FaberWindowRect,
        leftSidebarVisible: Bool,
        rightInspectorVisible: Bool,
        leadingSlotWidth: Double = Double(WorkbenchMetrics.sidebarWidth + FaberShellMetrics.sidebarDividerWidth),
        trailingSlotWidth: Double = Double(WorkbenchMetrics.inspectorWidth + FaberShellMetrics.sidebarDividerWidth),
        titlebarHeight: Double = defaultTitlebarHeight,
        includeFilmstrip: Bool = false,
        minWindowWidth: Double = Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
        minWindowHeight: Double = Double(WorkbenchMetrics.windowMinHeight)
    ) -> FaberWindowRect {
        defaultWindowFrame(
            visibleScreen: visibleScreen,
            leadingSlotWidth: leftSidebarVisible ? leadingSlotWidth : 0,
            trailingSlotWidth: rightInspectorVisible ? trailingSlotWidth : 0,
            titlebarHeight: titlebarHeight,
            includeFilmstrip: includeFilmstrip,
            minWindowWidth: minWindowWidth,
            minWindowHeight: minWindowHeight
        )
    }

    /// Ensures a restored user-customized window frame is wide enough for persisted open sidebar(s)
    /// without clipping the center stage or overflowing `visibleScreen`.
    public static func clampedRestoredFrame(
        _ frame: FaberWindowRect,
        visibleScreen: FaberWindowRect?,
        leadingSlotWidth: Double,
        trailingSlotWidth: Double,
        minWindowWidth: Double = Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
        minCenterWidth: Double = Double(FaberShellMetrics.sidebarMinCenterWidth)
    ) -> FaberWindowRect {
        let safeLeading = leadingSlotWidth.isFinite ? max(0, leadingSlotWidth) : 0
        let safeTrailing = trailingSlotWidth.isFinite ? max(0, trailingSlotWidth) : 0
        let requiredMinWidth = max(minWindowWidth, safeLeading + safeTrailing + minCenterWidth).rounded()

        var targetWidth = max(frame.width, requiredMinWidth).rounded()
        var targetX = frame.x.rounded()

        if let screen = visibleScreen, screen.width.isFinite, screen.width > 0 {
            targetWidth = min(targetWidth, max(minWindowWidth, screen.width.rounded())).rounded()
            let maxOriginX = max(screen.minX, screen.maxX - targetWidth)
            targetX = min(maxOriginX, max(screen.minX, targetX)).rounded()
        }

        return FaberWindowRect(
            x: targetX,
            y: frame.y,
            width: targetWidth,
            height: frame.height
        )
    }

    /// Computes the live Focus canvas dimensions inside a given window frame.
    public static func liveCanvasSize(
        for windowFrame: FaberWindowRect,
        leadingSlotWidth: Double,
        trailingSlotWidth: Double,
        titlebarHeight: Double = defaultTitlebarHeight,
        includeFilmstrip: Bool = false
    ) -> CGSize {
        let safeLeading = leadingSlotWidth.isFinite ? max(0, leadingSlotWidth) : 0
        let safeTrailing = trailingSlotWidth.isFinite ? max(0, trailingSlotWidth) : 0
        let safeTitlebar = (titlebarHeight.isFinite && titlebarHeight >= minValidTitlebarHeight && titlebarHeight <= maxValidTitlebarHeight)
            ? titlebarHeight
            : defaultTitlebarHeight
        let chromeW = safeLeading + safeTrailing + focusHorizontalInset
        let chromeH = safeTitlebar + (includeFilmstrip ? focusVerticalChromeWithFilmstrip : focusVerticalChromeNoFilmstrip)
        return CGSize(
            width: max(0, windowFrame.width - chromeW),
            height: max(0, windowFrame.height - chromeH)
        )
    }

    /// Converts source pixel dimensions into SwiftUI point dimensions for true `1:1` physical pixel display on Retina screens.
    public static func oneToOnePointSize(pixelSize: CGSize, displayScale: CGFloat) -> CGSize {
        let scale = (displayScale.isFinite && displayScale > 0) ? max(displayScale, 1) : 1
        let width = (pixelSize.width.isFinite && pixelSize.width > 0) ? (pixelSize.width / scale) : 1
        let height = (pixelSize.height.isFinite && pixelSize.height > 0) ? (pixelSize.height / scale) : 1
        return CGSize(width: max(width, 1), height: max(height, 1))
    }

    /// Formats the compact monospaced resolution and scale HUD readout shown in Focus & Compare tile headers.
    /// Examples: `"1920×1080 · 67% Fit"` or `"1920×1080 · 100% 1:1"`.
    public static func liveResolutionReadout(
        pixelSize: CGSize,
        fittedRectWidth: CGFloat,
        displayScale: CGFloat,
        isOneToOne: Bool
    ) -> String? {
        guard pixelSize.width.isFinite, pixelSize.height.isFinite,
              pixelSize.width >= 1, pixelSize.height >= 1 else {
            return nil
        }
        let widthPx = Int(pixelSize.width.rounded())
        let heightPx = Int(pixelSize.height.rounded())

        if isOneToOne {
            return "\(widthPx)×\(heightPx) · 100% 1:1"
        }

        guard fittedRectWidth.isFinite, fittedRectWidth > 0 else {
            return "\(widthPx)×\(heightPx) · Fit"
        }

        let scale = (displayScale.isFinite && displayScale > 0) ? max(displayScale, 1) : 1
        let renderedPhysicalWidth = Double(fittedRectWidth * scale)
        let percent = max(1, Int((renderedPhysicalWidth / Double(pixelSize.width) * 100.0).rounded()))
        return "\(widthPx)×\(heightPx) · \(percent)% Fit"
    }
}
