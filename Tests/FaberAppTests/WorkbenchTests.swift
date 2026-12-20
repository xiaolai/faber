import FaberConformance
import FaberCore
import FaberProtocol
import FaberSpecRegistry
import Foundation
import SwiftUI
import Testing
@testable import FaberApp

@Suite("Faber 1.0 Operate Workbench Tests (Wave 1, #2072)")
struct WorkbenchTests {
    @Test("App Store and Direct builds both ship full 2-mode shell with zero daemon/runtime/process coupling in MAS")
    func distributionGatingAndZeroLegacyOrProcessCoupling() throws {
        #if FABER_APP_STORE
        #expect(WorkbenchMode.isAppStoreBuild == true)
        #expect(WorkbenchMode.availableModes == [.workbench, .designAtlas])
        #expect(WorkbenchMode.applicationDisplayTitle == "Faber Review")
        #else
        #expect(WorkbenchMode.isAppStoreBuild == false)
        #expect(WorkbenchMode.availableModes == [.workbench, .designAtlas])
        #expect(WorkbenchMode.workbench.displayName == "Workbench")
        #expect(WorkbenchMode.designAtlas.displayName == "Design Atlas")
        #expect(WorkbenchMode.applicationDisplayTitle == "Faber")
        #endif
        #expect(WorkbenchLens.allCases == [.focus, .compare, .review, .icon])
        #expect(WorkbenchMode.applicationSubtitle == "A workbench for Producers")
        #expect(WorkbenchMode.websiteURL.absoluteString == "https://faber.review")
        #expect(WorkbenchMode.supportURL.absoluteString == "https://faber.review/support")
        #expect(WorkbenchMode.privacyURL.absoluteString == "https://faber.review/privacy")

        // Static hygiene invariant across Sources/FaberApp/:
        // 1. Zero Process() calls
        // 2. Zero WKWebView / import WebKit
        // 3. Zero unguarded FaberDaemonCore / FaberRuntime imports outside #if !FABER_APP_STORE
        //    (FaberConformance is linked into both Direct and MAS for Design Atlas + in-process static/asset audits)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appSources = repoRoot.appendingPathComponent("Sources/FaberApp", isDirectory: true)
        let enumerator = try #require(FileManager.default.enumerator(at: appSources, includingPropertiesForKeys: nil))

        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let lines = content.components(separatedBy: .newlines)
            let codeOnly = lines
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            let name = fileURL.lastPathComponent
            #expect(!codeOnly.contains("Process("), "Process() forbidden in Sources/FaberApp (\(name))")
            #expect(!codeOnly.contains("WKWebView"), "WKWebView forbidden in Sources/FaberApp (\(name))")
            #expect(!codeOnly.contains("import WebKit"), "WebKit forbidden in Sources/FaberApp (\(name))")

            var depth = 0
            var nonAppStoreDepth = 0
            for raw in lines {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("//") { continue }
                if line.hasPrefix("#if ") {
                    depth += 1
                    if line.contains("!FABER_APP_STORE") && nonAppStoreDepth == 0 {
                        nonAppStoreDepth = depth
                    }
                    continue
                } else if line.hasPrefix("#endif") {
                    if nonAppStoreDepth == depth { nonAppStoreDepth = 0 }
                    depth = max(0, depth - 1)
                    continue
                }
                if line.hasPrefix("import FaberDaemonCore")
                    || line.hasPrefix("import FaberRuntime") {
                    #expect(nonAppStoreDepth > 0, "Direct-studio import '\(line)' in \(name) must be inside #if !FABER_APP_STORE")
                }
            }
        }
    }

    #if !FABER_APP_STORE
    @Test("Direct build exposes WorkbenchLens (Cmd+1/2/3), device-class filtering, Fit vs 1:1, radio overlays 0..3, Space hold, and Esc clear")
    @MainActor
    func workbenchLensesDeviceFilteringScaleOverlaysAndShortcuts() throws {
        let yaml = """
        version: 1
        project:
          id: mochie
          name: Mochie
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            app: "im.mochie.app"
            posture: desktop
            viewport: [1280, 800]
          windowsMain:
            platform: windows
            app: "Mochie.exe"
            posture: desktop
            viewport: [1280, 800]
          linuxMain:
            platform: linux
            app: "mochie"
            posture: desktop
            viewport: [1280, 800]
          webPhone:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: phone
            viewport: [390, 844]
          iosMain:
            platform: ios
            app: "im.mochie.ios"
            posture: phone
            viewport: [393, 852]
          androidFold:
            platform: android
            app: "im.mochie.app"
            posture: unfolded
            viewport: [841, 701]
          harmonyFold:
            platform: harmony
            app: "im.mochie.harmony"
            posture: folded
            viewport: [390, 844]
        routes:
          inbox:
            title: "Inbox Workspace"
            webDesktop: { open: "/inbox" }
            macosMain: { open: "mochie://inbox" }
            webPhone: { open: "/inbox" }
            iosMain: { open: "mochie://inbox" }
            androidFold: { open: "mochie://inbox" }
            harmonyFold: { open: "mochie://inbox" }
          settings:
            title: "Account Settings"
            webDesktop: { open: "/settings" }
            androidFold: { open: "mochie://settings" }
        """
        let manifest = try FaberManifest.parse(yaml: yaml)
        let vm = WorkbenchViewModel(manifest: manifest)

        // Lenses & shortcuts
        #expect(WorkbenchLens.allCases == [.focus, .compare, .review, .icon])
        #expect(WorkbenchLens.focus.shortcutKey == "1")
        #expect(WorkbenchLens.compare.shortcutKey == "2")
        #expect(WorkbenchLens.review.shortcutKey == "3")
        #expect(WorkbenchLens.icon.shortcutKey == "4")
        #expect(WorkbenchLens.icon.displayName == "App Icon")
        #expect(vm.activeLens == .focus)
        vm.selectLens(.compare)
        #expect(vm.activeLens == .compare)
        vm.selectLens(.review)
        #expect(vm.activeLens == .review)
        vm.selectLens(.icon)
        #expect(vm.activeLens == .icon)
        vm.selectLens(.focus)

        // Device-class filtering (Desktop vs Phone)
        vm.selectDeviceClass(.desktop)
        #expect(vm.selectedDeviceClass == .desktop)
        #expect(vm.filteredTargetsForActiveClass.allSatisfy { $0.deviceClass == .desktop })
        #expect(vm.filteredTargetsForActiveClass.count == 4)
        #expect(!vm.filteredTargetsForActiveClass.contains(where: { $0.id == "webPhone" || $0.id == "androidFold" }))

        vm.selectDeviceClass(.phone)
        #expect(vm.selectedDeviceClass == .phone)
        #expect(vm.filteredTargetsForActiveClass.allSatisfy { $0.deviceClass == .phone })
        #expect(vm.filteredTargetsForActiveClass.count == 4)
        #expect(vm.filteredTargetsForActiveClass.contains(where: { $0.id == "androidFold" }))

        // Compare mode caps at 3 inline columns; adding a 4th opens a dedicated overflow window
        vm.selectDeviceClass(.desktop)
        vm.selectLens(.compare)
        #expect(vm.compareTargetIds.count <= 3)
        let fourthDesktop = try #require(
            vm.filteredTargetsForActiveClass.first(where: { !vm.compareTargetIds.contains($0.id) })
        )
        let overflowId = vm.addCompareTarget(fourthDesktop.id)
        #expect(overflowId == fourthDesktop.id)
        #expect(vm.compareTargetIds.count == 3)
        #expect(vm.compareOverflowRequests.last == fourthDesktop.id)

        // Cross-class compare defaults off; requires explicit opt-in
        #expect(vm.allowCrossClassCompare == false)
        #expect(vm.addCompareTarget("iosMain") == nil)
        vm.allowCrossClassCompare = true
        let crossOverflow = vm.addCompareTarget("iosMain")
        #expect(crossOverflow == "iosMain")

        // Fit vs 1:1
        #expect(vm.scaleMode == .fit)
        vm.scaleMode = .oneToOne
        #expect(vm.scaleMode == .oneToOne)

        // Radio overlays 0..3 (default Off)
        #expect(InspectionOverlayMode.allCases.map(\.rawValue) == [0, 1, 2, 3])
        #expect(vm.inspectionOverlay == .off)
        vm.selectOverlay(.insets)
        #expect(vm.inspectionOverlay == .insets)
        vm.selectOverlay(.hitTargets)
        #expect(vm.inspectionOverlay == .hitTargets)
        vm.selectOverlay(.typography)
        #expect(vm.inspectionOverlay == .typography)

        // Space holds live frame
        #expect(vm.isLiveFrameHeld == false)
        vm.toggleHoldLiveFrame()
        #expect(vm.isLiveFrameHeld == true)

        // Conditional posture disclosure strictly on Android or HarmonyOS with foldable postures
        vm.focusTarget("webDesktop")
        #expect(vm.shouldDisclosePostureControl == false)
        vm.focusTarget("iosMain")
        #expect(vm.shouldDisclosePostureControl == false)
        vm.focusTarget("androidFold")
        #expect(vm.shouldDisclosePostureControl == true)
        vm.focusTarget("harmonyFold")
        #expect(vm.shouldDisclosePostureControl == true)

        // Quiet header format: Platform · Scenario · StatusWord (zero raw IDs/hostnames/bundle IDs)
        let header = vm.quietTileHeader(for: "androidFold")
        #expect(header == "Android · Typical · Offline")
        #expect(!header.contains("im.mochie.app"))
        #expect(!header.contains("androidFold"))

        // Esc clears active pin mode / overlay
        vm.isPinModeEnabled = true
        vm.clearTransientState()
        #expect(vm.isPinModeEnabled == false)
        vm.clearTransientState()
        #expect(vm.inspectionOverlay == .off)
    }

    @Test("Review lens never wakes sleeping VMs and opens Focus frozen with Split Wipe & Onion-Skin Diff")
    @MainActor
    func reviewNeverWakesAndOpensFrozenDiff() throws {
        let vm = WorkbenchViewModel()
        vm.focusTarget("macosMain")
        if let idx = vm.targets.firstIndex(where: { $0.id == "macosMain" }) {
            vm.targets[idx].statusWord = .asleep
            vm.targets[idx].isAsleep = true
        }
        vm.reviewCells = [
            ReviewScenarioCell(
                id: "cell-1",
                targetId: "macosMain",
                platform: .macos,
                screenId: "inbox",
                screenTitle: "Inbox Workspace",
                scenarioName: "Stress",
                appearance: .dark,
                beforeImagePath: "/tmp/nonexistent-before.png",
                afterImagePath: "/tmp/nonexistent-after.png",
                heatmapImagePath: "/tmp/nonexistent-heatmap.png",
                passed: false,
                ssim: 0.942
            ),
        ]

        vm.selectLens(.review)
        #expect(vm.targets.first(where: { $0.id == "macosMain" })?.isAsleep == true)

        vm.openReviewCellInDiff("cell-1")
        #expect(vm.activeLens == .focus)
        #expect(vm.isLiveFrameHeld == true)
        #expect(vm.activeDiffState?.cell.id == "cell-1")
        #expect(vm.activeDiffState?.mode == .splitWipe)
        vm.activeDiffState?.mode = .onionSkin
        vm.activeDiffState?.showHeatmap = true
        vm.activeDiffState?.showStructuralBounds = true
        #expect(vm.activeDiffState?.showHeatmap == true)
        #expect(vm.activeDiffState?.showStructuralBounds == true)
    }

    @Test("HIGAtlasWindowView loads curated 9-pattern crosswalk via GuidelinesRegistry")
    @MainActor
    func higAtlasLoadsCrosswalk() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let registry = GuidelinesRegistry(guidelinesDirectory: repoRoot.appendingPathComponent("guidelines"))
        let patterns = try registry.loadCrosswalk()
        #expect(patterns.count == 9)
        let vm = HIGAtlasViewModel(registry: registry)
        vm.load()
        #expect(vm.patterns.count == 9)
        #expect(vm.loadError == nil)

        // Pure SwiftUI body evaluation smoke check across Workbench views
        let wb = WorkbenchViewModel()
        _ = ReviewStageView(viewModel: wb).body
        _ = HIGInspectorCard(viewModel: wb).body
        _ = PinConfirmPopover(viewModel: wb).body
        _ = CompareOverflowWindowView(viewModel: wb, targetId: "webDesktop").body
        _ = HIGAtlasWindowView().body
    }

    @Test("All 9 HIG Atlas patterns resolve all 7 platforms with complete crosswalk content (including HarmonyOS NEXT and full iOS constructs)")
    @MainActor
    func higAtlasAllNinePatternsResolveAllSevenPlatforms() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let registry = GuidelinesRegistry(guidelinesDirectory: repoRoot.appendingPathComponent("guidelines"))
        let vm = HIGAtlasViewModel(registry: registry)
        #expect(vm.patterns.count == 9)
        #expect(HIGAtlasViewModel.nativeOSColumns.count == 7)

        let harmonyColumn = try #require(HIGAtlasViewModel.nativeOSColumns.first { $0.id == "harmonyos" })
        #expect(harmonyColumn.sourceKey == "harmony")

        let iosColumn = try #require(HIGAtlasViewModel.nativeOSColumns.first { $0.id == "ios" })

        for pattern in vm.patterns {
            for column in HIGAtlasViewModel.nativeOSColumns {
                let entry = try #require(
                    vm.entry(for: column, in: pattern),
                    "Missing crosswalk entry for pattern '\(pattern.id)' platform '\(column.id)' (sourceKey '\(column.sourceKey)')"
                )
                let constructs = vm.nativeConstructs(for: column, entry: entry)
                #expect(!constructs.isEmpty, "Empty nativeConstructs for \(pattern.id)/\(column.id)")
                #expect(!entry.keyRules.isEmpty, "Empty keyRules for \(pattern.id)/\(column.id)")
                #expect(!entry.antiPatterns.isEmpty, "Empty antiPatterns for \(pattern.id)/\(column.id)")
                #expect(!entry.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty notes for \(pattern.id)/\(column.id)")
            }

            // Real iOS entries (entry.platform == "ios") must preserve all constructs without Apple-split filtering
            let iosEntry = try #require(vm.entry(for: iosColumn, in: pattern))
            #expect(vm.nativeConstructs(for: iosColumn, entry: iosEntry) == iosEntry.nativeConstructs)
        }
    }

    @Test("WorkbenchViewModel loads faber.yaml & legacy contracts, computes apply scopes, and measures hover sibling gaps")
    @MainActor
    func projectLoadingScopesAndHoverMeasure() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-proj-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let yaml = """
        version: 1
        project:
          id: sampleproj
          name: Sample Project
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            app: "com.example.sample"
            posture: desktop
            viewport: [1280, 800]
          iosMain:
            platform: ios
            app: "com.example.sample.ios"
            posture: phone
            viewport: [393, 852]
        routes:
          home:
            title: "Home Dashboard"
            webDesktop: { open: "/" }
            macosMain: { open: "sample://home" }
            iosMain: { open: "sample://home" }
        """
        let yamlURL = tmpDir.appendingPathComponent("faber.yaml")
        try Data(yaml.utf8).write(to: yamlURL)

        let suite = "faber.wb.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let vm = WorkbenchViewModel(userDefaults: defaults)
        vm.loadProject(at: tmpDir)
        #expect(vm.projectLoadError == nil)
        #expect(vm.projectDisplayName == "Sample Project")
        #expect(vm.screenDisplayTitle(for: "home") == "Home Dashboard")

        // Apply scopes
        vm.focusTarget("webDesktop")
        vm.applyScope = .thisPlatform
        #expect(vm.targetIDsForScope() == ["webDesktop"])
        vm.applyScope = .visiblePeers
        #expect(Set(vm.targetIDsForScope()) == ["webDesktop", "macosMain"])
        vm.applyScope = .allTargets
        #expect(vm.targetIDsForScope().count == 3)

        // Hover measure sibling gap calculation
        let n1 = InspectNode(
            ref: "@e1", role: "button", name: "First",
            bounds: try AgentRect(x: 100, y: 100, width: 60, height: 32),
            interactive: true, enabled: true
        )
        var n1WithGroup = n1
        n1WithGroup.rowGroup = "toolbar"
        var n2 = InspectNode(
            ref: "@e2", role: "button", name: "Second",
            bounds: try AgentRect(x: 172, y: 100, width: 60, height: 32),
            interactive: true, enabled: true
        )
        n2.rowGroup = "toolbar"
        let img = try InspectImage(image: "/tmp/h.png", px: [1440, 900])
        let frame = try InspectFrame(clean: img, unit: .csspx, toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
        let obs = try InspectObservation(
            session: "s1", epoch: 1, snapshot: "p1", revision: 1,
            platform: .web, frame: frame, nodes: [n1WithGroup, n2],
            consistency: .instrumented, settle: .stable,
            viewport: try AgentRect(x: 0, y: 0, width: 1440, height: 900)
        )
        vm.updateObservation(obs, for: "webDesktop")
        vm.updateHover(normalizedX: 120.0 / 1440.0, normalizedY: 116.0 / 900.0, for: "webDesktop")
        #expect(vm.hoveredNode?.ref == "@e1")
        #expect(vm.hoveredSiblingGapPt == 12.0)
        vm.updateObservation(obs, for: "macosMain")
        vm.updateHover(normalizedX: nil, normalizedY: nil, for: "macosMain")
        vm.updateHover(normalizedX: 0, normalizedY: 0, for: "macosMain")
        #expect(vm.hoveredNode?.ref == "@e1")
        let revision = try InspectObservation(session: "s1", epoch: 1, snapshot: "p1", revision: 2,
            platform: .web, frame: frame, nodes: [], consistency: .instrumented, settle: .stable)
        vm.updateObservation(revision, for: "webDesktop")
        #expect(vm.hoveredNode == nil && vm.hoveredSiblingGapPt == nil)
        vm.updateObservation(obs, for: "webDesktop")
        vm.updateHover(normalizedX: 120.0 / 1440.0, normalizedY: 116.0 / 900.0, for: "webDesktop")
        vm.projectGeneration = UUID()
        #expect(vm.hoveredNode == nil && vm.hoveredSiblingGapPt == nil)
        vm.updateHover(normalizedX: 120.0 / 1440.0, normalizedY: 116.0 / 900.0, for: "webDesktop")
        let next = try InspectObservation(session: "s1", epoch: 2, snapshot: "p2", revision: 2,
            platform: .web, frame: frame, nodes: [], consistency: .instrumented, settle: .stable)
        vm.updateObservation(next, for: "webDesktop")
        #expect(vm.hoveredNode == nil && vm.hoveredSiblingGapPt == nil)
        vm.updateObservation(obs, for: "webDesktop")
        vm.updateHover(normalizedX: 120.0 / 1440.0, normalizedY: 116.0 / 900.0, for: "webDesktop")
        vm.beginApplyingState(targetIds: ["webDesktop"])
        #expect(vm.hoveredNode == nil && vm.hoveredSiblingGapPt == nil)

        // Invalid YAML surfaces projectLoadError without crashing
        let badDir = tmpDir.appendingPathComponent("bad", isDirectory: true)
        try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        try Data(":::bad\n\tindent".utf8).write(to: badDir.appendingPathComponent("faber.yaml"))
        vm.loadProject(at: badDir)
        #expect(vm.projectLoadError != nil)
    }

    @Test("Wave 4 atlas is a 7-OS native crosswalk with a confirm-gated era digest")
    @MainActor
    func sevenOSAtlasEraDigestAndConfirmGate() throws {
        #expect(HIGAtlasViewModel.nativeOSColumns.count == WorkbenchMetrics.nativeOSCount)
        #expect(HIGAtlasViewModel.nativeOSColumns.map(\.id) == ["macos", "ios", "android", "windows", "linux", "harmonyos", "web"])

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let registry = GuidelinesRegistry(guidelinesDirectory: repoRoot.appendingPathComponent("guidelines"))
        let atlas = HIGAtlasViewModel(registry: registry)
        #expect(atlas.eraCards.count == WorkbenchMetrics.nativeOSCount)
        #expect(atlas.eraCards.allSatisfy { $0.lines.count == WorkbenchMetrics.digestLineCount })
        #expect(atlas.eraCards.allSatisfy { $0.designChip.hasPrefix("Design") && $0.toolsChip.hasPrefix("Tools") })
        #expect(atlas.atlasNeedsAttention == true)

        let apple = CrosswalkPlatformEntry(
            platform: "apple",
            nativeConstructs: [
                "NavigationSplitView (macOS / iPadOS)",
                "TabView (iOS compact)",
            ]
        )
        let macConstructs = atlas.nativeConstructs(for: HIGAtlasViewModel.nativeOSColumns[0], entry: apple)
        let iosConstructs = atlas.nativeConstructs(for: HIGAtlasViewModel.nativeOSColumns[1], entry: apple)
        #expect(macConstructs.contains { $0.contains("NavigationSplitView") })
        #expect(!macConstructs.contains { $0.contains("TabView") })
        #expect(iosConstructs.contains { $0.contains("TabView") })
        #expect(!iosConstructs.contains { $0.contains("NavigationSplitView") })

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-era-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let yaml = """
        version: 1
        project:
          id: era
          name: Era Sample
        platforms:
          ios:
            minOS: "26.0"
            targetOS: "26.0"
          windows:
            minOS: "10.0.19041"
            targetOS: "10.0.26100"
            winAppSDK: "1.8"
        targets:
          iosMain:
            platform: ios
            posture: phone
            viewport: [390, 844]
        routes:
          home:
            title: Home
            iosMain: { open: "sample://home" }
        """
        let yamlURL = tmpDir.appendingPathComponent("faber.yaml")
        try Data(yaml.utf8).write(to: yamlURL)
        let vm = WorkbenchViewModel(manifest: try FaberManifest.parse(yaml: yaml))
        vm.projectURL = tmpDir

        let preview = vm.previewEraAdoption(platformKey: "ios", field: "targetOS", proposed: "27.0")
        let staged = try #require(preview)
        #expect(staged.platformKey == "ios")
        #expect(staged.field == "targetOS")
        #expect(staged.previous == "26.0")
        #expect(try String(contentsOf: yamlURL, encoding: .utf8).contains("targetOS: \"26.0\""))

        vm.reviewCells = [
            ReviewScenarioCell(
                id: "ios-fail",
                targetId: "iosMain",
                platform: .ios,
                screenId: "home",
                screenTitle: "Home",
                scenarioName: "Typical",
                appearance: .light,
                passed: false,
                ssim: 0.91
            ),
        ]
        #expect(vm.commitEraAdoption(staged))
        let written = try String(contentsOf: yamlURL, encoding: .utf8)
        #expect(written.contains("targetOS: \"27.0\""))
        #expect(written.contains("minOS: \"26.0\""))
        #expect(written.contains("targetOS: \"10.0.26100\""))
        #expect(!written.contains("regression"))
        #expect(vm.eraShiftPlatformKeys.contains("ios"))
        #expect(vm.reviewCells[0].findingTag == .eraShift)
        #expect(vm.reviewCells[0].findingTag.rawValue == "era-shift")

        let inline = """
        platforms:
          apple: {minOS: "26.0", targetOS: "26.0"}
        """
        let adopted = try #require(FaberEraTargetEditor.apply(yaml: inline, platformKey: "apple", field: "targetOS", proposed: "27.0"))
        #expect(adopted.yaml.contains("minOS: \"26.0\""))
        #expect(adopted.yaml.contains("targetOS: \"27.0\""))
        #expect(!adopted.yaml.contains("targetOS: \"26.0\""))
        #expect(FaberEraTargetEditor.resolvedKey(yaml: inline, requested: "ios") == "apple")
    }

    @Test("Review diff stays inline, phone compare is ordered, and foldables disclose six postures")
    @MainActor
    func reviewDiffPhoneCompareAndSixPostures() throws {
        let yaml = """
        version: 1
        project:
          id: mochie
          name: Mochie
        targets:
          webDesktop:
            platform: web
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            posture: desktop
            viewport: [1280, 800]
          webPhone:
            platform: web
            posture: phone
            viewport: [390, 844]
          iosMain:
            platform: ios
            posture: phone
            viewport: [393, 852]
          androidFold:
            platform: android
            posture: unfolded
            viewport: [841, 701]
          harmonyFold:
            platform: harmony
            posture: folded
            viewport: [390, 844]
        routes:
          inbox:
            title: Inbox
            iosMain: { open: "app://inbox" }
            androidFold: { open: "app://inbox" }
            webPhone: { open: "/inbox" }
            harmonyFold: { open: "app://inbox" }
        """
        let vm = WorkbenchViewModel(manifest: try FaberManifest.parse(yaml: yaml))
        vm.selectDeviceClass(.phone)
        #expect(vm.compareTargetIds.count == 3)
        #expect(vm.orderedCompareCandidates(for: .phone).map(\.platform) == [.ios, .android, .harmony, .web])
        #expect(vm.orderedCompareTargets.map(\.platform) == [.ios, .android, .harmony])
        #expect(vm.phoneClassCompareCaption.contains("iOS"))
        #expect(vm.phoneClassCompareCaption.contains("Web"))

        vm.focusTarget("iosMain")
        #expect(vm.shouldDisclosePostureControl == false)
        vm.focusTarget("androidFold")
        #expect(vm.shouldDisclosePostureControl == true)
        #expect(vm.focusedTarget?.declaredFoldablePostures.count == WorkbenchMetrics.postureDisclosureCount)
        #expect(Set(vm.focusedTarget?.declaredFoldablePostures ?? []) == Set(FaberPosture.allCases))
        vm.selectedPosture = .desktop
        #expect(vm.postureForBroadcast(to: try #require(vm.focusedTarget)) == .unfolded)
        vm.focusTarget("harmonyFold")
        #expect(vm.disclosesPosture(for: try #require(vm.focusedTarget)))

        if let index = vm.targets.firstIndex(where: { $0.id == "macosMain" }) {
            vm.targets[index].statusWord = .asleep
            vm.targets[index].isAsleep = true
        }
        vm.reviewCells = [
            ReviewScenarioCell(
                id: "cell-1",
                targetId: "macosMain",
                platform: .macos,
                screenId: "inbox",
                screenTitle: "Inbox",
                scenarioName: "Stress",
                appearance: .dark,
                passed: false
            ),
        ]
        vm.previewReviewDiff("cell-1")
        #expect(vm.activeLens == .review)
        #expect(vm.reviewKeepsDiffInline == true)
        #expect(vm.activeDiffState?.mode == .splitWipe)
        #expect(vm.targets.first(where: { $0.id == "macosMain" })?.isAsleep == true)
        vm.toggleReviewHeatmap()
        vm.toggleReviewStructuralBounds()
        vm.activeDiffState?.mode = .onionSkin
        #expect(vm.activeDiffState?.showHeatmap == true)
        #expect(vm.activeDiffState?.showStructuralBounds == true)
        #expect(vm.activeDiffState?.mode == .onionSkin)
        _ = ReviewDiffOverlay(viewModel: vm).body
    }

    @Test("Smart Pin re-verify writes the Before/After inline badge")
    @MainActor
    func smartPinReverifyInlineBadge() async throws {
        #expect(PinVerifyBadge.title(.stillFailing) == "Still failing")
        #expect(PinVerifyBadge.title(.cleared) == "Cleared")
        #expect(PinVerifyBadge.title(.needsALook) == "Needs a look")

        let vm = WorkbenchViewModel()
        vm.focusTarget("iosMain")
        let node = InspectNode(
            ref: "@e4",
            role: "button",
            name: "Send",
            nativeId: "composer_send",
            bounds: try AgentRect(x: 8, y: 8, width: 48, height: 48),
            interactive: true,
            enabled: true
        )
        let image = try InspectImage(image: "/tmp/pin.png", px: [390, 844])
        let frame = try InspectFrame(clean: image, unit: .pt, toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
        let observation = try InspectObservation(
            session: "s-pin", epoch: 1, snapshot: "snap", revision: 1,
            platform: .ios, frame: frame, nodes: [node],
            consistency: .instrumented, settle: .stable,
            viewport: try AgentRect(x: 0, y: 0, width: 390, height: 844)
        )
        vm.updateObservation(observation, for: "iosMain")
        let finding = try AuditFinding(
            ruleId: "apple.hit.minimum",
            tier: .runtime,
            severity: .error,
            confidence: .measured,
            message: "Hit target is below the floor",
            ref: "@e4"
        )
        vm.updateAuditReceipt(try AuditReceipt(platform: .ios, findings: [finding]), for: "iosMain")
        _ = vm.beginSmartPin(targetId: "iosMain", normalizedX: 20.0 / 390.0, normalizedY: 20.0 / 844.0)
        let pin = try #require(vm.confirmPendingPin())
        #expect(pin.measuredRuleIds == ["apple.hit.minimum"])
        await vm.reverifyPin(id: pin.pinId)
        let verified = try #require(vm.pins.first(where: { $0.pinId == pin.pinId }))
        #expect(verified.verifyState == .stillFailing)
        vm.updateAuditReceipt(try AuditReceipt(platform: .ios, findings: []), for: "iosMain")
        await vm.reverifyPin(id: pin.pinId)
        #expect(vm.pins.first(where: { $0.pinId == pin.pinId })?.verifyState == .needsALook)
        #expect(PinVerifyBadge.title(.stillFailing) == "Still failing")
        _ = HIGInspectorCard(viewModel: vm).body
    }

    @Test("HIGAtlasWindowView parses markdown digest links cleanly and selectDeviceClass prefers active targets")
    @MainActor
    func digestMarkdownFormattingAndActiveTargetFocusPreference() throws {
        let rendered = HIGAtlasWindowView.digestAttributedLine(
            "Use `TabView` and [Apple default control size](https://developer.apple.com/design/human-interface-guidelines/accessibility) of 44 pt."
        )
        let plain = String(rendered.characters)
        #expect(plain.contains("TabView"))
        #expect(plain.contains("Apple default control size"))
        #expect(!plain.contains("https://developer.apple.com"))
        #expect(!plain.contains("[Apple default control size]"))

        let vm = WorkbenchViewModel()
        vm.selectDeviceClass(.phone)
        #expect(vm.focusedTargetId == "iosMain")

        let obs = try InspectObservation(
            session: "s-web", epoch: 1, snapshot: "snap", revision: 1,
            platform: .web,
            frame: try InspectFrame(
                clean: try InspectImage(image: "/tmp/w.png", px: [1440, 900]),
                unit: .csspx,
                toPx: [1, 0, 0, 1, 0, 0],
                captureKind: .continuousVideo
            ),
            nodes: [],
            consistency: .instrumented,
            settle: .stable,
            viewport: try AgentRect(x: 0, y: 0, width: 1440, height: 900)
        )
        if let idx = vm.targets.firstIndex(where: { $0.id == "webDesktop" }) {
            vm.targets[idx].sessionId = "s-web"
            vm.targets[idx].latestObservation = obs
        }
        vm.selectDeviceClass(.desktop)
        #expect(vm.focusedTargetId == "webDesktop")

        let sampleBefore = "/tmp/artifacts/sha256/ab/cd/" + String(repeating: "a", count: 64)
        let afterSha = String(repeating: "b", count: 64)
        let pin = try PinRecord(
            pinId: "pin-1",
            projectId: "mochie",
            session: "s1",
            targetId: "webDesktop",
            platform: .web,
            deviceClass: .desktop,
            screenId: "inbox",
            scenario: PinRecord.Scenario(name: "Typical", appearance: "Light", type: "Default", locale: "en-US", viewport: [1440, 900]),
            nx: 0.5,
            ny: 0.5,
            nodeCrop: sampleBefore,
            contextCrop: "/tmp/ctx.png",
            reproduce: "faber audit",
            beforeSha256: String(repeating: "a", count: 64),
            afterSha256: afterSha,
            verifyState: .cleared,
            status: .open,
            createdAt: "2026-12-18T00:00:00Z"
        )
        #expect(HIGInspectorCard.resolvedAfterCropPath(for: pin) == "/tmp/artifacts/sha256/bb/bb/" + afterSha)
    }

    @Test("Design Atlas carries authentic OS design system names and single-window shell switches all 3 modes in-place")
    @MainActor
    func designAtlasAuthenticSystemNamesAndSingleWindowSwitching() {
        let expected: [String: String] = [
            "macos": "Apple HIG",
            "ios": "Apple HIG",
            "android": "Material 3",
            "windows": "Fluent 2",
            "linux": "GNOME HIG / Libadwaita",
            "harmonyos": "HarmonyOS Design",
            "web": "Web Standards / WCAG",
        ]
        #expect(HIGAtlasViewModel.nativeOSColumns.count == expected.count)
        for column in HIGAtlasViewModel.nativeOSColumns {
            #expect(!column.designSystemName.isEmpty)
            #expect(column.designSystemName == expected[column.id])
        }

        let workbenchVM = WorkbenchViewModel()
        let studioVM = StudioViewModel()
        let atlasVM = HIGAtlasViewModel()
        var leftVisible = true
        var inspectorVisible = true

        for mode in WorkbenchMode.availableModes {
            var activeMode = mode
            let mainView = FaberMainWindowView(
                activeWorkspace: Binding(get: { activeMode }, set: { activeMode = $0 }),
                workbenchViewModel: workbenchVM,
                studioViewModel: studioVM,
                atlasViewModel: atlasVM,
                leftSidebarVisible: Binding(get: { leftVisible }, set: { leftVisible = $0 }),
                isInspectorPresented: Binding(get: { inspectorVisible }, set: { inspectorVisible = $0 })
            )
            _ = mainView.body
        }
    }

    @Test("Canonical 7-OS target ordering, all-OS Focus filmstrip, and Desktop/Mobile sidebar groups (#2178)")
    @MainActor
    func canonicalSevenOSOrderAndAllOSFocusFilmstrip() throws {
        let manifest = WorkbenchManifestStore.makeStarterManifest()
        let vm = WorkbenchViewModel(manifest: manifest)

        // Canonical 7-OS order: macOS, iOS, Android, HarmonyOS, Windows, Linux, Web (desktop before phone)
        let platforms = vm.targets.map(\.platform)
        #expect(platforms == [.macos, .ios, .android, .harmony, .windows, .linux, .web, .web])

        // Sidebar Desktop & Mobile groups cover all 7 OSes cleanly
        #expect(vm.desktopTargets.map(\.platform) == [.macos, .windows, .linux, .web])
        #expect(vm.mobileTargets.map(\.platform) == [.ios, .android, .harmony, .web])
        let webPhone = try #require(vm.mobileTargets.first(where: { $0.platform == .web }))
        #expect(vm.targetDisplayTitle(for: webPhone) == "Web Phone")

        // Focus filmstrip includes ALL non-focused targets across both Desktop and Mobile (all 7 OSes visible)
        vm.focusTarget("macosMain")
        #expect(vm.focusPeerTargets.count == vm.targets.count - 1)
        #expect(vm.focusPeerTargets.map(\.platform) == [.ios, .android, .harmony, .windows, .linux, .web, .web])
        #expect(!vm.focusPeerTargets.contains(where: { $0.id == "macosMain" }))
    }

    @Test("Persisted iconStudio mode migrates to Workbench App Icon lens, never wakes sleeping guests, and supports Linked + Standalone sync (#2178)")
    @MainActor
    func appIconLensMigrationAndLinkedStandaloneSync() throws {
        // Legacy persisted "iconStudio" migrates to .workbench + .icon lens
        let migrated = WorkbenchMode.resolvePersistedDirectMode(rawValue: "iconStudio")
        #expect(migrated.mode == .workbench)
        #expect(migrated.initialLens == .icon)

        let atlas = WorkbenchMode.resolvePersistedDirectMode(rawValue: "designAtlas")
        #expect(atlas.mode == .designAtlas)
        #expect(atlas.initialLens == nil)

        let fallback = WorkbenchMode.resolvePersistedDirectMode(rawValue: "unknown-mode")
        #expect(fallback.mode == .workbench)
        #expect(fallback.initialLens == nil)

        // Switching to App Icon lens never wakes sleeping guests
        let wb = WorkbenchViewModel()
        if let idx = wb.targets.firstIndex(where: { $0.id == "macosMain" }) {
            wb.targets[idx].statusWord = .asleep
            wb.targets[idx].isAsleep = true
        }
        wb.selectLens(.icon)
        #expect(wb.activeLens == .icon)
        #expect(wb.targets.first(where: { $0.id == "macosMain" })?.isAsleep == true)

        // Linked sync updates project name & bundle ID unless manually overridden
        let studio = StudioViewModel(enableDebouncedIctool: false, enableSessionAutosave: false)
        studio.syncFromWorkbenchProject(name: "Mochie", bundleIdentifier: "im.mochie.app")
        #expect(studio.isStandaloneIconMode == false)
        #expect(studio.project.name == "Mochie")
        #expect(studio.project.bundleIdentifier == "im.mochie.app")

        // Manual override is respected on subsequent project syncs
        studio.project.name = "Custom Icon Name"
        studio.hasManualProjectNameOverride = true
        studio.syncFromWorkbenchProject(name: "Another App", bundleIdentifier: "com.example.another")
        #expect(studio.project.name == "Custom Icon Name")
        #expect(studio.project.bundleIdentifier == "com.example.another")

        // Standalone mode detaches from project cleanly
        studio.enterStandaloneIconMode()
        #expect(studio.isStandaloneIconMode == true)
        #expect(studio.project.name == "Untitled Icon")
        #expect(studio.project.bundleIdentifier == nil)

        // Smoke check FaberMainWindowView body with App Icon lens active
        let atlasVM = HIGAtlasViewModel()
        var activeMode: WorkbenchMode = .workbench
        var leftVisible = true
        var inspectorVisible = true
        let mainView = FaberMainWindowView(
            activeWorkspace: Binding(get: { activeMode }, set: { activeMode = $0 }),
            workbenchViewModel: wb,
            studioViewModel: studio,
            atlasViewModel: atlasVM,
            leftSidebarVisible: Binding(get: { leftVisible }, set: { leftVisible = $0 }),
            isInspectorPresented: Binding(get: { inspectorVisible }, set: { inspectorVisible = $0 })
        )
        _ = mainView.body
    }
    #endif
}
