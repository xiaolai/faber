import AppKit
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberPluginIconStudio

@Suite("Faber Outward-Expanding Sidebars & HIG Toolbar Tests (#2094)")
struct SidebarWindowCalculatorTests {
    @Test("Trailing sidebar expands rightward with origin.x anchored and 0pt center drift across 100 ticks")
    func trailingOutwardExpandAndCollapseZeroJitter() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 2560, height: 1440)
        let startFrame = FaberWindowRect(x: 300, y: 120, width: 1000, height: 900)

        let expandPlan = FaberSidebarWindowCalculator.planExpand(
            edge: .trailing,
            from: startFrame,
            sidebarWidth: 312,
            dividerWidth: 1,
            visibleScreen: screen
        )

        #expect(expandPlan.didExpandOutward == true)
        #expect(expandPlan.targetFrame.x == 300)
        #expect(expandPlan.targetFrame.width == 1313)
        #expect(expandPlan.targetSlotWidth == 313)
        #expect(expandPlan.appliedDelta == FaberSidebarFrameDelta(originXDelta: 0, widthDelta: 313))

        // Verify 0pt center-stage width & left-edge drift across 100 display-link ticks.
        for i in 0...100 {
            let t = Double(i) / 100.0
            let sample = FaberSidebarWindowCalculator.interpolatedFrame(
                edge: .trailing,
                startFrame: startFrame,
                endFrame: expandPlan.targetFrame,
                startPaneWidth: 0,
                endPaneWidth: expandPlan.targetSlotWidth,
                rawProgress: t
            )
            #expect(sample.windowFrame.x == 300)
            #expect(sample.windowFrame.width - sample.paneWidth == 1000)
        }

        let collapsePlan = FaberSidebarWindowCalculator.planCollapse(
            edge: .trailing,
            from: expandPlan.targetFrame,
            slotWidthToRemove: expandPlan.targetSlotWidth,
            appliedDelta: expandPlan.appliedDelta,
            minWindowWidth: 640,
            visibleScreen: screen
        )

        #expect(collapsePlan.didCollapseInward == true)
        #expect(collapsePlan.targetFrame == startFrame)
    }

    @Test("Leading sidebar expands leftward with maxX anchored and 0pt center screen-X drift across 100 ticks")
    func leadingOutwardExpandAndCollapseZeroJitter() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 2560, height: 1440)
        let startFrame = FaberWindowRect(x: 600, y: 120, width: 1000, height: 900)
        let initialCenterScreenX = startFrame.x
        let initialMaxX = startFrame.maxX

        let expandPlan = FaberSidebarWindowCalculator.planExpand(
            edge: .leading,
            from: startFrame,
            sidebarWidth: 304,
            dividerWidth: 1,
            visibleScreen: screen
        )

        #expect(expandPlan.didExpandOutward == true)
        #expect(expandPlan.targetFrame.x == 295)
        #expect(expandPlan.targetFrame.width == 1305)
        #expect(expandPlan.targetFrame.maxX == initialMaxX)
        #expect(expandPlan.appliedDelta == FaberSidebarFrameDelta(originXDelta: -305, widthDelta: 305))

        // Verify 0pt drift in center screen X (window.x + paneWidth), center width (window.width - paneWidth), and maxX.
        for i in 0...100 {
            let t = Double(i) / 100.0
            let sample = FaberSidebarWindowCalculator.interpolatedFrame(
                edge: .leading,
                startFrame: startFrame,
                endFrame: expandPlan.targetFrame,
                startPaneWidth: 0,
                endPaneWidth: expandPlan.targetSlotWidth,
                rawProgress: t
            )
            #expect(sample.windowFrame.x + sample.paneWidth == initialCenterScreenX)
            #expect(sample.windowFrame.width - sample.paneWidth == 1000)
            #expect(sample.windowFrame.maxX == initialMaxX)
        }

        let collapsePlan = FaberSidebarWindowCalculator.planCollapse(
            edge: .leading,
            from: expandPlan.targetFrame,
            slotWidthToRemove: expandPlan.targetSlotWidth,
            appliedDelta: expandPlan.appliedDelta,
            minWindowWidth: 640,
            visibleScreen: screen
        )

        #expect(collapsePlan.didCollapseInward == true)
        #expect(collapsePlan.targetFrame == startFrame)
    }

    @Test("Screen-edge clamping shifts safely inside visibleFrame for both edges and reverses cleanly")
    func screenEdgeClampingForBothEdges() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 1440, height: 900)

        // Near left screen edge: leading expand clamps origin.x to screen.minX (0).
        let nearLeft = FaberWindowRect(x: 80, y: 50, width: 900, height: 800)
        let leftPlan = FaberSidebarWindowCalculator.planExpand(
            edge: .leading,
            from: nearLeft,
            sidebarWidth: 304,
            dividerWidth: 1,
            visibleScreen: screen
        )
        #expect(leftPlan.didExpandOutward == true)
        #expect(leftPlan.targetFrame.minX == 0)
        #expect(leftPlan.targetFrame.width == 1205)
        #expect(leftPlan.targetFrame.maxX <= screen.maxX)

        // Near right screen edge: trailing expand shifts origin.x left so maxX stays <= screen.maxX.
        let nearRight = FaberWindowRect(x: 480, y: 50, width: 900, height: 800)
        let rightPlan = FaberSidebarWindowCalculator.planExpand(
            edge: .trailing,
            from: nearRight,
            sidebarWidth: 312,
            dividerWidth: 1,
            visibleScreen: screen
        )
        #expect(rightPlan.didExpandOutward == true)
        #expect(rightPlan.targetFrame.maxX == 1440)
        #expect(rightPlan.targetFrame.minX >= screen.minX)
        #expect(rightPlan.targetFrame.width == 1213)
    }

    @Test("Fullscreen, zoomed, maximized, and non-resizable windows fall back gracefully to in-place slide")
    func inPlaceFallbackConditions() {
        let screen = FaberWindowRect(x: 0, y: 0, width: 1440, height: 900)
        let normalFrame = FaberWindowRect(x: 200, y: 50, width: 1000, height: 800)
        let maximizedFrame = FaberWindowRect(x: 0, y: 0, width: 1440, height: 900)

        for edge in FaberSidebarEdge.allCases {
            #expect(FaberSidebarWindowCalculator.planExpand(
                edge: edge, from: normalFrame, sidebarWidth: 300, visibleScreen: screen, isFullScreen: true
            ).didExpandOutward == false)

            #expect(FaberSidebarWindowCalculator.planExpand(
                edge: edge, from: normalFrame, sidebarWidth: 300, visibleScreen: screen, isZoomed: true
            ).didExpandOutward == false)

            #expect(FaberSidebarWindowCalculator.planExpand(
                edge: edge, from: normalFrame, sidebarWidth: 300, visibleScreen: screen, isResizable: false
            ).didExpandOutward == false)

            #expect(FaberSidebarWindowCalculator.planExpand(
                edge: edge, from: maximizedFrame, sidebarWidth: 300, visibleScreen: screen
            ).didExpandOutward == false)
        }
    }

    @Test("Animation duration defaults to smooth 1.0s and toolbar display mode maps Icon Only | Icon and Text")
    func durationAndToolbarDisplayModeContracts() {
        #expect(FaberSidebarAnimationDuration.defaultSeconds == 1.0)
        #expect(StudioMetrics.sidebarAnimationDuration == 1.0)
        #expect(FaberSidebarAnimationDuration.clamped(-1.0) == 0.0)
        #expect(FaberSidebarAnimationDuration.clamped(5.0) == 2.0)

        #expect(FaberToolbarDisplayMode.iconOnly.displayName == "Icon Only")
        #expect(FaberToolbarDisplayMode.iconAndText.displayName == "Icon and Text")
        #expect(FaberToolbarDisplayMode.iconOnly.nsDisplayMode == .iconOnly)
        #expect(FaberToolbarDisplayMode.iconAndText.nsDisplayMode == .iconAndLabel)
        #expect(FaberToolbarDisplayMode(nsDisplayMode: .iconOnly) == .iconOnly)
        #expect(FaberToolbarDisplayMode(nsDisplayMode: .iconAndLabel) == .iconAndText)
    }

    @Test("Coordinator defaults to both sidebars collapsed and updates visibility synchronously when detached")
    @MainActor
    func coordinatorDetachedTransitions() {
        let coordinator = FaberSidebarWindowCoordinator()
        #expect(coordinator.hasAttachedWindow == false)
        #expect(coordinator.presentedLeadingVisible == false)
        #expect(coordinator.presentedTrailingVisible == false)

        coordinator.handleSidebarChange(
            edge: .leading,
            isVisible: true,
            sidebarWidth: 304,
            otherSidebarSlotWidth: 0,
            reduceMotion: false
        )
        #expect(coordinator.presentedLeadingVisible == true)

        coordinator.handleSidebarChange(
            edge: .trailing,
            isVisible: true,
            sidebarWidth: 312,
            otherSidebarSlotWidth: 305,
            reduceMotion: false
        )
        #expect(coordinator.presentedTrailingVisible == true)

        coordinator.handleSidebarChange(
            edge: .leading,
            isVisible: false,
            sidebarWidth: 304,
            otherSidebarSlotWidth: 313,
            reduceMotion: false
        )
        #expect(coordinator.presentedLeadingVisible == false)

        coordinator.handleSidebarChange(
            edge: .trailing,
            isVisible: false,
            sidebarWidth: 312,
            otherSidebarSlotWidth: 0,
            reduceMotion: false
        )
        #expect(coordinator.presentedTrailingVisible == false)
    }

    @Test("Sidebar preferences default to collapsed on fresh launch and persist across relaunches")
    @MainActor
    func sidebarPreferencesPersistenceAndCoordinatorRestore() throws {
        let suiteName = "review.faber.tests.sidebar.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Fresh launch: both sidebars start collapsed.
        #expect(FaberSidebarPreferences.loadLeftSidebarVisible(from: defaults) == false)
        #expect(FaberSidebarPreferences.loadRightInspectorVisible(from: defaults) == false)

        // Persist toggled state and verify reload + coordinator frame-0 restoration.
        FaberSidebarPreferences.save(leftSidebarVisible: true, rightInspectorVisible: false, to: defaults)
        let restoredLeft = FaberSidebarPreferences.loadLeftSidebarVisible(from: defaults)
        let restoredRight = FaberSidebarPreferences.loadRightInspectorVisible(from: defaults)
        #expect(restoredLeft == true)
        #expect(restoredRight == false)

        let restoredCoordinator = FaberSidebarWindowCoordinator(
            leadingVisible: restoredLeft,
            trailingVisible: restoredRight
        )
        #expect(restoredCoordinator.presentedLeadingVisible == true)
        #expect(restoredCoordinator.presentedTrailingVisible == false)

        // Persist both open and verify reload.
        FaberSidebarPreferences.save(leftSidebarVisible: true, rightInspectorVisible: true, to: defaults)
        #expect(FaberSidebarPreferences.loadLeftSidebarVisible(from: defaults) == true)
        #expect(FaberSidebarPreferences.loadRightInspectorVisible(from: defaults) == true)
    }
}
