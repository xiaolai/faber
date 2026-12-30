import AppKit
import FaberCore
import FaberPluginHostUI
import FaberProtocol
import Observation
import SwiftUI
import UniformTypeIdentifiers

@Observable
@MainActor
final class UICraftChromeState {
    var selectedAtlasPlatformFilter: String?
    var pendingEraAdoption: FaberEraTargetEditor.Adoption?
}

/// Tier-2 compile-time SwiftUI peer plugin adapter for `FaberPluginUICraft`
/// (Workbench core lenses Focus/Compare/Review, Live Wall, Browser Parity, Design Atlas, Health Doctor).
///
/// The top-level host shell (`FaberMainWindowView`, `FaberWorkspaceNavigationState`,
/// dynamic `Tools` switcher) lives in `Sources/FaberApp/Shell/`.
@MainActor
public final class UICraftPluginUI: FaberWorkbenchHostUI {
    public let plugin: any FaberPlugin
    public let lensID: String = UICraftPlugin.lensID
    public let displayName: String = "Workbench"
    public let symbolName: String = "macwindow.on.rectangle"
    public let placement: FaberPluginPlacement = .primaryWorkbench
    public let shortcutHint: Character? = nil

    public private(set) var permissionsManager: FaberPermissionsManager
    private(set) var viewModel: WorkbenchViewModel
    private(set) var atlasViewModel = HIGAtlasViewModel()
    private let chromeState = UICraftChromeState()
    private var currentWorkspaceID: String = "workbench"
    private var fixtureMode: Bool = false

    public var onHostProjectChanged: ((_ name: String, _ bundleIdentifier: String?, _ projectURL: URL?, _ forceReload: Bool) -> Void)?
    public var onExternalNavigationRequested: ((_ workspaceID: String?, _ lensID: String?) -> Void)?
    public var onOpenSecondaryLensRequested: ((_ lensID: String) -> Void)?
    public var onCoreLensChanged: ((_ lensID: String) -> Void)?
    public var activeLensIDProvider: (() -> String)?

    public init(defaults: UserDefaults = FaberEnvironment.defaultUserDefaults) {
        self.plugin = UICraftPlugin()
        let perms = FaberPermissionsManager(userDefaults: defaults)
        let vm = WorkbenchViewModel(userDefaults: defaults, permissionsManager: perms)
        self.permissionsManager = perms
        self.viewModel = vm
        vm.onCoreLensChanged = { [weak self] lens in
            self?.onCoreLensChanged?(lens.rawValue)
        }
    }

    public var appDisplayTitle: String { WorkbenchMode.applicationDisplayTitle }
    public var companionHealthProvider: any FaberCompanionHealthProviding { viewModel.daemonClient }
    public var reviewV2Transport: any FaberReviewV2Transport { viewModel.daemonClient }
    public var isRunningStaticAudit: Bool { viewModel.isRunningStaticAudit }
    public var hasProjectURL: Bool { viewModel.projectURL != nil }
    public var projectDisplayName: String { viewModel.projectDisplayName }
    public var projectURL: URL? { viewModel.projectURL }
    public var primaryBundleIdentifier: String? { viewModel.primaryBundleIdentifier }
    public var canReplaceReview: Bool { viewModel.canReplaceReview }
    public var higAtlasNeedsAttention: Bool { viewModel.higAtlasNeedsAttention }
    public var isFocusedPNGActive: Bool { focusedPNG != nil }
    public var isBrowserCompareActive: Bool { viewModel.isBrowserCompareActive }

    private var focusedPNG: PNGReviewSession? {
        viewModel.activeLens == .focus ? viewModel.pngReview : nil
    }

    public var activeLensID: String {
        get { viewModel.activeLens.rawValue }
        set {
            if let lens = WorkbenchLens(rawValue: newValue) {
                viewModel.selectLens(lens)
            }
        }
    }

    public var activeWorkspaceID: String {
        get { currentWorkspaceID }
        set {
            if let mode = WorkbenchMode(rawValue: newValue) {
                currentWorkspaceID = mode.rawValue
            }
        }
    }

