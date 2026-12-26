import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Shared icon workflows")
struct IconExportWorkflowTests {
    @Test func exportIdentity() throws {
        #expect(try IconExportWorkflow.appID(bundle: "  org.example.id ", name: "Ignore") == "org.example.id")
        #expect(try IconExportWorkflow.appID(bundle: " ", name: "My App_2.X/") == "my-app_2.x")
        #expect(try IconExportWorkflow.appID(bundle: nil, name: "图标") == "app")
        #expect(throws: CocoaError.self) { try IconExportWorkflow.appID(bundle: "a\0b", name: "Other") }
    }

    @Test func layerDeviceGeometry() throws {
        var layer = ForegroundLayer(name: "Front", assetPath: "a.png", scale: 0.75,
                                     offsetX: 128, offsetY: -32, rotationDegrees: 90, opacity: 0.5)
        let plan = try #require(IconDraw(layer, canvas: 256, width: 6, height: 3))
        #expect(plan.center == CGPoint(x: 160, y: 136))
        #expect(plan.rect == CGRect(x: -96, y: -48, width: 192, height: 96))
        #expect(plan.radians == -.pi / 2)
        #expect(plan.alpha == 0.5)
        #expect(plan.shadowBlur == 4.5 && plan.shadowOffset == -2)
        layer.opacity = 0
        #expect(IconDraw(layer, canvas: 256, width: 6, height: 3) == nil)
    }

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

extension IconExportWorkflowTests {
    @Test func snapshotRoundTripAndConflict() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let live = root.appendingPathComponent("live")
        let backup = root.appendingPathComponent("recovery")
        let a = ForegroundLayer(name: "Front", assetPath: "a.svg")
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="20"><rect width="10" height="20"/></svg>"#.utf8)
        let project = IconProject(name: "Example", foregroundLayers: [a])
        let assets = [a.assetPath: svg]
        #expect(!IconSession.shouldRegisterUndo(from: project.background, to: project.background, modeChanged: false))
        #expect(IconSession.shouldRegisterUndo(from: project.background, to: project.background, modeChanged: true))
        try IconSession.save(project: project, assets: [:], hidden: [a.id], recovery: false, exporting: true, to: live)
        let data = try Data(contentsOf: live.appendingPathComponent("faber.json"))
        #expect(try JSONDecoder().decode(IconProject.self, from: data).foregroundLayers.isEmpty)
        func save(_ busy: Bool) throws {
            try IconSession.save(project: project, assets: assets, hidden: [a.id], recovery: true, exporting: busy, to: backup)
        }
        #expect(throws: IconSession.UpdateRestartPreconditionError.exportInProgress) { try save(true) }
        try save(false)
        #expect(throws: IconSession.UpdateRestartPreconditionError.unrecoveredPreviousSnapshot(backup.path)) { try save(false) }
        #expect(try IconSession.restore(from: backup) == nil)
        let snapshot = try IconSession.restore(from: backup, allowSamePIDForTesting: true)
        let restored = try #require(snapshot)
        #expect(restored.project == project && restored.assets == assets && restored.hidden == [a.id])
        try Data("corrupt".utf8).write(to: backup.appendingPathComponent("Assets/a.svg"))
        #expect(throws: CocoaError.self) { try IconSession.restore(from: backup, allowSamePIDForTesting: true) }
        #expect(FileManager.default.fileExists(atPath: backup.appendingPathComponent("faber.json").path))
    }
}

@Suite("Headless icon workspace")
struct IconWorkspaceTests {
    @Test @MainActor func switchRepositoryAndDiscardStaleRender() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = IconWorkspace(project: IconProject(name: "Manual"), assets: [:],
                                      neutral: SRGBColor(red: 0, green: 0, blue: 0))
        workspace.hasManualProjectNameOverride = true
        workspace.syncFromWorkbenchProject(name: "Ignored", bundleIdentifier: nil)
        #expect(workspace.project.name == "Manual")
        workspace.syncFromWorkbenchProject(name: "Linked", bundleIdentifier: "org.example", projectURL: directory)
        #expect(workspace.project.name == "Linked")
        #expect(workspace.project.bundleIdentifier == "org.example")
        let generation = workspace.generation
        workspace.enterStandaloneIconMode()
        #expect(workspace.linkedProjectURL == nil)
        #expect(workspace.generation != generation)
        #expect(IconWorkspace.refinement(current: false, enabled: true, overridden: false, result: 2) == .discard)
        #expect(IconWorkspace.refinement(current: true, enabled: true, overridden: true, result: 2) == .stop)
        #expect(IconWorkspace.refinement(current: true, enabled: true, overridden: false, result: 2) == .showNative)
    }
}

