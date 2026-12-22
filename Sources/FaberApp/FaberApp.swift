import AppKit
import FaberCore
import FaberPluginHostUI
import FaberProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Resolves the `UserDefaults` store for `FaberApp` without ever passing the app's own
/// bundle identifier to `UserDefaults(suiteName:)` (which triggers Foundation's
/// `_NSUserDefaults_Log_Nonsensical_Suites` error and breaks preference observation).
enum FaberAppPreferences {
    static let activeWorkspaceKey = "faber.ui.activeWorkspace"

    static func resolveDefaults(
        profile: FaberRuntimeProfile,
        bundleIdentifier: String?,
        isExportSheetFixture: Bool,
        isolatedFixtureDefaultsProvider: () -> UserDefaults? = { nil }
    ) -> UserDefaults {
        if isExportSheetFixture, let isolated = isolatedFixtureDefaultsProvider() {
            return isolated
        }
        if isExportSheetFixture {
            let suite = "review.faber.fixture.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite) ?? UserDefaults()
            defaults.removePersistentDomain(forName: suite)
            return defaults
        }
        if let suite = profile.userDefaultsSuiteName,
           suite != bundleIdentifier,
           let scoped = UserDefaults(suiteName: suite) {
            return scoped
        }
        return .standard
    }
}

/// Observable top-level workspace state shared between `FaberApp`'s menu bar commands
/// and `FaberMainWindowView`, persisting every transition directly to the resolved store.
@Observable
@MainActor
final class FaberWorkspaceNavigationState {
    @ObservationIgnored private let defaults: UserDefaults

