import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("Wave 4A App-Layer Fault-Injection & Parity Regressions")
@MainActor
struct Wave4AFaultMatrixAppTests {
    @Test("Fault #1 & #2: StudioViewModel cold launch on corrupt faber.json & dangling symlink surfaces issue and blocks writes")
    func corruptAndDanglingSymlinkColdLaunch() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-app-fault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Corrupt faber.json
        let corruptDir = root.appendingPathComponent("corrupt", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        let corruptFile = corruptDir.appendingPathComponent("faber.json")
        let payload = Data("{broken".utf8)
        try payload.write(to: corruptFile)

        let ws = IconWorkspace(
            project: IconProject(name: "Init", bundleIdentifier: "com.faber.init"),
            assets: [:],
            neutral: SRGBColor(red: 0.12, green: 0.16, blue: 0.22)
        )
        #expect(ws.resumeStandalone(from: corruptDir))
        #expect(ws.sessionIssue != nil)
        #expect(!ws.sessionWritable(enabled: true, previewOnly: false))
        #expect(try Data(contentsOf: corruptFile) == payload)

        // 2. Dangling symlink
        let danglingDir = root.appendingPathComponent("dangling-dir")
        try FileManager.default.createSymbolicLink(
            atPath: danglingDir.path,
            withDestinationPath: root.appendingPathComponent("missing-target").path
        )
        let wsDangling = IconWorkspace(
            project: IconProject(name: "Init", bundleIdentifier: "com.faber.init"),
            assets: [:],
            neutral: SRGBColor(red: 0.12, green: 0.16, blue: 0.22)
        )
        _ = wsDangling.resumeStandalone(from: danglingDir)
        #expect(wsDangling.sessionIssue != nil)
        #expect(!wsDangling.sessionWritable(enabled: true, previewOnly: false))
    }

    @Test("Fault #6 & #9: Multi-tile frozen Tile B re-focus clears Tile A guest keys; observation reset preserves sessionDevice & autoInspection")
    func multiTileRefocusAndObservationReset() {
        let vm = WorkbenchViewModel(manifest: .starter, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)
        let tileA = vm.targets[0].id
        let tileB = vm.targets[1].id
        vm.focusTarget(tileA)
        vm.focusedGuestKeys = PreviewInputSource(
            targetID: tileA, session: "sess-a", ticket: UUID(), epoch: 1, width: 800, height: 600
        )

        vm.focusFrozenConsole(tileB, userInitiated: true)
        #expect(vm.focusedTargetId == tileB)
        #expect(vm.focusedGuestKeys == nil)

        var remote = WorkbenchTargetState(
            id: "linux-remote",
            platform: .linux,
            deviceClass: .desktop,
            declaredFoldablePostures: [],
            viewport: [1280, 800],
            epoch: 2,
            captureKind: .continuousVideo,
            statusWord: .live,
            isApplying: false,
            isAsleep: false,
            frameGeneration: 2,
            frameSeq: 2
        )
        remote.bindSession("linux-sess-1")
        remote.sessionDevice = "byo-linux-host"
        remote.autoInspection = false
        remote.awaitingInputInspection = true

        remote.applyReset(.observations)
        #expect(remote.sessionDevice == "byo-linux-host")
        #expect(remote.autoInspection == false)
        #expect(remote.awaitingInputInspection == false)
    }
}
