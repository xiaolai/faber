import CryptoKit
import FaberCore
import Foundation

/// Pure state model backing `ExportSheetView` so selection semantics, subtitle formatting,
/// and fixture-mode export guards can be verified deterministically without launching GUI pickers.
struct ExportSheetSelectionState: Equatable, Sendable {
    var selectedTargets: Set<PlatformTarget>
    var isChoosingFolder: Bool
    var exportError: String?
    var exportResult: StudioExportSummary?
    let fixtureMode: Bool

    init(
        selectedTargets: Set<PlatformTarget> = Set(PlatformTarget.allCases),
        isChoosingFolder: Bool = false,
        exportError: String? = nil,
        exportResult: StudioExportSummary? = nil,
        fixtureMode: Bool = false
    ) {
        self.selectedTargets = selectedTargets
        self.isChoosingFolder = isChoosingFolder
        self.exportError = exportError
        self.exportResult = exportResult
        self.fixtureMode = fixtureMode
    }

    /// Re-creates fresh default sheet state matching SwiftUI `.sheet` presentation lifecycle.
    static func reopenedDefault(fixtureMode: Bool = false) -> ExportSheetSelectionState {
        ExportSheetSelectionState(fixtureMode: fixtureMode)
    }

    var toggleAllButtonTitle: String {
        selectedTargets.count == PlatformTarget.allCases.count ? "Deselect All" : "Select All"
    }

    /// Canonical sorted member fingerprint so equal-cardinality subsets with different members
    /// always produce distinct identities.
    var canonicalSelectionFingerprint: String {
        selectedTargets
            .map(\.rawValue)
            .sorted()
            .joined(separator: ",")
    }

    func isExportDisabled(isExporting: Bool) -> Bool {
        IconFixturePolicy.authorization(fixture: false, picker: false, count: selectedTargets.count, busy: isExporting) != 0
    }

    static func headerSubtitle(projectName: String, appearance: IconAppearance) -> String {
        "Exports \(projectName) (\(appearance.displayName) appearance)"
    }

    mutating func toggleAll() {
        if selectedTargets.count == PlatformTarget.allCases.count {
            selectedTargets.removeAll()
        } else {
            selectedTargets = Set(PlatformTarget.allCases)
        }
    }

    mutating func setTarget(_ target: PlatformTarget, selected: Bool) {
        if selected {
            selectedTargets.insert(target)
        } else {
            selectedTargets.remove(target)
        }
    }

    /// Attempts to open the folder picker. Always blocked in fixture mode.
    @discardableResult
    mutating func requestFolderPicker() -> Bool {
        guard IconFixturePolicy.authorization(fixture: fixtureMode, picker: true, count: selectedTargets.count, busy: false) == 0 else {
            isChoosingFolder = false
            exportError = ExportSceneFixtureError.unauthorizedFilePickerInFixtureMode.localizedDescription
            return false
        }
        isChoosingFolder = true
        return true
    }

    /// Returns the authorized targets to export, or `nil` when blocked by fixture mode or empty selection.
    mutating func beginExportIfAuthorized() -> Set<PlatformTarget>? {
        let decision = IconFixturePolicy.authorization(fixture: fixtureMode, picker: false, count: selectedTargets.count, busy: false)
        if decision == 1 {
            isChoosingFolder = false
            exportResult = nil
            exportError = ExportSceneFixtureError.realExportForbiddenInFixtureMode.localizedDescription
            return nil
        }
        guard decision == 0 else {
            return nil
        }
        exportError = nil
        exportResult = nil
        return selectedTargets
    }
}

/// Errors raised when validating `faber.design.v1.json` or enforcing fixture-mode safety invariants.
enum ExportSceneFixtureError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedVersion(Int)
    case invalidBuildVariant(String)
    case missingRequiredField(String)
    case unknownPlatformTarget(String)
    case duplicatePlatformTarget(stateID: String, target: String)
    case invalidSpacingBinding(String)
    case unsafeFixturePolicy(String)
    case randomLayerIDsMustBeExcluded
    case unauthorizedFilePickerInFixtureMode
    case realExportForbiddenInFixtureMode
    case missingStarterAsset(String)
    case invalidBaselineTimingSpec(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return "Unsupported faber.design.v1.json version: \(version) (expected 1)."
        case .invalidBuildVariant(let variant):
            return "Invalid build variant '\(variant)' for WI-001 pilot (expected 'direct')."
        case .missingRequiredField(let field):
            return "Missing required non-empty fixture field: \(field)."
        case .unknownPlatformTarget(let target):
            return "Unknown platform target in export fixture: '\(target)'."
        case .duplicatePlatformTarget(let stateID, let target):
            return "Duplicate platform target '\(target)' in expected state '\(stateID)'."
        case .invalidSpacingBinding(let reason):
            return "Invalid export sheet spacing binding: \(reason)."
        case .unsafeFixturePolicy(let reason):
            return "Unsafe fixture policy rejected: \(reason)."
        case .randomLayerIDsMustBeExcluded:
            return "Starter digest specification must exclude random ForegroundLayer UUIDs."
        case .unauthorizedFilePickerInFixtureMode:
            return "File picker is forbidden in ExportSheet fixture mode."
        case .realExportForbiddenInFixtureMode:
            return "Real filesystem export is forbidden in ExportSheet fixture mode."
        case .missingStarterAsset(let assetName):
            return "Starter asset '\(assetName)' is missing from StudioViewModel.assets."
        case .invalidBaselineTimingSpec(let reason):
            return "Invalid baseline timing benchmark spec: \(reason)."
        }
    }
}

