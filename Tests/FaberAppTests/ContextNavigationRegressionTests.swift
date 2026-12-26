import FaberCore
import SwiftUI
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("CenterStage Context Navigation & Titlebar Clearance Regression Tests")
struct ContextNavigationRegressionTests {
    @Test("All 9 context tabs switch cleanly to and from Web without locking state")
    @MainActor
    func allNineTabsSwitchRoundTripThroughWeb() {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        let allModes = ContextMode.allCases
        #expect(allModes == [.studio, .macOS, .windows, .linux, .iOS, .android, .web, .optical, .compare])

        // Round-trip every tab -> Web -> Studio -> tab and instantiate CenterStageView at each step.
        for mode in allModes {
            vm.contextMode = mode
            #expect(vm.contextMode == mode)
            _ = CenterStageView(viewModel: vm).body

            vm.contextMode = .web
            #expect(vm.contextMode == .web)
            _ = CenterStageView(viewModel: vm).body

            vm.contextMode = .studio
            #expect(vm.contextMode == .studio)
            _ = CenterStageView(viewModel: vm).body
        }
    }

    @Test("Titlebar clearance meets macOS 26/27 52pt unified toolbar height so ScrollView tabs never occlude tab bar")
    func titlebarClearanceProtectsContextNavigatorBar() {
        #expect(StudioMetrics.trafficLightClearance >= 52)
        #expect(StudioMetrics.windowMinWidth >= 960)
        #expect(StudioMetrics.windowMinHeight >= 640)
    }
}
