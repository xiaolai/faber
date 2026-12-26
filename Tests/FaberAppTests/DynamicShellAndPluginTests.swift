@testable import FaberApp
import FaberPluginHostUI
@testable import FaberIconCore
@testable import FaberPluginIconStudio
@testable import FaberPluginUICraft
import FaberProtocol
@testable import FaberStageCore
@testable import FaberStageUI
import Foundation
import SwiftUI
import Testing

private struct MockToolHeadlessPlugin: FaberPlugin {
    let manifest: BladeManifestV1

    init(id: String, displayName: String, priority: Int = 20) {
        self.manifest = BladeManifestV1(
            schemaVersion: "1.0",
            id: id,
            version: "1.0.0",
            displayName: displayName,
            transport: .init(kind: "builtin", command: [], timeoutMs: 1_000),
            match: .init(extensions: [], mediaTypes: [], priority: priority),
            anchorSchemes: [ReviewAnchorScheme.ui.rawValue],
            capabilities: .init(inspect: true, renderIR: "review-view.v1", diff: [], edit: false, scar: false, stream: false),
            quotaPolicy: .init(maxArtifactBytes: 1_024, maxFolderBytes: 4_096),
            permissions: .init(fs: "none", network: false, exec: false),
            conformanceProfiles: [],
            uiTier: .tier2Native
        )
    }

    func match(path: URL) -> FaberPluginMatchResult { .noMatch }

    func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        ReviewCheckReceiptV2(source: manifest.id, status: .skipped, blocking: 0, advisory: 0, digest: "", summary: "mock")
    }

    func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        .failure("unsupported", "mock")
    }

    func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? { nil }
}

@MainActor
private final class MockPluginUI: FaberPluginUI, MenuCommandsPlugin, ProjectSyncPlugin {
    let plugin: any FaberPlugin
    let lensID: String
    let displayName: String
    let symbolName: String
    let placement: FaberPluginPlacement
    let shortcutHint: Character?

    var sidebarRenderCount = 0
    var stageRenderCount = 0
    var inspectorRenderCount = 0
    var headerRenderCount = 0
    var syncedProjects: [(name: String, bundleID: String?, url: URL?, forceReload: Bool)] = []

    init(
        id: String = "faber.mock-tool",
        lensID: String = "mock-tool",
        displayName: String = "Mock Tool",
        symbolName: String = "sparkles",
        placement: FaberPluginPlacement = .secondaryTool,
        shortcutHint: Character? = nil,
        priority: Int = 20
    ) {
        self.plugin = MockToolHeadlessPlugin(id: id, displayName: displayName, priority: priority)
        self.lensID = lensID
        self.displayName = displayName
        self.symbolName = symbolName
        self.placement = placement
        self.shortcutHint = shortcutHint
    }

    func makeSidebarView() -> AnyView {
        sidebarRenderCount += 1
        return AnyView(Text("Mock Sidebar"))
    }

    func makeStageHeaderBar(host: FaberPluginHostActions) -> AnyView {
        headerRenderCount += 1
        return AnyView(Text("Mock Header"))
    }

    func makeStageView() -> AnyView {
        stageRenderCount += 1
        return AnyView(Text("Mock Stage"))
    }

    func makeInspectorView() -> AnyView {
        inspectorRenderCount += 1
        return AnyView(Text("Mock Inspector"))
    }

    func makeCommandSections(host: FaberPluginHostActions) -> [FaberPluginCommandSection] {
        [
            FaberPluginCommandSection(
                id: "mock.commands",
                placement: .afterToolbar,
                items: [
                    FaberPluginCommandItem(
                        id: "mock.colliding-digit",
                        title: "Colliding Assigned Digit",
                        shortcutKey: "7",
                        shortcutModifiers: .command
                    ) {},
                    FaberPluginCommandItem(
                        id: "mock.unique-action",
                        title: "Run Mock Action",
                        shortcutKey: "y",
                        shortcutModifiers: [.command, .option]
                    ) {},
                ]
            ),
        ]
    }

    func applyStartupPolicy(
        hasProject: Bool,
        restoredPendingUpdate: Bool,
        projectName: String,
        bundleIdentifier: String?,
        projectURL: URL?
    ) {
        if hasProject {
            syncedProjects.append((projectName, bundleIdentifier, projectURL, false))
        }
    }

    func syncFromHostProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL?,
        forceReload: Bool
    ) {
        syncedProjects.append((name, bundleIdentifier, projectURL, forceReload))
    }
}