/// Frozen `faber.design.v1.json` fixture manifest for WI-001 (Icon Studio ExportSheet pilot).
struct ExportSceneFixtureManifest: Codable, Equatable, Sendable {
    static let supportedVersion = 1

    struct StarterSpec: Codable, Equatable, Sendable {
        let assetName: String
        let defaultScale: Double
        let syntheticAppName: String
        let appearance: IconAppearance
        let fixedClockISO8601: String
        let randomSeed: Int
        let scriptVersion: String
        let excludeRandomLayerIDs: Bool
    }

    struct SpacingBindingSpec: Codable, Equatable, Sendable {
        let file: String
        let line: Int
        let symbol: String
        let defaultPoints: Int
        let allowedPoints: [Int]
        let forbidSharedMetricsEdit: Bool
    }

    struct SafetySpec: Codable, Equatable, Sendable {
        let allowFilePicker: Bool
        let allowRealExport: Bool
        let forbidWorkbenchOpenProjectForStarter: Bool
    }

    struct ExpectedStateSpec: Codable, Equatable, Sendable {
        let id: String
        let selectedTargets: [String]
        let expectedToggleTitle: String
        let expectedExportEnabled: Bool
        let syntheticAppName: String?
        let appearance: IconAppearance?
        let expectedSubtitle: String
    }

    struct BaselineTimingSpec: Codable, Equatable, Sendable {
        let baselineMethod: String
        let pairedRunsTarget: Int
        let minimumPilotPairs: Int
        let clockSource: String
        let animationsDisabled: Bool
        let metrics: [String]
        let medianReductionThresholdPercent: Int
    }

    let version: Int
    let buildVariant: String
    let bundleIdentifier: String
    let sceneID: String
    let entryPoint: String
    let starter: StarterSpec
    let spacingBinding: SpacingBindingSpec
    let safety: SafetySpec
    let expectedStates: [ExpectedStateSpec]
    let baselineTimingSpec: BaselineTimingSpec
}

/// Deterministic validator and starter-digest calculator for WI-001 ExportSheet fixtures.
enum ExportSceneFixtureValidator {
    static func decodeAndValidate(from data: Data) throws -> ExportSceneFixtureManifest {
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(ExportSceneFixtureManifest.self, from: data)
        try validate(manifest)
        return manifest
    }

