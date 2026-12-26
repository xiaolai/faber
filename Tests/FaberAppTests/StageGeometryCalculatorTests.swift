import CoreGraphics
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("Faber 16:9 Stage Geometry & Retina 1:1 Calculator Tests (#2100)")
struct StageGeometryCalculatorTests {
    private let leadingSlot: Double = Double(WorkbenchMetrics.sidebarWidth + StudioMetrics.sidebarDividerWidth) // 305
    private let trailingSlot: Double = Double(WorkbenchMetrics.inspectorWidth + StudioMetrics.sidebarDividerWidth) // 313

    @Test("5K Studio Display produces exact 1280x720 (16:9) live canvas and 1930x889 window")
    func studioDisplay5KDefaultGeometry() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 2560, height: 1402)
        let frame = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: screen,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )

        #expect(frame.width == 1930)
        #expect(frame.height == 889)
        #expect(frame.minX >= screen.minX)
        #expect(frame.maxX <= screen.maxX)
        #expect(frame.minY >= screen.minY)
        #expect(frame.maxY <= screen.maxY)

        let canvas = FaberStageGeometryCalculator.liveCanvasSize(
            for: frame,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        #expect(canvas.width == 1280)
        #expect(canvas.height == 720)
        #expect(abs((canvas.width / canvas.height) - FaberStageGeometryCalculator.targetAspectRatio) < 0.01)
    }

    @Test("16-inch MacBook Pro produces exact 974x548 (16:9) live canvas and 1624x717 window")
    func macBookPro16DefaultGeometry() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 1728, height: 1079)
        let frame = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: screen,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )

        #expect(frame.width == 1624)
        #expect(frame.height == 717)

        let canvas = FaberStageGeometryCalculator.liveCanvasSize(
            for: frame,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        #expect(canvas.width == 974)
        #expect(canvas.height == 548)
        #expect(abs((canvas.width / canvas.height) - FaberStageGeometryCalculator.targetAspectRatio) < 0.01)
    }

    @Test("14-inch MacBook Pro produces 1421x640 window with 771pt canvas and respects lowered 640pt min height")
    func macBookPro14DefaultGeometry() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 1512, height: 944)
        let frame = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: screen,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )

        #expect(WorkbenchMetrics.windowMinHeight == 640)
        #expect(StudioMetrics.windowMinHeight == 640)
        #expect(frame.width == 1421)
        #expect(frame.height == 640)
        #expect(frame.maxX <= screen.maxX)
        #expect(frame.maxY <= screen.maxY)

        let canvas = FaberStageGeometryCalculator.liveCanvasSize(
            for: frame,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        #expect(canvas.width == 771)
        #expect(canvas.height >= 434)
    }

    @Test("All 4 sidebar open/closed permutations produce exact 16:9 live canvas on 5K and 16-inch screens")
    func allSidebarPermutationsPreserve16By9() {
        let screens = [
            FaberWindowRect(x: 0, y: 0, width: 2560, height: 1402),
            FaberWindowRect(x: 0, y: 0, width: 1728, height: 1079),
        ]
        let permutations: [(Double, Double)] = [
            (leadingSlot, trailingSlot),
            (leadingSlot, 0),
            (0, trailingSlot),
            (0, 0),
        ]

        for screen in screens {
            for (lead, trail) in permutations {
                let frame = FaberStageGeometryCalculator.defaultWindowFrame(
                    visibleScreen: screen,
                    leadingSlotWidth: lead,
                    trailingSlotWidth: trail
                )
                let canvas = FaberStageGeometryCalculator.liveCanvasSize(
                    for: frame,
                    leadingSlotWidth: lead,
                    trailingSlotWidth: trail
                )
                let ratio = Double(canvas.width / canvas.height)
                #expect(abs(ratio - FaberStageGeometryCalculator.targetAspectRatio) < 0.02)
                #expect(frame.minX >= screen.minX)
                #expect(frame.maxX <= screen.maxX)
                #expect(frame.minY >= screen.minY)
                #expect(frame.maxY <= screen.maxY)
            }
        }
    }

    @Test("Narrow and short screens clamp cleanly inside visibleScreen without overflow")
    func narrowAndShortScreenClamping() {
        let narrowShort = FaberWindowRect(x: 40, y: 30, width: 1024, height: 700)
        let frame = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: narrowShort,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )

        #expect(frame.width <= narrowShort.width)
        #expect(frame.height <= narrowShort.height)
        #expect(frame.minX >= narrowShort.minX)
        #expect(frame.maxX <= narrowShort.maxX)
        #expect(frame.minY >= narrowShort.minY)
        #expect(frame.maxY <= narrowShort.maxY)
    }

    @Test("Outward sidebar collapse and re-expand preserve 16:9 center stage with 0pt drift")
    func outwardSidebarTogglePreserves16By9CenterStage() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 2560, height: 1402)
        let initialFrame = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: screen,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        let initialCanvas = FaberStageGeometryCalculator.liveCanvasSize(
            for: initialFrame,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        #expect(initialCanvas == CGSize(width: 1280, height: 720))

        // Collapse leading sidebar inward: center stage stays exact 1280x720.
        let collapseLeading = FaberSidebarWindowCalculator.planCollapse(
            edge: .leading,
            from: initialFrame,
            slotWidthToRemove: leadingSlot,
            appliedDelta: .zero,
            minWindowWidth: Double(StudioMetrics.sidebarCollapsedMinWindowWidth),
            visibleScreen: screen
        )
        #expect(collapseLeading.didCollapseInward == true)
        let canvasAfterLeadingCollapse = FaberStageGeometryCalculator.liveCanvasSize(
            for: collapseLeading.targetFrame,
            leadingSlotWidth: 0,
            trailingSlotWidth: trailingSlot
        )
        #expect(canvasAfterLeadingCollapse == initialCanvas)

        // Collapse trailing sidebar inward: center stage stays exact 1280x720.
        let collapseTrailing = FaberSidebarWindowCalculator.planCollapse(
            edge: .trailing,
            from: collapseLeading.targetFrame,
            slotWidthToRemove: trailingSlot,
            appliedDelta: .zero,
            minWindowWidth: Double(StudioMetrics.sidebarCollapsedMinWindowWidth),
            visibleScreen: screen
        )
        #expect(collapseTrailing.didCollapseInward == true)
        let canvasBothCollapsed = FaberStageGeometryCalculator.liveCanvasSize(
            for: collapseTrailing.targetFrame,
            leadingSlotWidth: 0,
            trailingSlotWidth: 0
        )
        #expect(canvasBothCollapsed == initialCanvas)

        // Re-expand both outward: exact round-trip back to 1280x720.
        let expandLeading = FaberSidebarWindowCalculator.planExpand(
            edge: .leading,
            from: collapseTrailing.targetFrame,
            sidebarWidth: Double(WorkbenchMetrics.sidebarWidth),
            dividerWidth: Double(StudioMetrics.sidebarDividerWidth),
            visibleScreen: screen
        )
        let expandTrailing = FaberSidebarWindowCalculator.planExpand(
            edge: .trailing,
            from: expandLeading.targetFrame,
            sidebarWidth: Double(WorkbenchMetrics.inspectorWidth),
            dividerWidth: Double(StudioMetrics.sidebarDividerWidth),
            visibleScreen: screen
        )
        #expect(expandTrailing.targetFrame == initialFrame)
        let canvasRestored = FaberStageGeometryCalculator.liveCanvasSize(
            for: expandTrailing.targetFrame,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        #expect(canvasRestored == initialCanvas)
    }

    @Test("Retina 1:1 point-size helper divides pixel dimensions by displayScale for exact 1:1 physical pixels")
    func retinaOneToOnePointSizeScaling() {
        let hdPixels = CGSize(width: 1920, height: 1080)
        #expect(FaberStageGeometryCalculator.oneToOnePointSize(pixelSize: hdPixels, displayScale: 2.0) == CGSize(width: 960, height: 540))
        #expect(FaberStageGeometryCalculator.oneToOnePointSize(pixelSize: hdPixels, displayScale: 1.0) == CGSize(width: 1920, height: 1080))
        #expect(FaberStageGeometryCalculator.oneToOnePointSize(pixelSize: hdPixels, displayScale: 3.0) == CGSize(width: 640, height: 360))
        #expect(FaberStageGeometryCalculator.oneToOnePointSize(pixelSize: hdPixels, displayScale: 0.0) == CGSize(width: 1920, height: 1080))

        let iphonePixels = CGSize(width: 1179, height: 2556)
        #expect(FaberStageGeometryCalculator.oneToOnePointSize(pixelSize: iphonePixels, displayScale: 3.0) == CGSize(width: 393, height: 852))
    }

    @Test("Live resolution & zoom HUD readout formats exact Fit percentages and 100% 1:1")
    func liveResolutionReadoutFormatting() {
        let hdPixels = CGSize(width: 1920, height: 1080)

        let fit67 = FaberStageGeometryCalculator.liveResolutionReadout(
            pixelSize: hdPixels,
            fittedRectWidth: 640,
            displayScale: 2.0,
            isOneToOne: false
        )
        #expect(fit67 == "1920×1080 · 67% Fit")

        let fit100 = FaberStageGeometryCalculator.liveResolutionReadout(
            pixelSize: hdPixels,
            fittedRectWidth: 960,
            displayScale: 2.0,
            isOneToOne: false
        )
        #expect(fit100 == "1920×1080 · 100% Fit")

        let oneToOne = FaberStageGeometryCalculator.liveResolutionReadout(
            pixelSize: hdPixels,
            fittedRectWidth: 960,
            displayScale: 2.0,
            isOneToOne: true
        )
        #expect(oneToOne == "1920×1080 · 100% 1:1")

        let invalid = FaberStageGeometryCalculator.liveResolutionReadout(
            pixelSize: .zero,
            fittedRectWidth: 640,
            displayScale: 2.0,
            isOneToOne: false
        )
        #expect(invalid == nil)
    }

    @Test("Fresh launch with both sidebars collapsed gets full 1280x720 (16:9) live canvas on 5K and 16-inch MBP, and 1243x699 (16:9) on 14-inch MBP")
    func collapsedDefaultFreshLaunchGeometry() {
        #expect(FaberSidebarPreferences.defaultLeftSidebarVisible == false)
        #expect(FaberSidebarPreferences.defaultRightInspectorVisible == false)

        let studio5K = FaberWindowRect(x: 0, y: 0, width: 2560, height: 1402)
        let frame5K = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: studio5K,
            leftSidebarVisible: false,
            rightInspectorVisible: false
        )
        #expect(frame5K.width == 1312)
        #expect(frame5K.height == 889)
        let canvas5K = FaberStageGeometryCalculator.liveCanvasSize(
            for: frame5K,
            leadingSlotWidth: 0,
            trailingSlotWidth: 0
        )
        #expect(canvas5K == CGSize(width: 1280, height: 720))

        // 16-inch MacBook Pro gets full 1280x720 canvas when both sidebars start collapsed!
        let mbp16 = FaberWindowRect(x: 0, y: 0, width: 1728, height: 1079)
        let frame16 = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: mbp16,
            leftSidebarVisible: false,
            rightInspectorVisible: false
        )
        #expect(frame16.width == 1312)
        #expect(frame16.height == 889)
        let canvas16 = FaberStageGeometryCalculator.liveCanvasSize(
            for: frame16,
            leadingSlotWidth: 0,
            trailingSlotWidth: 0
        )
        #expect(canvas16 == CGSize(width: 1280, height: 720))

        // 14-inch MacBook Pro gets crisp 1243x699 (16:9) live canvas inside 1275x868 window.
        let mbp14 = FaberWindowRect(x: 0, y: 0, width: 1512, height: 944)
        let frame14 = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: mbp14,
            leftSidebarVisible: false,
            rightInspectorVisible: false
        )
        #expect(frame14.width == 1275)
        #expect(frame14.height == 868)
        #expect(frame14.maxX <= mbp14.maxX)
        #expect(frame14.maxY <= mbp14.maxY)
        let canvas14 = FaberStageGeometryCalculator.liveCanvasSize(
            for: frame14,
            leadingSlotWidth: 0,
            trailingSlotWidth: 0
        )
        #expect(canvas14 == CGSize(width: 1243, height: 699))
        #expect(abs((canvas14.width / canvas14.height) - FaberStageGeometryCalculator.targetAspectRatio) < 0.01)
    }

    @Test("Outward expansion from collapsed-default preserves 1280x720 center with 0pt drift and clamps cleanly to visibleFrame")
    func outwardExpansionFromCollapsedDefault() {
        // 5K: full unclamped outward expansion left then right preserves exact 1280x720 center screen position.
        let studio5K = FaberWindowRect(x: 0, y: 0, width: 2560, height: 1402)
        let collapsedFrame = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: studio5K,
            leftSidebarVisible: false,
            rightInspectorVisible: false
        )
        let centerScreenX = collapsedFrame.x
        let centerScreenMaxX = collapsedFrame.maxX

        let expandLeft = FaberSidebarWindowCalculator.planExpand(
            edge: .leading,
            from: collapsedFrame,
            sidebarWidth: Double(WorkbenchMetrics.sidebarWidth),
            dividerWidth: Double(StudioMetrics.sidebarDividerWidth),
            visibleScreen: studio5K
        )
        #expect(expandLeft.didExpandOutward == true)
        #expect(expandLeft.targetFrame.x == centerScreenX - leadingSlot)
        #expect(expandLeft.targetFrame.maxX == centerScreenMaxX)
        #expect(expandLeft.targetFrame.width == collapsedFrame.width + leadingSlot)

        let expandRight = FaberSidebarWindowCalculator.planExpand(
            edge: .trailing,
            from: expandLeft.targetFrame,
            sidebarWidth: Double(WorkbenchMetrics.inspectorWidth),
            dividerWidth: Double(StudioMetrics.sidebarDividerWidth),
            visibleScreen: studio5K
        )
        #expect(expandRight.didExpandOutward == true)
        #expect(expandRight.targetFrame.x == expandLeft.targetFrame.x)
        #expect(expandRight.targetFrame.width == 1930)
        let canvasBothOpen = FaberStageGeometryCalculator.liveCanvasSize(
            for: expandRight.targetFrame,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        #expect(canvasBothOpen == CGSize(width: 1280, height: 720))

        // 16-inch MBP: outward expansion from 1312pt collapsed window clamps cleanly inside 1728pt visibleScreen.
        let mbp16 = FaberWindowRect(x: 0, y: 0, width: 1728, height: 1079)
        let collapsed16 = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: mbp16,
            leftSidebarVisible: false,
            rightInspectorVisible: false
        )
        let expandLeft16 = FaberSidebarWindowCalculator.planExpand(
            edge: .leading,
            from: collapsed16,
            sidebarWidth: Double(WorkbenchMetrics.sidebarWidth),
            dividerWidth: Double(StudioMetrics.sidebarDividerWidth),
            visibleScreen: mbp16
        )
        #expect(expandLeft16.targetFrame.minX >= mbp16.minX)
        #expect(expandLeft16.targetFrame.maxX <= mbp16.maxX)

        let expandRight16 = FaberSidebarWindowCalculator.planExpand(
            edge: .trailing,
            from: expandLeft16.targetFrame,
            sidebarWidth: Double(WorkbenchMetrics.inspectorWidth),
            dividerWidth: Double(StudioMetrics.sidebarDividerWidth),
            visibleScreen: mbp16
        )
        #expect(expandRight16.targetFrame.minX >= mbp16.minX)
        #expect(expandRight16.targetFrame.maxX <= mbp16.maxX)
        #expect(expandRight16.targetFrame.width <= mbp16.width)
    }

    @Test("Restored user-customized frame clamps cleanly when persisted sidebars are open")
    func restoredFrameClampingWithPersistedSidebars() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 1512, height: 944)
        let tooNarrow = FaberWindowRect(x: 400, y: 100, width: 800, height: 700)
        let clamped = FaberStageGeometryCalculator.clampedRestoredFrame(
            tooNarrow,
            visibleScreen: screen,
            leadingSlotWidth: leadingSlot,
            trailingSlotWidth: trailingSlot
        )
        let expectedMinWidth = leadingSlot + trailingSlot + Double(StudioMetrics.sidebarMinCenterWidth)
        #expect(clamped.width == expectedMinWidth)
        #expect(clamped.minX >= screen.minX)
        #expect(clamped.maxX <= screen.maxX)
    }
}
