import FaberCore
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("WI-001 ExportSceneFixture Tests")
struct ExportSceneFixtureTests {
    @Test func stableStarterDigestAndOverridePrecedence() throws {
        let digest = ExportSceneFixtureValidator.computeStarterDigest(
            starterAssetBytes: Data([0, 1, 255]), projectName: "Faber", appearance: .defaultLight, scriptVersion: "1")
        #expect(digest == "b9a227e261e351e724a616288a1d4d4671ea439c1ed2215e53bb2bfaef444355")
        let config = try FaberDesignFixtureLaunchConfig.parseStrict(
            arguments: ["app", "--design-fixture=unknown", "--design-scene", "--design-fixture-app-name", "  Café  "],
            environment: ["FABER_DESIGN_FIXTURE": "unknown", "FABER_DESIGN_FIXTURE_APP_NAME": "ignored"])
        #expect(config.syntheticAppName == "Café")
        #expect(config.isExportSheetFixture)
    }

    @Test func startupKeepsRestoredDocumentsAndFixtureNeverAutosaves() {
        #expect(IconFixturePolicy.startup(project: true, restored: true) == .sync)
        #expect(IconFixturePolicy.startup(project: false, restored: true) == .keep)
        #expect(IconFixturePolicy.startup(project: false, restored: false) == .standalone)
        #expect(IconFixturePolicy.startup(project: true, restored: false) == .reload)
        #expect(!IconFixturePolicy.autosave(enabled: true, rendered: true, fixture: true))
        #expect(IconFixturePolicy.autosave(enabled: true, rendered: true, fixture: false))
    }

    @Test func recoveryCoordinatorDiscardsOnlyCompletedSnapshots() throws {
        var events = [String]()
        func prepare(cancel: Bool) throws {
            try IconFixturePolicy.prepare(cancel: cancel,
                savePins: { events.append("pins") },
                saveDocument: { events.append("document"); throw CocoaError(.fileWriteUnknown) },
                clearPins: { events.append("clearPins") }, clearDocument: { events.append("clearDocument") })
        }
        #expect(throws: CocoaError.self) { try prepare(cancel: false) }
        #expect(events == ["pins", "document", "clearPins"])
        events.removeAll()
        try prepare(cancel: true)
        #expect(events == ["clearDocument", "clearPins"])
        #expect(IconFixturePolicy.orderedTargets([.web, .linux, .apple]) == [.apple, .linux, .web])
    }

