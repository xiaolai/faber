import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

@Suite("Wave 1A Workbench & Studio P1 Regressions")
@MainActor
struct Wave1AWorkbenchRegressionTests {
    @Test("Defect 7: focusFrozenConsole re-focuses tile and clears guest key focus")
    func frozenTileClickRefocusesAndClearsGuestKeys() {
        let vm = WorkbenchViewModel(manifest: .starter, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)
        let first = vm.targets[0].id
        let second = vm.targets[1].id
        vm.focusTarget(first)
        vm.focusedGuestKeys = PreviewInputSource(
            targetID: first,
            session: "s1",
            ticket: UUID(),
            epoch: 1,
            width: 800,
            height: 600
        )

        vm.focusFrozenConsole(second, userInitiated: true)
        #expect(vm.focusedTargetId == second)
        #expect(vm.focusedGuestKeys == nil)
    }

    @Test("Defect 7: observations-only reset preserves sessionDevice and autoInspection")
    func observationsResetPreservesSessionDeviceAndAutoInspection() {
        var target = WorkbenchTargetState(
            id: "windows",
            platform: .windows,
            deviceClass: .desktop,
            declaredFoldablePostures: [],
            viewport: [1280, 800],
            epoch: 1,
            captureKind: .continuousVideo,
            statusWord: .live,
            isApplying: false,
            isAsleep: false,
            frameGeneration: 1,
            frameSeq: 1
        )
        target.bindSession("win-1")
        target.sessionDevice = "faber-windows-11"
        target.autoInspection = false
        target.awaitingInputInspection = true

        target.applyReset(.observations)
        #expect(target.sessionDevice == "faber-windows-11")
        #expect(target.autoInspection == false)
        #expect(target.awaitingInputInspection == false)

        // Full session detach still resets sessionDevice and autoInspection
        target.bindSession(nil)
        #expect(target.sessionDevice == nil)
        #expect(target.autoInspection == true)
    }
}
