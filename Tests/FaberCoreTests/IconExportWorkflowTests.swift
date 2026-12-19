import Foundation
import Testing
@testable import FaberCore

@Suite("Shared icon workflows")
struct IconExportWorkflowTests {
    @Test func orderedEffectsAndPolicy() throws {
        let all = try IconExportWorkflow.plan([.web, .apple, .windows, .web, .apple], previews: true)
        #expect(all == [.icon, .car, .appSet, .legacy, .menu, .previews, .traySource, .web, .windows, .publish])
        #expect(try IconExportWorkflow.plan([.android, .harmony], previews: true) == [.source, .android, .harmony, .publish])
        #expect(try IconExportWorkflow.plan([.linux], previews: false) == [.traySource, .linux, .publish])
        for required in [false, true] {
            for carFailed in [false, true] {
                #expect(!IconExportWorkflow.canPublish(requireCar: required, carFailed: carFailed, failed: true))
                #expect(IconExportWorkflow.canPublish(requireCar: required, carFailed: carFailed, failed: false) == (!required || !carFailed))
            }
        }
    }

    @Test func editCommitSelectionAndHiddenState() throws {
        let a = ForegroundLayer(name: "Front", assetPath: "a.png")
        let b = ForegroundLayer(name: "Back", assetPath: "b.png")
        var project = IconProject(name: "Example", foregroundLayers: [a, b])
        var selected: UUID? = b.id
        var hidden: Set<UUID> = [a.id, b.id]
        #expect(!project.editLayer(a.id) { $0.offsetX = .infinity })
        #expect(!project.editLayer(a.id) { $0.id = b.id })
        #expect(!project.editLayer(a.id) { $0.opacity = 1.001 })
        #expect(project.foregroundLayers == [a, b])
        #expect(project.editLayer(b.id) { $0.resetTransform() })
        #expect(project.foregroundLayers[1].scale == 0.74)
        #expect(project.deleteLayer(a.id, selection: &selected, hidden: &hidden))
        #expect(selected == b.id && hidden == [b.id])
        #expect(!project.deleteLayer(a.id, selection: &selected, hidden: &hidden))
        #expect(project.deleteLayer(b.id, selection: &selected, hidden: &hidden))
        #expect(selected == nil && hidden.isEmpty && project.foregroundLayers.isEmpty)
    }

    @Test func rollbackRestoresPreviousFilesAndRefusesSymlink() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let stage = root.appendingPathComponent("stage")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let old = root.appendingPathComponent("first")
        try Data([1]).write(to: old)
        try Data([2]).write(to: stage.appendingPathComponent("first"))
        try Data([3]).write(to: stage.appendingPathComponent("last"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("last"), withDestinationURL: old)
        var preserve = false
        #expect(throws: SafeFileIOError.self) {
            try IconExportWorkflow.publish(paths: ["first", "last"], staging: stage, root: root, preserveBackup: &preserve)
        }
        #expect(try Data(contentsOf: old) == Data([1]))
        #expect(!preserve)
    }
}