    var activeWorkspace: WorkbenchMode {
        didSet {
            guard activeWorkspace != oldValue else { return }
            defaults.set(activeWorkspace.rawValue, forKey: FaberAppPreferences.activeWorkspaceKey)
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
            defaults.set(WorkbenchMode.workbench.rawValue, forKey: FaberAppPreferences.activeWorkspaceKey)
            workbenchViewModel.selectLens(.icon)
        } else if let persistedRaw = defaults.string(forKey: FaberAppPreferences.activeWorkspaceKey) {
            let resolved = WorkbenchMode.resolvePersistedDirectMode(rawValue: persistedRaw)
            self.activeWorkspace = resolved.mode
            if persistedRaw == WorkbenchMode.iconStudio.rawValue {
                defaults.set(resolved.mode.rawValue, forKey: FaberAppPreferences.activeWorkspaceKey)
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

/// Pure declarative SwiftUI macOS 26+ Faber Review application shell.
/// Ships the full single-window 3-column 2-mode shell:
/// Workbench (`⌘0`, with Focus/Compare/Review/App Icon lenses) + Design Atlas (`⇧⌘H`) + Settings (`⌘,`).
@main
struct FaberApp: App {
    private let fixtureOutcome: FaberPluginFixtureOutcome
    private let iconPlugin: any FaberPluginUI
    private let appStorageDefaults: UserDefaults
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var permissionsManager: FaberPermissionsManager
    @State private var workbenchViewModel: WorkbenchViewModel
    @State private var atlasViewModel = HIGAtlasViewModel()
    #if DirectStudio
    @State private var updateController = FaberUpdateController()
    #endif
    @State private var navigationState: FaberWorkspaceNavigationState
    @AppStorage private var leftSidebarVisible: Bool
    @AppStorage private var isInspectorPresented: Bool
    @AppStorage private var toolbarDisplayModeRaw: String
    @AppStorage private var userCustomizedWindowFrame: Bool
    @State private var resetStageRequestCount: Int = 0

    init() {
        let registeredIconPlugin = FaberPluginBootstrap.registerFirstPartyPlugins(fixtureMode: false)
        let outcome = registeredIconPlugin.parseFixtureLaunch(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        )
        if let validationError = outcome.validationError {
            FileHandle.standardError.write(Data("FaberApp: \(validationError)\n".utf8))
            Foundation.exit(2)
        }
        if outcome.active {
            registeredIconPlugin.configureFixtureMode(true)
        }
        self.fixtureOutcome = outcome
        self.iconPlugin = registeredIconPlugin
        let defaults = FaberAppPreferences.resolveDefaults(
            profile: FaberRuntimeProfile.current,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            isExportSheetFixture: outcome.active,
            isolatedFixtureDefaultsProvider: { registeredIconPlugin.makeIsolatedFixtureDefaults() }
        )
        self.appStorageDefaults = defaults
        let initialPermissions = FaberPermissionsManager(userDefaults: defaults)
        let initialWorkbench = WorkbenchViewModel(
            userDefaults: defaults,
            permissionsManager: initialPermissions
        )
        let initialNavigation = FaberWorkspaceNavigationState(
            defaults: defaults,
            isExportSheetFixture: outcome.active,
            workbenchViewModel: initialWorkbench
        )
        _permissionsManager = State(initialValue: initialPermissions)
        _workbenchViewModel = State(initialValue: initialWorkbench)
        _navigationState = State(initialValue: initialNavigation)
        _leftSidebarVisible = AppStorage(
            wrappedValue: FaberSidebarPreferences.defaultLeftSidebarVisible,
            FaberSidebarPreferences.leftSidebarVisibleKey,
            store: defaults
        )
        _isInspectorPresented = AppStorage(
            wrappedValue: FaberSidebarPreferences.defaultRightInspectorVisible,
            FaberSidebarPreferences.rightInspectorVisibleKey,
            store: defaults
        )
        _toolbarDisplayModeRaw = AppStorage(
            wrappedValue: FaberToolbarDisplayMode.iconOnly.rawValue,
            "faber.ui.toolbarDisplayMode",
            store: defaults
        )
        _userCustomizedWindowFrame = AppStorage(
            wrappedValue: false,
            "faber.ui.userCustomizedWindowFrame",
            store: defaults
        )
    }

    private var activeWorkspaceBinding: Binding<WorkbenchMode> {
        navigationState.binding
    }

    private var toolbarDisplayModeBinding: Binding<FaberToolbarDisplayMode> {
        Binding(
            get: { FaberToolbarDisplayMode(rawValue: toolbarDisplayModeRaw) ?? .iconOnly },
            set: { toolbarDisplayModeRaw = $0.rawValue }
        )
    }

    private func makeHostActions() -> FaberPluginHostActions {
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
            switchToWorkbenchMode: { navigationState.select(.workbench) }
        )
    }

    @ViewBuilder
    private func renderPluginCommandItems(_ items: [FaberPluginCommandItem]) -> some View {
        ForEach(items) { item in
            switch item.kind {
            case .divider:
                Divider()
            case .button(let action):
                if let key = item.shortcutKey {
                    Button(item.title, action: action)
                        .keyboardShortcut(key, modifiers: item.shortcutModifiers)
                        .disabled(item.isDisabled)
                } else {
                    Button(item.title, action: action)
                        .disabled(item.isDisabled)
                }
            case .toggle(let isOn):
                if let key = item.shortcutKey {
                    Toggle(item.title, isOn: isOn)
                        .keyboardShortcut(key, modifiers: item.shortcutModifiers)
                        .disabled(item.isDisabled)
                } else {
                    Toggle(item.title, isOn: isOn)
                        .disabled(item.isDisabled)
                }
            }
        }
    }

    private func initialDefaultWindowSize(
        leadingSlotWidth: CGFloat,
        trailingSlotWidth: CGFloat,
        minWindowHeight: CGFloat
    ) -> CGSize {
        let fallbackScreen = FaberWindowRect(
            x: 0,
            y: 0,
            width: Double(WorkbenchMetrics.windowDefaultWidth),
            height: Double(WorkbenchMetrics.windowDefaultHeight)
        )
        let screenRect = NSScreen.main.map {
            FaberWindowRect(
                x: Double($0.visibleFrame.origin.x),
                y: Double($0.visibleFrame.origin.y),
                width: Double($0.visibleFrame.size.width),
                height: Double($0.visibleFrame.size.height)
            )
        } ?? fallbackScreen
        let frame = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: screenRect,
            leftSidebarVisible: leftSidebarVisible,
            rightInspectorVisible: isInspectorPresented,
            leadingSlotWidth: Double(leadingSlotWidth),
            trailingSlotWidth: Double(trailingSlotWidth),
            minWindowWidth: Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
            minWindowHeight: Double(minWindowHeight)
        )
        return CGSize(width: frame.width, height: frame.height)
    }

    var body: some Scene {
        let workbenchDefaultSize = initialDefaultWindowSize(
            leadingSlotWidth: WorkbenchMetrics.sidebarWidth + FaberShellMetrics.sidebarDividerWidth,
            trailingSlotWidth: WorkbenchMetrics.inspectorWidth + FaberShellMetrics.sidebarDividerWidth,
            minWindowHeight: WorkbenchMetrics.windowMinHeight
        )
        let hostActions = makeHostActions()
        let pluginCommandSections = iconPlugin.makeCommandSections(host: hostActions)
        Window(WorkbenchMode.applicationDisplayTitle, id: "workbench") {
            FaberMainWindowView(
                activeWorkspace: activeWorkspaceBinding,
                workbenchViewModel: workbenchViewModel,
                iconPlugin: iconPlugin,
                atlasViewModel: atlasViewModel,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented,
                toolbarDisplayMode: toolbarDisplayModeBinding,
                userCustomizedWindowFrame: $userCustomizedWindowFrame,
                resetStageRequestCount: resetStageRequestCount,
                fixtureMode: fixtureOutcome.active
            )
            .onAppear {
                if fixtureOutcome.active {
                    #if DirectStudio
                    updateController.startPeriodicChecksIfNeeded(fixtureMode: true)
                    #endif
                    navigationState.select(.workbench)
                    if let targetLens = fixtureOutcome.targetLensID.flatMap(WorkbenchLens.init(rawValue:)) {
                        workbenchViewModel.selectLens(targetLens)
                    }
                    iconPlugin.applyFixtureIfActive()
                } else if ProcessInfo.processInfo.environment["FABER_OPEN_LENS"] == "artifacts"
                    || ProcessInfo.processInfo.environment["FABER_UNIVERSAL_SCENE"] != nil {
                    navigationState.select(.workbench)
                    workbenchViewModel.selectLens(.artifacts)
                } else if ProcessInfo.processInfo.environment["FABER_OPEN_LENS"] == "icon" {
                    navigationState.select(.workbench)
                    workbenchViewModel.selectLens(.icon)
                    if let projectURL = workbenchViewModel.projectURL {
                        iconPlugin.syncFromHostProject(
                            name: workbenchViewModel.projectDisplayName,
                            bundleIdentifier: workbenchViewModel.primaryBundleIdentifier,
                            projectURL: projectURL,
                            forceReload: true
                        )
                    } else {
                        iconPlugin.applyStartupPolicy(
                            hasProject: false,
                            restoredPendingUpdate: false,
                            projectName: workbenchViewModel.projectDisplayName,
                            bundleIdentifier: workbenchViewModel.primaryBundleIdentifier,
                            projectURL: nil
                        )
                    }
                } else {
                    var restoredPlugin = false
                    #if DirectStudio
                    restoredPlugin = iconPlugin.restorePendingUpdateSnapshotIfPresent()
                    workbenchViewModel.restorePendingUpdatePinsIfPresent()
                    #endif
                    iconPlugin.applyStartupPolicy(
                        hasProject: workbenchViewModel.projectURL != nil,
                        restoredPendingUpdate: restoredPlugin,
                        projectName: workbenchViewModel.projectDisplayName,
                        bundleIdentifier: workbenchViewModel.primaryBundleIdentifier,
                        projectURL: workbenchViewModel.projectURL
                    )
                    #if DirectStudio
                    let activePlugin = iconPlugin
                    let activeWorkbench = workbenchViewModel
                    updateController.onBeforeTermination = {
                        try activeWorkbench.savePendingUpdatePinsSnapshot()
                        try activePlugin.savePendingUpdateSnapshot()
                    }
                    updateController.onCancelTermination = {
                        WorkbenchViewModel.clearPendingUpdatePinsSnapshot()
                        activePlugin.clearPendingUpdateSnapshot()
                    }
                    updateController.startPeriodicChecksIfNeeded(fixtureMode: false) {
                        NSApp?.activate(ignoringOtherApps: true)
                        openSettings()
                    }
                    #endif
                    if ProcessInfo.processInfo.environment["FABER_OPEN_SETTINGS"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            NSApp?.activate(ignoringOtherApps: true)
                            openSettings()
                        }
                    }
                }
            }
            .defaultAppStorage(appStorageDefaults)
            .frame(
                minWidth: FaberShellMetrics.sidebarCollapsedMinWindowWidth,
                minHeight: WorkbenchMetrics.windowMinHeight
            )
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(
            width: workbenchDefaultSize.width,
            height: workbenchDefaultSize.height
        )
        .commands {
            #if DirectStudio
            CommandGroup(after: .appInfo) {
                if !fixtureOutcome.active, updateController.selfUpdateEnabled {
                    if let update = updateController.availableUpdate {
                        Button(update.trayMenuTitle) {
                            Task {
                                await updateController.installAvailableUpdateAndRestart()
                                if case .failed = updateController.state {
                                    NSApp?.activate(ignoringOtherApps: true)
                                    openSettings()
                                }
                            }
                        }
                        .disabled(updateController.state.isBusy)
                    }

                    Button("Check for Updates…") {
                        NSApp?.activate(ignoringOtherApps: true)
                        openSettings()
                        Task { await updateController.checkForUpdates(manual: true) }
                    }
                    .disabled(updateController.state.isBusy)
                }
            }
            #endif

            CommandGroup(after: .newItem) {
                Button("Open Project or PNG…") {
                    navigationState.select(.workbench)
                    workbenchViewModel.isShowingProjectImporter = true
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!workbenchViewModel.canReplaceReview)

                Button("Run Static & Asset Audit") {
                    navigationState.select(.workbench)
                    Task { _ = await workbenchViewModel.runInProcessStaticAndAssetAudit() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(workbenchViewModel.projectURL == nil || workbenchViewModel.isRunningStaticAudit)

                ForEach(pluginCommandSections.filter { $0.placement == .afterNewItem }) { section in
                    renderPluginCommandItems(section.items)
                }
            }

            CommandGroup(after: .toolbar) {
                Toggle("Show Sidebar", isOn: $leftSidebarVisible)
                    .keyboardShortcut("s", modifiers: [.command, .control])

                Toggle("Show Inspector", isOn: $isInspectorPresented)
                    .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                Picker("Toolbar Style", selection: toolbarDisplayModeBinding) {
                    ForEach(FaberToolbarDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Divider()

                ForEach(WorkbenchLens.allCases) { lens in
                    Button(lens.displayName) {
                        navigationState.select(.workbench)
                        workbenchViewModel.selectLens(lens)
                    }
                    .keyboardShortcut(lens.shortcutKey, modifiers: .command)
                }

                Divider()

                Button("Workbench") {
                    navigationState.select(.workbench)
                }
                .keyboardShortcut("0", modifiers: .command)

                Button(iconPlugin.displayName) {
                    navigationState.select(.workbench)
                    if let lens = WorkbenchLens(rawValue: iconPlugin.lensID) {
                        workbenchViewModel.selectLens(lens)
                    }
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button {
                    navigationState.select(.designAtlas)
                } label: {
                    if workbenchViewModel.higAtlasNeedsAttention {
                        Label("Design Atlas", systemImage: "circle.fill")
                    } else {
                        Text("Design Atlas")
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                ForEach(pluginCommandSections.filter { $0.placement == .afterToolbar }) { section in
                    renderPluginCommandItems(section.items)
                }
            }

            CommandGroup(after: .windowSize) {
                Button("Reset Stage to 16:9") {
                    userCustomizedWindowFrame = false
                    resetStageRequestCount += 1
                }
                .keyboardShortcut("0", modifiers: [.command, .option, .control])
            }
        }

        WindowGroup("Compare Window", id: "compare-overflow", for: String.self) { $targetId in
            if let targetId {
                CompareOverflowWindowView(viewModel: workbenchViewModel, targetId: targetId)
            } else {
                ContentUnavailableView("Select a Target", systemImage: "macwindow")
            }
        }
        .defaultSize(
            width: WorkbenchMetrics.compareOverflowWidth,
            height: WorkbenchMetrics.compareOverflowHeight
        )

        #if DirectStudio
        MenuBarExtra {
            if !fixtureOutcome.active,
               updateController.selfUpdateEnabled,
               let update = updateController.availableUpdate {
                Button(update.trayMenuTitle) {
                    Task {
                        await updateController.installAvailableUpdateAndRestart()
                        if case .failed = updateController.state {
                            NSApp?.activate(ignoringOtherApps: true)
                            openSettings()
                        }
                    }
                }
                .disabled(updateController.state.isBusy)

                Divider()
            }

            Button("Open \(FaberRuntimeProfile.current.appName)") {
                NSApp?.activate(ignoringOtherApps: true)
                openWindow(id: "workbench")
            }

            if !fixtureOutcome.active, updateController.selfUpdateEnabled {
                Button("Check for Updates…") {
                    NSApp?.activate(ignoringOtherApps: true)
                    openSettings()
                    Task { await updateController.checkForUpdates(manual: true) }
                }
                .disabled(updateController.state.isBusy)
            }

            Divider()

            SettingsLink {
                Text("Settings…")
            }

            Button("Quit \(FaberRuntimeProfile.current.appName)") {
                NSApp?.terminate(nil)
            }
        } label: {
            Image(nsImage: updateController.menuBarIcon)
                .renderingMode((updateController.badgeState.showsBadge || updateController.isDevProfile) ? .original : .template)
                .accessibilityLabel(updateController.menuBarAccessibilityLabel)
        }
        #endif

        Settings {
            #if DirectStudio
            FaberSettingsView(
                permissionsManager: permissionsManager,
                workbenchViewModel: workbenchViewModel,
                updateController: updateController
            )
            #else
            FaberSettingsView(
                permissionsManager: permissionsManager,
                workbenchViewModel: workbenchViewModel
            )
            #endif
        }
    }
}

/// Shared 3-column workspace shell with zero-jitter outward-expanding left & right sidebars
/// driven in `CADisplayLink` lockstep with `NSWindow.frame` (1.0s smooth cubic animation).
struct FaberSplitWorkspaceShell<Sidebar: View, Detail: View, Inspector: View>: View {
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    @Binding var toolbarDisplayMode: FaberToolbarDisplayMode
    @Binding var userCustomizedWindowFrame: Bool
    var resetStageRequestCount: Int = 0
    var windowMinHeight: CGFloat = WorkbenchMetrics.windowMinHeight
    var sidebarMinWidth: CGFloat = FaberShellMetrics.sidebarMinWidth
    var sidebarIdealWidth: CGFloat = FaberShellMetrics.sidebarWidth
    var sidebarMaxWidth: CGFloat = FaberShellMetrics.sidebarMaxWidth
    var inspectorMinWidth: CGFloat = FaberShellMetrics.inspectorMinWidth
    var inspectorIdealWidth: CGFloat = FaberShellMetrics.inspectorWidth
    var inspectorMaxWidth: CGFloat = FaberShellMetrics.inspectorMaxWidth
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let inspector: () -> Inspector

    @State private var coordinator: FaberSidebarWindowCoordinator
    @State private var leadingWidth: CGFloat
    @State private var trailingWidth: CGFloat
    @State private var isDraggingLeadingGutter = false
    @State private var isHoveringLeadingGutter = false
    @State private var leadingDragStartWidth: CGFloat?
    @State private var isDraggingTrailingGutter = false
    @State private var isHoveringTrailingGutter = false
    @State private var trailingDragStartWidth: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        leftSidebarVisible: Binding<Bool>,
        isInspectorPresented: Binding<Bool>,
        toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconOnly),
        userCustomizedWindowFrame: Binding<Bool> = .constant(false),
        resetStageRequestCount: Int = 0,
        windowMinHeight: CGFloat = WorkbenchMetrics.windowMinHeight,
        sidebarMinWidth: CGFloat = FaberShellMetrics.sidebarMinWidth,
        sidebarIdealWidth: CGFloat = FaberShellMetrics.sidebarWidth,
        sidebarMaxWidth: CGFloat = FaberShellMetrics.sidebarMaxWidth,
        inspectorMinWidth: CGFloat = FaberShellMetrics.inspectorMinWidth,
        inspectorIdealWidth: CGFloat = FaberShellMetrics.inspectorWidth,
        inspectorMaxWidth: CGFloat = FaberShellMetrics.inspectorMaxWidth,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder detail: @escaping () -> Detail,
        @ViewBuilder inspector: @escaping () -> Inspector
    ) {
        self._leftSidebarVisible = leftSidebarVisible
        self._isInspectorPresented = isInspectorPresented
        self._toolbarDisplayMode = toolbarDisplayMode
        self._userCustomizedWindowFrame = userCustomizedWindowFrame
        self.resetStageRequestCount = resetStageRequestCount
        self.windowMinHeight = windowMinHeight
        self.sidebarMinWidth = sidebarMinWidth
        self.sidebarIdealWidth = sidebarIdealWidth
        self.sidebarMaxWidth = sidebarMaxWidth
        self.inspectorMinWidth = inspectorMinWidth
        self.inspectorIdealWidth = inspectorIdealWidth
        self.inspectorMaxWidth = inspectorMaxWidth
        self.sidebar = sidebar
        self.detail = detail
        self.inspector = inspector
        self._coordinator = State(
            initialValue: FaberSidebarWindowCoordinator(
                leadingVisible: leftSidebarVisible.wrappedValue,
                trailingVisible: isInspectorPresented.wrappedValue
            )
        )
        self._leadingWidth = State(initialValue: sidebarIdealWidth)
        self._trailingWidth = State(initialValue: inspectorIdealWidth)
    }

    var body: some View {
        GeometryReader { proxy in
            let divider = FaberShellMetrics.sidebarDividerWidth
            let showLeading = coordinator.presentedLeadingVisible || coordinator.isCollapsingLeading
            let showTrailing = coordinator.presentedTrailingVisible || coordinator.isCollapsingTrailing

            let effectiveLeadingSlot: CGFloat = {
                if let revealed = coordinator.revealedLeadingSlotWidth {
                    return max(0, min(revealed, proxy.size.width))
                }
                return showLeading ? min(leadingWidth + divider, proxy.size.width) : 0
            }()

            let effectiveTrailingSlot: CGFloat = {
                let remaining = max(0, proxy.size.width - effectiveLeadingSlot)
                if let revealed = coordinator.revealedTrailingSlotWidth {
                    return max(0, min(revealed, remaining))
                }
                return showTrailing ? min(trailingWidth + divider, remaining) : 0
            }()

            let effectiveCenterWidth: CGFloat = {
                let available = max(0, proxy.size.width - effectiveLeadingSlot - effectiveTrailingSlot)
                if let locked = coordinator.lockedCenterWidth {
                    return min(locked, available)
                }
                return available
            }()

            let leadingClipWidth = max(0, effectiveLeadingSlot - divider)
            let leadingInnerWidth = coordinator.animatingLeadingContentWidth ?? leadingWidth
            let leadingOpacity: Double = {
                guard coordinator.animatingLeadingContentWidth != nil else { return 1 }
                let span = max(1, min(FaberShellMetrics.sidebarRevealFadeSpan, leadingInnerWidth))
                return min(1, max(0, Double(leadingClipWidth / span)))
            }()

            let trailingClipWidth = max(0, effectiveTrailingSlot - divider)
            let trailingInnerWidth = coordinator.animatingTrailingContentWidth ?? trailingWidth
            let trailingOpacity: Double = {
                guard coordinator.animatingTrailingContentWidth != nil else { return 1 }
                let span = max(1, min(FaberShellMetrics.sidebarRevealFadeSpan, trailingInnerWidth))
                return min(1, max(0, Double(trailingClipWidth / span)))
            }()

            ZStack(alignment: .leading) {
                // Center stage — pinned in screen coordinates during outward sidebar animations.
                detail()
                    .frame(width: effectiveCenterWidth)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .offset(x: effectiveLeadingSlot)

                // Left sidebar — glides outward to the left without squishing inner content.
                if showLeading {
                    ZStack(alignment: .trailing) {
                        sidebar()
                            .frame(width: leadingInnerWidth, alignment: .trailing)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(width: leadingClipWidth, alignment: .trailing)
                    .frame(maxHeight: .infinity)
                    .background(.bar)
                    .clipped()
                    .opacity(leadingOpacity)
                    .allowsHitTesting(coordinator.presentedLeadingVisible && !coordinator.isAnimatingWindow)

                    Rectangle()
                        .fill(
                            (isDraggingLeadingGutter || isHoveringLeadingGutter)
                                ? Color.accentColor.opacity(FaberShellMetrics.sidebarGutterHoverOpacity)
                                : Color(nsColor: .separatorColor)
                        )
                        .frame(width: divider)
                        .frame(maxHeight: .infinity)
                        .opacity(leadingOpacity)
                        .allowsHitTesting(false)
                        .offset(x: leadingClipWidth)

                    if coordinator.presentedLeadingVisible && !coordinator.isAnimatingWindow {
                        FaberSidebarResizeHandle(
                            onHoverChanged: { isHoveringLeadingGutter = $0 },
                            onDragChanged: { deltaX in
                                if !isDraggingLeadingGutter {
                                    isDraggingLeadingGutter = true
                                    leadingDragStartWidth = leadingWidth
                                }
                                let base = leadingDragStartWidth ?? leadingWidth
                                leadingWidth = min(max(base + deltaX, sidebarMinWidth), sidebarMaxWidth).rounded()
                            },
                            onDragEnded: {
                                isDraggingLeadingGutter = false
                                leadingDragStartWidth = nil
                            },
                            onDoubleClick: {
                                leadingWidth = sidebarIdealWidth
                            }
                        )
                        .frame(width: FaberShellMetrics.sidebarGutterHitWidth)
                        .frame(maxHeight: .infinity)
                        .offset(x: leadingClipWidth + (divider - FaberShellMetrics.sidebarGutterHitWidth) * 0.5)
                    }
                }

                // Right inspector — full-height, glides outward to the right without squishing inner content.
                if showTrailing {
                    let trailingDividerX = effectiveLeadingSlot + effectiveCenterWidth

                    Rectangle()
                        .fill(
                            (isDraggingTrailingGutter || isHoveringTrailingGutter)
                                ? Color.accentColor.opacity(FaberShellMetrics.sidebarGutterHoverOpacity)
                                : Color(nsColor: .separatorColor)
                        )
                        .frame(width: divider)
                        .frame(maxHeight: .infinity)
                        .opacity(trailingOpacity)
                        .allowsHitTesting(false)
                        .offset(x: trailingDividerX)

                    ZStack(alignment: .leading) {
                        inspector()
                            .frame(width: trailingInnerWidth, alignment: .leading)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(width: trailingClipWidth, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .background(.bar)
                    .clipped()
                    .opacity(trailingOpacity)
                    .allowsHitTesting(coordinator.presentedTrailingVisible && !coordinator.isAnimatingWindow)
                    .offset(x: trailingDividerX + divider)

                    if coordinator.presentedTrailingVisible && !coordinator.isAnimatingWindow {
                        FaberSidebarResizeHandle(
                            onHoverChanged: { isHoveringTrailingGutter = $0 },
                            onDragChanged: { deltaX in
                                if !isDraggingTrailingGutter {
                                    isDraggingTrailingGutter = true
                                    trailingDragStartWidth = trailingWidth
                                }
                                let base = trailingDragStartWidth ?? trailingWidth
                                trailingWidth = min(max(base - deltaX, inspectorMinWidth), inspectorMaxWidth).rounded()
                            },
                            onDragEnded: {
                                isDraggingTrailingGutter = false
                                trailingDragStartWidth = nil
                            },
                            onDoubleClick: {
                                trailingWidth = inspectorIdealWidth
                            }
                        )
                        .frame(width: FaberShellMetrics.sidebarGutterHitWidth)
                        .frame(maxHeight: .infinity)
                        .offset(x: trailingDividerX + (divider - FaberShellMetrics.sidebarGutterHitWidth) * 0.5)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .background(
            FaberWindowBridge(
                coordinator: coordinator,
                leadingVisible: leftSidebarVisible,
                trailingVisible: isInspectorPresented,
                leadingSlotWidth: Double(leadingWidth + FaberShellMetrics.sidebarDividerWidth),
                trailingSlotWidth: Double(trailingWidth + FaberShellMetrics.sidebarDividerWidth),
                minWindowHeight: Double(windowMinHeight),
                userCustomizedWindowFrame: userCustomizedWindowFrame,
                toolbarDisplayMode: toolbarDisplayMode,
                onToolbarDisplayModeChanged: { observed in
                    if toolbarDisplayMode != observed {
                        toolbarDisplayMode = observed
                    }
                },
                onUserDidResizeWindow: {
                    if !userCustomizedWindowFrame {
                        userCustomizedWindowFrame = true
                    }
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .onChange(of: resetStageRequestCount) { _, _ in
            let leadingSlot = leftSidebarVisible ? Double(leadingWidth + FaberShellMetrics.sidebarDividerWidth) : 0
            let trailingSlot = isInspectorPresented ? Double(trailingWidth + FaberShellMetrics.sidebarDividerWidth) : 0
            coordinator.resetStageToDefaultAspect(
                leadingSlotWidth: leadingSlot,
                trailingSlotWidth: trailingSlot,
                minWindowWidth: Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
                minWindowHeight: Double(windowMinHeight),
                animate: !reduceMotion
            )
        }
        .onChange(of: leftSidebarVisible) { _, newValue in
            let otherSlot = coordinator.presentedTrailingVisible
                ? Double(trailingWidth + FaberShellMetrics.sidebarDividerWidth)
                : 0
            coordinator.handleSidebarChange(
                edge: .leading,
                isVisible: newValue,
                sidebarWidth: Double(leadingWidth),
                otherSidebarSlotWidth: otherSlot,
                reduceMotion: reduceMotion
            )
        }
        .onChange(of: isInspectorPresented) { _, newValue in
            let otherSlot = coordinator.presentedLeadingVisible
                ? Double(leadingWidth + FaberShellMetrics.sidebarDividerWidth)
                : 0
            coordinator.handleSidebarChange(
                edge: .trailing,
                isVisible: newValue,
                sidebarWidth: Double(trailingWidth),
                otherSidebarSlotWidth: otherSlot,
                reduceMotion: reduceMotion
            )
        }
        .onChange(of: toolbarDisplayMode) { _, newValue in
            coordinator.applyToolbarDisplayMode(newValue)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help("Toggle Inspector (⌥⌘I)")
                .accessibilityLabel(isInspectorPresented ? "Hide Inspector" : "Show Inspector")
            }
        }
    }
}

/// Interactive resize gutter handle between sidebar/inspector and center stage.
private struct FaberSidebarResizeHandle: View {
    let onHoverChanged: (Bool) -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onDoubleClick: () -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onHover { hovering in
                onHoverChanged(hovering)
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        onDragChanged(value.translation.width)
                    }
                    .onEnded { _ in
                        onDragEnded()
                    }
            )
            .onTapGesture(count: FaberShellMetrics.sidebarResetTapCount) {
                onDoubleClick()
            }
    }
}

/// Single-window 3-column shell hosting Workbench (Focus/Compare/Review/App Icon) and Design Atlas inside ONE persistent `FaberSplitWorkspaceShell`.
struct FaberMainWindowView: View {
    @Binding var activeWorkspace: WorkbenchMode
    @Bindable var workbenchViewModel: WorkbenchViewModel
    let iconPlugin: any FaberPluginUI
    @Bindable var atlasViewModel: HIGAtlasViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    var toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconOnly)
    var userCustomizedWindowFrame: Binding<Bool> = .constant(false)
    var resetStageRequestCount: Int = 0
    var fixtureMode: Bool = false

    @State private var selectedAtlasPlatformFilter: String?
    @State private var pendingEraAdoption: FaberEraTargetEditor.Adoption?
    @State private var workbenchStateWatcher: WorkbenchStateWatcher?

    private var isAppIconLensActive: Bool {
        activeWorkspace == .workbench && workbenchViewModel.activeLens.rawValue == iconPlugin.lensID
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
                } else {
                    FaberWorkbenchStageView(viewModel: workbenchViewModel)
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
            // Leading native Apple HIG Sidebar toggle + 2-mode Workspace switcher (Workbench | Design Atlas).
            ToolbarItem(placement: .navigation) {
                Button {
                    leftSidebarVisible.toggle()
                } label: {
                    Label("Sidebar", systemImage: "sidebar.left")
                }
                .help("Toggle Sidebar (⌃⌘S)")
                .accessibilityLabel(leftSidebarVisible ? "Hide Sidebar" : "Show Sidebar")
            }

            ToolbarItemGroup(placement: .navigation) {
                ForEach(WorkbenchMode.availableModes) { mode in
                    Toggle(isOn: Binding(
                        get: { activeWorkspace == mode },
                        set: { if $0 { activeWorkspace = mode } }
                    )) {
                        Label(mode.displayName, systemImage: mode.symbolName)
                    }
                    .help(mode.toolbarTooltip)
                    .accessibilityLabel(mode.displayName)
                }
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

            // Native Apple HIG 5-lens Workbench switcher (Focus | Compare | Review | App Icon | Artifacts).
            if activeWorkspace == .designAtlas {
                ToolbarItem(placement: .principal) {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityHidden(true)
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItemGroup(placement: .principal) {
                    ForEach(WorkbenchLens.allCases) { lens in
                        Toggle(isOn: Binding(
                            get: { workbenchViewModel.activeLens == lens },
                            set: { if $0 { workbenchViewModel.selectLens(lens) } }
                        )) {
                            Label(lens.displayName, systemImage: lens.symbolName)
                        }
                        .help(lens.toolbarTooltip)
                        .accessibilityLabel(lens.displayName)
                    }
                }
            }

            // Native Apple HIG trailing action icon buttons (zero text-pill clutter in Icon Only mode).
            ToolbarItemGroup(placement: .automatic) {
                switch activeWorkspace {
                case .workbench, .iconStudio:
                    if let focusedPNG {
                        Button {
                            isInspectorPresented.toggle()
                        } label: {
                            Label("Review Notes", systemImage: focusedPNG.issues.isEmpty ? "text.bubble" : "text.bubble.fill")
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
                        }
                        .help("Show or hide browser notes and findings")
                        .accessibilityLabel("Browser Notes")
                    } else if !isAppIconLensActive {
                        Toggle(isOn: Binding(
                            get: { workbenchViewModel.scaleMode == .oneToOne },
                            set: { workbenchViewModel.scaleMode = $0 ? .oneToOne : .fit }
                        )) {
                            Label(
                                workbenchViewModel.scaleMode == .oneToOne ? "1:1 Scale" : "Fit Stage",
                                systemImage: workbenchViewModel.scaleMode == .oneToOne
                                    ? "1.square"
                                    : "arrow.up.left.and.arrow.down.right"
                            )
                        }
                        .help(workbenchViewModel.scaleMode == .oneToOne ? "Switch to Fit Stage" : "Switch to 1:1 Pixel Scale")
                        .accessibilityLabel(workbenchViewModel.scaleMode == .oneToOne ? "1:1 Pixel Scale" : "Fit to Stage")
                    }
                case .designAtlas:
                    Button {
                        isInspectorPresented.toggle()
                    } label: {
                        Label(
                            "Era & Runtime",
                            systemImage: atlasViewModel.atlasNeedsAttention ? "clock.badge" : "clock"
                        )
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
        .task {
            await workbenchViewModel.connectAndSyncWithDaemon()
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
            guard activeWorkspace == .workbench && !isAppIconLensActive,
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
        Task { await workbenchViewModel.connectAndSyncWithDaemon() }
        if fromExternal, let requestSeq {
            workbenchViewModel.markSwitchApplied(seq: requestSeq)
        } else if !fromExternal {
            _ = try? workbenchViewModel.recordLocalProjectOpen(
                manifestURL: workbenchViewModel.sessionManifestURL ?? url,
                workspace: activeWorkspace,
                lens: workbenchViewModel.activeLens
            )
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
        }
    }
}
