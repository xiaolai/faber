import AppKit
import FaberCore
import FaberPluginHostUI
import FaberProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Observable top-level workspace state shared between menu bar commands
/// and `FaberMainWindowView`, persisting every transition directly to the resolved store.
@Observable
@MainActor
final class FaberWorkspaceNavigationState {
    static let activeWorkspaceKey = "faber.ui.activeWorkspace"

    @ObservationIgnored private let defaults: UserDefaults

    var activeWorkspace: WorkbenchMode {
        didSet {
            guard activeWorkspace != oldValue else { return }
            defaults.set(activeWorkspace.rawValue, forKey: Self.activeWorkspaceKey)
        }
    }

    init(
        defaults: UserDefaults,
        isExportSheetFixture: Bool,
        workbenchViewModel: WorkbenchViewModel
    ) {
        self.defaults = defaults
        if isExportSheetFixture {
            self.activeWorkspace = .workbench
            defaults.set(WorkbenchMode.workbench.rawValue, forKey: Self.activeWorkspaceKey)
            workbenchViewModel.selectLens(.icon)
        } else if let persistedRaw = defaults.string(forKey: Self.activeWorkspaceKey) {
            let resolved = WorkbenchMode.resolvePersistedDirectMode(rawValue: persistedRaw)
            self.activeWorkspace = resolved.mode
            if persistedRaw == WorkbenchMode.iconStudio.rawValue {
                defaults.set(resolved.mode.rawValue, forKey: Self.activeWorkspaceKey)
            }
            if let initialLens = resolved.initialLens {
                workbenchViewModel.selectLens(initialLens)
            }
        } else {
            self.activeWorkspace = .workbench
        }
    }

    var binding: Binding<WorkbenchMode> {
        Binding(
            get: { self.activeWorkspace },
            set: { self.activeWorkspace = $0 }
        )
    }

    func select(_ mode: WorkbenchMode) {
        activeWorkspace = mode
    }
}

/// Tier-2 compile-time SwiftUI mounting adapter for `FaberPluginUICraft`
/// (Workbench, Live Wall, Browser Parity, Compare/Focus/Review, Design Atlas, Screen Sharing).
@MainActor
public final class UICraftPluginUI: FaberWorkbenchHostUI {
    public let plugin: any FaberPlugin
    public let lensID: String = UICraftPlugin.lensID
    public let displayName: String = "Workbench"
    public let symbolName: String = "macwindow.on.rectangle"

    public private(set) var permissionsManager: FaberPermissionsManager
    private(set) var viewModel: WorkbenchViewModel
    private(set) var atlasViewModel = HIGAtlasViewModel()
    private(set) var navigationState: FaberWorkspaceNavigationState
    private weak var iconPluginRef: (any FaberPluginUI)?

    public init(defaults: UserDefaults = FaberEnvironment.defaultUserDefaults) {
        self.plugin = UICraftPlugin()
        let perms = FaberPermissionsManager(userDefaults: defaults)
        let vm = WorkbenchViewModel(userDefaults: defaults, permissionsManager: perms)
        self.permissionsManager = perms
        self.viewModel = vm
        self.navigationState = FaberWorkspaceNavigationState(
            defaults: defaults,
            isExportSheetFixture: false,
            workbenchViewModel: vm
        )
    }

    public var isStandaloneMode: Bool { false }
    public var usedNativePreview: Bool { false }
    public var previewImage: CGImage? { nil }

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

    public var activeLensID: String {
        get { viewModel.activeLens.rawValue }
        set {
            if let lens = WorkbenchLens(rawValue: newValue) {
                viewModel.selectLens(lens)
            }
        }
    }

    public var activeWorkspaceID: String {
        get { navigationState.activeWorkspace.rawValue }
        set {
            if let mode = WorkbenchMode(rawValue: newValue) {
                navigationState.select(mode)
            }
        }
    }