    static func validate(_ manifest: ExportSceneFixtureManifest) throws {
        guard manifest.version == ExportSceneFixtureManifest.supportedVersion else {
            throw ExportSceneFixtureError.unsupportedVersion(manifest.version)
        }
        guard manifest.buildVariant == "direct" else {
            throw ExportSceneFixtureError.invalidBuildVariant(manifest.buildVariant)
        }
        if manifest.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ExportSceneFixtureError.missingRequiredField("bundleIdentifier")
        }
        if manifest.sceneID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ExportSceneFixtureError.missingRequiredField("sceneID")
        }
        if manifest.entryPoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ExportSceneFixtureError.missingRequiredField("entryPoint")
        }

        // Starter spec invariants
        if manifest.starter.assetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ExportSceneFixtureError.missingRequiredField("starter.assetName")
        }
        if manifest.starter.syntheticAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ExportSceneFixtureError.missingRequiredField("starter.syntheticAppName")
        }
        if manifest.starter.scriptVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ExportSceneFixtureError.missingRequiredField("starter.scriptVersion")
        }
        guard manifest.starter.excludeRandomLayerIDs else {
            throw ExportSceneFixtureError.randomLayerIDsMustBeExcluded
        }

        // Bounded spacing binding invariants (4, 8, 12 pt; never edit shared StudioMetrics)
        let binding = manifest.spacingBinding
        guard binding.allowedPoints.count == 3, binding.allowedPoints.allSatisfy(IconFixturePolicy.spacing),
              binding.allowedPoints == Array(Set(binding.allowedPoints)).sorted() else {
            throw ExportSceneFixtureError.invalidSpacingBinding("allowedPoints must be [4, 8, 12]")
        }
        guard binding.allowedPoints.contains(binding.defaultPoints) else {
            throw ExportSceneFixtureError.invalidSpacingBinding("defaultPoints \(binding.defaultPoints) is outside allowedPoints")
        }
        guard binding.forbidSharedMetricsEdit else {
            throw ExportSceneFixtureError.invalidSpacingBinding("forbidSharedMetricsEdit must be true")
        }
        guard binding.line > 0, !binding.file.isEmpty, !binding.symbol.isEmpty else {
            throw ExportSceneFixtureError.invalidSpacingBinding("file, line, and symbol must be populated")
        }

        // Fixture safety invariants: no file picker, no real export, no Workbench Open Project shortcut
        switch IconFixturePolicy.safety(picker: manifest.safety.allowFilePicker,
            write: manifest.safety.allowRealExport, isolated: manifest.safety.forbidWorkbenchOpenProjectForStarter) {
        case 0: break
        case 1: throw ExportSceneFixtureError.unsafeFixturePolicy("allowFilePicker must be false in fixture mode")
        case 2: throw ExportSceneFixtureError.unsafeFixturePolicy("allowRealExport must be false in fixture mode")
        default: throw ExportSceneFixtureError.unsafeFixturePolicy("forbidWorkbenchOpenProjectForStarter must be true")
        }

        // Expected states validation
        guard !manifest.expectedStates.isEmpty else {
            throw ExportSceneFixtureError.missingRequiredField("expectedStates")
        }
        for state in manifest.expectedStates {
            if state.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ExportSceneFixtureError.missingRequiredField("expectedStates[].id")
            }
            var seenTargets: Set<PlatformTarget> = []
            for rawTarget in state.selectedTargets {
                guard let parsed = PlatformTarget(rawValue: rawTarget) else {
                    throw ExportSceneFixtureError.unknownPlatformTarget(rawTarget)
                }
                if !seenTargets.insert(parsed).inserted {
                    throw ExportSceneFixtureError.duplicatePlatformTarget(stateID: state.id, target: rawTarget)
                }
            }
        }

        // Baseline timing spec validation
        let timing = manifest.baselineTimingSpec
        guard !timing.baselineMethod.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExportSceneFixtureError.invalidBaselineTimingSpec("baselineMethod must not be empty")
        }
        switch IconFixturePolicy.timing(runs: timing.pairedRunsTarget, pairs: timing.minimumPilotPairs,
            percent: timing.medianReductionThresholdPercent, disabled: timing.animationsDisabled,
            metrics: !timing.metrics.isEmpty) {
        case 0: break
        case 1:
            throw ExportSceneFixtureError.invalidBaselineTimingSpec("pairedRunsTarget must be >= 5 and minimumPilotPairs >= 1")
        case 2:
            throw ExportSceneFixtureError.invalidBaselineTimingSpec("animationsDisabled must be true")
        default:
            throw ExportSceneFixtureError.invalidBaselineTimingSpec("metrics must be non-empty and medianReductionThresholdPercent >= 30")
        }
    }

    /// Computes a stable SHA-256 hex digest over starter raw bytes, synthetic project name,
    /// appearance, and script version — explicitly excluding random `ForegroundLayer.id` UUIDs.
    static func computeStarterDigest(
        starterAssetBytes: Data,
        projectName: String,
        appearance: IconAppearance,
        scriptVersion: String
    ) -> String {
        var hasher = SHA256()
        let fields: [Data] = [
            Data("faber.export-scene-starter.v1".utf8),
            Data(scriptVersion.utf8),
            Data(projectName.utf8),
            Data(appearance.rawValue.utf8),
            starterAssetBytes,
        ]
        for field in fields {
            var lengthBE = UInt64(field.count).bigEndian
            withUnsafeBytes(of: &lengthBE) { hasher.update(bufferPointer: $0) }
            hasher.update(data: field)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Computes the deterministic starter digest directly from a live `StudioViewModel`,
    /// reading starter raw bytes by asset path and ignoring all random layer UUIDs.
    @MainActor
    static func computeStarterDigest(
        for viewModel: StudioViewModel,
        scriptVersion: String
    ) throws -> String {
        let assetName = viewModel.project.foregroundLayers.first?.assetPath
            ?? StarterArtwork.templateSVGAssetName
        guard let rawBytes = viewModel.assets[assetName] else {
            throw ExportSceneFixtureError.missingStarterAsset(assetName)
        }
        return computeStarterDigest(
            starterAssetBytes: rawBytes,
            projectName: viewModel.project.name,
            appearance: viewModel.selectedAppearance,
            scriptVersion: scriptVersion
        )
    }
}
