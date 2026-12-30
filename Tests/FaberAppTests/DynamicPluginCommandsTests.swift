@testable import FaberApp
import FaberPluginHostUI
@testable import FaberIconCore
@testable import FaberPluginIconStudio
@testable import FaberPluginUICraft
import FaberProtocol
@testable import FaberStageCore
@testable import FaberStageUI
import Foundation
import os
import SwiftUI
import Testing

private struct SyntheticHeadlessPlugin: FaberPlugin {
    let manifest: BladeManifestV1

    init(id: String, priority: Int) {
        self.manifest = BladeManifestV1(
            schemaVersion: "1.0",
            id: id,
            version: "1.0.0",
            displayName: id,
            transport: .init(kind: "stdio-jsonrpc", command: ["true"], timeoutMs: 1_000),
            match: .init(extensions: [".bin"], mediaTypes: ["application/octet-stream"], priority: priority),
            anchorSchemes: [ReviewAnchorScheme.ui.rawValue],
            capabilities: .init(inspect: true, renderIR: "review-view.v1", diff: [], edit: false, scar: false, stream: false),
            quotaPolicy: .init(maxArtifactBytes: 1_024, maxFolderBytes: 4_096),
            permissions: .init(fs: "none", network: false, exec: false),
            conformanceProfiles: [],
            uiTier: .tier0IR
        )
    }

    func match(path: URL) -> FaberPluginMatchResult { .noMatch }

    func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        ReviewCheckReceiptV2(source: id, status: .skipped, blocking: 0, advisory: 0, digest: "", summary: "synthetic")
    }

    func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        .failure("unsupported", "synthetic")
    }

    func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? { nil }
}

@MainActor
private final class SyntheticMenuPluginUI: FaberPluginUI, MenuCommandsPlugin {
    let plugin: any FaberPlugin
    let lensID: String
    let displayName: String
    let symbolName: String = "puzzlepiece.extension"
    let placement: FaberPluginPlacement = .secondaryTool
    let shortcutHint: Character? = nil
    private let sectionID: String
    private let sectionItems: [FaberPluginCommandItem]

    init(
        id: String,
        lensID: String,
        priority: Int,
        sectionID: String? = nil,
        items: [FaberPluginCommandItem]
    ) {
        self.plugin = SyntheticHeadlessPlugin(id: id, priority: priority)
        self.lensID = lensID
        self.displayName = id
        self.sectionID = sectionID ?? "\(id).commands"
        self.sectionItems = items
    }

    func makeSidebarView() -> AnyView { AnyView(EmptyView()) }
    func makeStageView() -> AnyView { AnyView(EmptyView()) }
    func makeInspectorView() -> AnyView { AnyView(EmptyView()) }

    func makeCommandSections(host: FaberPluginHostActions) -> [FaberPluginCommandSection] {
        [
            FaberPluginCommandSection(
                id: sectionID,
                placement: .afterToolbar,
                items: sectionItems
            ),
        ]
    }
}