    public var availableLensDescriptors: [FaberWorkbenchLensDescriptor] {
        WorkbenchLens.allCases.map { lens in
            let digit: Character = switch lens {
            case .focus: "1"
            case .compare: "2"
            case .review: "3"
            case .icon: "4"
            case .artifacts: "5"
            case .stage: "6"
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
        let nav = FaberWorkspaceNavigationState(
            defaults: defaults,
            isExportSheetFixture: isExportSheetFixture,
            workbenchViewModel: vm
        )
        self.permissionsManager = perms
        self.viewModel = vm
        self.navigationState = nav
        if let fixtureTargetLensID, let lens = WorkbenchLens(rawValue: fixtureTargetLensID) {
            vm.selectLens(lens)
        }
    }

    public func loadProject(at url: URL) {
        viewModel.loadProject(at: url)
    }

    public func requestOpenProjectImporter() {
        navigationState.select(.workbench)
        viewModel.isShowingProjectImporter = true
    }

    public func connectAndSyncWithDaemon() async {
        await viewModel.connectAndSyncWithDaemon()
    }

    public func runStaticAndAssetAudit() async {
        navigationState.select(.workbench)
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

    public func syncIconPluginOnLaunch(restoredPendingUpdate: Bool) {
        guard let iconPlugin = iconPluginRef else { return }
        iconPlugin.applyStartupPolicy(
            hasProject: viewModel.projectURL != nil,
            restoredPendingUpdate: restoredPendingUpdate,
            projectName: viewModel.projectDisplayName,
            bundleIdentifier: viewModel.primaryBundleIdentifier,
            projectURL: viewModel.projectURL
        )
    }

    public func selectLensID(_ lensID: String) {
        if let lens = WorkbenchLens(rawValue: lensID) {
            viewModel.selectLens(lens)
        }
    }

    public func selectWorkspaceID(_ workspaceID: String) {
        if let mode = WorkbenchMode(rawValue: workspaceID) {
            navigationState.select(mode)
        }
    }

    public func openOnboardingHealth() {
        let envTab = ProcessInfo.processInfo.environment["FABER_OPEN_HEALTH_TAB"]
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

    public func configureFixtureMode(_ isFixtureMode: Bool) {}

    public func parseFixtureLaunch(arguments: [String], environment: [String: String]) -> FaberPluginFixtureOutcome {
        .inactive
    }

    public func makeIsolatedFixtureDefaults() -> UserDefaults? { nil }

    public func applyFixtureIfActive() {}

    public func applyStartupPolicy(
        hasProject: Bool,
        restoredPendingUpdate: Bool,
        projectName: String,
        bundleIdentifier: String?,
        projectURL: URL?
    ) {}

    public func syncFromHostProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL?,
        forceReload: Bool
    ) {
        if let projectURL {
            viewModel.loadProject(at: projectURL)
        }
    }

    public func savePendingUpdateSnapshot() throws {
        try viewModel.savePendingUpdatePinsSnapshot()
    }

    public func restorePendingUpdateSnapshotIfPresent() -> Bool {
        viewModel.restorePendingUpdatePinsIfPresent()
        return false
    }

    public func clearPendingUpdateSnapshot() {
        WorkbenchViewModel.clearPendingUpdatePinsSnapshot()
    }

    public func startLiveWatch() {}

    public func stopLiveWatch() {}

    public func makeSidebarView() -> AnyView {
        AnyView(FaberWorkbenchSidebarView(viewModel: viewModel, iconPlugin: iconPluginRef))
    }

    public func makeStageHeaderBar(host: FaberPluginHostActions) -> AnyView {
        AnyView(EmptyView())
    }

    public func makeStageView() -> AnyView {
        AnyView(FaberWorkbenchStageView(viewModel: viewModel))
    }

    public func makeInspectorView() -> AnyView {
        AnyView(HIGInspectorCard(viewModel: viewModel))
    }

    public func attachDialogs(to content: AnyView, fixtureMode: Bool) -> AnyView {
        content
    }

    public func makeCommandSections(host: FaberPluginHostActions) -> [FaberPluginCommandSection] {
        []
    }

    public func makeTrayTemplateImage(pointSize: CGFloat) -> NSImage? {
        nil
    }

    public func makeMainWindowView(
        host: FaberWorkbenchShellHost,
        leftSidebarVisible: Binding<Bool>,
        isInspectorPresented: Binding<Bool>,
        toolbarDisplayMode: Binding<FaberToolbarDisplayMode>,
        userCustomizedWindowFrame: Binding<Bool>,
        resetStageRequestCount: Int
    ) -> AnyView {
        self.iconPluginRef = host.iconPlugin
        return AnyView(
            FaberMainWindowView(
                activeWorkspace: navigationState.binding,
                workbenchViewModel: viewModel,
                iconPlugin: host.iconPlugin,
                stagePlugin: host.stagePlugin,
                atlasViewModel: atlasViewModel,
                makeArtifactsLens: host.makeArtifactsLens,
                leftSidebarVisible: leftSidebarVisible,
                isInspectorPresented: isInspectorPresented,
                toolbarDisplayMode: toolbarDisplayMode,
                userCustomizedWindowFrame: userCustomizedWindowFrame,
                resetStageRequestCount: resetStageRequestCount,
                fixtureMode: host.isFixtureMode
            )
        )
    }

    public func makeCompareOverflowView(targetId: String) -> AnyView {
        AnyView(CompareOverflowWindowView(viewModel: viewModel, targetId: targetId))
    }
}

/// Single-window 3-column shell hosting Workbench (Focus/Compare/Review/App Icon/Artifacts)
/// and Design Atlas inside ONE persistent `FaberSplitWorkspaceShell`.
struct FaberMainWindowView: View {
    @Binding var activeWorkspace: WorkbenchMode
    @Bindable var workbenchViewModel: WorkbenchViewModel
    let iconPlugin: any FaberPluginUI
    var stagePlugin: (any FaberPluginUI)? = nil
    @Bindable var atlasViewModel: HIGAtlasViewModel
    var makeArtifactsLens: (_ projectRootURL: URL?) -> AnyView = { _ in AnyView(EmptyView()) }
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    var toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconAndText)
    var userCustomizedWindowFrame: Binding<Bool> = .constant(false)
    var resetStageRequestCount: Int = 0
    var fixtureMode: Bool = false

    @State private var selectedAtlasPlatformFilter: String?
    @State private var pendingEraAdoption: FaberEraTargetEditor.Adoption?
    @State private var workbenchStateWatcher: WorkbenchStateWatcher?

    private var isAppIconLensActive: Bool {
        activeWorkspace == .workbench && workbenchViewModel.activeLens.rawValue == iconPlugin.lensID
    }

    private var activeStagePlugin: (any FaberPluginUI)? {
        stagePlugin ?? FaberPluginUIRegistry.shared.plugin(forLensID: WorkbenchLens.stage.rawValue)
    }

    private var isStageLensActive: Bool {
        activeWorkspace == .workbench && workbenchViewModel.activeLens == .stage
    }

    private var activeSecondaryToolLabel: (title: String, symbol: String) {
        if activeWorkspace == .designAtlas {
            return (WorkbenchMode.designAtlas.displayName, WorkbenchMode.designAtlas.symbolName)
        }
        switch workbenchViewModel.activeLens {
        case .icon:
            return (WorkbenchLens.icon.displayName, WorkbenchLens.icon.symbolName)
        case .artifacts:
            return (WorkbenchLens.artifacts.displayName, WorkbenchLens.artifacts.symbolName)
        case .stage:
            return (WorkbenchLens.stage.displayName, WorkbenchLens.stage.symbolName)
        case .focus, .compare, .review:
            return ("Tools", "square.grid.2x2")
        }
    }

    private var primaryReviewLenses: [WorkbenchLens] {
        [.focus, .compare, .review]
    }

    private var focusedPNG: PNGReviewSession? {
        workbenchViewModel.activeLens == .focus ? workbenchViewModel.pngReview : nil
    }

    private var hostActions: FaberPluginHostActions {
        FaberPluginHostActions(
            projectDisplayName: { workbenchViewModel.projectDisplayName },
            projectURL: { workbenchViewModel.projectURL },
            primaryBundleIdentifier: { workbenchViewModel.primaryBundleIdentifier },
            canReplaceReview: { workbenchViewModel.canReplaceReview },
            openProjectImporter: { workbenchViewModel.isShowingProjectImporter = true },
            activateHostLens: { lensID in
                if let lens = WorkbenchLens(rawValue: lensID) {
                    workbenchViewModel.selectLens(lens)
                }
            },
            switchToWorkbenchMode: { activeWorkspace = .workbench }
        )
    }

    var body: some View {
        let baseShell = FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented,
            toolbarDisplayMode: toolbarDisplayMode,
            userCustomizedWindowFrame: userCustomizedWindowFrame,
            resetStageRequestCount: resetStageRequestCount,
            windowMinHeight: WorkbenchMetrics.windowMinHeight,
            sidebarMinWidth: WorkbenchMetrics.sidebarMinWidth,
            sidebarIdealWidth: WorkbenchMetrics.sidebarWidth,
            sidebarMaxWidth: WorkbenchMetrics.sidebarMaxWidth,
            inspectorMinWidth: WorkbenchMetrics.inspectorMinWidth,
            inspectorIdealWidth: WorkbenchMetrics.inspectorWidth,
            inspectorMaxWidth: WorkbenchMetrics.inspectorMaxWidth
        ) {
            switch activeWorkspace {
            case .workbench, .iconStudio:
                if let focusedPNG {
                    PNGReviewSidebar(session: focusedPNG) {
                        workbenchViewModel.isShowingProjectImporter = true
                    }
                } else if workbenchViewModel.activeLens.rawValue == iconPlugin.lensID {
                    iconPlugin.makeSidebarView()
                } else if isStageLensActive, let stage = activeStagePlugin {
                    stage.makeSidebarView()
                } else {
                    FaberWorkbenchSidebarView(
                        viewModel: workbenchViewModel,
                        iconPlugin: iconPlugin
                    )
                }
            case .designAtlas:
                DesignAtlasSidebarView(viewModel: atlasViewModel)
            }
        } detail: {
            switch activeWorkspace {
            case .workbench, .iconStudio:
                if let focusedPNG {
                    PNGReviewStage(session: focusedPNG) { workbenchViewModel.pngReview = nil }
                        .id(focusedPNG.id)
                } else if workbenchViewModel.activeLens.rawValue == iconPlugin.lensID {
                    VStack(spacing: 0) {
                        iconPlugin.makeStageHeaderBar(host: hostActions)
                        Divider()
                        iconPlugin.makeStageView()
                    }
                } else if isStageLensActive, let stage = activeStagePlugin {
                    VStack(spacing: 0) {
                        stage.makeStageHeaderBar(host: hostActions)
                        Divider()
                        stage.makeStageView()
                    }
                } else {
                    FaberWorkbenchStageView(
                        viewModel: workbenchViewModel,
                        makeArtifactsLens: makeArtifactsLens,
                        onSwitchProject: { url in
                            applyWorkbenchProjectSwitch(
                                url: url,
                                workspace: nil,
                                lens: nil,
                                requestSeq: nil,
                                fromExternal: false
                            )
                        }
                    )
                }
            case .designAtlas:
                DesignAtlasDetailView(
                    viewModel: atlasViewModel,
                    selectedPlatformFilter: $selectedAtlasPlatformFilter
                )
            }
        } inspector: {
            switch activeWorkspace {
            case .workbench, .iconStudio:
                if let focusedPNG {
                    PNGReviewNotes(session: focusedPNG)
                } else if workbenchViewModel.activeLens.rawValue == iconPlugin.lensID {
                    iconPlugin.makeInspectorView()
                } else if isStageLensActive, let stage = activeStagePlugin {
                    stage.makeInspectorView()
                } else if workbenchViewModel.isBrowserCompareActive {
                    BrowserParityInspector(model: workbenchViewModel.browserParity)
                } else {
                    HIGInspectorCard(viewModel: workbenchViewModel)
                }
            case .designAtlas:
                DesignAtlasInspectorView(
                    viewModel: atlasViewModel,
                    workbench: workbenchViewModel,
                    pendingAdoption: $pendingEraAdoption
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Menu {
                    Button {
                        activeWorkspace = .workbench
                        workbenchViewModel.selectLens(.icon)
                    } label: {
                        Label(
                            activeWorkspace == .workbench && workbenchViewModel.activeLens == .icon
                                ? "\(WorkbenchLens.icon.displayName) (Active)"
                                : WorkbenchLens.icon.displayName,
                            systemImage: WorkbenchLens.icon.symbolName
                        )
                    }
                    Button {
                        activeWorkspace = .workbench
                        workbenchViewModel.selectLens(.artifacts)
                    } label: {
                        Label(
                            activeWorkspace == .workbench && workbenchViewModel.activeLens == .artifacts
                                ? "\(WorkbenchLens.artifacts.displayName) (Active)"
                                : WorkbenchLens.artifacts.displayName,
                            systemImage: WorkbenchLens.artifacts.symbolName
                        )
                    }
                    Button {
                        activeWorkspace = .workbench
                        workbenchViewModel.selectLens(.stage)
                    } label: {
                        Label(
                            activeWorkspace == .workbench && workbenchViewModel.activeLens == .stage
                                ? "\(WorkbenchLens.stage.displayName) (Active)"
                                : WorkbenchLens.stage.displayName,
                            systemImage: WorkbenchLens.stage.symbolName
                        )
                    }
                    Divider()
                    Button {
                        activeWorkspace = .designAtlas
                    } label: {
                        Label(
                            activeWorkspace == .designAtlas
                                ? "\(WorkbenchMode.designAtlas.displayName) (Active)"
                                : WorkbenchMode.designAtlas.displayName,
                            systemImage: WorkbenchMode.designAtlas.symbolName
                        )
                    }
                } label: {
                    let tool = activeSecondaryToolLabel
                    Label(tool.title, systemImage: tool.symbol)
                        .faberToolbarLabelStyle(toolbarDisplayMode.wrappedValue)
                }
                .help("Switch secondary workspace (App Icon, Artifacts, Stage, Design Atlas)")
                .accessibilityLabel("Workspaces & Tools: \(activeSecondaryToolLabel.title)")
            }

            if FaberRuntimeProfile.current.isDev {
                ToolbarItem(placement: .navigation) {
                    Text("DEV")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, WorkbenchMetrics.spaceSMTight)
                        .padding(.vertical, WorkbenchMetrics.spaceXXS)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.orange.opacity(0.16))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.75)
                        )
                        .help("Faber Dev (isolated profile: ~/.faber-dev)")
                        .accessibilityLabel("Faber Dev Profile")
                }
                .sharedBackgroundVisibility(.hidden)
            }

