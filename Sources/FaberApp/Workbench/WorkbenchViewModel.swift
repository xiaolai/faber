import Foundation
import SwiftUI
#if !FABER_APP_STORE
import AppKit
import FaberConformance
import FaberProtocol
import Observation
#endif

// MARK: - Top-Level Application Distribution Mode

/// Distribution split between the sandboxed Mac App Store Icon Studio build (`-DFABER_APP_STORE`)
/// and the Direct single-window Faber shell (Workbench + Icon Studio + Design Atlas).
enum WorkbenchMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case workbench
    case iconStudio
    case designAtlas

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .workbench: "Workbench"
        case .iconStudio: "Icon Studio"
        case .designAtlas: "Design Atlas"
        }
    }

    var symbolName: String {
        switch self {
        case .workbench: "macwindow.on.rectangle"
        case .iconStudio: "app.dashed"
        case .designAtlas: "book.closed"
        }
    }

    static var isAppStoreBuild: Bool {
        #if FABER_APP_STORE
        true
        #else
        false
        #endif
    }

    static var availableModes: [WorkbenchMode] {
        #if FABER_APP_STORE
        [.iconStudio]
        #else
        [.workbench, .iconStudio, .designAtlas]
        #endif
    }

    static var applicationDisplayTitle: String {
        #if FABER_APP_STORE
        "Faber - an icon smith"
        #else
        "Faber"
        #endif
    }
}

#if !FABER_APP_STORE

// MARK: - Operate Workbench Enums & Models

/// Three calm Stage Lenses in Faber Workbench (`⌘1`, `⌘2`, `⌘3`).
enum WorkbenchLens: String, CaseIterable, Identifiable, Hashable, Sendable {
    case focus
    case compare
    case review

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .focus: "Focus"
        case .compare: "Compare"
        case .review: "Review"
        }
    }

    var symbolName: String {
        switch self {
        case .focus: "rectangle.inset.filled"
        case .compare: "rectangle.split.2x1"
        case .review: "square.grid.3x2"
        }
    }

    var shortcutKey: KeyEquivalent {
        switch self {
        case .focus: "1"
        case .compare: "2"
        case .review: "3"
        }
    }
}

/// Device class boundary enforcing same-class comparisons (`Desktop` vs `Phone`).
enum WorkbenchDeviceClass: String, CaseIterable, Identifiable, Hashable, Sendable {
    case desktop
    case phone

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .desktop: "Desktop"
        case .phone: "Phone"
        }
    }

    var pinDeviceClass: PinRecord.DeviceClass {
        switch self {
        case .desktop: .desktop
        case .phone: .phone
        }
    }

    static func classify(platform: FaberPlatform, posture: FaberPosture?) -> WorkbenchDeviceClass {
        switch platform {
        case .macos, .windows, .linux:
            return .desktop
        case .ios, .android, .harmony:
            return .phone
        case .web:
            switch posture {
            case .phone, .tablet, .folded, .halfOpen, .unfolded:
                return .phone
            case .desktop, .none:
                return .desktop
            }
        }
    }
}

enum ScenarioAppearance: String, CaseIterable, Identifiable, Hashable, Sendable {
    case light = "Light"
    case dark = "Dark"
    case increaseContrast = "Increase Contrast"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var themeParam: String {
        switch self {
        case .light: "light"
        case .dark: "dark"
        case .increaseContrast: "dark"
        }
    }

    var contrastParam: String {
        switch self {
        case .increaseContrast: "increased"
        case .light, .dark: "normal"
        }
    }
}

enum ScenarioTypeScale: String, CaseIterable, Identifiable, Hashable, Sendable {
    case `default` = "Default"
    case large = "Large"
    case larger = "Larger"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var scaleMultiplier: Double {
        switch self {
        case .default: WorkbenchMetrics.typeScaleDefault
        case .large: WorkbenchMetrics.typeScaleLarge
        case .larger: WorkbenchMetrics.typeScaleLarger
        }
    }
}

enum ApplyScope: String, CaseIterable, Identifiable, Hashable, Sendable {
    case thisPlatform = "This platform"
    case visiblePeers = "Visible peers"
    case allTargets = "All targets"

    var id: String { rawValue }
    var displayName: String { rawValue }

    var wireValue: String {
        switch self {
        case .thisPlatform: "single"
        case .visiblePeers: "visible"
        case .allTargets: "all"
        }
    }
}

enum DiffViewMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case splitWipe = "Split Wipe"
    case onionSkin = "Onion-Skin"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

/// Visible review label for a new finding. Era adoption uses `era-shift` and never the word regression.
enum ReviewFindingTag: String, Hashable, Sendable {
    case none
    case eraShift = "era-shift"
}

enum PinVerifyBadge {
    static func title(_ state: PinRecord.Verification) -> String {
        switch state {
        case .stillFailing: "Still failing"
        case .cleared: "Cleared"
        case .needsALook: "Needs a look"
        }
    }
}

struct WorkbenchLocaleOption: Identifiable, Hashable, Sendable {
    let code: String
    let displayName: String
    let isPinned: Bool

    var id: String { code }

    static let defaultLocales: [WorkbenchLocaleOption] = [
        WorkbenchLocaleOption(code: "en-US", displayName: "English (US)", isPinned: false),
        WorkbenchLocaleOption(code: "zh-Hans", displayName: "中文", isPinned: true),
        WorkbenchLocaleOption(code: "ar", displayName: "العربية", isPinned: true),
        WorkbenchLocaleOption(code: "ja-JP", displayName: "日本語", isPinned: false),
    ]
}

struct WorkbenchTargetState: Identifiable, @unchecked Sendable {
    let id: String
    let platform: FaberPlatform
    let deviceClass: WorkbenchDeviceClass
    var posture: FaberPosture?
    var declaredFoldablePostures: [FaberPosture]
    var viewport: [Int]
    var sessionId: String?
    var epoch: UInt64
    var captureKind: CaptureKind
    var statusWord: TargetTileStatusWord
    var isApplying: Bool
    var isAsleep: Bool
    var lastGoodFrame: DecodedMediaFrame?
    var fallbackImagePath: String?
    var frameGeneration: UInt64
    var frameSeq: UInt64
    var latestObservation: InspectObservation?
    var contrastReport: GraderContrastReport?
    var auditReceipt: FaberProtocol.AuditReceipt?
    var unverifiedSettings: [String] = []
    var lastError: String?
}

struct PendingPinDraft: Equatable, Sendable {
    let targetId: String
    let nx: Double
    let ny: Double
    let candidateNodes: [InspectNode]
    /// `nil` selects `"Area / Human Taste"` instead of a specific DOM/AX node.
    var selectedNodeIndex: Int?
    var note: String

    var selectedNode: InspectNode? {
        guard let idx = selectedNodeIndex, candidateNodes.indices.contains(idx) else {
            return nil
        }
        return candidateNodes[idx]
    }
}

struct ReviewScenarioCell: Identifiable, Hashable, Sendable {
    let id: String
    let targetId: String
    let platform: FaberPlatform
    let screenId: String
    let screenTitle: String
    let scenarioName: String
    let appearance: ScenarioAppearance
    let beforeImagePath: String?
    let afterImagePath: String?
    let heatmapImagePath: String?
    let passed: Bool
    let ssim: Double?
    let observation: InspectObservation?
    var findingTag: ReviewFindingTag