@Suite("Wave D2 Host Shell Extraction & Registry-Driven Dynamic Tools")
struct DynamicShellAndPluginTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test("Synthetic MockPluginUI mounts in Tools menu and renders sidebar/stage/inspector with zero host edits")
    @MainActor
    func syntheticMockPluginMountsAndRendersDynamically() throws {
        let suite = "review.faber.tests.d2.mock-tool.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = FaberPluginUIRegistry()
        let uiCraft = UICraftPluginUI(defaults: defaults)
        let icon = IconStudioPluginUI(fixtureMode: true)
        let artifacts = ArtifactsReviewPluginUI(workbenchHost: uiCraft)
        let stage = StageStudioPluginUI()
        let mock = MockPluginUI()

        registry.register(uiCraft)
        registry.register(icon)
        registry.register(artifacts)
        registry.register(stage)
        registry.register(mock)

        let shellState = FaberWorkspaceNavigationState(defaults: defaults)
        var leftVisible = true
        var inspectorVisible = true
        let mainView = FaberMainWindowView(
            shellState: shellState,
            workbenchHost: uiCraft,
            registry: registry,
            leftSidebarVisible: Binding(get: { leftVisible }, set: { leftVisible = $0 }),
            isInspectorPresented: Binding(get: { inspectorVisible }, set: { inspectorVisible = $0 })
        )

        let menuItems = mainView.secondaryToolMenuItems()
        let mockMenuItem = try #require(menuItems.first { $0.lensID == "mock-tool" })
        #expect(mockMenuItem.displayName == "Mock Tool")
        #expect(mockMenuItem.symbolName == "sparkles")
        #expect(mockMenuItem.shortcutDigit == "7")
        #expect(!mockMenuItem.isActive)

        // Core tools keep preferred Cmd+4/5/6 slots intact.
        #expect(menuItems.first { $0.lensID == "icon" }?.shortcutDigit == "4")
        #expect(menuItems.first { $0.lensID == "artifacts" }?.shortcutDigit == "5")
        #expect(menuItems.first { $0.lensID == "stage" }?.shortcutDigit == "6")

        // Activate synthetic plugin strictly via shellState.selectLens("mock-tool").
        shellState.selectLens("mock-tool")
        let activeLabel = shellState.activeToolsMenuLabel(in: registry)
        #expect(activeLabel.title == "Mock Tool")
        #expect(activeLabel.symbol == "sparkles")
        #expect(mainView.secondaryToolMenuItems().first { $0.lensID == "mock-tool" }?.isActive == true)

        let resolvedTool = try #require(shellState.activeSecondaryPlugin(in: registry))
        _ = mainView.resolvedSidebar(activeSecondaryPlugin: resolvedTool)
        _ = mainView.resolvedStage(activeSecondaryPlugin: resolvedTool)
        _ = mainView.resolvedInspector(activeSecondaryPlugin: resolvedTool)
        _ = mainView.body

        #expect(mock.sidebarRenderCount >= 1)
        #expect(mock.headerRenderCount >= 1)
        #expect(mock.stageRenderCount >= 1)
        #expect(mock.inspectorRenderCount >= 1)
    }

    @Test("Synthetic MenuCommandsPlugin mounts cleanly inside FaberDynamicPluginCommands (closes D1 audit P1)")
    @MainActor
    func syntheticMenuCommandsPluginMountsInDynamicCommands() throws {
        let suite = "review.faber.tests.d2.menu-plugin.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = FaberPluginUIRegistry()
        let uiCraft = UICraftPluginUI(defaults: defaults)
        let icon = IconStudioPluginUI(fixtureMode: true)
        let artifacts = ArtifactsReviewPluginUI(workbenchHost: uiCraft)
        let stage = StageStudioPluginUI()
        let mock = MockPluginUI()

        registry.register(uiCraft)
        registry.register(icon)
        registry.register(artifacts)
        registry.register(stage)
        registry.register(mock)

        let secondaryChords = registry.resolvedSecondaryToolShortcuts().compactMap { entry in
            entry.digit.map { FaberShortcutChord(key: KeyEquivalent($0), modifiers: .command) }
        }
        let reservedChords = Set(
            uiCraft.availableLensDescriptors.map {
                FaberShortcutChord(key: KeyEquivalent($0.shortcutDigit), modifiers: .command)
            } + secondaryChords
        )
        let host = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {},
            activeLensID: { "mock-tool" },
            activeWorkspaceID: { "workbench" }
        )

        let sections = FaberDynamicPluginCommands.resolvedSections(
            reservedLensChords: reservedChords,
            hostActions: host,
            registry: registry
        )
        let mockSection = try #require(sections.first { $0.id == "faber.mock-tool::mock.commands" })
        let colliding = try #require(mockSection.items.first { $0.id == "mock.colliding-digit" })
        let unique = try #require(mockSection.items.first { $0.id == "mock.unique-action" })
        #expect(colliding.shortcutKey == nil)
        #expect(unique.shortcutKey == "y")
        #expect(unique.shortcutModifiers == [.command, .option])

        let commands = FaberDynamicPluginCommands(
            activeWorkspaceID: "workbench",
            activeLensID: "mock-tool",
            reservedLensChords: reservedChords,
            hostActions: host,
            registry: registry
        )
        _ = commands.body
    }

    @Test("FABER_OPEN_LENS and FABER_UNIVERSAL_SCENE resolve strictly via FaberPluginUIRegistry")
    @MainActor
    func launchEnvironmentUsesRegistryLookup() throws {
        let suite = "review.faber.tests.d2.env.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = FaberPluginUIRegistry()
        let uiCraft = UICraftPluginUI(defaults: defaults)
        let icon = IconStudioPluginUI(fixtureMode: true)
        let artifacts = ArtifactsReviewPluginUI(workbenchHost: uiCraft)
        let stage = StageStudioPluginUI()
        let mock = MockPluginUI()
        registry.register(uiCraft)
        registry.register(icon)
        registry.register(artifacts)
        registry.register(stage)
        registry.register(mock)

        for expected in ["artifacts", "icon", "stage", "mock-tool"] {
            let state = FaberWorkspaceNavigationState(defaults: defaults)
            let mounted = state.applyLaunchEnvironment(["FABER_OPEN_LENS": expected], registry: registry)
            #expect(mounted?.lensID == expected)
            #expect(state.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID)
            #expect(state.activeLensID == expected)
        }

        let sceneState = FaberWorkspaceNavigationState(defaults: defaults)
        let sceneMounted = sceneState.applyLaunchEnvironment(["FABER_UNIVERSAL_SCENE": "demo"], registry: registry)
        #expect(sceneMounted?.lensID == "artifacts")
        #expect(sceneState.activeLensID == "artifacts")

        let unknownState = FaberWorkspaceNavigationState(defaults: defaults)
        let unknownMounted = unknownState.applyLaunchEnvironment(["FABER_OPEN_LENS": "nonexistent"], registry: registry)
        #expect(unknownMounted == nil)
        #expect(unknownState.activeLensID == "focus")
    }

    @Test("ProjectSyncPlugin fan-out dispatches host project switches to StageStudioPluginUI and synthetic plugins")
    @MainActor
    func projectSyncFanOutReachesStageAndSyntheticPlugins() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-d2-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let stageMock = FaberStageDemoCatalog.healthStudioDocument()
        let stageMockURL = tmp.appendingPathComponent("stage.mock.json")
        try StageDocumentLoader.encode(stageMock).write(to: stageMockURL, options: .atomic)
        let manifestURL = tmp.appendingPathComponent("faber.yaml")
        try Data("""
        version: 1
        project:
          id: sync-demo
          name: Sync Demo
        targets:
          macosMain:
            platform: macos
            app: "com.example.sync"
            posture: desktop
            viewport: [1280, 800]
        routes:
          home:
            title: "Home"
            macosMain: { open: "sync://home" }
        """.utf8).write(to: manifestURL)

        let suite = "review.faber.tests.d2.sync.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = FaberPluginUIRegistry()
        let uiCraft = UICraftPluginUI(defaults: defaults)
        let stage = StageStudioPluginUI()
        let mock = MockPluginUI()
        registry.register(uiCraft)
        registry.register(stage)
        registry.register(mock)

        uiCraft.onHostProjectChanged = { name, bundleID, projectURL, forceReload in
            for plugin in registry.allPlugins() {
                (plugin as? any ProjectSyncPlugin)?.syncFromHostProject(
                    name: name,
                    bundleIdentifier: bundleID,
                    projectURL: projectURL,
                    forceReload: forceReload
                )
            }
        }

        uiCraft.applyProjectSwitch(
            url: manifestURL,
            workspace: nil,
            lens: nil,
            requestSeq: nil,
            fromExternal: false
        )

        #expect(stage.viewModel.statusNote == "Loaded stage.mock.json")
        #expect(mock.syncedProjects.count == 1)
        #expect(mock.syncedProjects[0].name == "Sync Demo")
        #expect(mock.syncedProjects[0].forceReload == true)
    }

    @Test("FaberPluginUICraft no longer owns FaberMainWindowView or FaberWorkspaceNavigationState")
    func shellExtractedOutOfUICraft() throws {
        let uiCraftPath = Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/UICraftPluginUI.swift")
        let uiCraftSource = try String(contentsOf: uiCraftPath, encoding: .utf8)
        #expect(!uiCraftSource.contains("struct FaberMainWindowView"))
        #expect(!uiCraftSource.contains("class FaberWorkspaceNavigationState"))

        let shellDir = Self.repoRoot.appendingPathComponent("Sources/FaberApp/Shell")
        let files = try FileManager.default.contentsOfDirectory(at: shellDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 3)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let codeOnly = text
                .components(separatedBy: .newlines)
                .filter { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("/*") && !trimmed.hasPrefix("*")
                }
                .joined(separator: "\n")
            #expect(codeOnly.range(of: #"\bimport\s+FaberPluginUICraft\b"#, options: .regularExpression) == nil, "Forbidden import in \(file.lastPathComponent)")
        }
    }
}