            ToolbarItemGroup(placement: .principal) {
                ForEach(primaryReviewLenses) { lens in
                    Toggle(isOn: Binding(
                        get: { activeWorkspace == .workbench && workbenchViewModel.activeLens == lens },
                        set: {
                            if $0 {
                                activeWorkspace = .workbench
                                workbenchViewModel.selectLens(lens)
                            }
                        }
                    )) {
                        Label(lens.displayName, systemImage: lens.symbolName)
                            .faberToolbarLabelStyle(toolbarDisplayMode.wrappedValue)
                    }
                    .help(lens.toolbarTooltip)
                    .accessibilityLabel(lens.displayName)
                }
            }

            ToolbarItem(placement: .automatic) {
                HealthReadinessToolbarButton(healthModel: workbenchViewModel.healthModel) {
                    workbenchViewModel.healthModel.open(
                        tab: workbenchViewModel.quarantinedPlatforms.isEmpty ? .daemon : .projectErrors,
                        projectDir: workbenchViewModel.projectURL?.path
                    )
                }
            }

            ToolbarItemGroup(placement: .automatic) {
                switch activeWorkspace {
                case .workbench, .iconStudio:
                    if let focusedPNG {
                        Button {
                            isInspectorPresented.toggle()
                        } label: {
                            Label("Review Notes", systemImage: focusedPNG.issues.isEmpty ? "text.bubble" : "text.bubble.fill")
                                .faberToolbarLabelStyle(toolbarDisplayMode.wrappedValue)
                        }
                        .accessibilityLabel("Review Notes")
                        .help("Show or hide review notes and agent replies")
                    } else if workbenchViewModel.isBrowserCompareActive {
                        Button {
                            isInspectorPresented.toggle()
                        } label: {
                            Label(
                                "Browser Notes",
                                systemImage: workbenchViewModel.browserParity.evidence?.receipt.notes.isEmpty == false
                                    ? "text.bubble.fill" : "text.bubble"
                            )
                            .faberToolbarLabelStyle(toolbarDisplayMode.wrappedValue)
                        }
                        .help("Show or hide browser notes and findings")
                        .accessibilityLabel("Browser Notes")
                    }
                case .designAtlas:
                    Button {
                        isInspectorPresented.toggle()
                    } label: {
                        Label(
                            "Era & Runtime",
                            systemImage: atlasViewModel.atlasNeedsAttention ? "clock.badge" : "clock"
                        )
                        .faberToolbarLabelStyle(toolbarDisplayMode.wrappedValue)
                    }
                    .help("Toggle Era & Runtime Inspector")
                    .accessibilityLabel(atlasViewModel.atlasNeedsAttention ? "Era & Runtime, needs attention" : "Era & Runtime")
                }
            }
        }
        .task(id: workbenchViewModel.pngReview?.id) {
            await workbenchViewModel.pngReview?.monitor()
        }
        .onOpenURL { url in
            if workbenchViewModel.openPNGIfSelected(url, fromPicker: false) { activeWorkspace = .workbench }
        }
        .fileImporter(
            isPresented: $workbenchViewModel.isShowingProjectImporter,
            allowedContentTypes: [.folder, .yaml, .json, .png],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                guard workbenchViewModel.canReplaceReview else { return }
                if workbenchViewModel.openPNGIfSelected(url, fromPicker: true) { return }
                applyWorkbenchProjectSwitch(
                    url: url,
                    workspace: nil,
                    lens: nil,
                    requestSeq: nil,
                    fromExternal: false
                )
            }
        }
        .confirmationDialog(
            "Use these rules?",
            isPresented: Binding(
                get: { pendingEraAdoption != nil },
                set: { if !$0 { pendingEraAdoption = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Update \(pendingEraAdoption?.field ?? "targetOS")") {
                if let pendingEraAdoption {
                    _ = workbenchViewModel.commitEraAdoption(pendingEraAdoption)
                }
                self.pendingEraAdoption = nil
                reloadAtlasDigest()
            }
            Button("Cancel", role: .cancel) {
                pendingEraAdoption = nil
            }
        } message: {
            Text(HIGAtlasWindowView.eraAdoptionConfirmMessage(for: pendingEraAdoption))
        }
        .sheet(isPresented: $workbenchViewModel.healthModel.isPresented) {
            HealthDoctorSheetView(
                healthModel: workbenchViewModel.healthModel,
                projectDir: workbenchViewModel.projectURL?.path,
                onDismiss: { workbenchViewModel.healthModel.isPresented = false }
            )
        }
        .task {
            await workbenchViewModel.connectAndSyncWithDaemon()
            if !fixtureMode {
                await workbenchViewModel.checkLocalDaemonHealthIfIdle()
            }
            reloadAtlasDigest()
        }
        .onAppear {
            guard !fixtureMode else { return }
            iconPlugin.startLiveWatch()
            checkPendingWorkbenchSwitch()
            if workbenchStateWatcher == nil {
                let watcher = WorkbenchStateWatcher(stateURL: workbenchViewModel.workbenchStateURL) {
                    checkPendingWorkbenchSwitch()
                }
                workbenchStateWatcher = watcher
                watcher.start()
            }
        }
        .onDisappear {
            workbenchStateWatcher?.stop()
            workbenchStateWatcher = nil
            iconPlugin.stopLiveWatch()
        }
        .onChange(of: workbenchViewModel.canReplaceReview) { _, canReplace in
            guard canReplace, let deferred = workbenchViewModel.pendingSwitchRecord else { return }
            workbenchViewModel.pendingSwitchRecord = nil
            processExternalWorkbenchRecord(deferred)
        }
        .onChange(of: activeWorkspace) { _, newValue in
            if newValue == .designAtlas {
                reloadAtlasDigest()
            }
        }
        .onKeyPress { press in
            guard activeWorkspace == .workbench && !isAppIconLensActive && !isStageLensActive,
                  focusedPNG == nil else { return .ignored }
            return FaberWorkbenchStageView.handleStageKeyPress(press, viewModel: workbenchViewModel)
        }

        iconPlugin.attachDialogs(to: AnyView(baseShell), fixtureMode: fixtureMode)
    }

    private func applyWorkbenchProjectSwitch(
        url: URL,
        workspace: String?,
        lens: String?,
        requestSeq: UInt64?,
        fromExternal: Bool
    ) {
        let priorContext = workbenchViewModel.projectContext
        workbenchViewModel.loadProject(at: url)
        guard workbenchViewModel.projectLoadError == nil || workbenchViewModel.projectContext != priorContext else {
            let reason = workbenchViewModel.projectLoadError ?? "invalid manifest"
            workbenchViewModel.lastStaticAuditSummary = "Rejected project switch: \(reason)"
            if fromExternal, let requestSeq {
                workbenchViewModel.markSwitchApplied(seq: requestSeq)
            }
            return
        }
        workbenchViewModel.pngReview = nil
        iconPlugin.syncFromHostProject(
            name: workbenchViewModel.projectDisplayName,
            bundleIdentifier: workbenchViewModel.primaryBundleIdentifier,
            projectURL: workbenchViewModel.projectURL,
            forceReload: true
        )
        if let workspace, let mode = WorkbenchMode(rawValue: workspace) {
            activeWorkspace = mode
        }
        if let lens, let resolvedLens = WorkbenchLens(rawValue: lens) {
            workbenchViewModel.selectLens(resolvedLens)
        }
        reloadAtlasDigest()
        Task {
            await workbenchViewModel.connectAndSyncWithDaemon()
            if !fixtureMode, workbenchViewModel.healthModel.isPresented {
                await workbenchViewModel.healthModel.refreshFast(projectDir: workbenchViewModel.projectURL?.path)
            }
        }
        if fromExternal, let requestSeq {
            workbenchViewModel.markSwitchApplied(seq: requestSeq)
        } else if !fromExternal {
            let manifestURL = workbenchViewModel.sessionManifestURL ?? url
            let lens = workbenchViewModel.activeLens
            if WorkbenchStateStore.isDaemonWriterLeaseHeld(for: workbenchViewModel.workbenchStateURL) {
                Task {
                    await workbenchViewModel.recordDaemonProjectOpen(
                        manifestURL: manifestURL,
                        workspace: activeWorkspace,
                        lens: lens
                    )
                }
            } else {
                _ = try? workbenchViewModel.recordLocalProjectOpen(
                    manifestURL: manifestURL,
                    workspace: activeWorkspace,
                    lens: lens
                )
            }
        }
    }

    private func checkPendingWorkbenchSwitch() {
        do {
            guard let record = try WorkbenchStateStore.readIfPresent(from: workbenchViewModel.workbenchStateURL) else {
                return
            }
            processExternalWorkbenchRecord(record)
        } catch {
            workbenchViewModel.lastStaticAuditSummary = "Ignored invalid workbench state: \(error.localizedDescription)"
        }
    }

    private func processExternalWorkbenchRecord(_ record: WorkbenchStateRecord) {
        switch workbenchViewModel.evaluateExternalSwitch(record) {
        case 0:
            return
        case 1:
            workbenchViewModel.markSelfAck(seq: record.seq)
        case 2:
            workbenchViewModel.lastStaticAuditSummary = "Rejected external project switch: invalid manifest '\(record.manifestPath)'"
        case 3:
            workbenchViewModel.pendingSwitchRecord = record
            workbenchViewModel.lastStaticAuditSummary = "External project switch deferred while PNG review has unsaved state"
        case 4:
            workbenchViewModel.pendingSwitchRecord = nil
            applyWorkbenchProjectSwitch(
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

    private func reloadAtlasDigest() {
        atlasViewModel.reloadDigest(projectYAML: workbenchViewModel.projectYAMLForAtlas)
        workbenchViewModel.higAtlasNeedsAttention = atlasViewModel.atlasNeedsAttention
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
        case .icon: "App Icon Lens (⌘4 / ⇧⌘I)"
        case .artifacts: "Universal Artifact Reviewer (⌘5)"
        case .stage: "Stage Mock Lens (⌘6)"
        }
    }
}
