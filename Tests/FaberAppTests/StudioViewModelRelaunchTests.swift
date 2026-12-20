import FaberCore
import Foundation
import Testing
@testable import FaberApp

@MainActor
struct StudioViewModelRelaunchTests {
    private func make(_ root: URL) -> StudioViewModel {
        StudioViewModel(enableDebouncedIctool: false, enableSessionAutosave: true,
                        sessionAutosaveDebounceNanoseconds: 0, sessionDirectoryURL: root)
    }

    private func seed(_ root: URL) throws -> IconProject {
        let initial = StudioViewModel(enableDebouncedIctool: false)
        initial.project.name = "Retained artwork"
        initial.addStarterEmblem()
        try IconSession.save(project: initial.project, assets: initial.assets, hidden: [],
                             recovery: false, exporting: false, to: root)
        return initial.project
    }

    @Test func preservesOrdinarySessionAndRepeatedAppearance() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let expected = try seed(root)
        let url = root.appendingPathComponent("faber.json")
        var original = try Data(contentsOf: url)
        original.append(10)
        try original.write(to: url)
        let vm = make(root)
        try await Task.sleep(for: .milliseconds(120))
        #expect(try Data(contentsOf: url) == original)
        vm.resumeStandaloneIconMode()
        #expect(vm.project == expected)
        #expect(vm.isStandaloneIconMode)
        #expect(vm.selectedLayerID == expected.foregroundLayers.first?.id)
        for row in expected.foregroundLayers {
            #expect(vm.assets[row.assetPath]?.isEmpty == false)
        }
        vm.project.name = "Unsaved edit"
        vm.resumeStandaloneIconMode()
        #expect(vm.project.name == "Unsaved edit")
        try await Task.sleep(for: .milliseconds(120))
        #expect(try Data(contentsOf: url) == original)
        vm.scheduleSessionAutosave()
        for _ in 0..<80 {
            if try Data(contentsOf: url) != original { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let saved = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: url))
        #expect(saved.name == "Unsaved edit")
        #expect(saved.foregroundLayers == expected.foregroundLayers)
    }

    @Test(arguments: ["json", "missing-image", "damaged-image", "future-schema"])
    func corruptSessionSuppressesAutosave(problem: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var expected = try seed(root)
        let url = root.appendingPathComponent("faber.json")
        let layer = try #require(expected.foregroundLayers.first)
        let asset = root.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName).appendingPathComponent(layer.assetPath)
        switch problem {
        case "json": try Data("broken".utf8).write(to: url)
        case "missing-image": try FileManager.default.removeItem(at: asset)
        case "damaged-image": try Data("broken".utf8).write(to: asset)
        default:
            expected.schemaVersion = IconProject.currentSchemaVersion + 1
            try JSONEncoder().encode(expected).write(to: url)
        }
        let original = try Data(contentsOf: url)
        let vm = make(root)
        vm.resumeStandaloneIconMode()
        #expect(vm.errorMessage?.contains("autosave paused") == true)
        vm.editMetadata("Do not replace", bundle: false)
        vm.scheduleLiveRender()
        vm.scheduleSessionAutosave()
        try await Task.sleep(for: .milliseconds(250))
        #expect(try Data(contentsOf: url) == original)
        if problem == "missing-image" { #expect(!FileManager.default.fileExists(atPath: asset.path)) }
        if problem == "damaged-image" { #expect(try Data(contentsOf: asset) == Data("broken".utf8)) }
    }

    @Test func newDocumentCommandStaysSeparateFromStartup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = StudioViewModel(enableDebouncedIctool: false, sessionDirectoryURL: root)
        vm.resumeStandaloneIconMode()
        #expect(vm.isStandaloneIconMode && vm.project.foregroundLayers.isEmpty)
        vm.addStarterEmblem()
        vm.resumeStandaloneIconMode()
        #expect(!vm.project.foregroundLayers.isEmpty)
        vm.enterStandaloneIconMode()
        #expect(vm.project.foregroundLayers.isEmpty)
    }
}