    init(
        id: String,
        targetId: String,
        platform: FaberPlatform,
        screenId: String,
        screenTitle: String,
        scenarioName: String,
        appearance: ScenarioAppearance,
        beforeImagePath: String? = nil,
        afterImagePath: String? = nil,
        heatmapImagePath: String? = nil,
        passed: Bool,
        ssim: Double? = nil,
        observation: InspectObservation? = nil,
        findingTag: ReviewFindingTag = .none
    ) {
        self.id = id
        self.targetId = targetId
        self.platform = platform
        self.screenId = screenId
        self.screenTitle = screenTitle
        self.scenarioName = scenarioName
        self.appearance = appearance
        self.beforeImagePath = beforeImagePath
        self.afterImagePath = afterImagePath
        self.heatmapImagePath = heatmapImagePath
        self.passed = passed
        self.ssim = ssim
        self.observation = observation
        self.findingTag = findingTag
    }
}

struct DiffComparisonState: Equatable, Sendable {
    var cell: ReviewScenarioCell
    var mode: DiffViewMode = .splitWipe
    var splitRatio: Double = WorkbenchMetrics.diffDefaultSplit
    var onionOpacity: Double = WorkbenchMetrics.diffDefaultOnionOpacity
    var showHeatmap: Bool = false
    var showStructuralBounds: Bool = false
}

struct RunLedgerEntry: Identifiable, Hashable, Sendable {
    let id: String
    let timestamp: String
    let kind: String
    let verdict: String
    let detail: String
}

// MARK: - Faber Operate Workbench ViewModel

@Observable
@MainActor
final class WorkbenchViewModel {
    static let lastOpenedManifestKey = "faber.workbench.lastOpenedRepoPath"
    static let standardScenarios: [String] = ["Empty", "Typical", "Stress", "Error"]

    // MARK: - Project & Targets
    var projectURL: URL?
    var manifest: FaberManifest
    var projectLoadError: String?
    var isShowingProjectImporter: Bool = false
    var targets: [WorkbenchTargetState] = []

    // MARK: - Stage Lenses & Selection
    var activeLens: WorkbenchLens = .focus
    var selectedDeviceClass: WorkbenchDeviceClass = .desktop
    var focusedTargetId: String = ""
    var compareTargetIds: [String] = []
    var allowCrossClassCompare: Bool = false
    var compareOverflowRequests: [String] = []
    var scaleMode: StageScaleMode = .fit
    var inspectionOverlay: InspectionOverlayMode = .off
    var isLiveFrameHeld: Bool = false

    // MARK: - Inspector Broadcast & Scenario Controls
    var selectedScreenId: String = ""
    var selectedScenarioName: String = "Typical"
    var selectedAppearance: ScenarioAppearance = .light
    var selectedTypeScale: ScenarioTypeScale = .default
    var selectedLocale: String = "en-US"
    var selectedPosture: FaberPosture = .phone
    var applyScope: ApplyScope = .thisPlatform
    var isApplyingScenario: Bool = false

    // MARK: - Hover Measure
    var hoveredNode: InspectNode?
    var hoveredSiblingGapPt: Double?

    // MARK: - Review & Diff
    var reviewCells: [ReviewScenarioCell] = []
    var activeDiffState: DiffComparisonState?
    /// When true, Review keeps the diff overlay inline instead of jumping to Focus.
    var reviewKeepsDiffInline: Bool = false
    /// Platforms whose target era was adopted. New findings on these platforms read `era-shift`.
    var eraShiftPlatformKeys: Set<String> = []
    var higAtlasNeedsAttention: Bool = false

    // MARK: - Confirm-First Smart Pins
    var isPinModeEnabled: Bool = false
    var pendingPinDraft: PendingPinDraft?
    var pins: [PinRecord] = []
    var selectedPinId: String?
    var lastPinFeedback: String?

    // MARK: - Daemon Sync & Run Ledger
    var daemonConnected: Bool = false
    var daemonError: String?
    var runLedger: [RunLedgerEntry] = []

    private let daemonClient: any FaberDaemonClientProtocol
    private let userDefaults: UserDefaults
    private var mediaConsumerTask: Task<Void, Never>?

    init(
        manifest: FaberManifest? = nil,
        daemonClient: (any FaberDaemonClientProtocol)? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        let initialManifest = manifest ?? Self.makeStarterManifest()
        self.manifest = initialManifest
        self.daemonClient = daemonClient ?? FaberDaemonClient()
        self.userDefaults = userDefaults

        rebuildFromManifest(initialManifest)

        if manifest == nil {
            restoreLastOpenedProjectIfAvailable()
        }
        refreshEraAttention()
    }

    /// Phone compare order: iOS, Android, HarmonyOS, then Web phone. Desktop keeps manifest order.
    func orderedCompareCandidates(for deviceClass: WorkbenchDeviceClass) -> [WorkbenchTargetState] {
        let matching = targets.filter { $0.deviceClass == deviceClass }
        guard deviceClass == .phone else { return matching }
        return matching.sorted { phoneCompareRank($0) < phoneCompareRank($1) }
    }

    var phoneClassCompareCaption: String {
        orderedCompareCandidates(for: .phone).map(\.platform.displayTitle).joined(separator: " · ")
    }

    func disclosesPosture(for target: WorkbenchTargetState) -> Bool {
        (target.platform == .android || target.platform == .harmony) && target.declaredFoldablePostures.count == WorkbenchMetrics.postureDisclosureCount
    }

    /// Foldable Android and HarmonyOS disclose all six postures. Desktop is clamped on apply.
    func postureForBroadcast(to target: WorkbenchTargetState) -> FaberPosture? {
        guard disclosesPosture(for: target) else { return nil }
        if selectedPosture == .desktop { return target.posture ?? .phone }
        return selectedPosture
    }

    // MARK: - Computed Projections

    var projectDisplayName: String {
        manifest.project.name
    }

    var focusedTarget: WorkbenchTargetState? {
        targets.first(where: { $0.id == focusedTargetId }) ?? targets.first
    }

    var filteredTargetsForActiveClass: [WorkbenchTargetState] {
        targets.filter { $0.deviceClass == selectedDeviceClass }
    }

    var focusPeerTargets: [WorkbenchTargetState] {
        let classToMatch = focusedTarget?.deviceClass ?? selectedDeviceClass
        return targets.filter { $0.deviceClass == classToMatch && $0.id != focusedTarget?.id }
    }

    var orderedCompareTargets: [WorkbenchTargetState] {
        compareTargetIds.compactMap { targetState(id: $0) }
    }

    var orderedRouteIDs: [String] {
        manifest.routes.keys.sorted()
    }

    var orderedScenarioOptions: [String] {
        var list = Self.standardScenarios
        for key in manifest.fixtures.keys.sorted() {
            let cap = key.prefix(1).uppercased() + key.dropFirst()
            if !list.contains(where: { $0.caseInsensitiveCompare(cap) == .orderedSame }) {
                list.append(cap)
            }
        }
        if !selectedScenarioName.isEmpty && !list.contains(selectedScenarioName) {
            list.append(selectedScenarioName)
        }
        return list
    }

    var declaredMatrixScenarios: [(id: String, scenario: FaberManifest.Scenario)] {
        manifest.matrix.keys.sorted().compactMap { key in
            manifest.matrix[key].map { (key, $0) }
        }
    }

    var availableLocales: [WorkbenchLocaleOption] {
        var options = WorkbenchLocaleOption.defaultLocales
        for cell in manifest.matrix.values {
            if let loc = cell.locale, !loc.isEmpty, !options.contains(where: { $0.code == loc }) {
                options.append(WorkbenchLocaleOption(code: loc, displayName: loc, isPinned: false))
            }
        }
        return options
    }

    /// Posture is disclosed strictly when focused target is Android or HarmonyOS and declares foldable postures.
    var shouldDisclosePostureControl: Bool {
        guard let target = focusedTarget else { return false }
        guard target.platform == .android || target.platform == .harmony else { return false }
        return !target.declaredFoldablePostures.isEmpty
    }

    var openPins: [PinRecord] {
        pins.filter { $0.status == .open }
    }

