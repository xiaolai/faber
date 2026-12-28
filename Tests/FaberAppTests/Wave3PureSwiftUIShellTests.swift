import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberIconCore
@testable import FaberPluginIconStudio
@testable import FaberPluginUICraft

@Suite("Wave 3 Pure SwiftUI Shell, Dead Code & UI Simplification (#3275)")
struct Wave3PureSwiftUIShellTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Decision #210 shell and unified toolbar use pure native SwiftUI with zero AppKit dependencies")
    func pureSwiftUIShellInvariants() throws {
        for rel in [
            "Sources/FaberPluginHostUI/Shell/FaberSplitWorkspaceShell.swift",
            "Sources/FaberApp/Shell/FaberMainWindowView.swift",
        ] {
            let source = try String(contentsOf: Self.repoRoot.appendingPathComponent(rel), encoding: .utf8)
            let code = source.components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            #expect(!code.contains("import AppKit"))
            #expect(!code.contains("NSToolbar"))
            #expect(!code.contains("NSWindow"))
            #expect(!code.contains("CADisplayLink"))
            #expect(!code.contains("NSViewRepresentable"))
            #expect(!code.contains("FaberSidebarWindowCoordinator"))
        }

        let shellSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberPluginHostUI/Shell/FaberSplitWorkspaceShell.swift"),
            encoding: .utf8
        )
        #expect(shellSource.contains("NavigationSplitView("))
        #expect(shellSource.contains(".inspector(isPresented:"))
        #expect(!shellSource.contains(".toolbar {"))

        let mainWindowSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberApp/Shell/FaberMainWindowView.swift"),
            encoding: .utf8
        )
        #expect(mainWindowSource.contains(".toolbar(id: \"faber.main.toolbar\")"))
        #expect(mainWindowSource.contains("ToolbarSpacer(.fixed, placement: .primaryAction)"))

        for rel in [
            "Sources/FaberApp/Shell/FaberMainWindowView.swift",
            "Sources/FaberPluginHostUI/Shell/FaberSplitWorkspaceShell.swift",
            "Sources/FaberPluginUICraft/UICraftPluginUI.swift",
            "Sources/FaberPluginUICraft/Onboarding/HealthReadinessChrome.swift",
        ] {
            let src = try String(contentsOf: Self.repoRoot.appendingPathComponent(rel), encoding: .utf8)
            #expect(!src.contains(".labelStyle(.titleAndIcon)"))
            #expect(!src.contains("TitleAndIconLabelStyle"))
            #expect(!src.contains("FaberToolbarDisplayMode"))
        }

        let healthSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/Onboarding/HealthReadinessChrome.swift"),
            encoding: .utf8
        )
        let toolbarButtonStart = try #require(healthSource.range(of: "struct HealthReadinessToolbarButton: View"))
        let toolbarButtonEnd = try #require(healthSource.range(of: "struct OnboardingChecklistBanner: View"))
        let toolbarButtonBody = String(healthSource[toolbarButtonStart.lowerBound..<toolbarButtonEnd.lowerBound])
        #expect(toolbarButtonBody.contains("Label("))
        #expect(!toolbarButtonBody.contains("HStack"))
        #expect(HealthReadinessToolbarButton.resolvedToolbarForegroundColor(allowHostWindow: false, tone: .pending) == .primary)
        #expect(HealthReadinessToolbarButton.resolvedToolbarForegroundColor(allowHostWindow: true, tone: .pending) == .orange)

        let deletedCoordinator = Self.repoRoot.appendingPathComponent("Sources/FaberPluginHostUI/Shell/FaberSidebarWindowCoordinator.swift")
        #expect(!FileManager.default.fileExists(atPath: deletedCoordinator.path))
        let deletedDisplayMode = Self.repoRoot.appendingPathComponent("Sources/FaberPluginHostUI/Shell/FaberToolbarDisplayMode.swift")
        #expect(!FileManager.default.fileExists(atPath: deletedDisplayMode.path))
    }

    @Test("Dead LiveWall UI files and duplicate FaberWorkbenchView wrapper are removed")
    func deadLiveWallAndWrapperRemoved() throws {
        let deadFiles = [
            "LiveWallView.swift",
            "LiveWallViewModel.swift",
            "LiveWallSessionActions.swift",
            "LiveWallStateSync.swift",
            "LiveWallMetrics.swift",
            "LiveWallPinStore.swift",
            "LiveSurfaceRepresentables.swift",
            "LiveWallModels.swift",
        ]
        let liveWallDir = Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/LiveWall")
        for name in deadFiles {
            #expect(!FileManager.default.fileExists(atPath: liveWallDir.appendingPathComponent(name).path))
        }

        let workbenchSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/Workbench/FaberWorkbenchView.swift"),
            encoding: .utf8
        )
        #expect(!workbenchSource.contains("struct FaberWorkbenchView:"))
        #expect(workbenchSource.contains(".scrollEdgeEffectStyle(.soft, for: .bottom)"))
    }

    @Test("Compare segment enforces same-class seeding, preserves customized columns across Browsers round trip, and filters Phone targets")
    @MainActor
    func compareSegmentAndFocusedSeed() throws {
        let suite = "review.faber.tests.wave3.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let vm = WorkbenchViewModel(manifest: .starter, userDefaults: defaults)
        #expect(WorkbenchCompareSegment.allCases == [.desktop, .phone, .browsers])
        #expect(vm.allowCrossClassCompare == false)

        // Start on Desktop with a customized subset of columns.
        vm.selectCompareSegment(.desktop)
        #expect(vm.compareTargetIds.count >= 2)
        let removedId = vm.compareTargetIds.last!
        vm.removeCompareTarget(removedId)
        let customizedDesktop = vm.compareTargetIds

        // Round-tripping Desktop -> Browsers -> Desktop preserves customized columns.
        vm.selectCompareSegment(.browsers)
        #expect(vm.compareKind == .browsers)
        #expect(vm.activeCompareSegment == .browsers)
        vm.selectCompareSegment(.desktop)
        #expect(vm.compareKind == .devices)
        #expect(vm.selectedDeviceClass == .desktop)
        #expect(vm.compareTargetIds == customizedDesktop)

        // Focusing a phone while Desktop columns are populated and entering Compare MUST NOT mix classes.
        let phoneTarget = try #require(vm.targets.first(where: { $0.deviceClass == .phone }))
        vm.focusTarget(phoneTarget.id)
        vm.selectLens(.compare)
        #expect(vm.compareTargetIds.first == phoneTarget.id)
        #expect(!vm.compareTargetIds.isEmpty)
        #expect(vm.compareTargetIds.count <= WorkbenchMetrics.compareMaxInlineColumns)
        #expect(vm.orderedCompareTargets.allSatisfy { $0.deviceClass == .phone })

        // Switching back to Desktop seeds the focused desktop target cleanly with desktop-only targets.
        let lastDesktop = try #require(vm.desktopTargets.last)
        vm.focusTarget(lastDesktop.id)
        vm.selectCompareSegment(.desktop)
        #expect(vm.compareTargetIds.first == lastDesktop.id)
        #expect(!vm.compareTargetIds.isEmpty)
        #expect(vm.orderedCompareTargets.allSatisfy { $0.deviceClass == .desktop })

        // Switching to Phone produces non-empty phone-only IDs.
        vm.selectCompareSegment(.phone)
        #expect(vm.selectedDeviceClass == .phone)
        #expect(vm.activeCompareSegment == .phone)
        #expect(!vm.compareTargetIds.isEmpty)
        #expect(vm.compareTargetIds.count <= WorkbenchMetrics.compareMaxInlineColumns)
        #expect(vm.orderedCompareTargets.allSatisfy { $0.deviceClass == .phone })
    }

    @Test("Icon Studio shortcuts bind and release cleanly across workspace and lens transitions")
    @MainActor
    func dynamicIconShortcutRebindingAcrossTransitions() {
        let plugin = IconStudioPluginUI(fixtureMode: true)
        var workspace = "workbench"
        var lens = "focus"
        let host = FaberPluginHostActions(
            projectDisplayName: { "Demo" },
            projectURL: { nil },
            primaryBundleIdentifier: { nil },
            canReplaceReview: { true },
            openProjectImporter: {},
            activateHostLens: { _ in },
            switchToWorkbenchMode: {},
            activeLensID: { lens },
            activeWorkspaceID: { workspace }
        )
        let scopedIDs: Set<String> = [
            "icon.import-foreground",
            "icon.sample-background",
            "icon.export-all",
            "icon.compare",
            "icon.keyline-grid",
        ]
        func scopedItems() -> [FaberPluginCommandItem] {
            plugin.makeCommandSections(host: host).flatMap(\.items).filter { scopedIDs.contains($0.id) }
        }

        // Starts in Focus: all 5 disabled with nil shortcut.
        #expect(scopedItems().count == 5)
        #expect(scopedItems().allSatisfy { $0.isDisabled && $0.shortcutKey == nil })

        // Transition into Icon Studio: all 5 enabled with shortcuts.
        lens = IconStudioPlugin.lensID
        #expect(scopedItems().allSatisfy { !$0.isDisabled && $0.shortcutKey != nil })

        // Transition to Design Atlas (remembering icon lens): all 5 released again.
        workspace = "designAtlas"
        #expect(scopedItems().allSatisfy { $0.isDisabled && $0.shortcutKey == nil })

        // Transition back to Workbench Focus: still released.
        workspace = "workbench"
        lens = "focus"
        #expect(scopedItems().allSatisfy { $0.isDisabled && $0.shortcutKey == nil })
    }

    @Test("Filmstrip captions drop redundant Typical and Desktop preview middle segments")
    @MainActor
    func filmstripCaptionConcise() throws {
        let suite = "review.faber.tests.wave3.caption.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let vm = WorkbenchViewModel(manifest: .starter, userDefaults: defaults)
        for target in vm.targets {
            let caption = vm.filmstripCaption(for: target.id)
            #expect(!caption.contains("· Typical ·"))
            #expect(!caption.contains("· Desktop preview ·"))
            #expect(caption.contains(" · "))
        }
    }

    @Test("App delegates toolbar style to native macOS and inspector removes duplicate Apply screen picker")
    func toolbarAndInspectorSimplifications() throws {
        let appSource = try String(contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberApp/FaberApp.swift"), encoding: .utf8)
        #expect(!appSource.contains("FaberToolbarDisplayMode"))
        #expect(!appSource.contains("Picker(\"Toolbar Style\""))
        #expect(!appSource.contains("faber.ui.toolbarDisplayMode"))
        #expect(appSource.contains("FaberDynamicPluginCommands"))

        let inspectorSource = try String(contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/Workbench/HIGInspectorCard.swift"), encoding: .utf8)
        #expect(!inspectorSource.contains("labeledRow(\"Apply screen\")"))

        let healthSource = try String(contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/Onboarding/HealthDoctorSheetView.swift"), encoding: .utf8)
        #expect(healthSource.contains(".listStyle(.sidebar)"))
        #expect(!healthSource.contains(".pickerStyle(.segmented)"))
    }
}
