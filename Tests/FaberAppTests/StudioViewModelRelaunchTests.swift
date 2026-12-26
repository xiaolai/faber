import FaberCore
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@MainActor
struct StudioViewModelRelaunchTests {
    private func make(_ root: URL) -> StudioViewModel {
        StudioViewModel(enableDebouncedIctool: false, enableSessionAutosave: true,
                        sessionAutosaveDebounceNanoseconds: 0, sessionDirectoryURL: root)
    }

    private func seed(_ root: URL) throws -> IconProject {
        let initial = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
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
        #expect(vm.isStandaloneIconMode && vm.project.foregroundLayers.isEmpty)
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

    @Test func explicitNewBeforeFirstAppearanceProtectsDiskAndEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("faber.json")
        let bytes = Data("broken".utf8)
        try bytes.write(to: file)
        let vm = make(root)
        vm.enterStandaloneIconMode()
        vm.addStarterEmblem()
        let edited = vm.project
        // Yield past the autosave debounce window BEFORE first appearance to prove
        // pre-appearance edits cannot overwrite the corrupt on-disk session.
        try await Task.sleep(for: .milliseconds(250))
        #expect(try Data(contentsOf: file) == bytes)
        vm.resumeStandaloneIconMode()
        #expect(vm.project == edited)
        #expect(vm.errorMessage?.contains("autosave paused") == true)
        try await Task.sleep(for: .milliseconds(250))
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func unhydratedComparisonBoardPreservesPersistedItemsBeforeFirstLoad() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let vm1 = make(root)
        let savedItem = IconCompareRecord(
            id: UUID(),
            title: "Saved CLI Icon",
            subtitle: "Persisted",
            pixelWidth: 512,
            pixelHeight: 512,
            kind: .importedFile,
            sourcePath: nil,
            isPinned: true
        )
        var initialState = IconCompareBoardState()
        initialState.items = [savedItem]
        initialState.density = IconCompareLayoutDensity.compact.rawValue
        try IconComparisonBoard.saveState(initialState, to: vm1.comparisonBoardStateURL)

        let vm2 = make(root)
        // Mutating before an explicit load must hydrate persisted state rather than overwriting it.
        vm2.compareBackdrop = .dark
        let persisted = try IconComparisonBoard.loadState(from: vm2.comparisonBoardStateURL)
        #expect(persisted.items.contains(where: { $0.id == savedItem.id }))
        #expect(persisted.backdrop == IconCompareBackdrop.dark.rawValue)

        let vm3 = make(root)
        vm3.resumeStandaloneIconMode()
        #expect(vm3.comparisonItems.contains(where: { $0.id == savedItem.id }))
    }

    @Test func explicitNewCancelsEarlierSaveAndSurvivesAppearance() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = IconWorkspace(project: IconProject(name: "Old"), assets: [:], neutral: .crispWhiteBase)
        workspace.scheduleAutosave(to: root, delay: 10_000_000) { _ in Issue.record("Unexpected autosave") }
        workspace.enterStandaloneIconMode()
        workspace.editMetadata("Unsaved", bundle: false)
        #expect(!workspace.resumeStandalone(from: root))
        #expect(workspace.project.name == "Unsaved")
        try await Task.sleep(for: .milliseconds(150))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("faber.json").path))
    }

    @Test func danglingDirectoryBlocksWritesAndRecoveryUnlocks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent("studio", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: root.appendingPathComponent("missing"))
        let workspace = IconWorkspace(project: IconProject(name: "Old"), assets: [:], neutral: .crispWhiteBase)
        _ = workspace.resumeStandalone(from: directory)
        #expect(workspace.sessionIssue != nil)
        #expect(!workspace.sessionWritable(enabled: true, previewOnly: false))
        let recovery = root.appendingPathComponent("backup")
        let expected = try seed(root)
        let snapshot = make(root)
        snapshot.resumeStandaloneIconMode()
        try IconSession.save(project: expected, assets: snapshot.assets, hidden: [], recovery: true,
                             exporting: false, to: recovery)
        #expect(try workspace.recover(from: recovery, allowSamePID: true))
        #expect(workspace.sessionIssue == nil)
        #expect(workspace.sessionWritable(enabled: true, previewOnly: false))
        #expect(workspace.project == expected)
    }
}