    private static let syntheticAppName = "Faber Export Fixture"
    private static let overlongSyntheticAppName =
        "Faber Synthetic Verification Studio Project With Deliberately Overlong Multi Segment Application Name 0123456789 Alpha Beta Gamma Delta"
    private static let scriptVersion = "1"

    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // FaberAppTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    @MainActor
    private func makeIsolatedStarterViewModel(
        syntheticName: String = ExportSceneFixtureTests.syntheticAppName,
        appearance: IconAppearance = .defaultLight
    ) -> StudioViewModel {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-export-fixture-\(UUID().uuidString)", isDirectory: true)
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false,
            sessionDirectoryURL: dir
        )
        vm.project.name = syntheticName
        vm.selectedAppearance = appearance
        return vm
    }

    // MARK: - 1. Default All-Selected State & Deterministic Starter Digest

    @Test("Default ExportSheet state selects all 6 platforms and starter digest excludes random layer UUIDs")
    @MainActor
    func defaultAllSelectedAndDeterministicStarterDigest() throws {
        let vm1 = makeIsolatedStarterViewModel()
        let vm2 = makeIsolatedStarterViewModel()

        // Confirm fresh StudioViewModel instances generate distinct random layer UUIDs.
        let id1 = try #require(vm1.project.foregroundLayers.first?.id)
        let id2 = try #require(vm2.project.foregroundLayers.first?.id)
        #expect(id1 != id2)

        // Starter digest MUST ignore random layer UUIDs and stay identical across clean launches.
        let digest1 = try ExportSceneFixtureValidator.computeStarterDigest(
            for: vm1,
            scriptVersion: Self.scriptVersion
        )
        let digest2 = try ExportSceneFixtureValidator.computeStarterDigest(
            for: vm2,
            scriptVersion: Self.scriptVersion
        )
        #expect(digest1 == digest2)
        #expect(digest1.count == 64)

        // Changing name, appearance, or script version MUST perturb the digest.
        let differentScriptDigest = try ExportSceneFixtureValidator.computeStarterDigest(
            for: vm1,
            scriptVersion: "2"
        )
        #expect(differentScriptDigest != digest1)

        vm2.selectedAppearance = .dark
        let darkDigest = try ExportSceneFixtureValidator.computeStarterDigest(
            for: vm2,
            scriptVersion: Self.scriptVersion
        )
        #expect(darkDigest != digest1)

        // Default sheet state starts with all 6 PlatformTarget cases selected.
        let state = ExportSheetSelectionState(fixtureMode: true)
        #expect(state.selectedTargets == Set(PlatformTarget.allCases))
        #expect(state.selectedTargets.count == 6)
        #expect(state.toggleAllButtonTitle == "Deselect All")
        #expect(state.isExportDisabled(isExporting: false) == false)
        #expect(state.isExportDisabled(isExporting: true) == true)
    }

    // MARK: - 2. Empty Selection Disables Export

    @Test("Deselecting all targets empties selection, flips button title, and disables export")
    func emptySelectionDisablesExport() {
        var state = ExportSheetSelectionState(fixtureMode: false)
        #expect(state.selectedTargets.count == PlatformTarget.allCases.count)

        state.toggleAll()
        #expect(state.selectedTargets.isEmpty)
        #expect(state.toggleAllButtonTitle == "Select All")
        #expect(state.isExportDisabled(isExporting: false) == true)
        #expect(state.canonicalSelectionFingerprint.isEmpty)
        #expect(state.beginExportIfAuthorized() == nil)

        // Toggling again restores all targets.
        state.toggleAll()
        #expect(state.selectedTargets == Set(PlatformTarget.allCases))
        #expect(state.toggleAllButtonTitle == "Deselect All")
        #expect(state.isExportDisabled(isExporting: false) == false)
    }

    // MARK: - 3. Partial Selection (Including Equal-Cardinality Distinct Subsets)

    @Test("Partial selection distinguishes equal-cardinality subsets with different members")
    func partialSelectionDistinguishesEqualCardinalitySubsets() {
        var subsetAState = ExportSheetSelectionState(selectedTargets: [], fixtureMode: true)
        subsetAState.setTarget(.apple, selected: true)
        subsetAState.setTarget(.android, selected: true)
        subsetAState.setTarget(.web, selected: true)

        var subsetBState = ExportSheetSelectionState(selectedTargets: [], fixtureMode: true)
        subsetBState.setTarget(.windows, selected: true)
        subsetBState.setTarget(.linux, selected: true)
        subsetBState.setTarget(.harmony, selected: true)

        // Cardinality is identical (3 vs 3), but member sets and fingerprints MUST differ.
        #expect(subsetAState.selectedTargets.count == 3)
        #expect(subsetBState.selectedTargets.count == 3)
        #expect(subsetAState.selectedTargets != subsetBState.selectedTargets)
        #expect(subsetAState != subsetBState)
        #expect(subsetAState.canonicalSelectionFingerprint == "android,apple,web")
        #expect(subsetBState.canonicalSelectionFingerprint == "harmony,linux,windows")
        #expect(subsetAState.canonicalSelectionFingerprint != subsetBState.canonicalSelectionFingerprint)

        // Both partial states show "Select All" and allow export when not exporting.
        #expect(subsetAState.toggleAllButtonTitle == "Select All")
        #expect(subsetBState.toggleAllButtonTitle == "Select All")
        #expect(subsetAState.isExportDisabled(isExporting: false) == false)
        #expect(subsetBState.isExportDisabled(isExporting: false) == false)
    }

    // MARK: - 4. Close & Reopen Restores Default All-Selected State

    @Test("Closing and reopening ExportSheet restores default all-selected state")
    @MainActor
    func closeAndReopenRestoresDefaultAllSelectedState() {
        let vm = makeIsolatedStarterViewModel()
        vm.isShowingExportSheet = true

        var sessionState = ExportSheetSelectionState(fixtureMode: true)
        sessionState.setTarget(.windows, selected: false)
        sessionState.setTarget(.linux, selected: false)
        #expect(sessionState.selectedTargets.count == 4)
        #expect(sessionState.toggleAllButtonTitle == "Select All")

        // Simulate dismissing sheet and presenting a fresh ExportSheetView instance.
        vm.isShowingExportSheet = false
        #expect(vm.isShowingExportSheet == false)

        vm.isShowingExportSheet = true
        let reopenedState = ExportSheetSelectionState.reopenedDefault(fixtureMode: true)
        #expect(reopenedState.selectedTargets == Set(PlatformTarget.allCases))
        #expect(reopenedState.selectedTargets.count == 6)
        #expect(reopenedState.toggleAllButtonTitle == "Deselect All")
        #expect(reopenedState.isExportDisabled(isExporting: false) == false)
        #expect(reopenedState.isChoosingFolder == false)
        #expect(reopenedState.exportError == nil)
    }

    // MARK: - 5. Overlong Synthetic Project Name & Appearance Subtitle Verification

    @Test("Overlong synthetic project name and appearance update subtitle and starter digest deterministically")
    @MainActor
    func overlongSyntheticNameAndAppearanceSubtitle() throws {
        let vm = makeIsolatedStarterViewModel(
            syntheticName: Self.overlongSyntheticAppName,
            appearance: .dark
        )

        #expect(vm.project.name == Self.overlongSyntheticAppName)
        #expect(vm.project.name.count > 120)

        let darkSubtitle = ExportSheetSelectionState.headerSubtitle(
            projectName: vm.project.name,
            appearance: vm.selectedAppearance
        )
        #expect(darkSubtitle == "Exports \(Self.overlongSyntheticAppName) (Dark appearance)")

        let darkDigest = try ExportSceneFixtureValidator.computeStarterDigest(
            for: vm,
            scriptVersion: Self.scriptVersion
        )

        // Verify all IconAppearance display names in subtitle formatting.
        let expectedLabels: [(IconAppearance, String)] = [
            (.defaultLight, "Light"),
            (.dark, "Dark"),
            (.clear, "Clear"),
            (.tinted, "Tinted"),
        ]
        var seenDigests: Set<String> = []
        for (appearance, label) in expectedLabels {
            vm.selectedAppearance = appearance
            let subtitle = ExportSheetSelectionState.headerSubtitle(
                projectName: vm.project.name,
                appearance: vm.selectedAppearance
            )
            #expect(subtitle == "Exports \(Self.overlongSyntheticAppName) (\(label) appearance)")
            let digest = try ExportSceneFixtureValidator.computeStarterDigest(
                for: vm,
                scriptVersion: Self.scriptVersion
            )
            seenDigests.insert(digest)
        }
        #expect(seenDigests.count == IconAppearance.allCases.count)
        #expect(seenDigests.contains(darkDigest))
    }

    // MARK: - 6. Unauthorized File Picker / Real Export Forbidden in Fixture Mode

    @Test("Fixture mode blocks file picker presentation and real filesystem export")
    func unauthorizedFilePickerAndRealExportForbiddenInFixtureMode() {
        var state = ExportSheetSelectionState(fixtureMode: true)

        let openedPicker = state.requestFolderPicker()
        #expect(openedPicker == false)
        #expect(state.isChoosingFolder == false)
        #expect(state.exportError == ExportSceneFixtureError.unauthorizedFilePickerInFixtureMode.localizedDescription)

        let authorizedTargets = state.beginExportIfAuthorized()
        #expect(authorizedTargets == nil)
        #expect(state.exportResult == nil)
        #expect(state.exportError == ExportSceneFixtureError.realExportForbiddenInFixtureMode.localizedDescription)
    }

    // MARK: - 7. Frozen Manifest & Intentional-Bad Input Rejection

    @Test("Frozen examples/faber.design.v1.json validates cleanly and matches ExportSheet semantics")
    @MainActor
    func frozenDesignManifestValidatesAndMatchesLiveState() throws {
        let manifestURL = Self.repoRootURL
            .appendingPathComponent("examples", isDirectory: true)
            .appendingPathComponent("faber.design.v1.json")
        let data = try Data(contentsOf: manifestURL)
        let manifest = try ExportSceneFixtureValidator.decodeAndValidate(from: data)

        #expect(manifest.version == 1)
        #expect(manifest.buildVariant == "direct")
        #expect(manifest.sceneID == "icon-studio.export-sheet")
        #expect(manifest.spacingBinding.allowedPoints == [4, 8, 12])
        #expect(manifest.spacingBinding.defaultPoints == Int(StudioMetrics.spaceXS))
        #expect(manifest.safety.allowFilePicker == false)
        #expect(manifest.safety.allowRealExport == false)
        #expect(manifest.baselineTimingSpec.medianReductionThresholdPercent == 30)

        // Verify every expected state in the manifest against ExportSheetSelectionState.
        let vm = makeIsolatedStarterViewModel(
            syntheticName: manifest.starter.syntheticAppName,
            appearance: manifest.starter.appearance
        )
        for expected in manifest.expectedStates {
            let targets = Set(expected.selectedTargets.compactMap(PlatformTarget.init(rawValue:)))
            #expect(targets.count == expected.selectedTargets.count)

            let state = ExportSheetSelectionState(selectedTargets: targets, fixtureMode: true)
            #expect(state.toggleAllButtonTitle == expected.expectedToggleTitle)
            #expect(state.isExportDisabled(isExporting: false) == !expected.expectedExportEnabled)

            let effectiveName = expected.syntheticAppName ?? manifest.starter.syntheticAppName
            let effectiveAppearance = expected.appearance ?? manifest.starter.appearance
            vm.project.name = effectiveName
            vm.selectedAppearance = effectiveAppearance
            let actualSubtitle = ExportSheetSelectionState.headerSubtitle(
                projectName: vm.project.name,
                appearance: vm.selectedAppearance
            )
            #expect(actualSubtitle == expected.expectedSubtitle)
        }

        // Verify partial-selection-a and partial-selection-b are equal-cardinality distinct subsets.
        let partialA = try #require(manifest.expectedStates.first { $0.id == "partial-selection-a" })
        let partialB = try #require(manifest.expectedStates.first { $0.id == "partial-selection-b" })
        #expect(partialA.selectedTargets.count == partialB.selectedTargets.count)
        #expect(Set(partialA.selectedTargets) != Set(partialB.selectedTargets))
    }

    @Test("Intentional-bad manifest and mutated invalid inputs are rejected")
    func intentionalBadInputRejected() throws {
        // 1. Committed intentional-bad fixture file must fail validation.
        let invalidURL = Self.repoRootURL
            .appendingPathComponent("examples", isDirectory: true)
            .appendingPathComponent("faber.design.v1.invalid.json")
        let invalidData = try Data(contentsOf: invalidURL)
        #expect(throws: ExportSceneFixtureError.self) {
            _ = try ExportSceneFixtureValidator.decodeAndValidate(from: invalidData)
        }

        // 2. Targeted single-defect mutations on the valid manifest must each fail with the exact error.
        let validURL = Self.repoRootURL
            .appendingPathComponent("examples", isDirectory: true)
            .appendingPathComponent("faber.design.v1.json")
        let validManifest = try ExportSceneFixtureValidator.decodeAndValidate(from: Data(contentsOf: validURL))

        // Unknown platform target
        let badTargetManifest = ExportSceneFixtureManifest(
            version: validManifest.version,
            buildVariant: validManifest.buildVariant,
            bundleIdentifier: validManifest.bundleIdentifier,
            sceneID: validManifest.sceneID,
            entryPoint: validManifest.entryPoint,
            starter: validManifest.starter,
            spacingBinding: validManifest.spacingBinding,
            safety: validManifest.safety,
            expectedStates: [
                .init(
                    id: "bad-target",
                    selectedTargets: ["apple", "solaris"],
                    expectedToggleTitle: "Select All",
                    expectedExportEnabled: true,
                    syntheticAppName: nil,
                    appearance: nil,
                    expectedSubtitle: "Exports Faber Export Fixture (Light appearance)"
                ),
            ],
            baselineTimingSpec: validManifest.baselineTimingSpec
        )
        #expect(throws: ExportSceneFixtureError.unknownPlatformTarget("solaris")) {
            try ExportSceneFixtureValidator.validate(badTargetManifest)
        }

        // Unsafe file picker enabled
        let unsafePickerManifest = ExportSceneFixtureManifest(
            version: validManifest.version,
            buildVariant: validManifest.buildVariant,
            bundleIdentifier: validManifest.bundleIdentifier,
            sceneID: validManifest.sceneID,
            entryPoint: validManifest.entryPoint,
            starter: validManifest.starter,
            spacingBinding: validManifest.spacingBinding,
            safety: .init(
                allowFilePicker: true,
                allowRealExport: false,
                forbidWorkbenchOpenProjectForStarter: true
            ),
            expectedStates: validManifest.expectedStates,
            baselineTimingSpec: validManifest.baselineTimingSpec
        )
        #expect(throws: ExportSceneFixtureError.unsafeFixturePolicy("allowFilePicker must be false in fixture mode")) {
            try ExportSceneFixtureValidator.validate(unsafePickerManifest)
        }

        // Random layer IDs not excluded from starter digest
        let unstableDigestManifest = ExportSceneFixtureManifest(
            version: validManifest.version,
            buildVariant: validManifest.buildVariant,
            bundleIdentifier: validManifest.bundleIdentifier,
            sceneID: validManifest.sceneID,
            entryPoint: validManifest.entryPoint,
            starter: .init(
                assetName: validManifest.starter.assetName,
                defaultScale: validManifest.starter.defaultScale,
                syntheticAppName: validManifest.starter.syntheticAppName,
                appearance: validManifest.starter.appearance,
                fixedClockISO8601: validManifest.starter.fixedClockISO8601,
                randomSeed: validManifest.starter.randomSeed,
                scriptVersion: validManifest.starter.scriptVersion,
                excludeRandomLayerIDs: false
            ),
            spacingBinding: validManifest.spacingBinding,
            safety: validManifest.safety,
            expectedStates: validManifest.expectedStates,
            baselineTimingSpec: validManifest.baselineTimingSpec
        )
        #expect(throws: ExportSceneFixtureError.randomLayerIDsMustBeExcluded) {
            try ExportSceneFixtureValidator.validate(unstableDigestManifest)
        }
    }
}