extension IconWorkspaceTests {
    @Test @MainActor func atomicEditsAndUndoFence() throws {
        let black = SRGBColor(red: 0, green: 0, blue: 0)
        let workspace = IconWorkspace(project: IconProject(name: "Draft"), assets: [:], neutral: black)
        let front = ForegroundLayer(name: "Front", assetPath: "front.png")
        let back = ForegroundLayer(name: "Back", assetPath: "back.png")
        workspace.insert(back, payload: Data([1]))
        workspace.insert(front, payload: Data([2]))
        workspace.toggleLayerVisibility(back.id)
        workspace.moveLayers(from: [0], to: 2)
        var hiddenBack = back
        hiddenBack.visible = false
        #expect(workspace.project.foregroundLayers == [hiddenBack, front])
        #expect(workspace.visibleProject.foregroundLayers == [front])
        workspace.deleteLayer(front.id)
        #expect(workspace.selectedLayerID == back.id)
        workspace.updateTray { $0.scale = 0.1 }
        #expect(workspace.project.trayIcon.scale == TrayIconSpec.default.scale)
        let undo = try #require(workspace.setBackground(.solid(black), sampledName: nil,
                                                        modeChanged: true, expected: nil))
        workspace.enterStandaloneIconMode()
        let rejected = workspace.setBackground(undo.spec, sampledName: undo.sampledName,
                                               modeChanged: true, expected: undo.generation)
        #expect(rejected == nil)
        #expect(workspace.project.background == .solid(black))
    }
}

extension IconWorkspaceTests {
    @Test func documentIssuesRemainOrderedAcrossRustBoundary() {
        var color = SRGBColor(red: 1, green: 0, blue: 0)
        color.red = .infinity
        var layer = ForegroundLayer(name: " ", assetPath: "../icon.png")
        layer.opacity = 2
        layer.scale = -1
        layer.offsetX = .nan
        var tray = TrayIconSpec(source: .customAsset(assetPath: "../tray.png"))
        tray.scale = .nan
        tray.alphaThreshold = 1
        let project = IconProject(
            name: "Invalid",
            background: .gradient(.init(startColor: color, endColor: color, angleDegrees: .infinity)),
            foregroundLayers: [layer],
            appearanceBackgrounds: [.dark: .fullBleedImage(assetPath: "../dark.png")],
            trayIcon: tray
        )
        let issues = project.validate()
        #expect(issues.count == 12)
        let ordered = ["startColor", "endColor", "angleDegrees", "dark", ".name", ".assetPath", ".scale",
                       "offsets", ".opacity", "trayIcon.source", "trayIcon.scale", "trayIcon.alphaThreshold"]
        for (message, field) in zip(issues, ordered) {
            #expect(message.contains(field))
        }
    }

    @Test @MainActor func workspaceOverridesStayIsolatedAndResetOnDetach() {
        func workspace() -> IconWorkspace {
            IconWorkspace(project: IconProject(name: "Test"), assets: [:], neutral: .crispWhiteBase)
        }
        let a = workspace()
        let b = workspace()
        a.editMetadata("Hand Edited", bundle: false)
        a.editMetadata("org.example.custom", bundle: true)
        #expect(a.hasManualProjectNameOverride && a.hasManualBundleIDOverride)
        #expect(!b.hasManualProjectNameOverride && !b.hasManualBundleIDOverride)
        a.enterStandaloneIconMode()
        #expect(!a.hasManualProjectNameOverride && !a.hasManualBundleIDOverride)
        #expect(a.isStandaloneIconMode && !b.isStandaloneIconMode)
    }
}