    var resolvedPins: [PinRecord] {
        pins.filter { $0.status == .resolved }
    }

    var allTargetsApplyEstimateCount: Int {
        targets.count
    }

    func screenDisplayTitle(for routeId: String) -> String {
        manifest.routes[routeId]?.title ?? routeId
    }

    func targetState(id: String) -> WorkbenchTargetState? {
        targets.first(where: { $0.id == id })
    }

    /// Quiet stage tile header strictly matching `Platform · Scenario · StatusWord`.
    /// Never exposes raw session IDs, hostnames, or bundle IDs.
    func quietTileHeader(for targetId: String) -> String {
        guard let target = targetState(id: targetId) else {
            return "Target · \(selectedScenarioName) · Offline"
        }
        return "\(target.platform.displayTitle) · \(selectedScenarioName) · \(target.statusWord.rawValue)"
    }

    /// Formats contrast ratio honestly: `nil` renders as `"Unmeasured"` (never `"21:1"`).
    func formattedContrastRatio(_ ratio: Double?, status: String?) -> String {
        if let status, status.uppercased() == "UNVERIFIABLE" {
            return "Skipped (High Variance)"
        }
        guard let ratio else {
            return "Unmeasured"
        }
        return String(format: "%.1f : 1", ratio)
    }

    // MARK: - Lens, Device Class, Focus & Compare Actions

    func selectLens(_ lens: WorkbenchLens) {
        activeLens = lens
        if lens == .review {
            // Review lens never wakes sleeping guests.
            populateReviewCellsFromManifestIfEmpty()
        }
    }

    func selectDeviceClass(_ deviceClass: WorkbenchDeviceClass) {
        selectedDeviceClass = deviceClass
        let matching = orderedCompareCandidates(for: deviceClass)
        if !matching.contains(where: { $0.id == focusedTargetId }),
           let preferred = matching.first(where: { $0.lastGoodFrame != nil || $0.sessionId != nil }) ?? matching.first {
            focusTarget(preferred.id)
        }
        if !allowCrossClassCompare {
            compareTargetIds = Array(matching.prefix(WorkbenchMetrics.compareMaxInlineColumns).map(\.id))
        }
    }

    func focusTarget(_ targetId: String) {
        guard let target = targetState(id: targetId) else { return }
        focusedTargetId = target.id
        selectedDeviceClass = target.deviceClass
        if let posture = target.posture {
            selectedPosture = posture
        }
        hoveredNode = nil
        hoveredSiblingGapPt = nil
    }

    /// Adds a column in Compare view. Enforces same-device-class unless `allowCrossClassCompare` is opted-in,
    /// and returns an overflow target ID when already at 3 columns so UI opens it in a separate window.
    @discardableResult
    func addCompareTarget(_ targetId: String) -> String? {
        guard let target = targetState(id: targetId) else { return nil }
        if !allowCrossClassCompare && target.deviceClass != selectedDeviceClass {
            return nil
        }
        if compareTargetIds.contains(targetId) {
            return nil
        }
        if compareTargetIds.count >= WorkbenchMetrics.compareMaxInlineColumns {
            compareOverflowRequests.append(targetId)
            return targetId
        }
        compareTargetIds.append(targetId)
        return nil
    }

    func removeCompareTarget(_ targetId: String) {
        guard compareTargetIds.count > 1 else { return }
        compareTargetIds.removeAll { $0 == targetId }
    }

    func selectOverlay(_ mode: InspectionOverlayMode) {
        inspectionOverlay = mode
    }

    func toggleHoldLiveFrame() {
        isLiveFrameHeld.toggle()
    }

    /// `Esc` clears active transient controls in priority order: popover -> pin mode -> overlay -> diff.
    func clearTransientState() {
        if pendingPinDraft != nil {
            pendingPinDraft = nil
            return
        }
        if isPinModeEnabled {
            isPinModeEnabled = false
            return
        }
        if inspectionOverlay != .off {
            inspectionOverlay = .off
            return
        }
        if activeDiffState != nil {
            activeDiffState = nil
            isLiveFrameHeld = false
            reviewKeepsDiffInline = false
        }
    }

    // MARK: - Review & Diff Actions

    /// Stays on Review and opens Split Wipe, Onion-Skin, Heatmap, and Structural Bounds inline.
    func previewReviewDiff(_ cellId: String) {
        guard let cell = reviewCells.first(where: { $0.id == cellId }) else { return }
        activeDiffState = DiffComparisonState(cell: cell)
        reviewKeepsDiffInline = true
        activeLens = .review
    }

    func openReviewCellInDiff(_ cellId: String) {
        guard let cell = reviewCells.first(where: { $0.id == cellId }) else { return }
        focusTarget(cell.targetId)
        selectedScreenId = cell.screenId
        selectedScenarioName = cell.scenarioName
        selectedAppearance = cell.appearance
        isLiveFrameHeld = true
        reviewKeepsDiffInline = false
        activeLens = .focus
        activeDiffState = DiffComparisonState(cell: cell)
    }

    func toggleReviewHeatmap() {
        activeDiffState?.showHeatmap.toggle()
    }

    func toggleReviewStructuralBounds() {
        activeDiffState?.showStructuralBounds.toggle()
    }

    func noteEraShift(platformKey: String) {
        eraShiftPlatformKeys.insert(platformKey)
        if platformKey == "apple" {
            eraShiftPlatformKeys.insert("macos")
            eraShiftPlatformKeys.insert("ios")
        }
        retagReviewFindings()
    }

    func retagReviewFindings() {
        for index in reviewCells.indices {
            reviewCells[index].findingTag = findingTag(passed: reviewCells[index].passed, platform: reviewCells[index].platform)
        }
        if let cellID = activeDiffState?.cell.id, let cell = reviewCells.first(where: { $0.id == cellID }) {
            activeDiffState?.cell = cell
        }
    }

    func findingTag(passed: Bool, platform: FaberPlatform) -> ReviewFindingTag {
        guard !passed, eraShiftApplies(to: platform) else { return .none }
        return .eraShift
    }

    /// Reads the adoption. Does not write `faber.yaml`.
    func previewEraAdoption(platformKey: String, field: String, proposed: String) -> FaberEraTargetEditor.Adoption? {
        guard let yaml = projectYAMLText,
              let resolved = FaberEraTargetEditor.resolvedKey(yaml: yaml, requested: platformKey),
              let applied = FaberEraTargetEditor.apply(yaml: yaml, platformKey: resolved, field: field, proposed: proposed) else {
            return nil
        }
        return applied.adoption
    }

    /// Confirmed write of one era field. Restores the file if the manifest no longer parses.
    @discardableResult
    func commitEraAdoption(_ adoption: FaberEraTargetEditor.Adoption) -> Bool {
        guard let url = faberYAMLURL,
              let yaml = try? String(contentsOf: url, encoding: .utf8),
              let applied = FaberEraTargetEditor.apply(
                yaml: yaml,
                platformKey: adoption.platformKey,
                field: adoption.field,
                proposed: adoption.proposed
              ),
              applied.adoption.previous == adoption.previous else {
            return false
        }
        do {
            try applied.yaml.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return false
        }
        guard (try? FaberManifest.parse(yaml: applied.yaml)) != nil else {
            try? yaml.write(to: url, atomically: true, encoding: .utf8)
            return false
        }
        if let parsed = try? FaberManifest.parse(yaml: applied.yaml) {
            manifest = parsed
        }
        noteEraShift(platformKey: adoption.platformKey)
        refreshEraAttention()
        return true
    }

    func refreshEraAttention() {
        let directory = try? GuidelinesRegistry().resolveGuidelinesDirectory()
        higAtlasNeedsAttention = FaberEraDigest.needsAttention(
            guidelinesDirectory: directory,
            projectYAML: projectYAMLText
        )
    }