@Test func fixtureLaunchSelectionIsExplicitAndValidated() throws {
    func parse(_ ids: String) throws -> Set<PlatformTarget> {
        try FaberDesignFixtureLaunchConfig.parseStrict(
            arguments: ["FaberApp", "--design-scene", "icon-studio.export-sheet", "--design-fixture-selection", ids],
            environment: [:]).selectedTargets
    }
    #expect(try parse("apple,web") == [.apple, .web])
    #expect(try parse("none").isEmpty)
    #expect(throws: (any Error).self) { try parse("apple,apple") }
    #expect(throws: (any Error).self) { try parse("unknown") }
}

extension ExportSceneFixtureTests {
    @Test func fixtureFailuresAreTyped() throws {
        func parse(_ args: [String]) throws -> FaberDesignFixtureLaunchConfig {
            try FaberDesignFixtureLaunchConfig.parseStrict(arguments: ["app"] + args, environment: [:])
        }
        #expect(throws: FaberDesignFixtureLaunchError.unknownSceneOrFixture("appearance")) {
            try parse(["--design-scene", "appearance"])
        }
        let args = ["--design-scene", "export-sheet"]
        #expect(throws: FaberDesignFixtureLaunchError.unknownAppearance("purple")) {
            try parse(args + ["--design-fixture-appearance", "purple"])
        }
        #expect(throws: FaberDesignFixtureLaunchError.invalidSelection) {
            try parse(args + ["--design-fixture-selection", "apple,apple"])
        }
        let config = try parse(args + ["--design-fixture-selection", "linux,web"])
        #expect(config.selectedTargets == [.linux, .web])
        #expect(IconFixturePolicy.launch(scene: "export-sheet\0bad", appearance: "", targets: nil).active == false)
        #expect(IconFixturePolicy.Manifest().validate().code == 255)
        #expect(!IconFixturePolicy.current(.max, 0))
    }
}

