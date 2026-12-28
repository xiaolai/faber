@testable import FaberApp
import FaberCore
@testable import FaberIconCore
import FaberPluginHostUI
@testable import FaberPluginIconStudio
@testable import FaberPluginUICraft
import FaberProtocol
@testable import FaberStageCore
import FaberStageRenderer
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

    @Test("Synthetic MockPluginUI mounts via makeShellColumns() and suppresses stale trailing toolbar controls")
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
        FaberAppShellWiring.bind(workbenchHost: uiCraft, shellState: shellState, registry: registry)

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

        // Invoke the single makeShellColumns() tuple factory consumed by FaberMainWindowView.body.
        let columns = mainView.makeShellColumns()
        _ = columns
        #expect(mock.sidebarRenderCount == 1)
        #expect(mock.headerRenderCount == 1)
        #expect(mock.stageRenderCount == 1)
        #expect(mock.inspectorRenderCount == 1)

        // Secondary tool must NOT inherit stale trailing toolbar items (e.g. Review/Browser Notes).
        let pngURL = FileManager.default.temporaryDirectory.appendingPathComponent("faber-d2-\(UUID().uuidString).png")
        try Data([137, 80, 78, 71]).write(to: pngURL)
        defer { try? FileManager.default.removeItem(at: pngURL) }
        uiCraft.viewModel.pngReview = PNGReviewSession(file: pngURL, daemon: uiCraft.viewModel.daemonClient, enableReview: false)
        // Re-select mock tool so secondary remains active even with host PNG state present.
        shellState.selectLens("mock-tool")
        let secondaryTrailing = mainView.resolvedTrailingToolbar(activeSecondaryPlugin: mock)
        let primaryTrailing = mainView.resolvedTrailingToolbar(activeSecondaryPlugin: nil)
        #expect(String(describing: secondaryTrailing).contains("EmptyView"))
        #expect(!String(describing: primaryTrailing).contains("EmptyView"))
    }

    @Test("Synthetic MenuCommandsPlugin resolves inside FaberDynamicPluginCommands with collision safety (closes D1 audit P1)")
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

        // Note: headless Swift Testing verifies resolver output and SwiftUI Commands construction;
        // live NSMenu rendering is covered by remote GUI smoke tests.
        let commands = FaberDynamicPluginCommands(
            activeWorkspaceID: "workbench",
            activeLensID: "mock-tool",
            reservedLensChords: reservedChords,
            hostActions: host,
            registry: registry
        )
        _ = commands.body
    }

    @Test("FABER_OPEN_LENS resolves secondary plugins and core lenses symmetrically and keeps bidirectional sync")
    @MainActor
    func launchEnvironmentAndBidirectionalLensSync() throws {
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
            let outcome = state.applyLaunchEnvironment(["FABER_OPEN_LENS": expected], registry: registry)
            guard case .secondaryPlugin(let mounted) = outcome else {
                Issue.record("Expected .secondaryPlugin for \(expected)")
                continue
            }
            #expect(mounted.lensID == expected)
            #expect(state.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID)
            #expect(state.activeLensID == expected)
        }

        // Core lens launch requests sync both shell state AND workbenchHost.activeLensID.
        for coreLens in ["compare", "review", "focus"] {
            let state = FaberWorkspaceNavigationState(defaults: defaults)
            FaberAppShellWiring.bind(workbenchHost: uiCraft, shellState: state, registry: registry)
            let outcome = state.applyLaunchEnvironment(["FABER_OPEN_LENS": coreLens], registry: registry)
            guard case .coreLens(let lensID) = outcome else {
                Issue.record("Expected .coreLens for \(coreLens)")
                continue
            }
            uiCraft.selectLensID(lensID)
            #expect(state.activeLensID == coreLens)
            #expect(uiCraft.activeLensID == coreLens)
        }

        // Reverse sync: Workbench-driven transitions (e.g., Review -> Focus) update shellState.
        let syncState = FaberWorkspaceNavigationState(defaults: defaults)
        FaberAppShellWiring.bind(workbenchHost: uiCraft, shellState: syncState, registry: registry)
        uiCraft.viewModel.activeLens = .review
        #expect(syncState.activeLensID == "review")
        uiCraft.viewModel.activeLens = .focus
        #expect(syncState.activeLensID == "focus")

        // Delayed core-lens transition must NOT displace an active secondary tool plugin.
        let secondaryGuardState = FaberWorkspaceNavigationState(defaults: defaults)
        FaberAppShellWiring.bind(workbenchHost: uiCraft, shellState: secondaryGuardState, registry: registry)
        secondaryGuardState.selectLens("stage")
        uiCraft.viewModel.activeLens = .compare
        #expect(secondaryGuardState.activeLensID == "stage")

        let sceneState = FaberWorkspaceNavigationState(defaults: defaults)
        if case .secondaryPlugin(let sceneMounted) = sceneState.applyLaunchEnvironment(["FABER_UNIVERSAL_SCENE": "demo"], registry: registry) {
            #expect(sceneMounted.lensID == "artifacts")
        } else {
            Issue.record("Expected .secondaryPlugin(artifacts) for FABER_UNIVERSAL_SCENE")
        }
        #expect(sceneState.activeLensID == "artifacts")

        let unknownState = FaberWorkspaceNavigationState(defaults: defaults)
        let unknownOutcome = unknownState.applyLaunchEnvironment(["FABER_OPEN_LENS": "nonexistent"], registry: registry)
        if case .none = unknownOutcome {
            #expect(unknownState.activeLensID == "focus")
        } else {
            Issue.record("Expected .none for unknown FABER_OPEN_LENS")
        }
    }

    @Test("Production FaberAppShellWiring dispatches ProjectSyncPlugin and persists valid state from secondary lenses")
    @MainActor
    func projectSyncFanOutAndStatePersistenceFromSecondaryLens() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-d2-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let stateURL = tmp.appendingPathComponent(WorkbenchStateStore.fileName)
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
        uiCraft.viewModel.workbenchStateURL = stateURL
        let stage = StageStudioPluginUI()
        let mock = MockPluginUI()
        registry.register(uiCraft)
        registry.register(stage)
        registry.register(mock)

        let shellState = FaberWorkspaceNavigationState(defaults: defaults)
        FaberAppShellWiring.bind(workbenchHost: uiCraft, shellState: shellState, registry: registry)

        // Open project while a synthetic secondary lens is active: falls back to current core lens ("compare").
        uiCraft.viewModel.activeLens = .compare
        shellState.selectLens("mock-tool")
        WorkbenchStateStore.withProfileStateOverride(stateURL) {
            uiCraft.applyProjectSwitch(
                url: manifestURL,
                workspace: nil,
                lens: nil,
                requestSeq: nil,
                fromExternal: false
            )
        }

        #expect(stage.viewModel.statusNote == "Loaded stage.mock.json")
        let firstSync = try #require(mock.syncedProjects.first)
        #expect(mock.syncedProjects.count == 1)
        #expect(firstSync.name == "Sync Demo")
        #expect(firstSync.forceReload == true)

        let persisted = try #require(try WorkbenchStateStore.readIfPresent(from: stateURL))
        #expect(persisted.projectName == "Sync Demo")
        #expect(persisted.lens == "compare")

        // Supported secondary lens ("icon") persists unchanged.
        shellState.selectLens("icon")
        WorkbenchStateStore.withProfileStateOverride(stateURL) {
            uiCraft.applyProjectSwitch(
                url: manifestURL,
                workspace: nil,
                lens: nil,
                requestSeq: nil,
                fromExternal: false
            )
        }
        let persistedIcon = try #require(try WorkbenchStateStore.readIfPresent(from: stateURL))
        #expect(persistedIcon.lens == "icon")
    }

    @Test("ArtifactsReviewPluginUI mounts shared sidebar packet list, hides duplicate picker, isolates inspector, and resets per project")
    @MainActor
    func artifactsWrapperIsolatesChromeAndProjectIdentity() throws {
        let suite = "review.faber.tests.d2.artifacts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let uiCraft = UICraftPluginUI(defaults: defaults)
        var currentProject: URL? = URL(fileURLWithPath: "/tmp/project-a")
        let artifacts = ArtifactsReviewPluginUI(
            transportProvider: { uiCraft.reviewV2Transport },
            projectURLProvider: { currentProject },
            hostSidebarProvider: { AnyView(Text("Host Sidebar")) },
            hostInspectorProvider: { AnyView(Text("Host Inspector")) }
        )

        #expect(artifacts is any ProjectSyncPlugin)
        #expect(ArtifactsReviewPluginUI.stageShowsPacketPicker == false)
        let sidebarA = String(describing: artifacts.makeSidebarView())
        let modelA = artifacts.modelStore.model
        let keyA = artifacts.modelStore.projectKey
        #expect(!sidebarA.contains("EmptyView"))
        #expect(!sidebarA.contains("Host Sidebar"))
        #expect(sidebarA.contains("project-a"))
        #expect(String(describing: artifacts.makeInspectorView()).contains("EmptyView"))

        let stageA = String(describing: artifacts.makeStageView())
        #expect(stageA.contains("project-a"))
        #expect(artifacts.modelStore.model === modelA)
        #expect(artifacts.modelStore.projectKey == keyA)

        // Populating the shared model exposes the same packet list & selection across sidebar and stage.
        let pkt = ReviewPacketV2(
            packetId: "pkt_shared_1",
            outputId: "out_shared_1",
            revisionId: "rev_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            slot: "main",
            round: 1,
            sourceRef: ReviewArtifactRef(digest: String(repeating: "a", count: 64), mediaType: "text/markdown", bytes: 42),
            sourceTitle: "Shared.md"
        )
        modelA.packets = [pkt]
        modelA.selectedPacketId = pkt.packetId
        let sidebarView = UniversalReviewSidebarView(model: modelA)
        let stageView = UniversalReviewView(model: modelA, showsPacketPicker: ArtifactsReviewPluginUI.stageShowsPacketPicker)
        #expect(sidebarView.model === stageView.model)
        #expect(stageView.showsPacketPicker == false)
        #expect(sidebarView.model.activePacket?.packetId == "pkt_shared_1")

        // Switching projects resets the shared @Observable model and updates both sidebar & stage IDs.
        currentProject = URL(fileURLWithPath: "/tmp/project-b")
        let stageB = String(describing: artifacts.makeStageView())
        let sidebarB = String(describing: artifacts.makeSidebarView())
        #expect(stageB.contains("project-b"))
        #expect(sidebarB.contains("project-b"))
        #expect(stageA != stageB)
        #expect(sidebarA != sidebarB)
        #expect(artifacts.modelStore.model !== modelA)
        #expect(artifacts.modelStore.model.projectRootURL?.path == "/tmp/project-b")

        // ProjectSyncPlugin fan-out also resets the shared model even before views re-evaluate.
        let modelB = artifacts.modelStore.model
        let projectC = URL(fileURLWithPath: "/tmp/project-c")
        artifacts.syncFromHostProject(
            name: "Project C",
            bundleIdentifier: nil,
            projectURL: projectC,
            forceReload: true
        )
        #expect(artifacts.modelStore.model !== modelB)
        #expect(artifacts.modelStore.projectKey == projectC.standardizedFileURL.path)
        #expect(artifacts.modelStore.model.projectRootURL?.path == projectC.path)
    }

    @Test("StageStudioLayout enforces readable minimum width for multi-column Stage previews")
    func stageStudioLayoutMinimumWidths() {
        let doc = FaberStageDemoCatalog.healthStudioDocument()
        let variantA = doc.variants.first { $0.id == "A" }!
        let variantB = doc.variants.first { $0.id == "B" }!
        let variantC = doc.variants.first { $0.id == "C" }!

        #expect(StageStudioLayout.minimumPreviewWidth(for: variantA) == FaberStageTokens.embeddedPreviewMinWidth)
        #expect(StageStudioLayout.effectivePreviewWidth(for: variantA, availableWidth: 762) == FaberStageTokens.embeddedPreviewMinWidth)
        #expect(StageStudioLayout.effectivePreviewWidth(for: variantA, availableWidth: 1400) == 1400)
        #expect(StageStudioLayout.minimumPreviewWidth(for: variantB) == FaberStageTokens.embeddedPreviewMinWidth)
        #expect(StageStudioLayout.minimumPreviewWidth(for: variantC) == nil)
        #expect(StageStudioLayout.effectivePreviewWidth(for: variantC, availableWidth: 762) == 762)
        #expect(FaberStageTokens.metricCardMinWidth >= 140)
        #expect(FaberStageTokens.metricValueMinScaleFactor > 0 && FaberStageTokens.metricValueMinScaleFactor <= 1)

        let nestedSplit = StageNode(
            id: "nested-split",
            kind: .navigationSplit,
            children: [
                StageNode(id: "nested-sidebar", kind: .sidebar, title: "Side"),
                StageNode(id: "nested-detail", kind: .detail, title: "Detail"),
            ]
        )
        let wrappedVariant = StageVariant(
            id: "N",
            label: "Nested Split",
            summary: "Split wrapped inside vstack/scroll",
            root: StageNode(
                id: "outer-vstack",
                kind: .vstack,
                children: [
                    StageNode(
                        id: "inner-scroll",
                        kind: .scroll,
                        children: [nestedSplit]
                    ),
                ]
            )
        )
        #expect(StageStudioLayout.minimumPreviewWidth(for: wrappedVariant) == FaberStageTokens.embeddedPreviewMinWidth)
        #expect(StageStudioLayout.effectivePreviewWidth(for: wrappedVariant, availableWidth: 762) == FaberStageTokens.embeddedPreviewMinWidth)

        let standaloneRenderer = FaberStageSwiftUIRenderer(document: doc, variant: variantA, liveControls: true)
        let embeddedRenderer = FaberStageSwiftUIRenderer(document: doc, variant: wrappedVariant, liveControls: true, embeddedInSplitView: true)
        #expect(standaloneRenderer.embeddedInSplitView == false)
        #expect(embeddedRenderer.embeddedInSplitView == true)
    }

    @Test("IconComparisonBoard decodes SVG headlessly without AppKit fallback registration")
    func iconComparisonBoardHeadlessSVGFallback() throws {
        let svgURL = FileManager.default.temporaryDirectory.appendingPathComponent("faber-d3-svg-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: svgURL) }
        try Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 64 64">
          <rect x="8" y="8" width="48" height="48" fill="#3366ff"/>
        </svg>
        """.utf8).write(to: svgURL)

        let decoded = try #require(IconComparisonBoard.decodeImage(from: svgURL, useFallbackDecoder: false))
        #expect(decoded.width == 512)
        #expect(decoded.height == 512)

        // Blank SVG with no painted pixels must be rejected rather than returning a transparent tile.
        let blankSVG = FileManager.default.temporaryDirectory.appendingPathComponent("faber-d3-blank-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: blankSVG) }
        try Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="64" viewBox="0 0 64 64">
          <rect x="8" y="8" width="48" height="48" fill="none"/>
        </svg>
        """.utf8).write(to: blankSVG)
        #expect(IconComparisonBoard.decodeImage(from: blankSVG, useFallbackDecoder: false) == nil)
    }

    @Test("FaberPluginUICraft target holds zero shell declarations; FaberApp/Shell owns both with zero UICraft imports")
    func shellExtractedOutOfUICraft() throws {
        let uiCraftDir = Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft")
        let uiCraftEnum = try #require(FileManager.default.enumerator(at: uiCraftDir, includingPropertiesForKeys: nil))
        var uiCraftCount = 0
        for case let file as URL in uiCraftEnum where file.pathExtension == "swift" {
            uiCraftCount += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(!text.contains("struct FaberMainWindowView"), "Found FaberMainWindowView in \(file.lastPathComponent)")
            #expect(!text.contains("class FaberWorkspaceNavigationState"), "Found FaberWorkspaceNavigationState in \(file.lastPathComponent)")
        }
        #expect(uiCraftCount > 0)

        let shellDir = Self.repoRoot.appendingPathComponent("Sources/FaberApp/Shell")
        let files = try FileManager.default.contentsOfDirectory(at: shellDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 3)
        var foundMainWindow = false
        var foundNavState = false
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            if text.contains("struct FaberMainWindowView") { foundMainWindow = true }
            if text.contains("class FaberWorkspaceNavigationState") { foundNavState = true }
            let codeOnly = text
                .components(separatedBy: .newlines)
                .filter { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    return !trimmed.hasPrefix("//") && !trimmed.hasPrefix("/*") && !trimmed.hasPrefix("*")
                }
                .joined(separator: "\n")
            #expect(codeOnly.range(of: #"\bimport\s+FaberPluginUICraft\b"#, options: .regularExpression) == nil, "Forbidden import in \(file.lastPathComponent)")
        }
        #expect(foundMainWindow)
        #expect(foundNavState)
    }
}