    // MARK: - Project Loading

    func loadProject(at url: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let repoURL: URL
        let loadTarget: URL
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            repoURL = url.standardizedFileURL
            loadTarget = repoURL
        } else {
            loadTarget = url.standardizedFileURL
            if url.lastPathComponent == "faber.routes.json" {
                repoURL = url.deletingLastPathComponent().deletingLastPathComponent()
            } else {
                repoURL = url.deletingLastPathComponent()
            }
        }

        do {
            let loaded: FaberManifest
            if loadTarget.pathExtension.lowercased() == "yaml" || loadTarget.pathExtension.lowercased() == "yml" || loadTarget.pathExtension.lowercased() == "json" {
                loaded = try FaberManifest.load(from: loadTarget)
            } else {
                loaded = try FaberManifest.load(fromRepo: repoURL)
            }
            manifest = loaded
            projectURL = repoURL
            projectLoadError = nil
            userDefaults.set(repoURL.path, forKey: Self.lastOpenedManifestKey)
            rebuildFromManifest(loaded)
        } catch {
            projectLoadError = error.localizedDescription
        }
    }

    private func restoreLastOpenedProjectIfAvailable() {
        guard let saved = userDefaults.string(forKey: Self.lastOpenedManifestKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty else {
            return
        }
        let url = URL(fileURLWithPath: saved)
        let yaml = url.appendingPathComponent(FaberManifest.defaultRelativePath)
        let legacy = url.appendingPathComponent(FaberManifest.legacyRelativePath)
        if FileManager.default.fileExists(atPath: yaml.path) || FileManager.default.fileExists(atPath: legacy.path) {
            loadProject(at: url)
        }
    }

    private func rebuildFromManifest(_ manifest: FaberManifest) {
        let sortedIDs = manifest.targets.keys.sorted()
        targets = sortedIDs.compactMap { id in
            guard let spec = manifest.targets[id] else { return nil }
            let devClass = WorkbenchDeviceClass.classify(platform: spec.platform, posture: spec.posture)
            var foldablePostures: [FaberPosture] = []
            if spec.platform == .android || spec.platform == .harmony {
                let foldableMarkers: Set<FaberPosture> = [.folded, .halfOpen, .unfolded]
                let declaredFoldable = spec.posture.map { foldableMarkers.contains($0) } ?? false
                let flowDeclaresFoldable = manifest.flows.values.flatMap(\.self).contains { step in
                    step.action.posture.map { foldableMarkers.contains($0) } ?? false
                }
                if declaredFoldable || flowDeclaresFoldable {
                    foldablePostures = Self.sixPostureDisclosure
                }
            }
            return WorkbenchTargetState(
                id: id,
                platform: spec.platform,
                deviceClass: devClass,
                posture: spec.posture,
                declaredFoldablePostures: foldablePostures,
                viewport: spec.viewport ?? Self.defaultViewport(for: spec.platform, deviceClass: devClass),
                sessionId: nil,
                epoch: 0,
                captureKind: spec.platform == .harmony ? .sampledPreview : .continuousVideo,
                statusWord: .offline,
                isApplying: false,
                isAsleep: false,
                lastGoodFrame: nil,
                fallbackImagePath: nil,
                frameGeneration: 0,
                frameSeq: 0,
                latestObservation: nil,
                contrastReport: nil,
                auditReceipt: nil,
                unverifiedSettings: [],
                lastError: nil
            )
        }

        if let primaryDesktop = targets
            .filter({ $0.deviceClass == .desktop })
            .max(by: { ($0.viewport.first ?? 0) < ($1.viewport.first ?? 0) }) {
            selectedDeviceClass = .desktop
            focusedTargetId = primaryDesktop.id
        } else if let firstAny = targets.first {
            selectedDeviceClass = firstAny.deviceClass
            focusedTargetId = firstAny.id
        }
        compareTargetIds = Array(
            orderedCompareCandidates(for: selectedDeviceClass)
                .prefix(WorkbenchMetrics.compareMaxInlineColumns)
                .map(\.id)
        )
        selectedScreenId = manifest.routes.keys.sorted().first ?? ""
        if let posture = focusedTarget?.posture {
            selectedPosture = posture
        }
        populateReviewCellsFromManifestIfEmpty()
    }

    // MARK: - Daemon Synchronization (`control.sock` + `media.sock`)

    func connectAndSyncWithDaemon() async {
        startMediaConsumerIfNeeded()
        do {
            let sessions = try await daemonClient.listSessions(targetId: nil, platform: nil)
            applyDaemonSessions(sessions, preservingErrors: false)

            for session in sessions where targets.contains(where: { $0.id == session.targetId }) {
                _ = try? await daemonClient.subscribeMedia(session: session.session, codecPref: "jpeg", maxFps: 30)
            }

            if let focused = focusedTarget, let sid = focused.sessionId {
                await refreshInspectionAndAudit(targetId: focused.id, sessionId: sid, epoch: focused.epoch)
            }
            if let remotePins = try? await daemonClient.listPins(projectId: manifest.project.id), !remotePins.isEmpty {
                pins = remotePins
            }
        } catch {
            daemonConnected = false
            daemonError = error.localizedDescription
        }
    }

    @discardableResult
    func refreshSessionsFromDaemon(preservingErrors: Bool = true) async -> Bool {
        do {
            let sessions = try await daemonClient.listSessions(targetId: nil, platform: nil)
            applyDaemonSessions(sessions, preservingErrors: preservingErrors)
            return true
        } catch {
            if !preservingErrors {
                daemonConnected = false
                daemonError = error.localizedDescription
            }
            return false
        }
    }

    private func applyDaemonSessions(_ sessions: [DaemonSessionSummary], preservingErrors: Bool) {
        daemonConnected = true
        daemonError = nil

        var matchedTargetIds = Set<String>()
        for session in sessions {
            if let idx = targets.firstIndex(where: { $0.id == session.targetId }) {
                matchedTargetIds.insert(targets[idx].id)
                targets[idx].sessionId = session.session
                targets[idx].epoch = session.epoch
                targets[idx].captureKind = session.captureKind
                targets[idx].isAsleep = (session.status.lowercased() == "asleep" || session.status.lowercased() == "paused")
                if preservingErrors && targets[idx].lastError != nil {
                    continue
                }
                if targets[idx].isAsleep {
                    targets[idx].statusWord = .asleep
                } else if session.captureKind == .sampledPreview {
                    targets[idx].statusWord = .sampled
                } else {
                    targets[idx].statusWord = .live
                }
            }
        }

        for idx in targets.indices where !matchedTargetIds.contains(targets[idx].id) {
            targets[idx].sessionId = nil
            targets[idx].isAsleep = false
            if preservingErrors && targets[idx].lastError != nil {
                continue
            }
            targets[idx].statusWord = .offline
        }
    }

    func stopDaemonStreams() {
        mediaConsumerTask?.cancel()
        mediaConsumerTask = nil
        daemonClient.stopMediaStreamListener()
    }

    private func startMediaConsumerIfNeeded() {
        guard mediaConsumerTask == nil else { return }
        daemonClient.startMediaStreamListener()
        let client = daemonClient
        mediaConsumerTask = Task { @MainActor [weak self] in
            for await frame in client.mediaFrames {
                if Task.isCancelled { break }
                self?.ingestMediaFrame(frame)
            }
        }
    }

    func ingestMediaFrame(_ frame: MediaFrame) {
        guard let idx = targets.firstIndex(where: { target in
            guard let sid = target.sessionId else { return false }
            return MediaFrameHeader.sessionHash(sid) == frame.header.sessionHash
        }) else {
            return
        }
        let targetId = targets[idx].id
        // Holding live frame (`Space`) freezes the focused tile at its current frame.
        if isLiveFrameHeld && targetId == focusedTargetId {
            return
        }
        // Drop stale out-of-order frames within the same generation.
        if frame.header.generation == targets[idx].frameGeneration && frame.header.seq <= targets[idx].frameSeq {
            return
        }
        guard let decoded = DecodedMediaFrame.decode(from: frame, sessionId: targets[idx].sessionId) else {
            return
        }
        targets[idx].lastGoodFrame = decoded
        targets[idx].frameGeneration = frame.header.generation
        targets[idx].frameSeq = frame.header.seq
        targets[idx].captureKind = frame.header.captureKind
        targets[idx].isAsleep = false
        if !targets[idx].isApplying && targets[idx].lastError == nil {
            let isSampled = frame.header.captureKind == .sampledPreview || !targets[idx].unverifiedSettings.isEmpty
            targets[idx].statusWord = isSampled ? .sampled : .live
        }
    }

    func refreshInspectionAndAudit(targetId: String, sessionId: String, epoch: UInt64) async {
        do {
            let req = try InspectRequest(session: sessionId, epoch: epoch, interactive: false, som: false, timeoutMs: 5000)
            let obs = try await daemonClient.inspect(request: req)
            updateObservation(obs, for: targetId)
            let contrast = await Self.computeContrastReport(for: obs)
            updateContrastReport(contrast, for: targetId)
            let receipt = try await daemonClient.runAudit(
                targetPath: nil,
                session: sessionId,
                snapshot: obs.snapshot,
                platform: obs.platform
            )
            updateAuditReceipt(receipt, for: targetId)
        } catch {
            await handlePostDispatchFailure(error, targetId: targetId, actionKind: "inspect")
        }
    }

    private nonisolated static func computeContrastReport(for observation: InspectObservation) async -> GraderContrastReport {
        guard observation.isGradable else {
            return GraderContrastReport(minTextRatio: nil, minUIRatio: nil, contrastStatus: "UNMEASURED", checkedColorPairs: 0)
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let unmeasured = GraderContrastReport(minTextRatio: nil, minUIRatio: nil, contrastStatus: "UNMEASURED", checkedColorPairs: 0)
                do {
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("faber-inspect-\(UUID().uuidString).json")
                    defer { try? FileManager.default.removeItem(at: tempURL) }
                    let encoded = try JSONEncoder().encode(observation)
                    try encoded.write(to: tempURL)
                    let imgPath = observation.frame.clean.image
                    let imgURL = FileManager.default.fileExists(atPath: imgPath) ? URL(fileURLWithPath: imgPath) : nil
                    let receipt = try GraderBridge().gradeInspectObservation(
                        inspectJSONURL: tempURL,
                        imageURL: imgURL,
                        platform: observation.platform.specPlatformID.rawValue
                    )
                    continuation.resume(returning: receipt.contrast ?? unmeasured)
                } catch {
                    continuation.resume(returning: unmeasured)
                }
            }
        }
    }

    // MARK: - Scenario Broadcast & Applying State

    func targetIDsForScope() -> [String] {
        switch applyScope {
        case .thisPlatform:
            return focusedTarget.map { [$0.id] } ?? []
        case .visiblePeers:
            if activeLens == .compare {
                return compareTargetIds
            }
            return filteredTargetsForActiveClass.map(\.id)
        case .allTargets:
            return targets.map(\.id)
        }
    }

    /// Transitions target tiles into `.applying` while strictly preserving `lastGoodFrame`.
    func beginApplyingState(targetIds: [String]) {
        isApplyingScenario = true
        for id in targetIds {
            if let idx = targets.firstIndex(where: { $0.id == id }) {
                targets[idx].isApplying = true
                targets[idx].statusWord = .applying
                targets[idx].lastError = nil
            }
        }
    }

    func applyScenarioToScope() async {
        let scopeIds = targetIDsForScope()
        beginApplyingState(targetIds: scopeIds)

        defer { isApplyingScenario = false }

        for id in scopeIds {
            guard let idx = targets.firstIndex(where: { $0.id == id }) else { continue }
            guard let sid = targets[idx].sessionId else {
                targets[idx].isApplying = false
                targets[idx].statusWord = targets[idx].isAsleep ? .asleep : (targets[idx].lastGoodFrame != nil ? .settled : .offline)
                continue
            }

            do {
                let results = try await daemonClient.setTargetState(
                    session: sid,
                    routeId: selectedScreenId.isEmpty ? nil : selectedScreenId,
                    fixture: selectedScenarioName.lowercased(),
                    theme: selectedAppearance.themeParam,
                    contrast: selectedAppearance.contrastParam,
                    textScale: selectedTypeScale.scaleMultiplier,
                    locale: selectedLocale,
                    posture: postureForBroadcast(to: targets[idx]),
                    scope: applyScope.wireValue
                )
                targets[idx].isApplying = false
                guard let res = results[sid] else {
                    targets[idx].lastError = "Missing target.set result for session \(sid)"
                    targets[idx].statusWord = .issues
                    await refreshSessionsFromDaemon(preservingErrors: true)
                    continue
                }
                if let newEpoch = res.epoch {
                    targets[idx].epoch = newEpoch
                }
                let unverified = res.unverifiedSettings ?? []
                targets[idx].unverifiedSettings = unverified

                if let err = res.error, !err.isEmpty {
                    targets[idx].lastError = err
                    targets[idx].statusWord = .issues
                } else {
                    targets[idx].lastError = nil
                    let isSampled = targets[idx].captureKind == .sampledPreview
                        || res.status.lowercased() == "sampled"
                        || !unverified.isEmpty
                    targets[idx].statusWord = isSampled ? .sampled : .live
                    if !unverified.isEmpty {
                        recordLedgerEntry(
                            kind: "target.set",
                            verdict: "SAMPLED",
                            detail: "\(targets[idx].platform.displayTitle): unverified \(unverified.joined(separator: ", "))"
                        )
                    }
                    await refreshInspectionAndAudit(targetId: id, sessionId: sid, epoch: targets[idx].epoch)
                }
            } catch {
                targets[idx].isApplying = false
                await handlePostDispatchFailure(error, targetId: id, actionKind: "target.set")
            }
        }
    }

    func wakeTarget(_ targetId: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        let target = targets[idx]
        targets[idx].isApplying = true
        targets[idx].statusWord = .applying
        targets[idx].lastError = nil

        do {
            let summary = try await daemonClient.startSession(
                targetId: target.id,
                platform: target.platform,
                manifestPath: projectURL?.appendingPathComponent(FaberManifest.defaultRelativePath).path,
                posture: target.posture,
                viewport: target.viewport,
                baseURL: target.platform == .web ? manifest.targets[target.id]?.app : nil,
                bundleId: target.platform != .web ? manifest.targets[target.id]?.app : nil
            )
            targets[idx].sessionId = summary.session
            targets[idx].epoch = summary.epoch
            targets[idx].captureKind = summary.captureKind
            targets[idx].isAsleep = false
            targets[idx].isApplying = false
            targets[idx].unverifiedSettings = []
            targets[idx].statusWord = summary.captureKind == .sampledPreview ? .sampled : .live
            _ = try? await daemonClient.subscribeMedia(session: summary.session, codecPref: "jpeg", maxFps: 30)
            await refreshInspectionAndAudit(targetId: target.id, sessionId: summary.session, epoch: summary.epoch)
        } catch {
            targets[idx].isApplying = false
            targets[idx].lastError = error.localizedDescription
            targets[idx].statusWord = .offline
        }
    }

    func runMatrixFromDaemon() async {
        guard let manifestPath = projectURL?.appendingPathComponent(FaberManifest.defaultRelativePath).path else {
            return
        }
        do {
            let result = try await daemonClient.runMatrix(manifestPath: manifestPath, targets: nil, scenarios: nil, routes: nil)
            reviewCells = result.cells.enumerated().map { idx, cell in
                let target = targetState(id: cell.target)
                return ReviewScenarioCell(
                    id: cell.id ?? "matrix-\(idx)",
                    targetId: cell.target,
                    platform: target?.platform ?? .web,
                    screenId: cell.route,
                    screenTitle: screenDisplayTitle(for: cell.route),
                    scenarioName: cell.scenario ?? "Typical",
                    appearance: (cell.theme?.lowercased() == "dark") ? .dark : .light,
                    beforeImagePath: cell.beforePath,
                    afterImagePath: cell.afterPath,
                    heatmapImagePath: cell.heatmapPath,
                    passed: cell.passed ?? true,
                    ssim: cell.ssim,
                    observation: nil,
                    findingTag: findingTag(passed: cell.passed ?? true, platform: target?.platform ?? .web)
                )
            }
            let passedCount = reviewCells.filter(\.passed).count
            recordLedgerEntry(
                kind: "matrix.run",
                verdict: passedCount == reviewCells.count ? "PASS" : "FAIL",
                detail: "\(passedCount)/\(reviewCells.count) cells passed"
            )
        } catch {
            daemonError = error.localizedDescription
        }
    }

    func forwardInteractiveTap(targetId: String, normalizedX: Double, normalizedY: Double) async {
        guard let target = targetState(id: targetId),
              let sessionId = target.sessionId,
              let snapshot = target.latestObservation?.snapshot else {
            return
        }
        do {
            let action = try ActRequest.Action(op: .tap, norm: [normalizedX, normalizedY])
            let req = try ActRequest(
                session: sessionId,
                epoch: target.epoch,
                snapshot: snapshot,
                actionId: UUID().uuidString,
                action: action,
                timeoutMs: 5000,
                thenInspect: true
            )
            let receipt = try await daemonClient.act(request: req)
            if let idx = targets.firstIndex(where: { $0.id == targetId }) {
                targets[idx].lastError = nil
            }
            if let obs = receipt.observation {
                updateObservation(obs, for: targetId)
            }
        } catch {
            await handlePostDispatchFailure(error, targetId: targetId, actionKind: "act")
        }
    }

    private func handlePostDispatchFailure(_ error: Error, targetId: String, actionKind: String) async {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }

        let agentFailure = (error as? AgentFailure) ?? (error as? DaemonClientError)?.agentFailureValue
        if let failure = agentFailure {
            targets[idx].lastError = "\(failure.code.rawValue): \(failure.message)"
            if failure.code == .outcomeUnknown {
                targets[idx].statusWord = .issues
            }
            recordLedgerEntry(
                kind: actionKind,
                verdict: failure.code.rawValue,
                detail: "\(targets[idx].platform.displayTitle): \(failure.message)"
            )
            await refreshSessionsFromDaemon(preservingErrors: true)
            return
        }

        let isAmbiguous = (error as? DaemonClientError)?.isAmbiguousPostDispatchFailure == true || (error is POSIXError)
        targets[idx].lastError = error.localizedDescription
        targets[idx].statusWord = .issues
        recordLedgerEntry(
            kind: actionKind,
            verdict: isAmbiguous ? "OUTCOME_UNKNOWN" : "ERROR",
            detail: "\(targets[idx].platform.displayTitle): \(error.localizedDescription)"
        )
        if isAmbiguous {
            await refreshSessionsFromDaemon(preservingErrors: true)
        }
    }

    // MARK: - Observation, Contrast & Audit Updates

    func updateObservation(_ observation: InspectObservation, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].latestObservation = observation
        if let route = observation.routeObserved, manifest.routes[route] != nil {
            selectedScreenId = route
        }
    }

    func updateAuditReceipt(_ receipt: FaberProtocol.AuditReceipt, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].auditReceipt = receipt
        if receipt.status == .fail {
            targets[idx].statusWord = .issues
        }
        recordLedgerEntry(
            kind: "audit.run",
            verdict: receipt.status.rawValue,
            detail: "\(targets[idx].platform.displayTitle): \(receipt.findings.count) finding(s)"
        )
    }

    func updateContrastReport(_ report: GraderContrastReport, for targetId: String) {
        guard let idx = targets.firstIndex(where: { $0.id == targetId }) else { return }
        targets[idx].contrastReport = report
    }

    // MARK: - Hover Measure

    func updateHover(normalizedX: Double?, normalizedY: Double?, for targetId: String) {
        guard let nx = normalizedX, let ny = normalizedY,
              let target = targetState(id: targetId),
              let obs = target.latestObservation else {
            hoveredNode = nil
            hoveredSiblingGapPt = nil
            return
        }
        let candidates = hitTestNodes(in: obs, normalizedX: nx, normalizedY: ny)
        guard let primary = candidates.first else {
            hoveredNode = nil
            hoveredSiblingGapPt = nil
            return
        }
        hoveredNode = primary
        hoveredSiblingGapPt = Self.computeNearestSiblingGap(for: primary, in: obs.nodes)
    }

    // MARK: - Confirm-First Smart Pin Loop

    @discardableResult
    func beginSmartPin(targetId: String, normalizedX: Double, normalizedY: Double) -> PendingPinDraft? {
        guard let target = targetState(id: targetId) else { return nil }
        let candidates: [InspectNode]
        if let obs = target.latestObservation {
            candidates = Array(hitTestNodes(in: obs, normalizedX: normalizedX, normalizedY: normalizedY).prefix(WorkbenchMetrics.pinMaxCandidates))
        } else {
            candidates = []
        }
        let draft = PendingPinDraft(
            targetId: targetId,
            nx: min(max(normalizedX, 0), 1),
            ny: min(max(normalizedY, 0), 1),
            candidateNodes: candidates,
            selectedNodeIndex: candidates.isEmpty ? nil : 0,
            note: ""
        )
        pendingPinDraft = draft
        return draft
    }

    @discardableResult
    func confirmPendingPin() -> PinRecord? {
        guard let draft = pendingPinDraft,
              let target = targetState(id: draft.targetId) else {
            return nil
        }
        let chosenNode = draft.selectedNode
        let cleanedNote = draft.note
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNote = (cleanedNote?.isEmpty == false) ? cleanedNote : nil

        let measuredRules: [String]
        if let chosenNode, let ref = chosenNode.ref, let findings = target.auditReceipt?.findings {
            measuredRules = findings
                .filter { $0.confidence == .measured && $0.ref == ref && $0.mutedReason == nil }
                .map(\.ruleId)
        } else {
            measuredRules = []
        }

        let scenario = PinRecord.Scenario(
            name: selectedScenarioName,
            appearance: selectedAppearance.displayName,
            type: selectedTypeScale.displayName,
            locale: selectedLocale,
            viewport: target.viewport,
            posture: shouldDisclosePostureControl ? selectedPosture : target.posture
        )

        let pinID = "pin-\(UUID().uuidString.prefix(8).lowercased())"
        let screen = selectedScreenId.isEmpty ? (orderedRouteIDs.first ?? "default") : selectedScreenId
        let reproduce = "faber act --target \(target.id) --route \(screen) && faber audit --live --platform \(target.platform.rawValue)"

        do {
            let record = try PinRecord(
                pinId: pinID,
                projectId: manifest.project.id,
                session: target.sessionId ?? "offline-\(target.id)",
                targetId: target.id,
                platform: target.platform,
                deviceClass: target.deviceClass.pinDeviceClass,
                screenId: screen,
                scenario: scenario,
                nx: draft.nx,
                ny: draft.ny,
                node: chosenNode,
                measuredRuleIds: measuredRules,
                note: finalNote,
                nodeCrop: "~/.faber/pins/\(pinID)/node.png",
                contextCrop: "~/.faber/pins/\(pinID)/context-256.png",
                reproduce: reproduce,
                status: .open,
                createdAt: ISO8601DateFormatter().string(from: Date())
            )
            pins.insert(record, at: 0)
            selectedPinId = record.pinId
            pendingPinDraft = nil
            isPinModeEnabled = false
            lastPinFeedback = "Confirmed pin on \(chosenNode?.ref ?? "Area / Human Taste")"

            if daemonConnected, let sid = target.sessionId {
                let client = daemonClient
                let snapshot = target.latestObservation?.snapshot
                let epoch = target.epoch
                let localID = record.pinId
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let daemonPin = try await client.addPin(
                            projectId: record.projectId,
                            session: sid,
                            targetId: record.targetId,
                            platform: record.platform,
                            deviceClass: record.deviceClass,
                            screenId: record.screenId,
                            scenario: record.scenario,
                            nx: record.nx,
                            ny: record.ny,
                            node: record.node,
                            snapshot: snapshot,
                            epoch: epoch,
                            measuredRuleIds: record.measuredRuleIds,
                            note: record.note
                        )
                        if let idx = self.pins.firstIndex(where: { $0.pinId == localID }) {
                            self.pins[idx] = daemonPin
                        } else {
                            self.replacePin(daemonPin)
                        }
                        if self.selectedPinId == localID {
                            self.selectedPinId = daemonPin.pinId
                        }
                    } catch {
                        self.lastPinFeedback = error.localizedDescription
                    }
                }
            }
            return record
        } catch {
            lastPinFeedback = error.localizedDescription
            return nil
        }
    }

    func setPinVerification(id: String, verifyState: PinRecord.Verification, afterSha: String?) {
        guard let idx = pins.firstIndex(where: { $0.pinId == id }) else { return }
        let old = pins[idx]
        guard let updated = try? PinRecord(
            pinId: old.pinId,
            projectId: old.projectId,
            session: old.session,
            targetId: old.targetId,
            platform: old.platform,
            deviceClass: old.deviceClass,
            screenId: old.screenId,
            scenario: old.scenario,
            nx: old.nx,
            ny: old.ny,
            node: old.node,
            measuredRuleIds: old.measuredRuleIds,
            note: old.note,
            nodeCrop: old.nodeCrop,
            contextCrop: old.contextCrop,
            reproduce: old.reproduce,
            beforeSha256: old.beforeSha256,
            afterSha256: afterSha,
            verifyState: verifyState,
            status: old.status,
            createdAt: old.createdAt,
            resolvedAt: old.resolvedAt,
            resolvedSha: old.resolvedSha
        ) else { return }
        pins[idx] = updated
    }

    /// Re-runs pin verification. A connected daemon wins. Otherwise the latest observation decides the inline badge.
    func reverifyPin(id: String) async {
        guard pins.contains(where: { $0.pinId == id }) else { return }
        if daemonConnected, let updated = try? await daemonClient.verifyPin(pinId: id) {
            replacePin(updated)
            lastPinFeedback = updated.verifyState.map(PinVerifyBadge.title) ?? "Re-verified"
            await refreshSessionsFromDaemon(preservingErrors: true)
            if let refreshed = targetState(id: updated.targetId), let sid = refreshed.sessionId {
                await refreshInspectionAndAudit(targetId: refreshed.id, sessionId: sid, epoch: refreshed.epoch)
            }
            return
        }
        let state = localPinVerification(id: id)
        let after = pins.first(where: { $0.pinId == id })?.afterSha256
        setPinVerification(id: id, verifyState: state, afterSha: after)
        lastPinFeedback = PinVerifyBadge.title(state)
    }

    /// Only human confirmation resolves a pin (`status = .resolved`).
    func resolvePin(id: String) {
        guard let idx = pins.firstIndex(where: { $0.pinId == id }) else { return }
        let old = pins[idx]
        guard let updated = try? PinRecord(
            pinId: old.pinId,
            projectId: old.projectId,
            session: old.session,
            targetId: old.targetId,
            platform: old.platform,
            deviceClass: old.deviceClass,
            screenId: old.screenId,
            scenario: old.scenario,
            nx: old.nx,
            ny: old.ny,
            node: old.node,
            measuredRuleIds: old.measuredRuleIds,
            note: old.note,
            nodeCrop: old.nodeCrop,
            contextCrop: old.contextCrop,
            reproduce: old.reproduce,
            beforeSha256: old.beforeSha256,
            afterSha256: old.afterSha256,
            verifyState: old.verifyState,
            status: .resolved,
            createdAt: old.createdAt,
            resolvedAt: ISO8601DateFormatter().string(from: Date()),
            resolvedSha: old.afterSha256
        ) else { return }
        pins[idx] = updated
        if daemonConnected {
            let client = daemonClient
            Task { @MainActor [weak self] in
                if let synced = try? await client.resolvePin(pinId: id) {
                    self?.replacePin(synced)
                }
            }
        }
    }

    func formatAgentBrief(for pin: PinRecord) -> String {
        let rulesLine = pin.measuredRuleIds.isEmpty ? "human taste" : pin.measuredRuleIds.joined(separator: ", ")
        let nodeDesc: String
        if let n = pin.node {
            nodeDesc = "\(n.ref ?? "@unindexed") \(n.role) \"\(n.name)\" nativeId=\(n.nativeId ?? "none") bounds=(\(Int(n.bounds.x)),\(Int(n.bounds.y)),\(Int(n.bounds.width)),\(Int(n.bounds.height)))"
        } else {
            nodeDesc = "Area / Human Taste at (\(String(format: "%.2f", pin.nx)), \(String(format: "%.2f", pin.ny)))"
        }
        return """
        # Faber Smart Pin Brief (\(pin.pinId))
        - Project: \(pin.projectId) · Target: \(pin.targetId) (\(pin.platform.rawValue) / \(pin.deviceClass.rawValue))
        - Screen: \(pin.screenId) · Scenario: \(pin.scenario.name) · \(pin.scenario.appearance) · \(pin.scenario.type) · \(pin.scenario.locale)
        - Viewport: \(pin.scenario.viewport[0])x\(pin.scenario.viewport[1])\(pin.scenario.posture.map { " · Posture: \($0.rawValue)" } ?? "")
        - Confirmed Target: \(nodeDesc)
        - Measured Findings: \(rulesLine)
        - Note: \(pin.note ?? "(none)")
        - Crops: node=\(pin.nodeCrop) | context=\(pin.contextCrop)
        - Scope Fence: \(pin.scope)
        - Reproduce: \(pin.reproduce)
        """
    }

    @discardableResult
    func copyAgentBrief(for pin: PinRecord) -> String {
        let brief = formatAgentBrief(for: pin)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(brief, forType: .string)
        lastPinFeedback = "Copied Agent Brief (\(pin.pinId))"
        return brief
    }

    // MARK: - Private Hit Testing & Helpers

    private static let sixPostureDisclosure: [FaberPosture] = [
        .phone, .tablet, .folded, .halfOpen, .unfolded, .desktop,
    ]

    private func phoneCompareRank(_ target: WorkbenchTargetState) -> Int {
        switch target.platform {
        case .ios: 0
        case .android: 1
        case .harmony: 2
        case .web: 3
        default: 4
        }
    }

    private func eraShiftApplies(to platform: FaberPlatform) -> Bool {
        if eraShiftPlatformKeys.contains(platform.rawValue) { return true }
        if eraShiftPlatformKeys.contains("apple"), platform == .macos || platform == .ios { return true }
        return false
    }

    private var faberYAMLURL: URL? {
        guard let projectURL else { return nil }
        let yaml = projectURL.appendingPathComponent(FaberManifest.defaultRelativePath)
        return FileManager.default.fileExists(atPath: yaml.path) ? yaml : nil
    }

    var projectYAMLForAtlas: String? { projectYAMLText }

    private var projectYAMLText: String? {
        guard let faberYAMLURL else { return nil }
        return try? String(contentsOf: faberYAMLURL, encoding: .utf8)
    }

    private func replacePin(_ record: PinRecord) {
        if let index = pins.firstIndex(where: { $0.pinId == record.pinId }) {
            pins[index] = record
        } else {
            pins.insert(record, at: 0)
        }
    }

    private func localPinVerification(id: String) -> PinRecord.Verification {
        guard let pin = pins.first(where: { $0.pinId == id }),
              let target = targetState(id: pin.targetId),
              let observation = target.latestObservation,
              let node = pin.node,
              let nativeID = node.nativeId,
              !nativeID.isEmpty,
              !pin.measuredRuleIds.isEmpty else {
            return .needsALook
        }
        let matches = observation.nodes.filter { $0.nativeId == nativeID && $0.role == node.role }
        guard matches.count == 1, let current = matches.first, let receipt = target.auditReceipt else {
            return .needsALook
        }
        let stillFailing = receipt.findings.contains { finding in
            finding.ref == current.ref
                && pin.measuredRuleIds.contains(finding.ruleId)
                && finding.confidence == .measured
                && finding.mutedReason == nil
        }
        return stillFailing ? .stillFailing : .cleared
    }

    private func hitTestNodes(in obs: InspectObservation, normalizedX: Double, normalizedY: Double) -> [InspectNode] {
        let width = obs.viewport?.width ?? Double(obs.frame.clean.px[0])
        let height = obs.viewport?.height ?? Double(obs.frame.clean.px[1])
        let px = normalizedX * width
        let py = normalizedY * height

        return obs.nodes
            .filter { node in
                let b = node.hit ?? node.bounds
                return px >= b.x && px <= (b.x + b.width) && py >= b.y && py <= (b.y + b.height)
            }
            .sorted { lhs, rhs in
                let lArea = lhs.bounds.width * lhs.bounds.height
                let rArea = rhs.bounds.width * rhs.bounds.height
                if abs(lArea - rArea) > 0.5 {
                    return lArea < rArea
                }
                return lhs.interactive && !rhs.interactive
            }
    }

    private static func computeNearestSiblingGap(for node: InspectNode, in nodes: [InspectNode]) -> Double? {
        let siblings = nodes.filter { other in
            other.ref != node.ref && ((node.parentRef != nil && other.parentRef == node.parentRef) || (node.rowGroup != nil && other.rowGroup == node.rowGroup))
        }
        guard !siblings.isEmpty else { return nil }
        var bestGap: Double?
        for sib in siblings {
            let dx = max(0, max(sib.bounds.x - (node.bounds.x + node.bounds.width), node.bounds.x - (sib.bounds.x + sib.bounds.width)))
            let dy = max(0, max(sib.bounds.y - (node.bounds.y + node.bounds.height), node.bounds.y - (sib.bounds.y + sib.bounds.height)))
            let dist = (dx > 0 && dy > 0) ? hypot(dx, dy) : max(dx, dy)
            if bestGap == nil || dist < bestGap! {
                bestGap = dist
            }
        }
        return bestGap
    }

    private func populateReviewCellsFromManifestIfEmpty() {
        guard reviewCells.isEmpty else { return }
        if !declaredMatrixScenarios.isEmpty {
            reviewCells = declaredMatrixScenarios.map { id, cell in
                let target = targetState(id: cell.target)
                return ReviewScenarioCell(
                    id: id,
                    targetId: cell.target,
                    platform: target?.platform ?? .web,
                    screenId: cell.route,
                    screenTitle: screenDisplayTitle(for: cell.route),
                    scenarioName: (cell.fixture ?? "Typical").capitalized,
                    appearance: cell.theme == .dark ? .dark : .light,
                    beforeImagePath: nil,
                    afterImagePath: nil,
                    heatmapImagePath: nil,
                    passed: true,
                    ssim: nil,
                    observation: nil
                )
            }
        } else {
            reviewCells = targets.prefix(4).map { target in
                let routeId = orderedRouteIDs.first ?? "inbox"
                return ReviewScenarioCell(
                    id: "\(target.id)-\(routeId)",
                    targetId: target.id,
                    platform: target.platform,
                    screenId: routeId,
                    screenTitle: screenDisplayTitle(for: routeId),
                    scenarioName: selectedScenarioName,
                    appearance: selectedAppearance,
                    beforeImagePath: nil,
                    afterImagePath: nil,
                    heatmapImagePath: nil,
                    passed: true,
                    ssim: nil,
                    observation: nil
                )
            }
        }
    }

    private func recordLedgerEntry(kind: String, verdict: String, detail: String) {
        let entry = RunLedgerEntry(
            id: UUID().uuidString,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            kind: kind,
            verdict: verdict,
            detail: detail
        )
        runLedger.insert(entry, at: 0)
    }

    private static func defaultViewport(for platform: FaberPlatform, deviceClass: WorkbenchDeviceClass) -> [Int] {
        switch (platform, deviceClass) {
        case (.web, .desktop), (.macos, _), (.windows, _), (.linux, _):
            return [1440, 900]
        case (.web, .phone), (.ios, _), (.android, _), (.harmony, _):
            return [390, 844]
        }
    }

    private static func makeStarterManifest() -> FaberManifest {
        let starterYAML = """
        version: 1
        project:
          id: starter
          name: Faber Starter
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            app: "com.example.starter"
            posture: desktop
            viewport: [1280, 800]
          windowsMain:
            platform: windows
            app: "Starter.exe"
            posture: desktop
            viewport: [1280, 800]
          linuxMain:
            platform: linux
            app: "starter"
            posture: desktop
            viewport: [1280, 800]
          webPhone:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: phone
            viewport: [390, 844]
          iosMain:
            platform: ios
            app: "com.example.starter.ios"
            posture: phone
            viewport: [393, 852]
          androidFold:
            platform: android
            app: "com.example.starter.android"
            posture: unfolded
            viewport: [841, 701]
          harmonyPhone:
            platform: harmony
            app: "com.example.starter.harmony"
            posture: phone
            viewport: [390, 844]
        fixtures:
          typical:
            webDesktop: { ready: "inbox-list" }
            macosMain: { ready: "inbox-list" }
            androidFold: { ready: "inbox-list" }
        routes:
          inbox:
            title: "Inbox Workspace"
            webDesktop: { open: "/inbox", ready: "inbox-list" }
            macosMain: { open: "starter://inbox" }
            windowsMain: { open: "starter://inbox" }
            linuxMain: { open: "starter://inbox" }
            webPhone: { open: "/inbox" }
            iosMain: { open: "starter://inbox" }
            androidFold: { open: "starter://inbox" }
            harmonyPhone: { open: "starter://inbox" }
          settings:
            title: "Preferences"
            webDesktop: { open: "/settings" }
            macosMain: { open: "starter://settings" }
            iosMain: { open: "starter://settings" }
            androidFold: { open: "starter://settings" }
        matrix:
          webDesktopTypicalLight:
            target: webDesktop
            route: inbox
            fixture: typical
            theme: light
            contrast: normal
            locale: en-US
            textScale: 1.0
          webDesktopTypicalDark:
            target: webDesktop
            route: inbox
            fixture: typical
            theme: dark
            contrast: normal
            locale: en-US
            textScale: 1.0
        """
        return try! FaberManifest.parse(yaml: starterYAML)
    }
}

#endif
