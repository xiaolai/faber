import CryptoKit
import FaberPluginHostUI
import FaberCore
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation
import Observation

// MARK: - Faber Operate Workbench ViewModel

@Observable
@MainActor
final class WorkbenchViewModel {
    static let lastOpenedManifestKey = "faber.workbench.lastOpenedRepoPath"
    static let lastAppliedSwitchSeqKey = "faber.workbench.lastAppliedSwitchSeq"
    static let standardScenarios: [String] = ["Empty", "Typical", "Stress", "Error"]

    // MARK: - Project & Targets
    // A reopen at the same URL must invalidate outstanding daemon responses.
    var projectGeneration = UUID()
    @ObservationIgnored var capabilityTicket = UUID()
    @ObservationIgnored var syncTicket = UUID()
    @ObservationIgnored var activeSSHTunnels: [String: SSHPortTunnelLease] = [:]

    func registerSSHTunnel(_ lease: SSHPortTunnelLease, forSession sessionId: String) {
        if let existing = activeSSHTunnels.removeValue(forKey: sessionId), existing !== lease {
            existing.close()
        }
        activeSSHTunnels[sessionId] = lease
    }

    func closeSSHTunnel(forSession sessionId: String) {
        activeSSHTunnels.removeValue(forKey: sessionId)?.close()
    }

    func closeAllSSHTunnels() {
        let leases = Array(activeSSHTunnels.values)
        activeSSHTunnels.removeAll()
        for lease in leases {
            lease.close()
        }
    }
    struct ProjectContext: Equatable {
        let generation: UUID
        let url: URL?
        let project: String
    }
    var projectContext: ProjectContext {
        ProjectContext(generation: projectGeneration, url: sessionManifestURL, project: manifest?.project.id ?? "")
    }
    var projectURL: URL?
    var openedManifestURL: URL?
    var sessionManifestURL: URL? {
        openedManifestURL ?? projectURL?.appendingPathComponent(FaberManifest.defaultRelativePath)
    }
    var manifest: FaberManifest?
    var quarantinedPlatforms: [FaberPlatform: ManifestDiagnostic] = [:]
    var projectWarnings: [ManifestDiagnostic] = []
    var projectLoadError: String? {
        didSet {
            errorStateStore?.mirrorGUIError(action: "workbench.projectLoadError", message: projectLoadError)
        }
    }
    var isShowingProjectImporter = false {
        didSet { if isShowingProjectImporter { focusedGuestKeys = nil } }
    }
    var sharingDestination: SharingDestination? {
        didSet { if sharingDestination != nil { focusedGuestKeys = nil } }
    }

    // The window's onKeyPress can see keystrokes while its sheet is editing text.
    var stageInputSuspended: Bool {
        if sharingDestination != nil { return true }
        if healthModel.isPresented { return true }
        return isShowingProjectImporter
    }

    var pngReview: PNGReviewSession?
    var canReplaceReview: Bool { pngReview?.canLeave ?? true }
    var targets: [WorkbenchTargetState] = []
    var iPhoneDuoBinding: IPhoneDuoBinding?

    /// Canonical 13-surface matrix backed by Rust `faber_surface_profile_v1`.
    var allSurfaceProfiles: [FaberSurfaceDescriptor] {
        FaberSurfaceDescriptor.allProfiles
    }

    /// Resolves the canonical 13-surface profile for a given target (promoting `iPad`, `Apple Watch`, `Apple TV`, and `iPhone Duo` to first-class surfaces).
    func surfaceProfile(for target: WorkbenchTargetState) -> FaberSurfaceDescriptor {
        let lowerID = target.id.lowercased()
        let tokens = Set(lowerID.split { $0 == "-" || $0 == "_" || $0 == "." || $0 == " " }.map(String.init))
        if target.sessionId?.hasPrefix("rfb-") == true
            || lowerID == "real-machine"
            || lowerID.hasPrefix("real-machine-")
            || lowerID.hasPrefix("real-machine_")
            || tokens.contains("rfb")
            || tokens.contains("vnc") {
            return FaberSurfaceID.realMachine.profile
        }
        switch target.platform {
        case .macos: return FaberSurfaceID.macos.profile
        case .windows: return FaberSurfaceID.windows.profile
        case .linux: return target.desktop == .kde ? FaberSurfaceID.linuxKDE.profile : FaberSurfaceID.linuxGNOME.profile
        case .web: return FaberSurfaceID.web.profile
        case .android: return FaberSurfaceID.android.profile
        case .harmony: return FaberSurfaceID.harmony.profile
        case .ios:
            if let binding = iPhoneDuoBinding, binding.isValid,
               binding.primaryTargetID == target.id || binding.secondaryTargetID == target.id {
                return FaberSurfaceID.iphoneDuo.profile
            }
            if tokens.contains("duo") || lowerID == "iphoneduo" {
                return FaberSurfaceID.iphoneDuo.profile
            }
            if tokens.contains("watch") || tokens.contains("watchos") {
                return FaberSurfaceID.appleWatch.profile
            }
            if tokens.contains("tv") || tokens.contains("tvos") {
                return FaberSurfaceID.appleTV.profile
            }
            if target.posture == .tablet || tokens.contains("ipad") || tokens.contains("ipados") {
                return FaberSurfaceID.ipad.profile
            }
            return FaberSurfaceID.iphone.profile
        }
    }