    public var availableLensDescriptors: [FaberWorkbenchLensDescriptor] {
        WorkbenchLens.allCases.map { lens in
            let digit: Character = switch lens {
            case .focus: "1"
            case .compare: "2"
            case .review: "3"
            }
            return FaberWorkbenchLensDescriptor(
                id: lens.rawValue,
                displayName: lens.displayName,
                symbolName: lens.symbolName,
                tooltip: lens.toolbarTooltip,
                shortcutDigit: digit
            )
        }
    }

    public var availableWorkspaceDescriptors: [FaberWorkbenchWorkspaceDescriptor] {
        WorkbenchMode.availableModes.map { mode in
            FaberWorkbenchWorkspaceDescriptor(
                id: mode.rawValue,
                displayName: mode.displayName,
                symbolName: mode.symbolName,
                tooltip: mode.toolbarTooltip,
                shortcutKey: mode == .designAtlas ? "h" : "0",
                shiftCommand: mode == .designAtlas
            )
        }
    }

    public func configure(
        defaults: UserDefaults,
        isExportSheetFixture: Bool,
        fixtureTargetLensID: String?
    ) {
        let perms = FaberPermissionsManager(userDefaults: defaults)
        let vm = WorkbenchViewModel(userDefaults: defaults, permissionsManager: perms)
        self.permissionsManager = perms
        self.viewModel = vm
        self.fixtureMode = isExportSheetFixture
        vm.onCoreLensChanged = { [weak self] lens in
            self?.onCoreLensChanged?(lens.rawValue)
        }
        if let fixtureTargetLensID, let lens = WorkbenchLens(rawValue: fixtureTargetLensID) {
            vm.selectLens(lens)
        }
    }

    public func loadProject(at url: URL) {
        viewModel.loadProject(at: url)
    }

    public func requestOpenProjectImporter() {
        currentWorkspaceID = WorkbenchMode.workbench.rawValue
        onExternalNavigationRequested?(WorkbenchMode.workbench.rawValue, nil)
        viewModel.isShowingProjectImporter = true
    }

    public func connectAndSyncWithDaemon() async {
        await viewModel.connectAndSyncWithDaemon()
    }

    public func runStaticAndAssetAudit() async {
        currentWorkspaceID = WorkbenchMode.workbench.rawValue
        onExternalNavigationRequested?(WorkbenchMode.workbench.rawValue, nil)
        _ = await viewModel.runInProcessStaticAndAssetAudit()
    }

    public func savePendingUpdatePinsSnapshot() throws {
        try viewModel.savePendingUpdatePinsSnapshot()
    }

    public func restorePendingUpdatePinsIfPresent() {
        viewModel.restorePendingUpdatePinsIfPresent()
    }

    public func clearPendingUpdatePinsSnapshot() {
        WorkbenchViewModel.clearPendingUpdatePinsSnapshot()
    }

    public func selectLensID(_ lensID: String) {
        if let lens = WorkbenchLens(rawValue: lensID) {
            viewModel.selectLens(lens)
        }
    }

    public func selectWorkspaceID(_ workspaceID: String) {
        if let mode = WorkbenchMode(rawValue: workspaceID) {
            currentWorkspaceID = mode.rawValue
        }
    }

    public func openOnboardingHealth() {
        openOnboardingHealth(tab: nil)
    }

