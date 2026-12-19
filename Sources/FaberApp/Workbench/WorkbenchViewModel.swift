import FaberCore
import FaberProtocol
import Foundation
import Observation

// MARK: - Faber Operate Workbench ViewModel

@Observable
@MainActor
final class WorkbenchViewModel {
    static let lastOpenedManifestKey = "faber.workbench.lastOpenedRepoPath"
    static let standardScenarios: [String] = ["Empty", "Typical", "Stress", "Error"]

    // MARK: - Project & Targets
    var projectURL: URL?
    var openedManifestURL: URL?
    var sessionManifestURL: URL? {
        openedManifestURL ?? projectURL?.appendingPathComponent(FaberManifest.defaultRelativePath)
    }
    var manifest: FaberManifest
    var projectLoadError: String?
    var isShowingProjectImporter: Bool = false
    var pngReview: PNGReviewSession?
    var canReplaceReview: Bool { pngReview?.canLeave ?? true }
    var targets: [WorkbenchTargetState] = []

    // MARK: - Stage Lenses & Selection
    var activeLens: WorkbenchLens = .focus
    var compareKind: WorkbenchCompareKind = .devices
    var isBrowserCompareActive: Bool {
        !WorkbenchMode.isAppStoreBuild && activeLens == .compare && compareKind == .browsers
    }
    let browserParity: BrowserParityViewModel

    var suggestedBrowserURL: String? {
        manifest.targets.sorted { $0.key < $1.key }.first { $0.value.platform == .web }?.value.app
    }
    var selectedDeviceClass: WorkbenchDeviceClass = .desktop
    var focusedTargetId: String = "" {
        didSet { if focusedTargetId != oldValue { previewQueue.removeAll() } }
    }
    var compareTargetIds: [String] = []
    var allowCrossClassCompare: Bool = false
    var compareOverflowRequests: [String] = []
    var scaleMode: StageScaleMode = .fit
    var inspectionOverlay: InspectionOverlayMode = .off
    var isLiveFrameHeld: Bool = false {
        didSet { if isLiveFrameHeld { previewQueue.removeAll() } }
    }
    @ObservationIgnored var previewQueue: [(PreviewInputSource, ActRequest.Action)] = []
    @ObservationIgnored var previewDispatch: Task<Void, Never>?

    // MARK: - Inspector Broadcast & Scenario Controls
    private var preferredScreenID = ""
    private var selectionScope: [String] = []
    var selectedScreenId: String {
        get {
            if orderedRouteIDs.contains(preferredScreenID) { return preferredScreenID }
            // Never substitute another route for an explicit invalid scenario.
            if !preferredScreenID.isEmpty && selectionScope == targetIDsForScope() { return "" }
            return defaultScreenID
        }
        set {
            preferredScreenID = newValue
            selectionScope = targetIDsForScope()
        }
    }

    var canBroadcastSelectedScreen: Bool {
        !targets.isEmpty && (manifest.routes.isEmpty || targets.allSatisfy {
            manifest.routes[selectedScreenId]?.targets[$0.id] != nil
        })
    }
    var selectedLinuxViewport: [Int]?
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
    var isPinModeEnabled: Bool = false {
        didSet { if isPinModeEnabled { previewQueue.removeAll() } }
    }
    var pendingPinDraft: PendingPinDraft?
    var pins: [PinRecord] = []
    var unsyncedPinIDs: Set<String> = []
    var selectedPinId: String?
    var lastPinFeedback: String?

    private struct PendingUpdatePinsSnapshot: Codable {
        let savedByPID: Int32
        let pins: [PinRecord]
    }

    static var pendingUpdatePinsURL: URL {
        FaberRuntimeProfile.current.dataDir
            .appendingPathComponent("pending-update-workbench-pins.json", isDirectory: false)
    }