    /// Binds two distinct iPhone iOS simulator targets as a paired `iPhone Duo` side-by-side session.
    @discardableResult
    func bindIPhoneDuo(primaryTargetId: String, secondaryTargetId: String) -> IPhoneDuoBinding? {
        guard let primary = targetState(id: primaryTargetId),
              let secondary = targetState(id: secondaryTargetId),
              primary.platform == .ios, secondary.platform == .ios else {
            return nil
        }
        let primarySurface = surfaceProfile(for: primary).id
        let secondarySurface = surfaceProfile(for: secondary).id
        guard (primarySurface == .iphone || primarySurface == .iphoneDuo),
              (secondarySurface == .iphone || secondarySurface == .iphoneDuo) else {
            return nil
        }
        let primaryUDID = primary.sessionDevice ?? primary.id
        let secondaryUDID = secondary.sessionDevice ?? secondary.id
        let binding = IPhoneDuoBinding(
            primaryUDID: primaryUDID,
            secondaryUDID: secondaryUDID,
            primaryTargetID: primary.id,
            secondaryTargetID: secondary.id,
            bothRunning: primary.isRunning && secondary.isRunning
        )
        guard binding.isValid else { return nil }
        iPhoneDuoBinding = binding
        compareTargetIds = [primary.id, secondary.id]
        return binding
    }

    // MARK: - Stage Lenses & Selection
    var activeLens: WorkbenchLens = .focus {
        didSet {
            guard activeLens != oldValue else { return }
            onCoreLensChanged?(activeLens)
        }
    }
    @ObservationIgnored var onCoreLensChanged: ((WorkbenchLens) -> Void)?
    var compareKind: WorkbenchCompareKind = .devices
    var isBrowserCompareActive: Bool {
        activeLens == .compare && compareKind == .browsers
    }
    let browserParity: BrowserParityViewModel

    var suggestedBrowserURL: String? {
        manifest?.targets.sorted { $0.key < $1.key }.first { $0.value.platform == .web }?.value.app
    }
    var selectedDeviceClass: WorkbenchDeviceClass = .desktop
    var focusedTargetId: String = "" {
        didSet {
            previewQueue.invalidate(context: focusedTargetId != oldValue)
            if focusedConsole?.blocksInput == true {
                focusedGuestKeys = nil
                focusFrozenConsole(focusedTargetId, userInitiated: false)
            }
        }
    }
    var compareTargetIds: [String] = []
    var allowCrossClassCompare: Bool = false
    var compareOverflowRequests: [String] = []
    var scaleMode: StageScaleMode = .fit
    var inspectionOverlay: InspectionOverlayMode = .off
    var isLiveFrameHeld: Bool = false {
        didSet { previewQueue.invalidate(held: isLiveFrameHeld) }
    }
    @ObservationIgnored var previewQueue = PreviewPayloads<PreviewInputSource>()
    @ObservationIgnored var previewDispatch: Task<Void, Never>?

    // MARK: - Inspector Broadcast & Scenario Controls
    private var preferredScreenID = ""
    private var selectionScope: [String] = []
    var selectedScreenId: String {
        get {
            WorkbenchWorkflow.selected(preferredScreenID, sameScope: selectionScope == targetIDsForScope(),
                                       routes: scopedRoutes)
        }
        set {
            if preferredScreenID != newValue { hover = nil }
            preferredScreenID = newValue
            selectionScope = targetIDsForScope()
        }
    }