    public func openOnboardingHealth(tab: String?) {
        let requestedTab = (tab?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : HealthDoctorTab(rawValue: $0)
        }
        let envTab = requestedTab ?? ProcessInfo.processInfo.environment["FABER_OPEN_HEALTH_TAB"]
            .flatMap { HealthDoctorTab(rawValue: $0) }
        if let expandRaw = ProcessInfo.processInfo.environment["FABER_EXPAND_PROVISION"],
           !expandRaw.isEmpty {
            let platforms = expandRaw.split(separator: ",").compactMap {
                FaberPlatform(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }
            viewModel.healthModel.expandedProvisionPlatforms.formUnion(platforms)
        }
        let targetTab = envTab ?? (viewModel.quarantinedPlatforms.isEmpty ? .daemon : .projectErrors)
        viewModel.healthModel.open(
            tab: targetTab,
            projectDir: viewModel.projectURL?.path
        )
    }

    public func handleAppRoute(_ routeID: String) {
        switch routeID {
        case "health-doctor-sheet":
            openOnboardingHealth(tab: nil)
        case "screen-sharing-sheet":
            currentWorkspaceID = WorkbenchMode.workbench.rawValue
            viewModel.sharingDestination = .machine
        default:
            break
        }
    }

    func handleProjectImporterFailure(_ error: Error) {
        if (error as? CocoaError)?.code == .userCancelled { return }
        viewModel.projectLoadError = FaberErrorCatalog.describe(error).summary
    }

    public func reloadAtlasDigest() {
        atlasViewModel.reloadDigest(projectYAML: viewModel.projectYAMLForAtlas)
        viewModel.higAtlasNeedsAttention = atlasViewModel.atlasNeedsAttention
    }

    public func handleStageKeyPress(_ press: KeyPress) -> KeyPress.Result {
        FaberWorkbenchStageView.handleStageKeyPress(press, viewModel: viewModel)
    }

    public func makeSidebarView() -> AnyView {
        makeWorkspaceSidebarView(workspaceID: WorkbenchMode.workbench.rawValue)
    }

    public func makeStageView() -> AnyView {
        makeWorkspaceStageView(workspaceID: WorkbenchMode.workbench.rawValue) { [weak self] url in
            self?.applyProjectSwitch(url: url, workspace: nil, lens: nil, requestSeq: nil, fromExternal: false)
        }
    }

    public func makeInspectorView() -> AnyView {
        makeWorkspaceInspectorView(workspaceID: WorkbenchMode.workbench.rawValue)
    }

    public func makeWorkspaceSidebarView(workspaceID: String) -> AnyView {
        if workspaceID == WorkbenchMode.designAtlas.rawValue {
            return AnyView(DesignAtlasSidebarView(viewModel: atlasViewModel))
        }
        if let focusedPNG {
            return AnyView(
                PNGReviewSidebar(session: focusedPNG) {
                    self.viewModel.isShowingProjectImporter = true
                }
            )
        }
        return AnyView(
            FaberWorkbenchSidebarView(
                viewModel: viewModel,
                iconPlugin: FaberPluginUIRegistry.shared.plugin(forLensID: "icon"),
                onOpenLens: { [weak self] lensID in
                    self?.onOpenSecondaryLensRequested?(lensID)
                }
            )
        )
    }

    public func makeWorkspaceStageView(
        workspaceID: String,
        onSwitchProject: @escaping (URL) -> Void
    ) -> AnyView {
        if workspaceID == WorkbenchMode.designAtlas.rawValue {
            return AnyView(
                DesignAtlasDetailHostView(viewModel: atlasViewModel, chromeState: chromeState)
            )
        }
        if let focusedPNG {
            return AnyView(
                PNGReviewStage(session: focusedPNG) { self.viewModel.pngReview = nil }
                    .id(focusedPNG.id)
            )
        }
        return AnyView(
            FaberWorkbenchStageView(
                viewModel: viewModel,
                onSwitchProject: onSwitchProject
            )
        )
    }

    public func makeWorkspaceInspectorView(workspaceID: String) -> AnyView {
        if workspaceID == WorkbenchMode.designAtlas.rawValue {
            return AnyView(
                DesignAtlasInspectorHostView(
                    viewModel: atlasViewModel,
                    workbench: viewModel,
                    chromeState: chromeState
                )
            )
        }
        if let focusedPNG {
            return AnyView(PNGReviewNotes(session: focusedPNG))
        }
        if viewModel.isBrowserCompareActive {
            return AnyView(BrowserParityInspector(model: viewModel.browserParity))
        }
        return AnyView(HIGInspectorCard(viewModel: viewModel))
    }

    public func makeHealthToolbarButton() -> AnyView {
        AnyView(
            HealthReadinessToolbarButton(healthModel: viewModel.healthModel) {
                self.viewModel.healthModel.open(
                    tab: self.viewModel.quarantinedPlatforms.isEmpty ? .daemon : .projectErrors,
                    projectDir: self.viewModel.projectURL?.path
                )
            }
        )
    }

    public func makeWorkspaceTrailingToolbarItems(
        workspaceID: String,
        isInspectorPresented: Binding<Bool>
    ) -> AnyView? {
        if workspaceID == WorkbenchMode.designAtlas.rawValue {
            return AnyView(
                Button {
                    isInspectorPresented.wrappedValue.toggle()
                } label: {
                    Label(
                        "Era & Runtime",
                        systemImage: atlasViewModel.atlasNeedsAttention ? "clock.badge" : "clock"
                    )
                }
                .help("Toggle Era & Runtime Inspector")
                .accessibilityLabel(atlasViewModel.atlasNeedsAttention ? "Era & Runtime, needs attention" : "Era & Runtime")
            )
        }
        if let focusedPNG {
            return AnyView(
                Button {
                    isInspectorPresented.wrappedValue.toggle()
                } label: {
                    Label("Review Notes", systemImage: focusedPNG.issues.isEmpty ? "text.bubble" : "text.bubble.fill")
                }
                .accessibilityLabel("Review Notes")
                .help("Show or hide review notes and agent replies")
            )
        }
        if viewModel.isBrowserCompareActive {
            return AnyView(
                Button {
                    isInspectorPresented.wrappedValue.toggle()
                } label: {
                    Label(
                        "Browser Notes",
                        systemImage: viewModel.browserParity.evidence?.receipt.notes.isEmpty == false
                            ? "text.bubble.fill" : "text.bubble"
                    )
                }
                .help("Show or hide browser notes and findings")
                .accessibilityLabel("Browser Notes")
            )
        }
        return nil
    }

    public func attachWorkbenchChrome(
        to content: AnyView,
        activeWorkspaceID: Binding<String>,
        activeLensID: Binding<String>,
        fixtureMode: Bool
    ) -> AnyView {
        self.fixtureMode = fixtureMode
        return AnyView(
            content.modifier(
                UICraftWorkbenchChromeModifier(
                    pluginUI: self,
                    workbenchViewModel: viewModel,
                    chromeState: chromeState,
                    activeWorkspaceID: activeWorkspaceID,
                    activeLensID: activeLensID,
                    fixtureMode: fixtureMode
                )
            )
        )
    }

    public func makeCompareOverflowView(targetId: String) -> AnyView {
        AnyView(CompareOverflowWindowView(viewModel: viewModel, targetId: targetId))
    }

    public func applyProjectSwitch(
        url: URL,
        workspace: String?,
        lens: String?,
        requestSeq: UInt64?,
        fromExternal: Bool
    ) {
        let priorContext = viewModel.projectContext
        viewModel.loadProject(at: url)
        guard viewModel.projectLoadError == nil || viewModel.projectContext != priorContext else {
            let reason = viewModel.projectLoadError ?? "invalid manifest"
            viewModel.lastStaticAuditSummary = "Rejected project switch: \(reason)"
            if fromExternal, let requestSeq {
                viewModel.markSwitchApplied(seq: requestSeq)
            }
            return
        }
        viewModel.pngReview = nil
        onHostProjectChanged?(
            viewModel.projectDisplayName,
            viewModel.primaryBundleIdentifier,
            viewModel.projectURL,
            true
        )
        if let workspace, let mode = WorkbenchMode(rawValue: workspace) {
            currentWorkspaceID = mode.rawValue
        }
        if let lens, let resolvedLens = WorkbenchLens(rawValue: lens) {
            viewModel.selectLens(resolvedLens)
        }
        if workspace != nil || lens != nil {
            onExternalNavigationRequested?(workspace, lens)
        }
        reloadAtlasDigest()
        Task {
            await viewModel.connectAndSyncWithDaemon()
            if !fixtureMode, viewModel.healthModel.isPresented {
                await viewModel.healthModel.refreshFast(projectDir: viewModel.projectURL?.path)
            }
        }
        if fromExternal, let requestSeq {
            viewModel.markSwitchApplied(seq: requestSeq)
        } else if !fromExternal {
            let manifestURL = viewModel.sessionManifestURL ?? url
            let candidateLensID = activeLensIDProvider?() ?? viewModel.activeLens.rawValue
            // Keep persisted workbench-state.json valid when switching projects while a
            // dynamic secondary tool plugin (e.g., Stage, Artifacts, synthetic tool) is open.
            let resolvedLensID = WorkbenchStateStore.validLenses.contains(candidateLensID)
                ? candidateLensID
                : viewModel.activeLens.rawValue
            let workspaceID = currentWorkspaceID
            if WorkbenchStateStore.isDaemonWriterLeaseHeld(for: viewModel.workbenchStateURL) {
                Task {
                    await viewModel.recordDaemonProjectOpen(
                        manifestURL: manifestURL,
                        workspaceID: workspaceID,
                        lensID: resolvedLensID
                    )
                }
            } else {
                _ = try? viewModel.recordLocalProjectOpen(
                    manifestURL: manifestURL,
                    workspaceID: workspaceID,
                    lensID: resolvedLensID
                )
            }
        }
    }

    func checkPendingWorkbenchSwitch() {
        do {
            guard let record = try WorkbenchStateStore.readIfPresent(from: viewModel.workbenchStateURL) else {
                return
            }
            processExternalWorkbenchRecord(record)
        } catch {
            viewModel.lastStaticAuditSummary = "Ignored invalid workbench state: \(error.localizedDescription)"
        }
    }

    func processExternalWorkbenchRecord(_ record: WorkbenchStateRecord) {
        switch viewModel.evaluateExternalSwitch(record) {
        case 0:
            return
        case 1:
            viewModel.markSelfAck(seq: record.seq)
        case 2:
            viewModel.lastStaticAuditSummary = "Rejected external project switch: invalid manifest '\(record.manifestPath)'"
        case 3:
            viewModel.pendingSwitchRecord = record
            viewModel.lastStaticAuditSummary = "External project switch deferred while PNG review has unsaved state"
        case 4:
            viewModel.pendingSwitchRecord = nil
            applyProjectSwitch(
                url: URL(fileURLWithPath: record.manifestPath),
                workspace: record.workspace,
                lens: record.lens,
                requestSeq: record.seq,
                fromExternal: true
            )
        default:
            return
        }
    }
}

private struct DesignAtlasDetailHostView: View {
    @Bindable var viewModel: HIGAtlasViewModel
    @Bindable var chromeState: UICraftChromeState