@Suite("Wave D1 Dynamic Plugin Commands & Lean FaberPluginUI")
struct DynamicPluginCommandsTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test("FaberDynamicPluginCommands auto-mounts StageStudioPluginUI alongside IconStudioPluginUI")
    @MainActor
    func mountsStageAndIconCommandSections() throws {
        let suite = "review.faber.tests.d1.mount.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = FaberPluginUIRegistry()
        let iconPlugin = IconStudioPluginUI(fixtureMode: true)
        let uiCraft = UICraftPluginUI(defaults: defaults)
        let stagePlugin = StageStudioPluginUI()
        registry.register(iconPlugin)
        registry.register(uiCraft)
        registry.register(stagePlugin)

        var activatedLens: String?
        var switchedToWorkbench = false
        var activeLens = "focus"
        var activeWorkspace = "workbench"
        let host = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { activatedLens = $0 },
            switchToWorkbenchMode: { switchedToWorkbench = true },
            activeLensID: { activeLens },
            activeWorkspaceID: { activeWorkspace }
        )

        let focusSections = FaberDynamicPluginCommands.resolvedSections(
            reservedLensChords: Set(uiCraft.availableLensDescriptors.map { FaberShortcutChord(key: KeyEquivalent($0.shortcutDigit), modifiers: .command) }),
            hostActions: host,
            registry: registry
        )
        let sectionIDs = focusSections.map(\.id)
        #expect(sectionIDs.contains("faber.icon-asset::faber.icon-asset.file"))
        #expect(sectionIDs.contains("faber.icon-asset::faber.icon-asset.view"))
        #expect(sectionIDs.contains("faber.stage-mock::faber.stage-mock.commands"))

        let focusStageSection = try #require(focusSections.first { $0.id == "faber.stage-mock::faber.stage-mock.commands" })
        #expect(focusStageSection.placement == .afterToolbar)

        let openItem = try #require(focusStageSection.items.first { $0.id == "stage.open-lens" })
        let focusToggleItem = try #require(focusStageSection.items.first { $0.id == "stage.toggle-export-preview" })
        #expect(openItem.shortcutKey == nil)
        #expect(!openItem.isDisabled)
        #expect(focusToggleItem.shortcutKey == nil)
        #expect(focusToggleItem.isDisabled)

        if case .button(let openAction) = openItem.kind {
            openAction()
        } else {
            Issue.record("stage.open-lens must be a button command")
        }
        #expect(switchedToWorkbench)
        #expect(activatedLens == StageStudioPlugin.lensID)

        // Outside Stage lens, invoking the toggle guard must not mutate hidden state.
        let beforeFocusToggle = stagePlugin.viewModel.showExportPreview
        if case .button(let focusToggleAction) = focusToggleItem.kind {
            focusToggleAction()
        }
        #expect(stagePlugin.viewModel.showExportPreview == beforeFocusToggle)

        // Inside Workbench/Stage lens, export preview toggle is enabled and mutates state.
        activeLens = StageStudioPlugin.lensID
        activeWorkspace = "workbench"
        let stageSections = FaberDynamicPluginCommands.resolvedSections(
            reservedLensChords: Set(uiCraft.availableLensDescriptors.map { FaberShortcutChord(key: KeyEquivalent($0.shortcutDigit), modifiers: .command) }),
            hostActions: host,
            registry: registry
        )
        let activeStageSection = try #require(stageSections.first { $0.id == "faber.stage-mock::faber.stage-mock.commands" })
        let activeToggleItem = try #require(activeStageSection.items.first { $0.id == "stage.toggle-export-preview" })
        #expect(!activeToggleItem.isDisabled)
        if case .button(let toggleAction) = activeToggleItem.kind {
            toggleAction()
        } else {
            Issue.record("stage.toggle-export-preview must be a button command")
        }
        #expect(stagePlugin.viewModel.showExportPreview == !beforeFocusToggle)
    }

    @Test("Shortcut collision guard enforces implicit Shift, host precedence, priority order, and namespaced section IDs")
    @MainActor
    func resolvesShortcutCollisionsDeterministically() throws {
        let suite = "review.faber.tests.d1.collision.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let registry = FaberPluginUIRegistry()
        let iconPlugin = IconStudioPluginUI(fixtureMode: true)
        let uiCraft = UICraftPluginUI(defaults: defaults)
        // Deliberately register lower-priority plugin with lexically earlier ID BEFORE higher-priority plugins.
        let lowPlugin = SyntheticMenuPluginUI(
            id: "faber.aaa.low",
            lensID: "aaa-low",
            priority: 10,
            items: [
                FaberPluginCommandItem(id: "low.host-open-lower", title: "Lower Open", shortcutKey: "o", shortcutModifiers: .command) {},
                FaberPluginCommandItem(id: "low.host-open-upper", title: "Upper O (Cmd+Shift+O)", shortcutKey: "O", shortcutModifiers: .command) {},
                FaberPluginCommandItem(id: "low.host-health-upper", title: "Upper D (Cmd+Shift+D)", shortcutKey: "D", shortcutModifiers: .command) {},
                FaberPluginCommandItem(id: "low.host-icon", title: "Host Icon Lens", shortcutKey: "i", shortcutModifiers: [.command, .shift]) {},
                FaberPluginCommandItem(id: "low.cmd-i-only", title: "Cmd+I Distinct", shortcutKey: "i", shortcutModifiers: .command) {},
                FaberPluginCommandItem(id: "low.extra-reserved", title: "Extra Reserved", shortcutKey: "7", shortcutModifiers: .command) {},
                FaberPluginCommandItem(id: "low.plugin-export", title: "Lower Export", shortcutKey: "e", shortcutModifiers: .command) {},
                FaberPluginCommandItem(id: "low.vs-disabled", title: "Beats Disabled Keyed", shortcutKey: "m", shortcutModifiers: [.command, .option]) {},
                FaberPluginCommandItem(id: "low.vs-priority", title: "Loses To High Priority", shortcutKey: "j", shortcutModifiers: [.command, .option]) {},
                FaberPluginCommandItem(id: "low.tie-loser", title: "Equal Priority Loser", shortcutKey: "l", shortcutModifiers: [.command, .option]) {},
                FaberPluginCommandItem(id: "low.unique", title: "Unique Shortcut", shortcutKey: "k", shortcutModifiers: [.command, .option]) {},
            ]
        )
        let highPlugin = SyntheticMenuPluginUI(
            id: "faber.zzz.high",
            lensID: "zzz-high",
            priority: 200,
            items: [
                FaberPluginCommandItem(id: "high.disabled-keyed", title: "Disabled With Key", shortcutKey: "m", shortcutModifiers: [.command, .option], isDisabled: true) {},
                FaberPluginCommandItem(id: "high.enabled-keyed", title: "High Priority Key", shortcutKey: "j", shortcutModifiers: [.command, .option]) {},
            ]
        )
        let tieWinner = SyntheticMenuPluginUI(
            id: "faber.000.tie",
            lensID: "tie-win",
            priority: 10,
            items: [
                FaberPluginCommandItem(id: "tie.winner", title: "Equal Priority Winner", shortcutKey: "l", shortcutModifiers: [.command, .option]) {},
            ]
        )
        let duplicateSectionA = SyntheticMenuPluginUI(
            id: "faber.dup.a",
            lensID: "dup-a",
            priority: 50,
            sectionID: "tools",
            items: [FaberPluginCommandItem(id: "dup.a", title: "Dup A") {}]
        )
        let duplicateSectionB = SyntheticMenuPluginUI(
            id: "faber.dup.b",
            lensID: "dup-b",
            priority: 40,
            sectionID: "tools",
            items: [FaberPluginCommandItem(id: "dup.b", title: "Dup B") {}]
        )

        registry.register(lowPlugin)
        registry.register(tieWinner)
        registry.register(duplicateSectionB)
        registry.register(duplicateSectionA)
        registry.register(iconPlugin)
        registry.register(uiCraft)
        registry.register(highPlugin)

        let host = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {},
            activeLensID: { "focus" },
            activeWorkspaceID: { "workbench" }
        )

        let sections = FaberPluginCommandResolver.resolveSections(
            from: registry.allPlugins(),
            host: host,
            additionalReservedChords: [FaberShortcutChord(key: "7", modifiers: .command)]
        )
        // Namespaced section IDs are strictly unique even when plugins declare identical local IDs ("tools").
        #expect(Set(sections.map(\.id)).count == sections.count)
        #expect(sections.contains { $0.id == "faber.dup.a::tools" })
        #expect(sections.contains { $0.id == "faber.dup.b::tools" })

        let lowItems = try #require(sections.first { $0.id == "faber.aaa.low::faber.aaa.low.commands" }).items
        let lowHostOpen = try #require(lowItems.first { $0.id == "low.host-open-lower" })
        let lowUpperO = try #require(lowItems.first { $0.id == "low.host-open-upper" })
        let lowUpperD = try #require(lowItems.first { $0.id == "low.host-health-upper" })
        let lowHostIcon = try #require(lowItems.first { $0.id == "low.host-icon" })
        let lowCmdI = try #require(lowItems.first { $0.id == "low.cmd-i-only" })
        let lowExtra = try #require(lowItems.first { $0.id == "low.extra-reserved" })
        let lowVsDisabled = try #require(lowItems.first { $0.id == "low.vs-disabled" })
        let lowVsPriority = try #require(lowItems.first { $0.id == "low.vs-priority" })
        let lowTieLoser = try #require(lowItems.first { $0.id == "low.tie-loser" })
        let lowUnique = try #require(lowItems.first { $0.id == "low.unique" })

        // Host reservations strip matching shortcuts while keeping commands enabled.
        #expect(!lowHostOpen.isDisabled && lowHostOpen.shortcutKey == nil)
        #expect(!lowHostIcon.isDisabled && lowHostIcon.shortcutKey == nil)
        #expect(!lowExtra.isDisabled && lowExtra.shortcutKey == nil)
        // Implicit Shift: uppercase "O" + .command is Cmd+Shift+O (does NOT collide with Cmd+O);
        // uppercase "D" + .command is Cmd+Shift+D (DOES collide with host Cmd+Shift+D).
        #expect(!lowUpperO.isDisabled && lowUpperO.shortcutKey == "O")
        #expect(!lowUpperD.isDisabled && lowUpperD.shortcutKey == nil)
        // Same key with different modifiers (Cmd+I vs reserved Cmd+Shift+I / Cmd+Option+I) survives intact.
        #expect(!lowCmdI.isDisabled && lowCmdI.shortcutKey == "i" && lowCmdI.shortcutModifiers == .command)
        // Disabled high-priority command retaining shortcutKey "m" must NOT block lower-priority claimant.
        #expect(!lowVsDisabled.isDisabled && lowVsDisabled.shortcutKey == "m")
        // Higher-priority plugin (priority 200, lexically later ID) beats lower-priority plugin (priority 10).
        let highItems = try #require(sections.first { $0.id == "faber.zzz.high::faber.zzz.high.commands" }).items
        let highEnabled = try #require(highItems.first { $0.id == "high.enabled-keyed" })
        #expect(!highEnabled.isDisabled && highEnabled.shortcutKey == "j")
        #expect(!lowVsPriority.isDisabled && lowVsPriority.shortcutKey == nil)
        // Equal-priority tie breaks lexically by plugin ID ("faber.000.tie" beats "faber.aaa.low").
        let tieItems = try #require(sections.first { $0.id == "faber.000.tie::faber.000.tie.commands" }).items
        let tieWinnerItem = try #require(tieItems.first { $0.id == "tie.winner" })
        #expect(!tieWinnerItem.isDisabled && tieWinnerItem.shortcutKey == "l")
        #expect(!lowTieLoser.isDisabled && lowTieLoser.shortcutKey == nil)
        #expect(!lowUnique.isDisabled && lowUnique.shortcutKey == "k")
    }

    @Test("UI plugins conform only to opt-in capabilities they implement")
    @MainActor
    func capabilityConformancesAreHonest() throws {
        let suite = "review.faber.tests.d1.caps.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let iconPlugin: any FaberPluginUI = IconStudioPluginUI(fixtureMode: true)
        let stagePlugin: any FaberPluginUI = StageStudioPluginUI()
        let uiCraftPlugin: any FaberPluginUI = UICraftPluginUI(defaults: defaults)

        #expect(iconPlugin.placement == .secondaryTool)
        #expect(iconPlugin.shortcutHint == "4")
        #expect(iconPlugin is any FixtureCapablePlugin)
        #expect(iconPlugin is any ProjectSyncPlugin)
        #expect(iconPlugin is any UpdateSnapshotPlugin)
        #expect(iconPlugin is any LiveWatchPlugin)
        #expect(iconPlugin is any DialogAttachingPlugin)
        #expect(iconPlugin is any MenuCommandsPlugin)
        #expect(iconPlugin is any TrayIconPlugin)
        #expect(iconPlugin is any PreviewImagePlugin)

        #expect(stagePlugin.placement == .secondaryTool)
        #expect(stagePlugin.shortcutHint == "6")
        #expect(stagePlugin is any ProjectSyncPlugin)
        #expect(stagePlugin is any MenuCommandsPlugin)
        #expect(!(stagePlugin is any FixtureCapablePlugin))
        #expect(!(stagePlugin is any UpdateSnapshotPlugin))
        #expect(!(stagePlugin is any LiveWatchPlugin))
        #expect(!(stagePlugin is any DialogAttachingPlugin))
        #expect(!(stagePlugin is any TrayIconPlugin))
        #expect(!(stagePlugin is any PreviewImagePlugin))

        #expect(uiCraftPlugin.placement == .primaryWorkbench)
        #expect(uiCraftPlugin.shortcutHint == nil)
        #expect(!(uiCraftPlugin is any FixtureCapablePlugin))
        #expect(!(uiCraftPlugin is any ProjectSyncPlugin))
        #expect(!(uiCraftPlugin is any UpdateSnapshotPlugin))
        #expect(!(uiCraftPlugin is any LiveWatchPlugin))
        #expect(!(uiCraftPlugin is any DialogAttachingPlugin))
        #expect(!(uiCraftPlugin is any MenuCommandsPlugin))
        #expect(!(uiCraftPlugin is any TrayIconPlugin))
        #expect(!(uiCraftPlugin is any PreviewImagePlugin))
    }

    @Test("Zero empty configureFixtureMode or lifecycle stubs remain in Sources/")
    func zeroEmptyCapabilityStubsInSources() throws {
        let sourcesDir = Self.repoRoot.appendingPathComponent("Sources", isDirectory: true)
        let enumerator = try #require(
            FileManager.default.enumerator(
                at: sourcesDir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        )
        let emptyStubPatterns: [(String, NSRegularExpression)] = try [
            ("configureFixtureMode", #"func\s+configureFixtureMode\([^)]*\)\s*\{\s*\}"#),
            ("applyFixtureIfActive", #"func\s+applyFixtureIfActive\([^)]*\)\s*\{\s*\}"#),
            ("applyStartupPolicy", #"func\s+applyStartupPolicy\([^)]*\)\s*\{\s*\}"#),
            ("syncFromHostProject", #"func\s+syncFromHostProject\([^)]*\)\s*\{\s*\}"#),
            ("savePendingUpdateSnapshot", #"func\s+savePendingUpdateSnapshot\([^)]*\)\s*(?:throws\s*)?\{\s*\}"#),
            ("restorePendingUpdateSnapshotIfPresent", #"func\s+restorePendingUpdateSnapshotIfPresent\([^)]*\)\s*->\s*Bool\s*\{\s*return\s+false\s*\}"#),
            ("restorePendingUpdateSnapshotIfPresent", #"func\s+restorePendingUpdateSnapshotIfPresent\([^)]*\)\s*->\s*Bool\s*\{\s*false\s*\}"#),
            ("clearPendingUpdateSnapshot", #"func\s+clearPendingUpdateSnapshot\([^)]*\)\s*\{\s*\}"#),
            ("startLiveWatch", #"func\s+startLiveWatch\([^)]*\)\s*\{\s*\}"#),
            ("stopLiveWatch", #"func\s+stopLiveWatch\([^)]*\)\s*\{\s*\}"#),
        ].map { ($0.0, try NSRegularExpression(pattern: $0.1)) }

        var hits: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            let rel = url.path.replacingOccurrences(of: Self.repoRoot.path + "/", with: "")
            for (name, regex) in emptyStubPatterns where regex.firstMatch(in: text, range: range) != nil {
                hits.append("\(rel): empty stub '\(name)'")
            }
        }
        #expect(hits.isEmpty, Comment(rawValue: hits.joined(separator: "\n")))
    }

    @Test("FaberDynamicPluginCommands tracks live IconStudio layer count and keyline grid toggle")
    @MainActor
    func dynamicCommandsObserveLiveIconStudioState() throws {
        let registry = FaberPluginUIRegistry()
        let iconPlugin = IconStudioPluginUI(fixtureMode: true)
        registry.register(iconPlugin)

        let host = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {},
            activeLensID: { IconStudioPlugin.lensID },
            activeWorkspaceID: { "workbench" }
        )

        // Ensure starting with 1 layer disables Move Layer Up/Down.
        let vm = iconPlugin.viewModel
        let singleLayer = try #require(vm.project.foregroundLayers.first)
        vm.project.foregroundLayers = [singleLayer]
        vm.selectedLayerID = singleLayer.id

        let initialSnapshot = FaberDynamicPluginCommands.commandStateSnapshot(registry: registry)
        let initialItems = FaberDynamicPluginCommands.resolvedSections(
            reservedLensChords: [],
            hostActions: host,
            registry: registry
        ).flatMap(\.items)
        #expect(initialItems.first { $0.id == "icon.move-layer-up" }?.isDisabled == true)
        #expect(initialItems.first { $0.id == "icon.move-layer-down" }?.isDisabled == true)

        let observedLayerChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = FaberDynamicPluginCommands.commandStateSnapshot(registry: registry)
        } onChange: {
            observedLayerChange.withLock { $0 = true }
        }

        var secondLayer = singleLayer
        secondLayer.id = UUID()
        secondLayer.name = "Layer 2"
        vm.project.foregroundLayers.append(secondLayer)
        #expect(observedLayerChange.withLock { $0 })

        let twoLayerSnapshot = FaberDynamicPluginCommands.commandStateSnapshot(registry: registry)
        #expect(twoLayerSnapshot != initialSnapshot)
        // First of 2 layers selected (index 0): Move Up disabled, Move Down enabled.
        let firstSelectedItems = FaberDynamicPluginCommands.resolvedSections(
            reservedLensChords: [],
            hostActions: host,
            registry: registry
        ).flatMap(\.items)
        #expect(firstSelectedItems.first { $0.id == "icon.move-layer-up" }?.isDisabled == true)
        #expect(firstSelectedItems.first { $0.id == "icon.move-layer-down" }?.isDisabled == false)

        // Second of 2 layers selected (index 1): Move Up enabled, Move Down disabled.
        let observedSelectionChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = FaberDynamicPluginCommands.commandStateSnapshot(registry: registry)
        } onChange: {
            observedSelectionChange.withLock { $0 = true }
        }
        vm.selectedLayerID = secondLayer.id
        #expect(observedSelectionChange.withLock { $0 })
        let secondSelectedItems = FaberDynamicPluginCommands.resolvedSections(
            reservedLensChords: [],
            hostActions: host,
            registry: registry
        ).flatMap(\.items)
        #expect(secondSelectedItems.first { $0.id == "icon.move-layer-up" }?.isDisabled == false)
        #expect(secondSelectedItems.first { $0.id == "icon.move-layer-down" }?.isDisabled == true)

        // Reordering the selected layer (index 1 -> 0) updates commandStateSnapshot and flips boundaries.
        let observedReorderChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = FaberDynamicPluginCommands.commandStateSnapshot(registry: registry)
        } onChange: {
            observedReorderChange.withLock { $0 = true }
        }
        vm.project.foregroundLayers = [secondLayer, singleLayer]
        #expect(observedReorderChange.withLock { $0 })
        let reorderedItems = FaberDynamicPluginCommands.resolvedSections(
            reservedLensChords: [],
            hostActions: host,
            registry: registry
        ).flatMap(\.items)
        #expect(reorderedItems.first { $0.id == "icon.move-layer-up" }?.isDisabled == true)
        #expect(reorderedItems.first { $0.id == "icon.move-layer-down" }?.isDisabled == false)

        let observedGridChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = FaberDynamicPluginCommands.commandStateSnapshot(registry: registry)
        } onChange: {
            observedGridChange.withLock { $0 = true }
        }
        vm.showKeylineGrid = true
        #expect(observedGridChange.withLock { $0 })

        let gridItem = try #require(
            FaberDynamicPluginCommands.resolvedSections(
                reservedLensChords: [],
                hostActions: host,
                registry: registry
            ).flatMap(\.items).first { $0.id == "icon.keyline-grid" }
        )
        if case .toggle(let isOn) = gridItem.kind {
            #expect(isOn.wrappedValue == true)
        } else {
            Issue.record("Expected toggle command item for icon.keyline-grid")
        }
    }
}