    var canBroadcastSelectedScreen: Bool {
        guard let manifest else { return false }
        return !targets.isEmpty && (manifest.routes.isEmpty || targets.allSatisfy {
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
    struct Hover {
        let project: ProjectContext
        let revision: UInt64
        let target: String
        let session: String?
        let epoch: UInt64
        let snapshot: String
        let route: String?
        let node: InspectNode?
        let gap: Double?
    }

    var hover: Hover?
    private var visibleHover: Hover? {
        guard let hover, hover.project == projectContext, let target = focusedTarget, target.id == hover.target,
              target.latestObservation?.revision == hover.revision, console(for: target)?.blocksInput != true,
              target.epoch == hover.epoch, target.sessionId == hover.session, !target.isApplying,
              target.appliedRouteID == hover.route, target.latestObservation?.snapshot == hover.snapshot else { return nil }
        return hover
    }
    var hoveredNode: InspectNode? { visibleHover?.node }
    var hoveredSiblingGapPt: Double? { visibleHover?.gap }

    // MARK: - Review & Diff
    var reviewCells: [ReviewScenarioCell] = []
    var reviewTargetFilter: String = ""
    var reviewScenarioFilter: String = ""
    var reviewStatusMessage: String?
    var reviewError: String? {
        didSet {
            errorStateStore?.mirrorGUIError(action: "workbench.reviewError", message: reviewError)
        }
    }
    var baselineStoreRootURL: URL?
    var activeDiffState: DiffComparisonState?
    /// When true, Review keeps the diff overlay inline instead of jumping to Focus.
    var reviewKeepsDiffInline: Bool = false
    /// Platforms whose target era was adopted. New findings on these platforms read `era-shift`.
    var eraShiftPlatformKeys: Set<String> = []
    var higAtlasNeedsAttention: Bool = false

    // MARK: - Design Contract v1 (Read-Only)
    var designDescribeReceipt: DesignReceipt?
    var designStatusReceipt: DesignReceipt?
    var designStatusError: String? {
        didSet {
            errorStateStore?.mirrorGUIError(action: "workbench.designStatusError", message: designStatusError)
        }
    }
    var isLoadingDesignStatus: Bool = false

    var availableReviewTargets: [String] {
        Array(Set(reviewCells.map(\.targetId))).sorted()
    }

    var availableReviewScenarios: [String] {
        Array(Set(reviewCells.map(\.scenarioName))).sorted()
    }

    var filteredReviewCells: [ReviewScenarioCell] {
        reviewCells.filter { cell in
            (reviewTargetFilter.isEmpty || cell.targetId == reviewTargetFilter)
                && (reviewScenarioFilter.isEmpty || cell.scenarioName == reviewScenarioFilter)
        }
    }

    var resolvedBaselineStoreRootURL: URL {
        if let baselineStoreRootURL {
            return baselineStoreRootURL
        }
        if let projectURL {
            return projectURL.appendingPathComponent(VisualBaselineStore.defaultRelativePath, isDirectory: true)
        }
        return VisualBaselineStore.defaultDirectoryURL()
    }

    // MARK: - Confirm-First Smart Pins
    var isPinModeEnabled: Bool = false {
        didSet { previewQueue.invalidate(pin: isPinModeEnabled) }
    }
    @ObservationIgnored var focusedGuestKeys: PreviewInputSource?
    var previousConsoles: [String: [ConsolePresentation]] = [:]
    var consoles: [String: ConsolePresentation] = [:]
    @ObservationIgnored var pinInspections: [String: UUID] = [:]
    var pendingPinDraft: PendingPinDraft?
    var pins: [PinRecord] = []
    var unsyncedPinIDs: Set<String> = []
    var selectedPinId: String?
    var lastPinFeedback: String?

    static var pendingUpdatePinsURL: URL {
        FaberRuntimeProfile.current.dataDir
            .appendingPathComponent("pending-update-workbench-pins.json", isDirectory: false)
    }

    static func clearPendingUpdatePinsSnapshot(at url: URL = WorkbenchViewModel.pendingUpdatePinsURL) {
        WorkbenchWorkflow.discardSnapshot(at: url)
    }

    func savePendingUpdatePinsSnapshot(to url: URL = WorkbenchViewModel.pendingUpdatePinsURL) throws {
        try WorkbenchWorkflow.saveSnapshot(at: url, pins: pins, pending: &unsyncedPinIDs)
    }

    @discardableResult
    func restorePendingUpdatePinsIfPresent(
        from url: URL = WorkbenchViewModel.pendingUpdatePinsURL, allowSamePIDForTesting: Bool = false
    ) -> Bool {
        WorkbenchWorkflow.loadSnapshot(at: url, allowSame: allowSamePIDForTesting,
                                       pins: &pins, pending: &unsyncedPinIDs)
    }

    // MARK: - Daemon Sync, In-Process Static Audit & Run Ledger
    var daemonConnected: Bool = false
    var daemonError: String? {
        didSet {
            errorStateStore?.mirrorGUIError(action: "workbench.daemonError", message: daemonError)
        }
    }
    var foreignProjectSessions: [DaemonSessionSummary] = []
    var liveRuntimeGuidanceBanner: String?
    var isRunningStaticAudit: Bool = false
    var lastStaticAuditSummary: String?
    var runLedger: [RunLedgerEntry] = []
    var healthModel: HealthDoctorModel

    let daemonClient: any AppDaemonBridgeProtocol
    let userDefaults: UserDefaults
    let permissionsManager: FaberPermissionsManager?
    let allowTempManifests: Bool?
    var workbenchStateURL: URL
    @ObservationIgnored private let errorStateStore: LiveWallStateStore?
    private(set) var lastAppliedSwitchSeq: UInt64 = 0
    var pendingSwitchRecord: WorkbenchStateRecord?
    @ObservationIgnored private var localRequestIds: [String] = []
    var mediaConsumerTask: Task<Void, Never>?

    init(
        manifest: FaberManifest? = nil,
        daemonClient: (any AppDaemonBridgeProtocol)? = nil,
        userDefaults: UserDefaults = FaberEnvironment.defaultUserDefaults,
        permissionsManager: FaberPermissionsManager? = nil,
        workbenchStateURL: URL? = nil,
        allowTempManifests: Bool? = nil,
        healthModel: HealthDoctorModel? = nil,
        errorStateStore: LiveWallStateStore? = LiveWallStateStore.defaultForGUIErrorMirror()
    ) {
        self.allowTempManifests = allowTempManifests
        self.manifest = manifest
        let resolvedDaemon = daemonClient ?? AppDaemonBridge()
        self.daemonClient = resolvedDaemon
        self.browserParity = BrowserParityViewModel { try await resolvedDaemon.parity($0) }
        self.userDefaults = userDefaults
        self.permissionsManager = permissionsManager
        self.workbenchStateURL = workbenchStateURL ?? WorkbenchStateStore.defaultURL
        self.errorStateStore = errorStateStore
        self.healthModel = healthModel ?? HealthDoctorModel(errorStateStore: errorStateStore)
        self.healthModel.shmConsumerStatsProvider = { resolvedDaemon.shmConsumerStats }
        if let rawSeq = userDefaults.string(forKey: Self.lastAppliedSwitchSeqKey),
           let parsedSeq = UInt64(rawSeq) {
            self.lastAppliedSwitchSeq = parsedSeq
        }

        if let manifest {
            rebuildFromManifest(manifest)
        } else {
            targets = []
        }

        restoreLastOpenedProjectIfAvailable(explicit: manifest != nil)
        syncTargetRemoteFlags()
        syncHealthLiveContext()
        refreshEraAttention()
        self.healthModel.onProjectFixed = { [weak self] in
            guard let self, let url = self.sessionManifestURL ?? self.projectURL else { return }
            self.loadProject(at: url)
        }
        self.healthModel.onMachinesChanged = { [weak self] in
            guard let self else { return }
            self.syncTargetRemoteFlags()
            self.syncHealthLiveContext()
        }
    }

    func syncTargetRemoteFlags() {
        for idx in targets.indices {
            targets[idx].isRemoteConfigured =
                healthModel.machinesDocument.platformConfig(for: targets[idx].platform).activeMode == .lanSSH
        }
    }

    func syncHealthLiveContext() {
        let running = targets.filter(\.isRunning)
        healthModel.syncLiveProjectContext(
            projectURL: projectURL ?? sessionManifestURL,
            readyTargetCount: targets.count,
            runningTargetCount: running.count,
            runningPlatforms: Set(running.map(\.platform))
        )
    }

    func targetReadinessKind(for target: WorkbenchTargetState) -> TargetReadinessKind {
        HealthDoctorModel.readinessKind(
            for: target,
            quarantined: quarantinedPlatforms,
            doctorReport: healthModel.doctorReport
        )
    }

    /// Returns `true` when this target's active mode in `machines.json` is `lan_ssh`
    /// (or its doctor probe reported `verified_remote`).
    func isRemoteTarget(_ target: WorkbenchTargetState) -> Bool {
        if healthModel.machinesDocument.platformConfig(for: target.platform).activeMode == .lanSSH {
            return true
        }
        return target.runtimeStatus == AttestationStatus.verifiedRemote.rawValue
    }

    /// Returns `true` when a Linux target runs over bare-metal SSH instead of a local Lima desktop preview.
    func isBareMetalLinuxTarget(_ target: WorkbenchTargetState) -> Bool {
        guard target.platform == .linux else { return false }
        if target.sessionTransport == "ssh" || target.sessionId?.hasPrefix("linux-ssh-") == true {
            return true
        }
        let cfg = healthModel.machinesDocument.platformConfig(for: .linux)
        return cfg.activeMode == .lanSSH && healthModel.machinesDocument.resolvedLinuxRemoteKind() == .bareMetalSSH
    }

    /// Single source of truth for a target's live status word shared across sidebar dots,
    /// focus headers, compare cards, and peer filmstrip tiles.
    func effectiveStatusWord(for target: WorkbenchTargetState) -> TargetTileStatusWord {
        if target.isBusy {
            return target.statusWord
        }
        if target.isApplying {
            return .applying
        }
        if target.isAsleep {
            return .asleep
        }
        if target.appMismatchMessage != nil || target.lastError != nil || target.mediaError != nil || target.statusWord == .issues {
            return .issues
        }
        if target.isRunning && target.statusWord == .offline {
            return target.captureKind == .sampledPreview ? .sampled : .live
        }
        return target.statusWord
    }

    func foreignProjectSessionsBannerText() -> String? {
        guard !foreignProjectSessions.isEmpty else { return nil }
        let count = foreignProjectSessions.count
        let noun = count == 1 ? "session" : "sessions"
        let labels = Array(Set(foreignProjectSessions.map { Self.shortManifestLabel($0.manifestPath) })).sorted()
        let origin = labels.isEmpty ? "another project" : labels.joined(separator: ", ")
        return "\(count) live \(noun) running for another project (\(origin))."
    }

    private static func shortManifestLabel(_ rawPath: String?) -> String {
        guard let raw = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "unscoped session"
        }
        let components = URL(fileURLWithPath: raw).pathComponents.filter { $0 != "/" }
        if components.count >= 2 {
            return components.suffix(2).joined(separator: "/")
        }
        return components.last ?? "another project"
    }

    @discardableResult
    func recordLocalProjectOpen(
        manifestURL: URL,
        workspace: WorkbenchMode?,
        lens: WorkbenchLens?
    ) throws -> WorkbenchStateRecord {
        try recordLocalProjectOpen(manifestURL: manifestURL, workspaceID: workspace?.rawValue, lensID: lens?.rawValue)
    }

    @discardableResult
    func recordLocalProjectOpen(
        manifestURL: URL,
        workspaceID: String?,
        lensID: String?
    ) throws -> WorkbenchStateRecord {
        let requestId = UUID().uuidString
        localRequestIds.append(requestId)
        if localRequestIds.count > 16 {
            localRequestIds.removeFirst(localRequestIds.count - 16)
        }
        let doc = ProjectDocument(manifestURL)
        let canonical = (doc.source ?? doc.root.appendingPathComponent(FaberManifest.defaultRelativePath)).path
        return try WorkbenchStateStore.publish(
            manifestPath: canonical,
            workspace: workspaceID,
            lens: lensID,
            source: "gui",
            requestId: requestId,
            projectId: manifest?.project.id,
            projectName: manifest?.project.name,
            owner: .guiLocal,
            to: workbenchStateURL
        )
    }

    /// Routes project-open state writes through `faberd` (`workbench.open` RPC) whenever the daemon owns `writer.lock`.
    func recordDaemonProjectOpen(
        manifestURL: URL,
        workspace: WorkbenchMode?,
        lens: WorkbenchLens?
    ) async {
        await recordDaemonProjectOpen(manifestURL: manifestURL, workspaceID: workspace?.rawValue, lensID: lens?.rawValue)
    }

    func recordDaemonProjectOpen(
        manifestURL: URL,
        workspaceID: String?,
        lensID: String?
    ) async {
        let requestId = UUID().uuidString
        localRequestIds.append(requestId)
        if localRequestIds.count > 16 {
            localRequestIds.removeFirst(localRequestIds.count - 16)
        }
        let doc = ProjectDocument(manifestURL)
        let canonical = (doc.source ?? doc.root.appendingPathComponent(FaberManifest.defaultRelativePath)).path
        if let ack = try? await daemonClient.openWorkbenchProject(
            manifestPath: canonical,
            workspace: workspaceID,
            lens: lensID,
            requestId: requestId
        ) {
            markSelfAck(seq: ack.seq)
        }
    }

    func evaluateExternalSwitch(_ record: WorkbenchStateRecord) -> UInt8 {
        let isSelfOrigin = localRequestIds.contains(record.requestId)
        let allowTemp = allowTempManifests ?? (ProcessInfo.processInfo.environment["FABER_ALLOW_TEMP_MANIFEST"] == "1")
        let isStaleTemp = !allowTemp && WorkbenchStateStore.isTempManifestPath(record.manifestPath)
        let hasValidManifest = !isStaleTemp && (try? ProjectDocument(URL(fileURLWithPath: record.manifestPath)).loadResilient()) != nil
        return faber_workbench_switch_v1(
            hasValidManifest,
            record.seq,
            lastAppliedSwitchSeq,
            isSelfOrigin,
            canReplaceReview
        )
    }

    func markSwitchApplied(seq: UInt64) {
        guard seq > lastAppliedSwitchSeq else { return }
        lastAppliedSwitchSeq = seq
        userDefaults.set(String(seq), forKey: Self.lastAppliedSwitchSeqKey)
    }

    func markSelfAck(seq: UInt64) {
        markSwitchApplied(seq: seq)
    }

    /// Phone compare order: iOS, Android, HarmonyOS, then Web phone. Desktop keeps manifest order.
    func comparisonPlan(for deviceClass: WorkbenchDeviceClass, cross: Bool = false) -> WorkbenchWorkflow.ComparePlan {
        WorkbenchWorkflow.comparison(targets.map {
            ($0.platform, $0.deviceClass == .phone, $0.id == focusedTargetId, $0.lastGoodFrame != nil, $0.sessionId != nil)
        }, phone: deviceClass == .phone, cross: cross)
    }

    func orderedCompareCandidates(for deviceClass: WorkbenchDeviceClass) -> [WorkbenchTargetState] {
        comparisonPlan(for: deviceClass).candidates.map { targets[$0] }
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
        manifest?.project.name ?? "No Project Open"
    }

    var primaryBundleIdentifier: String? {
        guard let manifest else { return nil }
        let ranked: [(rank: UInt8, app: String)] = manifest.targets.keys.sorted().compactMap { id in
            guard let spec = manifest.targets[id], let app = spec.app?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let rank = WorkbenchWorkflow.appRank(spec.platform, value: app) else { return nil }
            return (rank, app)
        }
        return ranked.min(by: { $0.rank < $1.rank })?.app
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
        if isBareMetalLinuxTarget(target) {
            return target.platform.displayTitle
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
        let gnome = desktopTargets.first { $0.desktop == .gnome }
        let kde = desktopTargets.first { $0.desktop == .kde }
        guard WorkbenchWorkflow.linuxPair(gnome: gnome != nil, kde: kde != nil, validRoute: true) != .unavailable
        else { return [] }
        return [gnome?.id, kde?.id].compactMap { $0 }
    }

    func compareLinuxDesktops() {
        let pair = linuxCompareIDs
        guard let first = pair.first else { return }
        compareKind = .devices
        selectLens(.compare)
        focusTarget(first)
        compareTargetIds = pair
        applyScope = .visiblePeers
        if WorkbenchWorkflow.linuxPair(gnome: true, kde: true, validRoute: orderedRouteIDs.contains(selectedScreenId)) == .reset {
            selectedScreenId = defaultScreenID
        }
    }

    var linuxPreviewScope: [WorkbenchTargetState] {
        let scoped = targetIDsForScope().compactMap { targetState(id: $0) }
        return scoped.allSatisfy { $0.desktop != nil } ? scoped : []
    }

    var linuxViewportOptions: [[Int]] {
        let declared = linuxPreviewScope.compactMap { manifest?.targets[$0.id]?.viewport }
        let current = linuxPreviewScope.map(\.viewport) + [selectedLinuxViewport].compactMap { $0 }
        return (declared + current + WorkbenchMetrics.linuxViewports).reduce(into: []) { options, size in
            if WorkbenchWorkflow.option(valid: WorkbenchMetrics.supportsLinuxViewport(size), duplicate: options.contains(size)) { options.append(size) }
        }
    }

    var linuxViewport: [Int] {
        WorkbenchWorkflow.viewport(chosen: selectedLinuxViewport, current: linuxPreviewScope.first?.viewport,
                                   fallback: WorkbenchMetrics.linuxDefaultViewport)
    }

    private var scopedRoutes: (ids: [String], preferred: String) {
        guard let manifest else { return ([], "") }
        return WorkbenchWorkflow.routes(manifest, targets: targetIDsForScope(), desktops: linuxPreviewScope.map(\.id))
    }

    var defaultScreenID: String { scopedRoutes.preferred }
    var orderedRouteIDs: [String] { scopedRoutes.ids }

    var orderedScenarioOptions: [String] {
        var list = Self.standardScenarios
        for key in (manifest?.fixtures.keys.sorted() ?? []) {
            let cap = key.prefix(1).uppercased() + key.dropFirst()
            if WorkbenchWorkflow.option(valid: !cap.isEmpty, duplicate: list.contains(where: { $0.caseInsensitiveCompare(cap) == .orderedSame })) {
                list.append(cap)
            }
        }
        if WorkbenchWorkflow.option(valid: !selectedScenarioName.isEmpty, duplicate: list.contains(selectedScenarioName)) {
            list.append(selectedScenarioName)
        }
        return list
    }

    var declaredMatrixScenarios: [(id: String, scenario: FaberManifest.Scenario)] {
        guard let manifest else { return [] }
        return manifest.matrix.keys.sorted().compactMap { key in
            manifest.matrix[key].map { (key, $0) }
        }
    }

    var availableLocales: [WorkbenchLocaleOption] {
        var options = WorkbenchLocaleOption.defaultLocales
        for cell in (manifest?.matrix.values.map { $0 } ?? []) {
            if let loc = cell.locale, WorkbenchWorkflow.option(valid: !loc.isEmpty, duplicate: options.contains(where: { $0.code == loc })) {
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
        guard let manifest else { return [] }
        return WorkbenchWorkflow.projectPins(pins, project: manifest.project.id)
    }

    var openPins: [PinRecord] {
        guard let manifest else { return [] }
        return WorkbenchWorkflow.projectPins(pins, project: manifest.project.id, status: .open)
    }

    var resolvedPins: [PinRecord] {
        guard let manifest else { return [] }
        return WorkbenchWorkflow.projectPins(pins, project: manifest.project.id, status: .resolved)
    }

    var allTargetsApplyEstimateCount: Int {
        targets.count
    }

    func screenDisplayTitle(for routeId: String) -> String {
        manifest?.routes[routeId]?.title ?? routeId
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
        let status = effectiveStatusWord(for: target)
        let title = targetDisplayTitle(for: target)
        if target.desktop != nil && !isBareMetalLinuxTarget(target) {
            return "\(title) · Desktop preview · \(status.rawValue)"
        }
        return "\(title) · \(selectedScenarioName) · \(status.rawValue)"
    }

    /// Concise filmstrip caption omitting redundant `· Typical ·` and `· Desktop preview ·` middle segments.
    func filmstripCaption(for targetId: String) -> String {
        guard let target = targetState(id: targetId) else {
            return "Target · Offline"
        }
        let status = effectiveStatusWord(for: target)
        return "\(targetDisplayTitle(for: target)) · \(status.rawValue)"
    }

    var activeCompareSegment: WorkbenchCompareSegment {
        if compareKind == .browsers {
            return .browsers
        }
        return selectedDeviceClass == .phone ? .phone : .desktop
    }

    func selectCompareSegment(_ segment: WorkbenchCompareSegment) {
        switch segment {
        case .desktop:
            compareKind = .devices
            if selectedDeviceClass != .desktop || !hasValidCompareSelection(for: .desktop) {
                selectDeviceClass(.desktop)
            }
        case .phone:
            compareKind = .devices
            if selectedDeviceClass != .phone || !hasValidCompareSelection(for: .phone) {
                selectDeviceClass(.phone)
            }
        case .browsers:
            compareKind = .browsers
        }
    }

    private func hasValidCompareSelection(for deviceClass: WorkbenchDeviceClass) -> Bool {
        let valid = compareTargetIds.compactMap { targetState(id: $0) }
        guard !valid.isEmpty, valid.count == compareTargetIds.count else { return false }
        return allowCrossClassCompare || valid.allSatisfy { $0.deviceClass == deviceClass }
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
        guard WorkbenchWorkflow.reopen(local: url.host?.isEmpty != false, file: url.isFileURL && !url.hasDirectoryPath,
            png: url.pathExtension.lowercased() == "png", replace: canReplaceReview) else { return false }
        pngReview = PNGReviewSession(file: url, daemon: daemonClient, enableReview: fromPicker)
        selectLens(.focus)
        return true
    }

    func selectLens(_ lens: WorkbenchLens) {
        activeLens = lens
        if lens == .compare {
            seedCompareWithFocusedTarget()
        } else if lens == .review {
            // Review lens never wakes sleeping guests.
            populateReviewCellsFromManifestIfEmpty()
        }
    }

    func selectDeviceClass(_ deviceClass: WorkbenchDeviceClass) {
        selectedDeviceClass = deviceClass
        let plan = comparisonPlan(for: deviceClass, cross: allowCrossClassCompare)
        if let focus = plan.focus, targets[focus].id != focusedTargetId {
            focusTarget(targets[focus].id)
        }
        if let columns = plan.columns {
            compareTargetIds = prioritizeFocusedCompareTarget(in: columns.map { targets[$0].id }, for: deviceClass)
        }
    }

    private func seedCompareWithFocusedTarget() {
        guard !focusedTargetId.isEmpty else { return }
        compareTargetIds = prioritizeFocusedCompareTarget(in: compareTargetIds, for: selectedDeviceClass)
    }

    private func prioritizeFocusedCompareTarget(
        in existing: [String],
        for deviceClass: WorkbenchDeviceClass
    ) -> [String] {
        // Strictly enforce same-class membership unless cross-class opt-in is enabled.
        var ids = existing.compactMap { id -> String? in
            guard let target = targetState(id: id) else { return nil }
            return (allowCrossClassCompare || target.deviceClass == deviceClass) ? id : nil
        }
        if ids.isEmpty, let columns = comparisonPlan(for: deviceClass, cross: allowCrossClassCompare).columns {
            ids = columns.map { targets[$0].id }
        }
        guard let focused = targetState(id: focusedTargetId),
              allowCrossClassCompare || focused.deviceClass == deviceClass else {
            return ids
        }
        if let idx = ids.firstIndex(of: focused.id) {
            if idx > 0 {
                ids.remove(at: idx)
                ids.insert(focused.id, at: 0)
            }
            return ids
        }
        ids.insert(focused.id, at: 0)
        if ids.count > WorkbenchMetrics.compareMaxInlineColumns {
            ids = Array(ids.prefix(WorkbenchMetrics.compareMaxInlineColumns))
        }
        return ids
    }

    func focusTarget(_ targetId: String) {
        let target = targetState(id: targetId)
        let action = faber_workbench_focus_target_v1(target != nil, target?.posture != nil)
        guard action != 0, let target else { return }
        focusedTargetId = target.id
        selectedDeviceClass = target.deviceClass
        if action == 2, let posture = target.posture {
            selectedPosture = posture
        }
        hover = nil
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
        guard WorkbenchWorkflow.removeColumn(count: compareTargetIds.count, member: compareTargetIds.contains(targetId)) else { return }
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
        switch WorkbenchWorkflow.dismiss(draft: pendingPinDraft != nil, pin: isPinModeEnabled,
                                         overlay: inspectionOverlay != .off, diff: activeDiffState != nil) {
        case .none: break
        case .draft: pendingPinDraft = nil
        case .pin: isPinModeEnabled = false
        case .overlay: inspectionOverlay = .off
        case .diff:
            activeDiffState = nil
            isLiveFrameHeld = false
            reviewKeepsDiffInline = false
        }
    }

    // MARK: - Review & Diff Actions

    func previewReviewDiff(_ cellId: String) { showReviewDiff(cellId, inline: true) }
    func openReviewCellInDiff(_ cellId: String) { showReviewDiff(cellId, inline: false) }

    private func showReviewDiff(_ cellId: String, inline: Bool) {
        let cell = reviewCells.first(where: { $0.id == cellId })
        let plan = WorkbenchWorkflow.diff(found: cell != nil, inline: inline,
            target: cell.flatMap { targetState(id: $0.targetId) } != nil)
        guard plan != .none, let cell else { return }
        if plan == .focus {
            focusTarget(cell.targetId)
            selectedScreenId = cell.screenId
            selectedScenarioName = cell.scenarioName
            selectedAppearance = cell.appearance
            isLiveFrameHeld = true
        }
        reviewKeepsDiffInline = plan == .inline
        activeLens = plan == .inline ? .review : .focus
        activeDiffState = DiffComparisonState(cell: cell)
    }

    func toggleReviewHeatmap() {
        activeDiffState?.showHeatmap.toggle()
    }

    func toggleReviewStructuralBounds() {
        activeDiffState?.showStructuralBounds.toggle()
    }

    @discardableResult
    func saveReviewCellBaseline(_ cellId: String) -> BaselineSaveReceipt? {
        guard let cell = reviewCells.first(where: { $0.id == cellId }) else { return nil }
        return saveReviewCellBaseline(cell: cell)
    }

    @discardableResult
    func saveReviewCellBaseline(cell: ReviewScenarioCell) -> BaselineSaveReceipt? {
        guard let sourcePath = cell.afterImagePath,
              ReviewEvidenceAvailability.isReadableImage(at: sourcePath)
        else {
            let msg = "No readable candidate PNG available to promote as baseline for \(cell.screenTitle)."
            reviewStatusMessage = nil
            reviewError = msg
            return nil
        }

        let store = VisualBaselineStore(rootURL: resolvedBaselineStoreRootURL)
        let theme = cell.appearance == .dark ? "dark" : "light"
        let posture = targetState(id: cell.targetId)?.posture?.rawValue ?? "default"
        let scenarioSlug = cell.scenarioName.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let safeScenario = scenarioSlug.isEmpty ? "default" : scenarioSlug
        // Append an 8-hex SHA-256 suffix over the full canonical identity so distinct IDs
        // (e.g. `home.empty` vs `homeempty` or `Empty` vs `empty`) can never collide.
        let identityKey = "\(cell.targetId)\0\(cell.screenId)\0\(cell.scenarioName)\0\(theme)\0\(posture)"
        let identityHash = SHA256.hash(data: Data(identityKey.utf8))
            .prefix(4)
            .map { String(format: "%02x", $0) }
            .joined()
        let baselineName = "\(cell.targetId)-\(cell.screenId)-\(safeScenario)-\(identityHash)"
        do {
            let receipt = try store.save(
                imageURL: URL(fileURLWithPath: sourcePath),
                platform: cell.platform.rawValue,
                name: baselineName,
                theme: theme,
                posture: posture
            )
            // Saving a baseline never manufactures a formal A/B PASS; a fresh candidate must be compared.
            let updatedCell = ReviewScenarioCell(
                id: cell.id,
                targetId: cell.targetId,
                platform: cell.platform,
                screenId: cell.screenId,
                screenTitle: cell.screenTitle,
                scenarioName: cell.scenarioName,
                appearance: cell.appearance,
                beforeImagePath: receipt.baseline.imagePath,
                afterImagePath: nil,
                heatmapImagePath: nil,
                passed: false,
                ssim: nil,
                observation: cell.observation,
                findingTag: .none,
                browserProduct: cell.browserProduct,
                browserVersion: cell.browserVersion,
                driverVersion: cell.driverVersion,
                evidenceStatus: "BASELINE_SAVED",
                incomparableReason: "Baseline updated from candidate — run matrix again to compare a fresh candidate."
            )
            if let idx = reviewCells.firstIndex(where: { $0.id == cell.id && $0.afterImagePath == cell.afterImagePath }) {
                reviewCells[idx] = updatedCell
            }
            if activeDiffState?.cell.id == cell.id && activeDiffState?.cell.afterImagePath == cell.afterImagePath {
                activeDiffState?.cell = updatedCell
            }
            reviewError = nil
            reviewStatusMessage = "Saved baseline for \(cell.platform.displayTitle) · \(cell.screenTitle) (\(receipt.action)). Run matrix again to verify a fresh candidate."
            recordLedgerEntry(
                kind: "baseline.save",
                verdict: "SAVED",
                detail: "\(cell.platform.displayTitle) · \(cell.screenTitle) (\(theme))"
            )
            return receipt
        } catch {
            let msg = "Failed to save baseline: \(FaberErrorCatalog.describe(error).summary)"
            reviewStatusMessage = nil
            reviewError = msg
            return nil
        }
    }

    func recordLedgerEntry(kind: String, verdict: String, detail: String,
                           evidenceCells: [ReviewScenarioCell] = [], captureOnly: Bool = false) {
        let now = ISO8601DateFormatter().string(from: Date())
        if let first = runLedger.first,
           first.kind == kind,
           first.verdict == verdict,
           first.detail == detail,
           first.captureOnly == captureOnly,
           first.evidenceCells == evidenceCells {
            runLedger[0] = RunLedgerEntry(
                id: first.id,
                timestamp: now,
                kind: kind,
                verdict: verdict,
                detail: detail,
                evidenceCells: evidenceCells,
                captureOnly: captureOnly,
                count: first.count + 1
            )
            return
        }
        let entry = RunLedgerEntry(
            id: UUID().uuidString,
            timestamp: now,
            kind: kind,
            verdict: verdict,
            detail: detail,
            evidenceCells: evidenceCells,
            captureOnly: captureOnly,
            count: 1
        )
        runLedger.insert(entry, at: 0)
    }
}