    var body: some View {
        DesignAtlasDetailView(
            viewModel: viewModel,
            selectedPlatformFilter: $chromeState.selectedAtlasPlatformFilter
        )
    }
}

private struct DesignAtlasInspectorHostView: View {
    @Bindable var viewModel: HIGAtlasViewModel
    @Bindable var workbench: WorkbenchViewModel
    @Bindable var chromeState: UICraftChromeState

    var body: some View {
        DesignAtlasInspectorView(
            viewModel: viewModel,
            workbench: workbench,
            pendingAdoption: $chromeState.pendingEraAdoption
        )
    }
}

private struct UICraftWorkbenchChromeModifier: ViewModifier {
    let pluginUI: UICraftPluginUI
    @Bindable var workbenchViewModel: WorkbenchViewModel
    @Bindable var chromeState: UICraftChromeState
    @Binding var activeWorkspaceID: String
    @Binding var activeLensID: String
    let fixtureMode: Bool

    @State private var workbenchStateWatcher: WorkbenchStateWatcher?

    func body(content: Content) -> some View {
        content
            .task(id: workbenchViewModel.pngReview?.id) {
                await workbenchViewModel.pngReview?.monitor()
            }
            .onOpenURL { url in
                if workbenchViewModel.openPNGIfSelected(url, fromPicker: false) {
                    activeWorkspaceID = WorkbenchMode.workbench.rawValue
                    activeLensID = WorkbenchLens.focus.rawValue
                }
            }
            .background {
                ZStack {
                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .fileImporter(
                            isPresented: $workbenchViewModel.isShowingProjectImporter,
                            allowedContentTypes: [.folder, .yaml, .json, .png],
                            allowsMultipleSelection: false
                        ) { result in
                            switch result {
                            case .success(let urls):
                                guard let url = urls.first else { return }
                                guard workbenchViewModel.canReplaceReview else { return }
                                if workbenchViewModel.openPNGIfSelected(url, fromPicker: true) {
                                    activeLensID = WorkbenchLens.focus.rawValue
                                    return
                                }
                                pluginUI.applyProjectSwitch(
                                    url: url,
                                    workspace: nil,
                                    lens: nil,
                                    requestSeq: nil,
                                    fromExternal: false
                                )
                            case .failure(let error):
                                pluginUI.handleProjectImporterFailure(error)
                            }
                        }

                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .confirmationDialog(
                            "Use these rules?",
                            isPresented: Binding(
                                get: { chromeState.pendingEraAdoption != nil },
                                set: { if !$0 { chromeState.pendingEraAdoption = nil } }
                            ),
                            titleVisibility: .visible
                        ) {
                            Button("Update \(chromeState.pendingEraAdoption?.field ?? "targetOS")") {
                                if let pending = chromeState.pendingEraAdoption {
                                    _ = workbenchViewModel.commitEraAdoption(pending)
                                }
                                chromeState.pendingEraAdoption = nil
                                pluginUI.reloadAtlasDigest()
                            }
                            Button("Cancel", role: .cancel) {
                                chromeState.pendingEraAdoption = nil
                            }
                        } message: {
                            Text(HIGAtlasWindowView.eraAdoptionConfirmMessage(for: chromeState.pendingEraAdoption))
                        }

                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .sheet(isPresented: $workbenchViewModel.healthModel.isPresented) {
                            HealthDoctorSheetView(
                                healthModel: workbenchViewModel.healthModel,
                                projectDir: workbenchViewModel.projectURL?.path,
                                onDismiss: { workbenchViewModel.healthModel.isPresented = false }
                            )
                        }

                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .sheet(item: $workbenchViewModel.sharingDestination) { destination in
                            ScreenSharingSheet(
                                destination: destination,
                                viewModel: workbenchViewModel,
                                machinesDocument: workbenchViewModel.healthModel.machinesDocument
                            )
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("faber.workbench.screen-sharing-sheet")
                        }
                }
            }
            .task {
                await workbenchViewModel.connectAndSyncWithDaemon()
                if !fixtureMode {
                    await workbenchViewModel.checkLocalDaemonHealthIfIdle()
                }
                pluginUI.reloadAtlasDigest()
            }
            .onAppear {
                guard !fixtureMode else { return }
                pluginUI.checkPendingWorkbenchSwitch()
                if workbenchStateWatcher == nil {
                    let watcher = WorkbenchStateWatcher(stateURL: workbenchViewModel.workbenchStateURL) {
                        pluginUI.checkPendingWorkbenchSwitch()
                    }
                    workbenchStateWatcher = watcher
                    watcher.start()
                }
            }
            .onDisappear {
                workbenchStateWatcher?.stop()
                workbenchStateWatcher = nil
            }
            .onChange(of: workbenchViewModel.canReplaceReview) { _, canReplace in
                guard canReplace, let deferred = workbenchViewModel.pendingSwitchRecord else { return }
                workbenchViewModel.pendingSwitchRecord = nil
                pluginUI.processExternalWorkbenchRecord(deferred)
            }
            .onChange(of: activeWorkspaceID) { _, newValue in
                pluginUI.selectWorkspaceID(newValue)
                if newValue == WorkbenchMode.designAtlas.rawValue {
                    pluginUI.reloadAtlasDigest()
                }
            }
    }
}

private extension WorkbenchMode {
    var toolbarTooltip: String {
        switch self {
        case .workbench: "Workbench (⌘0)"
        case .iconStudio: "Icon Studio (⇧⌘I)"
        case .designAtlas: "Design Atlas (⇧⌘H)"
        }
    }
}

private extension WorkbenchLens {
    var toolbarTooltip: String {
        switch self {
        case .focus: "Focus Lens (⌘1)"
        case .compare: "Compare Lens (⌘2)"
        case .review: "Review Lens (⌘3)"
        }
    }
}