extension ExportSceneFixtureTests {
    @Test @MainActor func fixtureAndBusyExportsStopBeforeFilesystemAccess() async throws {
        let studio = makeIsolatedStarterViewModel()
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: StudioViewModel.ExportRequestError.emptySelection) {
            try await studio.exportPlatforms([], to: destination, revealInFinder: false)
        }
        studio.isExporting = true
        await #expect(throws: StudioViewModel.ExportRequestError.busy) {
            try await studio.exportPlatforms([.web], to: destination, revealInFinder: false)
        }
        #expect(studio.isExporting)
        studio.isExporting = false
        let config = try FaberDesignFixtureLaunchConfig.parseStrict(
            arguments: ["app", "--design-scene", "export-sheet"], environment: [:])
        config.applyIfActive(to: studio)
        await #expect(throws: ExportSceneFixtureError.realExportForbiddenInFixtureMode) {
            try await studio.exportPlatforms([.web], to: destination, revealInFinder: false)
        }
        #expect(!studio.isExporting)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
}

extension ExportSceneFixtureTests {
    @Test func invalidManifestFieldsReachSharedValidator() throws {
        let url = Self.repoRootURL.appendingPathComponent("examples/faber.design.v1.json")
        let original = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        let root = try #require(original as? [String: Any])
        let changes: [(String, String, Any, ExportSceneFixtureError)] = [
            ("starter", "scriptVersion", "  \n", .missingRequiredField("starter.scriptVersion")),
            ("starter", "excludeRandomLayerIDs", false, .randomLayerIDsMustBeExcluded),
            ("spacingBinding", "allowedPoints", [4, 12, 8], .invalidSpacingBinding("allowedPoints must be [4, 8, 12]")),
            ("spacingBinding", "line", -1, .invalidSpacingBinding("file, line, and symbol must be populated")),
            ("safety", "allowRealExport", true, .unsafeFixturePolicy("allowRealExport must be false in fixture mode")),
            ("baselineTimingSpec", "pairedRunsTarget", 4,
                .invalidBaselineTimingSpec("pairedRunsTarget must be >= 5 and minimumPilotPairs >= 1")),
            ("baselineTimingSpec", "medianReductionThresholdPercent", 29,
                .invalidBaselineTimingSpec("metrics must be non-empty and medianReductionThresholdPercent >= 30")),
        ]
        for (section, key, value, error) in changes {
            var document = root
            var nested = try #require(root[section] as? [String: Any])
            nested[key] = value
            document[section] = nested
            let data = try JSONSerialization.data(withJSONObject: document)
            #expect(throws: error) { try ExportSceneFixtureValidator.decodeAndValidate(from: data) }
        }
    }
}