    static func clearPendingUpdatePinsSnapshot(at url: URL = WorkbenchViewModel.pendingUpdatePinsURL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Persists unsynced or offline Workbench pins across Update & Restart so they are never lost
    /// and never permanently block future updates.
    func savePendingUpdatePinsSnapshot(to url: URL = WorkbenchViewModel.pendingUpdatePinsURL) throws {
        let livePinIDs = Set(pins.map(\.pinId))
        unsyncedPinIDs.formIntersection(livePinIDs)
        let toPreserve = pins.filter { unsyncedPinIDs.contains($0.pinId) || $0.session.hasPrefix("offline-") }
        guard !toPreserve.isEmpty else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let snapshot = PendingUpdatePinsSnapshot(
            savedByPID: ProcessInfo.processInfo.processIdentifier,
            pins: toPreserve
        )
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    /// Restores any unsynced/offline Workbench pins saved before Update & Restart.
    @discardableResult
    func restorePendingUpdatePinsIfPresent(
        from url: URL = WorkbenchViewModel.pendingUpdatePinsURL,
        allowSamePIDForTesting: Bool = false
    ) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(PendingUpdatePinsSnapshot.self, from: data) else {
            return false
        }
        if !allowSamePIDForTesting && snapshot.savedByPID == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        for pin in snapshot.pins.reversed() {
            if let existingIdx = pins.firstIndex(where: { $0.pinId == pin.pinId }) {
                pins[existingIdx] = pin
            } else {
                pins.insert(pin, at: 0)
            }
            unsyncedPinIDs.insert(pin.pinId)
        }
        try? fm.removeItem(at: url)
        return true
    }

    // MARK: - Daemon Sync, In-Process Static Audit & Run Ledger
    var daemonConnected: Bool = false
    var daemonError: String?
    var liveRuntimeGuidanceBanner: String?
    var isRunningStaticAudit: Bool = false
    var lastStaticAuditSummary: String?
    var runLedger: [RunLedgerEntry] = []

    let daemonClient: any AppDaemonBridgeProtocol
    let userDefaults: UserDefaults
    let permissionsManager: FaberPermissionsManager?
    var mediaConsumerTask: Task<Void, Never>?

    init(
        manifest: FaberManifest? = nil,
        daemonClient: (any AppDaemonBridgeProtocol)? = nil,
        userDefaults: UserDefaults = .standard,
        permissionsManager: FaberPermissionsManager? = nil
    ) {
        let initialManifest = manifest ?? WorkbenchManifestStore.makeStarterManifest()
        self.manifest = initialManifest
        #if DirectStudio && !FABER_APP_STORE
        let resolvedDaemon = daemonClient ?? AppDaemonBridge()
        #else
        let resolvedDaemon = daemonClient ?? SandboxedAppDaemonBridge()
        #endif
        self.daemonClient = resolvedDaemon
        self.browserParity = BrowserParityViewModel { try await resolvedDaemon.parity($0) }
        self.userDefaults = userDefaults
        self.permissionsManager = permissionsManager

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

    private func postureScope(_ target: WorkbenchTargetState) -> WorkbenchPolicy.Scope {
        WorkbenchPolicy.scope(platform: target.platform, declared: target.declaredFoldablePostures.count)
    }

    func disclosesPosture(for target: WorkbenchTargetState) -> Bool {
        postureScope(target) == .broadcast
    }

    func postureForBroadcast(to target: WorkbenchTargetState) -> FaberPosture? {
        WorkbenchPolicy.broadcast(scope: postureScope(target), selected: selectedPosture, current: target.posture)
    }

    // MARK: - Computed Projections

    var projectDisplayName: String {
        manifest.project.name
    }

    var primaryBundleIdentifier: String? {
        let preferredPlatforms: [FaberPlatform] = [.macos, .ios, .android, .harmony]
        for platform in preferredPlatforms {
            if let spec = manifest.targets.values.first(where: { $0.platform == platform }),
               let app = spec.app?.trimmingCharacters(in: .whitespacesAndNewlines),
               !app.isEmpty,
               app.contains("."),
               !app.contains("://"),
               !app.lowercased().hasSuffix(".exe") {
                return app
            }
        }
        return nil
    }

    var desktopTargets: [WorkbenchTargetState] {
        targets.filter { $0.deviceClass == .desktop }
    }

    var mobileTargets: [WorkbenchTargetState] {
        targets.filter { $0.deviceClass == .phone }
    }

    func targetDisplayTitle(for target: WorkbenchTargetState) -> String {
        if target.platform == .web && target.deviceClass == .phone {
            return "Web Phone"
        }
        return target.displayTitle
    }

    var focusedTarget: WorkbenchTargetState? {
        targets.first(where: { $0.id == focusedTargetId }) ?? targets.first
    }

    var filteredTargetsForActiveClass: [WorkbenchTargetState] {
        targets.filter { $0.deviceClass == selectedDeviceClass }
    }

    /// All non-focused targets in canonical 7-OS order so the Focus filmstrip shows every OS.
    var focusPeerTargets: [WorkbenchTargetState] {
        targets.filter { $0.id != focusedTarget?.id }
    }

    var orderedCompareTargets: [WorkbenchTargetState] {
        compareTargetIds.compactMap { targetState(id: $0) }
    }

    var linuxCompareIDs: [String] {
        guard let gnome = desktopTargets.first(where: { $0.desktop == .gnome }),
              let kde = desktopTargets.first(where: { $0.desktop == .kde }) else { return [] }
        return [gnome.id, kde.id]
    }

    func compareLinuxDesktops() {
        let pair = linuxCompareIDs
        guard let first = pair.first else { return }
        compareKind = .devices
        selectLens(.compare)
        focusTarget(first)
        compareTargetIds = pair
        applyScope = .visiblePeers
        if !orderedRouteIDs.contains(selectedScreenId) {
            selectedScreenId = defaultScreenID
        }
    }

    var linuxPreviewScope: [WorkbenchTargetState] {
        let scoped = targetIDsForScope().compactMap { targetState(id: $0) }
        return scoped.allSatisfy { $0.desktop != nil } ? scoped : []
    }

    var linuxViewportOptions: [[Int]] {
        let declared = linuxPreviewScope.compactMap { manifest.targets[$0.id]?.viewport }
        let current = linuxPreviewScope.map(\.viewport) + [selectedLinuxViewport].compactMap { $0 }
        return (declared + current + WorkbenchMetrics.linuxViewports).reduce(into: []) { options, size in
            if WorkbenchMetrics.supportsLinuxViewport(size), !options.contains(size) { options.append(size) }
        }
    }

    var linuxViewport: [Int] {
        if let selectedLinuxViewport { return selectedLinuxViewport }
        if let current = linuxPreviewScope.first?.viewport, WorkbenchMetrics.supportsLinuxViewport(current) { return current }
        return WorkbenchMetrics.linuxDefaultViewport
    }

    var defaultScreenID: String {
        let ids = orderedRouteIDs
        let previews = linuxPreviewScope
        return ids.first { id in
            previews.allSatisfy { manifest.routes[id]?.targets[$0.id]?.open == "demo:populated" }
        } ?? ids.first ?? ""
    }

    var orderedRouteIDs: [String] {
        let ids = targetIDsForScope()
        guard !ids.isEmpty else { return [] }
        return manifest.routes.keys.filter { route in
            ids.allSatisfy { manifest.routes[route]?.targets[$0] != nil }
        }.sorted()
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
        return postureScope(target) != .hidden
    }

    var projectPins: [PinRecord] {
        pins.filter { $0.projectId == manifest.project.id }
    }

    var openPins: [PinRecord] {
        projectPins.filter { $0.status == .open }
    }

    var resolvedPins: [PinRecord] {
        projectPins.filter { $0.status == .resolved }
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
        if target.desktop != nil {
            return "\(target.displayTitle) · Sway preview · \(target.statusWord.rawValue)"
        }
        return "\(target.displayTitle) · \(selectedScenarioName) · \(target.statusWord.rawValue)"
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

    /// A Finder event alone must not grant local agents access to a new file.
    @discardableResult
    func openPNGIfSelected(_ url: URL, fromPicker: Bool) -> Bool {
        guard url.isFileURL, url.host?.isEmpty != false, !url.hasDirectoryPath,
              url.pathExtension.lowercased() == "png", canReplaceReview else { return false }
        pngReview = PNGReviewSession(file: url, daemon: daemonClient, enableReview: fromPicker)
        selectLens(.focus)
        return true
    }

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
        switch WorkbenchPolicy.admission(
            count: compareTargetIds.count, duplicate: compareTargetIds.contains(targetId),
            sameClass: target.deviceClass == selectedDeviceClass, crossClass: allowCrossClassCompare
        ) {
        case .reject:
            return nil
        case .append:
            compareTargetIds.append(targetId)
            return nil
        case .overflow:
            compareOverflowRequests.append(targetId)
            return targetId
        }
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

    func recordLedgerEntry(kind: String, verdict: String, detail: String,
                           evidenceCells: [ReviewScenarioCell] = [], captureOnly: Bool = false) {
        let entry = RunLedgerEntry(
            id: UUID().uuidString,
            timestamp: ISO8601DateFormatter().string(from: Date()),
            kind: kind,
            verdict: verdict,
            detail: detail,
            evidenceCells: evidenceCells,
            captureOnly: captureOnly
        )
        runLedger.insert(entry, at: 0)
    }

    private func phoneCompareRank(_ target: WorkbenchTargetState) -> Int {
        switch target.platform {
        case .ios: 0
        case .android: 1
        case .harmony: 2
        case .web: 3
        default: 4
        }
    }
}
