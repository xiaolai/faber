import AppKit
import FaberCore
import FaberProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Validation error thrown when an unknown design scene, fixture, or appearance is supplied.
enum FaberDesignFixtureLaunchError: Error, Equatable, LocalizedError {
    case unknownSceneOrFixture(String)
    case unknownAppearance(String)

    var errorDescription: String? {
        switch self {
        case .unknownSceneOrFixture(let raw):
            return "Unknown design scene/fixture '\(raw)'. Expected '\(FaberDesignFixtureLaunchConfig.canonicalExportSheetSceneID)'."
        case .unknownAppearance(let raw):
            return "Unknown design fixture appearance '\(raw)'. Expected one of: default-light, light, dark, clear, tinted."
        }
    }
}

/// Restricted fixture launch configuration parsed from CLI flags (`--design-scene` / `--design-fixture`)
/// or environment (`FABER_DESIGN_SCENE` / `FABER_DESIGN_FIXTURE`). Never enables real filesystem export or pickers.
struct FaberDesignFixtureLaunchConfig: Equatable, Sendable {
    static let canonicalExportSheetSceneID = "icon-studio.export-sheet"
    static let canonicalExportFixtureAppName = "Faber Export Fixture"

    /// Accepted identifiers for the export-sheet scene, with canonical `icon-studio.export-sheet` first.
    /// Any non-empty scene/fixture value outside this set is explicitly rejected via `validationError`.
    static let exportSheetIdentifiers: Set<String> = [
        canonicalExportSheetSceneID,
        "studio.export-sheet",
        "export-sheet",
    ]

    let fixtureID: String?
    let canonicalSceneID: String?
    let syntheticAppName: String
    let appearance: IconAppearance
    let selectedTargets: Set<PlatformTarget>
    let validationError: String?

    var isExportSheetFixture: Bool {
        validationError == nil && canonicalSceneID == Self.canonicalExportSheetSceneID
    }

    static func current() -> FaberDesignFixtureLaunchConfig {
        parse(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        )
    }

    static func parseStrict(
        arguments: [String],
        environment: [String: String]
    ) throws -> FaberDesignFixtureLaunchConfig {
        let parsed = parse(arguments: arguments, environment: environment)
        if let err = parsed.validationError {
            if err.contains("appearance") {
                throw FaberDesignFixtureLaunchError.unknownAppearance(err)
            }
            throw FaberDesignFixtureLaunchError.unknownSceneOrFixture(parsed.fixtureID ?? err)
        }
        return parsed
    }

    static func parse(
        arguments: [String],
        environment: [String: String]
    ) -> FaberDesignFixtureLaunchConfig {
        func cliOption(_ name: String) -> String? {
            let prefix = "\(name)="
            var idx = 0
            while idx < arguments.count {
                let arg = arguments[idx]
                if arg == name {
                    if idx + 1 < arguments.count, !arguments[idx + 1].hasPrefix("--") {
                        return arguments[idx + 1]
                    }
                    return canonicalExportSheetSceneID
                }
                if arg.hasPrefix(prefix) {
                    return String(arg.dropFirst(prefix.count))
                }
                idx += 1
            }
            return nil
        }

        let rawFixture = (
            cliOption("--design-scene")
                ?? cliOption("--design-fixture")
                ?? environment["FABER_DESIGN_SCENE"]
                ?? environment["FABER_DESIGN_FIXTURE"]
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fixtureID = (rawFixture?.isEmpty == false) ? rawFixture : nil

        var canonicalSceneID: String?
        var validationError: String?
        if let fixtureID {
            if Self.exportSheetIdentifiers.contains(fixtureID.lowercased()) {
                canonicalSceneID = Self.canonicalExportSheetSceneID
            } else {
                validationError = FaberDesignFixtureLaunchError.unknownSceneOrFixture(fixtureID).localizedDescription
            }
        }

        let rawAppName = (
            cliOption("--design-fixture-app-name")
                ?? environment["FABER_DESIGN_FIXTURE_APP_NAME"]
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (rawAppName?.isEmpty == false) ? rawAppName! : Self.canonicalExportFixtureAppName

        let rawAppearance = (
            cliOption("--design-fixture-appearance")
                ?? environment["FABER_DESIGN_FIXTURE_APPEARANCE"]
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let appearance: IconAppearance
        if let rawAppearance, !rawAppearance.isEmpty {
            switch rawAppearance {
            case "default-light", "light":
                appearance = .defaultLight
            case "dark":
                appearance = .dark
            case "clear":
                appearance = .clear
            case "tinted":
                appearance = .tinted
            default:
                appearance = .defaultLight
                if validationError == nil {
                    validationError = FaberDesignFixtureLaunchError.unknownAppearance(rawAppearance).localizedDescription
                }
            }
        } else {
            appearance = .defaultLight
        }

        var selection = Set(PlatformTarget.allCases)
        if let raw = cliOption("--design-fixture-selection") {
            let ids = raw == "none" ? [] : raw.components(separatedBy: ",")
            selection = Set(ids.compactMap(PlatformTarget.init(rawValue:)))
            if selection.count != ids.count { validationError = "Invalid design fixture selection." }
        }
        return FaberDesignFixtureLaunchConfig(
            fixtureID: fixtureID,
            canonicalSceneID: canonicalSceneID,
            syntheticAppName: appName,
            appearance: appearance,
            selectedTargets: selection,
            validationError: validationError
        )
    }

    /// Creates an ephemeral isolated `UserDefaults` domain for fixture launches so prior runs
    /// never leak persisted preferences into fixture mode and fixture runs never mutate standard defaults.
    static func makeIsolatedDefaults(suiteName: String? = nil) -> (suiteName: String, defaults: UserDefaults) {
        let resolvedSuite = suiteName ?? "review.faber.fixture.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: resolvedSuite) ?? UserDefaults()
        defaults.removePersistentDomain(forName: resolvedSuite)
        return (resolvedSuite, defaults)
    }

    @MainActor
    func applyIfActive(to studioViewModel: StudioViewModel) {
        guard isExportSheetFixture else { return }
        studioViewModel.project.name = syntheticAppName
        studioViewModel.selectedAppearance = appearance
        studioViewModel.isShowingExportSheet = true
    }
}

/// Pure declarative SwiftUI macOS 26+ Faber Review application shell.
/// Both Direct and Mac App Store (`-DFABER_APP_STORE`) builds ship the full single-window 3-column 2-mode shell:
/// Workbench (`⌘0`, with Focus/Compare/Review/App Icon lenses) + Design Atlas (`⇧⌘H`) + Permissions Settings (`⌘,`).
/// Only self-update (`FaberUpdateController`) and unsandboxed host daemon/VM helpers remain gated behind `#if DirectStudio && !FABER_APP_STORE`.
@main
struct FaberApp: App {
    private let fixtureLaunchConfig: FaberDesignFixtureLaunchConfig
    private let appStorageDefaults: UserDefaults
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var viewModel = StudioViewModel()
    @State private var permissionsManager: FaberPermissionsManager
    @State private var workbenchViewModel: WorkbenchViewModel
    @State private var atlasViewModel = HIGAtlasViewModel()
    #if DirectStudio && !FABER_APP_STORE
    @State private var updateController = FaberUpdateController()
    #endif
    @AppStorage private var activeWorkspaceRaw: String
    @AppStorage private var leftSidebarVisible: Bool
    @AppStorage private var isInspectorPresented: Bool
    @AppStorage private var toolbarDisplayModeRaw: String
    @AppStorage private var userCustomizedWindowFrame: Bool
    @State private var resetStageRequestCount: Int = 0

    init() {
        let config = FaberDesignFixtureLaunchConfig.current()
        if let validationError = config.validationError {
            FileHandle.standardError.write(Data("FaberApp: \(validationError)\n".utf8))
            Foundation.exit(2)
        }
        self.fixtureLaunchConfig = config
        let defaults: UserDefaults
        if config.isExportSheetFixture {
            defaults = FaberDesignFixtureLaunchConfig.makeIsolatedDefaults().defaults
        } else if let suite = FaberRuntimeProfile.current.userDefaultsSuiteName,
                  let scoped = UserDefaults(suiteName: suite) {
            defaults = scoped
        } else {
            defaults = .standard
        }
        self.appStorageDefaults = defaults
        let initialPermissions = FaberPermissionsManager(userDefaults: defaults)
        let initialWorkbench = WorkbenchViewModel(
            userDefaults: defaults,
            permissionsManager: initialPermissions
        )
        if config.isExportSheetFixture {
            defaults.set(WorkbenchMode.workbench.rawValue, forKey: "faber.ui.activeWorkspace")
            initialWorkbench.selectLens(.icon)
        } else if let persistedRaw = defaults.string(forKey: "faber.ui.activeWorkspace") {
            let resolved = WorkbenchMode.resolvePersistedDirectMode(rawValue: persistedRaw)
            if persistedRaw == WorkbenchMode.iconStudio.rawValue {
                defaults.set(resolved.mode.rawValue, forKey: "faber.ui.activeWorkspace")
            }
            if let initialLens = resolved.initialLens {
                initialWorkbench.selectLens(initialLens)
            }
        }
        _permissionsManager = State(initialValue: initialPermissions)
        _workbenchViewModel = State(initialValue: initialWorkbench)
        _activeWorkspaceRaw = AppStorage(
            wrappedValue: WorkbenchMode.workbench.rawValue,
            "faber.ui.activeWorkspace",
            store: defaults
        )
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

    private var activeWorkspace: WorkbenchMode {
        WorkbenchMode.resolvePersistedDirectMode(rawValue: activeWorkspaceRaw).mode
    }

    private var activeWorkspaceBinding: Binding<WorkbenchMode> {
        Binding(
            get: { WorkbenchMode.resolvePersistedDirectMode(rawValue: activeWorkspaceRaw).mode },
            set: { activeWorkspaceRaw = $0.rawValue }
        )
    }

    private var toolbarDisplayModeBinding: Binding<FaberToolbarDisplayMode> {
        Binding(
            get: { FaberToolbarDisplayMode(rawValue: toolbarDisplayModeRaw) ?? .iconOnly },
            set: { toolbarDisplayModeRaw = $0.rawValue }
        )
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
            minWindowWidth: Double(StudioMetrics.sidebarCollapsedMinWindowWidth),
            minWindowHeight: Double(minWindowHeight)
        )
        return CGSize(width: frame.width, height: frame.height)
    }

    var body: some Scene {
        let workbenchDefaultSize = initialDefaultWindowSize(
            leadingSlotWidth: WorkbenchMetrics.sidebarWidth + StudioMetrics.sidebarDividerWidth,
            trailingSlotWidth: WorkbenchMetrics.inspectorWidth + StudioMetrics.sidebarDividerWidth,
            minWindowHeight: WorkbenchMetrics.windowMinHeight
        )
        Window(WorkbenchMode.applicationDisplayTitle, id: "workbench") {
            FaberMainWindowView(
                activeWorkspace: activeWorkspaceBinding,
                workbenchViewModel: workbenchViewModel,
                studioViewModel: viewModel,
                atlasViewModel: atlasViewModel,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented,
                toolbarDisplayMode: toolbarDisplayModeBinding,
                userCustomizedWindowFrame: $userCustomizedWindowFrame,
                resetStageRequestCount: resetStageRequestCount,
                fixtureMode: fixtureLaunchConfig.isExportSheetFixture
            )
            .onAppear {
                if fixtureLaunchConfig.isExportSheetFixture {
                    #if DirectStudio && !FABER_APP_STORE
                    updateController.startPeriodicChecksIfNeeded(fixtureMode: true)
                    #endif
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    workbenchViewModel.selectLens(.icon)
                    fixtureLaunchConfig.applyIfActive(to: viewModel)
                } else {
                    var restoredStudio = false
                    #if DirectStudio && !FABER_APP_STORE
                    restoredStudio = viewModel.restorePendingUpdateRecoverySnapshotIfPresent()
                    workbenchViewModel.restorePendingUpdatePinsIfPresent()
                    #endif
                    if let projectURL = workbenchViewModel.projectURL {
                        viewModel.syncFromWorkbenchProject(
                            name: workbenchViewModel.projectDisplayName,
                            bundleIdentifier: workbenchViewModel.primaryBundleIdentifier,
                            projectURL: projectURL,
                            forceReloadIcons: !restoredStudio
                        )
                    } else if !restoredStudio {
                        viewModel.enterStandaloneIconMode()
                    }
                    #if DirectStudio && !FABER_APP_STORE
                    updateController.onBeforeTermination = { [viewModel, workbenchViewModel] in
                        try workbenchViewModel.savePendingUpdatePinsSnapshot()
                        do {
                            try viewModel.savePendingUpdateRecoverySnapshot()
                        } catch {
                            WorkbenchViewModel.clearPendingUpdatePinsSnapshot()
                            throw error
                        }
                    }
                    updateController.onCancelTermination = {
                        StudioViewModel.clearPendingUpdateRecoverySnapshot()
                        WorkbenchViewModel.clearPendingUpdatePinsSnapshot()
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
                minWidth: StudioMetrics.sidebarCollapsedMinWindowWidth,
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
            #if DirectStudio && !FABER_APP_STORE
            CommandGroup(after: .appInfo) {
                if !fixtureLaunchConfig.isExportSheetFixture, updateController.selfUpdateEnabled {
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
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    workbenchViewModel.isShowingProjectImporter = true
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!workbenchViewModel.canReplaceReview)

                Button("Run Static & Asset Audit") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    Task { _ = await workbenchViewModel.runInProcessStaticAndAssetAudit() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(workbenchViewModel.projectURL == nil || workbenchViewModel.isRunningStaticAudit)

                Divider()

                Button("Import Foreground…") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    workbenchViewModel.selectLens(.icon)
                    viewModel.isImportingForeground = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Sample Background Texture…") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    workbenchViewModel.selectLens(.icon)
                    viewModel.isSamplingBackground = true
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("Export All Platforms…") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    workbenchViewModel.selectLens(.icon)
                    viewModel.isShowingExportSheet = true
                }
                .keyboardShortcut("e", modifiers: .command)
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
                        activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                        workbenchViewModel.selectLens(lens)
                    }
                    .keyboardShortcut(lens.shortcutKey, modifiers: .command)
                }

                Divider()

                Button("Workbench") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                }
                .keyboardShortcut("0", modifiers: .command)

                Button("App Icon") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    workbenchViewModel.selectLens(.icon)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button {
                    activeWorkspaceRaw = WorkbenchMode.designAtlas.rawValue
                } label: {
                    if workbenchViewModel.higAtlasNeedsAttention {
                        Label("Design Atlas", systemImage: "circle.fill")
                    } else {
                        Text("Design Atlas")
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Divider()

                Toggle("Show Apple Keyline Grid", isOn: $viewModel.showKeylineGrid)
                    .keyboardShortcut("g", modifiers: .command)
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

        #if DirectStudio && !FABER_APP_STORE
        MenuBarExtra {
            if !fixtureLaunchConfig.isExportSheetFixture,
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

            if !fixtureLaunchConfig.isExportSheetFixture, updateController.selfUpdateEnabled {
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
            #if DirectStudio && !FABER_APP_STORE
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
    var sidebarMinWidth: CGFloat = StudioMetrics.sidebarMinWidth
    var sidebarIdealWidth: CGFloat = StudioMetrics.sidebarWidth
    var sidebarMaxWidth: CGFloat = StudioMetrics.sidebarMaxWidth
    var inspectorMinWidth: CGFloat = StudioMetrics.inspectorMinWidth
    var inspectorIdealWidth: CGFloat = StudioMetrics.inspectorWidth
    var inspectorMaxWidth: CGFloat = StudioMetrics.inspectorMaxWidth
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
        sidebarMinWidth: CGFloat = StudioMetrics.sidebarMinWidth,
        sidebarIdealWidth: CGFloat = StudioMetrics.sidebarWidth,
        sidebarMaxWidth: CGFloat = StudioMetrics.sidebarMaxWidth,
        inspectorMinWidth: CGFloat = StudioMetrics.inspectorMinWidth,
        inspectorIdealWidth: CGFloat = StudioMetrics.inspectorWidth,
        inspectorMaxWidth: CGFloat = StudioMetrics.inspectorMaxWidth,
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
            let divider = StudioMetrics.sidebarDividerWidth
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
                let span = max(1, min(StudioMetrics.sidebarRevealFadeSpan, leadingInnerWidth))
                return min(1, max(0, Double(leadingClipWidth / span)))
            }()

            let trailingClipWidth = max(0, effectiveTrailingSlot - divider)
            let trailingInnerWidth = coordinator.animatingTrailingContentWidth ?? trailingWidth
            let trailingOpacity: Double = {
                guard coordinator.animatingTrailingContentWidth != nil else { return 1 }
                let span = max(1, min(StudioMetrics.sidebarRevealFadeSpan, trailingInnerWidth))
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
                                ? Color.accentColor.opacity(StudioMetrics.sidebarGutterHoverOpacity)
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
                        .frame(width: StudioMetrics.sidebarGutterHitWidth)
                        .frame(maxHeight: .infinity)
                        .offset(x: leadingClipWidth + (divider - StudioMetrics.sidebarGutterHitWidth) * 0.5)
                    }
                }

                // Right inspector — full-height, glides outward to the right without squishing inner content.
                if showTrailing {
                    let trailingDividerX = effectiveLeadingSlot + effectiveCenterWidth

                    Rectangle()
                        .fill(
                            (isDraggingTrailingGutter || isHoveringTrailingGutter)
                                ? Color.accentColor.opacity(StudioMetrics.sidebarGutterHoverOpacity)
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
                        .frame(width: StudioMetrics.sidebarGutterHitWidth)
                        .frame(maxHeight: .infinity)
                        .offset(x: trailingDividerX + (divider - StudioMetrics.sidebarGutterHitWidth) * 0.5)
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
                leadingSlotWidth: Double(leadingWidth + StudioMetrics.sidebarDividerWidth),
                trailingSlotWidth: Double(trailingWidth + StudioMetrics.sidebarDividerWidth),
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
            let leadingSlot = leftSidebarVisible ? Double(leadingWidth + StudioMetrics.sidebarDividerWidth) : 0
            let trailingSlot = isInspectorPresented ? Double(trailingWidth + StudioMetrics.sidebarDividerWidth) : 0
            coordinator.resetStageToDefaultAspect(
                leadingSlotWidth: leadingSlot,
                trailingSlotWidth: trailingSlot,
                minWindowWidth: Double(StudioMetrics.sidebarCollapsedMinWindowWidth),
                minWindowHeight: Double(windowMinHeight),
                animate: !reduceMotion
            )
        }
        .onChange(of: leftSidebarVisible) { _, newValue in
            let otherSlot = coordinator.presentedTrailingVisible
                ? Double(trailingWidth + StudioMetrics.sidebarDividerWidth)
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
                ? Double(leadingWidth + StudioMetrics.sidebarDividerWidth)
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
            .onTapGesture(count: StudioMetrics.sidebarResetTapCount) {
                onDoubleClick()
            }
    }
}

/// Single-window 3-column shell hosting Workbench (Focus/Compare/Review/App Icon) and Design Atlas inside ONE persistent `FaberSplitWorkspaceShell`.
struct FaberMainWindowView: View {
    @Binding var activeWorkspace: WorkbenchMode
    @Bindable var workbenchViewModel: WorkbenchViewModel
    @Bindable var studioViewModel: StudioViewModel
    @Bindable var atlasViewModel: HIGAtlasViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    var toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconOnly)
    var userCustomizedWindowFrame: Binding<Bool> = .constant(false)
    var resetStageRequestCount: Int = 0
    var fixtureMode: Bool = false

    @State private var selectedAtlasPlatformFilter: String?
    @State private var pendingEraAdoption: FaberEraTargetEditor.Adoption?

    private var isAppIconLensActive: Bool {
        activeWorkspace == .workbench && workbenchViewModel.activeLens == .icon
    }

    private var focusedPNG: PNGReviewSession? {
        workbenchViewModel.activeLens == .focus ? workbenchViewModel.pngReview : nil
    }

    private var isLinkedToWorkbenchProject: Bool {
        workbenchViewModel.projectURL != nil && !studioViewModel.isStandaloneIconMode
    }

    var body: some View {
        FaberSplitWorkspaceShell(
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
                } else if workbenchViewModel.activeLens == .icon {
                    SidebarView(viewModel: studioViewModel)
                } else {
                    FaberWorkbenchSidebarView(
                        viewModel: workbenchViewModel,
                        studioViewModel: studioViewModel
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
                } else if workbenchViewModel.activeLens == .icon {
                    VStack(spacing: 0) {
                        appIconLensHeaderBar
                        Divider()
                        CenterStageView(viewModel: studioViewModel)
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
                } else if workbenchViewModel.activeLens == .icon {
                    InspectorView(viewModel: studioViewModel)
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

            // Native Apple HIG 4-lens Workbench switcher (Focus | Compare | Review | App Icon).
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
                workbenchViewModel.pngReview = nil
                workbenchViewModel.loadProject(at: url)
                Task { await workbenchViewModel.connectAndSyncWithDaemon() }
                studioViewModel.syncFromWorkbenchProject(
                    name: workbenchViewModel.projectDisplayName,
                    bundleIdentifier: workbenchViewModel.primaryBundleIdentifier,
                    projectURL: workbenchViewModel.projectURL,
                    forceReloadIcons: true
                )
                reloadAtlasDigest()
            }
        }
        .modifier(StudioDialogsModifier(viewModel: studioViewModel, fixtureMode: fixtureMode))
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
        .onChange(of: activeWorkspace) { _, newValue in
            if newValue == .designAtlas {
                reloadAtlasDigest()
            }
        }
        .onKeyPress { press in
            guard activeWorkspace == .workbench && workbenchViewModel.activeLens != .icon,
                  focusedPNG == nil else { return .ignored }
            return FaberWorkbenchStageView.handleStageKeyPress(press, viewModel: workbenchViewModel)
        }
    }

    private var appIconLensHeaderBar: some View {
        HStack(spacing: WorkbenchMetrics.spaceMD) {
            Menu {
                if isLinkedToWorkbenchProject {
                    Text("Linked to \(workbenchViewModel.projectDisplayName)")
                    Divider()
                } else if let projectURL = workbenchViewModel.projectURL {
                    Button {
                        studioViewModel.syncFromWorkbenchProject(
                            name: workbenchViewModel.projectDisplayName,
                            bundleIdentifier: workbenchViewModel.primaryBundleIdentifier,
                            projectURL: projectURL,
                            forceReloadIcons: true
                        )
                    } label: {
                        Label("Link to \(workbenchViewModel.projectDisplayName)", systemImage: "link")
                    }
                    Divider()
                }
                Button {
                    studioViewModel.enterStandaloneIconMode()
                } label: {
                    Label("New Standalone Icon", systemImage: "app.dashed")
                }
                Button {
                    workbenchViewModel.isShowingProjectImporter = true
                } label: {
                    Label("Open Project or PNG…", systemImage: "folder.badge.plus")
                }
                .disabled(!workbenchViewModel.canReplaceReview)
            } label: {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Image(systemName: isLinkedToWorkbenchProject ? "link" : "app.dashed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isLinkedToWorkbenchProject ? Color.accentColor : Color.secondary)
                    Text(isLinkedToWorkbenchProject ? workbenchViewModel.projectDisplayName : "Standalone Icon")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .help(isLinkedToWorkbenchProject ? "Linked to \(workbenchViewModel.projectDisplayName) — switch to Standalone Icon or open another project" : "Standalone Icon — link to a Workbench project or start a new standalone icon")

            ContextNavigatorBar(viewModel: studioViewModel)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .frame(height: WorkbenchMetrics.iconLensHeaderHeight)
        .background(.bar)
    }

    private func reloadAtlasDigest() {
        atlasViewModel.reloadDigest(projectYAML: workbenchViewModel.projectYAMLForAtlas)
        workbenchViewModel.higAtlasNeedsAttention = atlasViewModel.atlasNeedsAttention
    }
}

/// Native macOS 3-column Studio dashboard: Left Sidebar + Center Stage + Right Inspector.
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    var toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconOnly)
    var userCustomizedWindowFrame: Binding<Bool> = .constant(false)
    var resetStageRequestCount: Int = 0
    var fixtureMode: Bool = false

    var body: some View {
        FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented,
            toolbarDisplayMode: toolbarDisplayMode,
            userCustomizedWindowFrame: userCustomizedWindowFrame,
            resetStageRequestCount: resetStageRequestCount,
            windowMinHeight: StudioMetrics.windowMinHeight
        ) {
            SidebarView(viewModel: viewModel)
        } detail: {
            CenterStageView(viewModel: viewModel)
        } inspector: {
            InspectorView(viewModel: viewModel)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    leftSidebarVisible.toggle()
                } label: {
                    Label("Sidebar", systemImage: "sidebar.left")
                }
                .help("Toggle Sidebar (⌃⌘S)")
                .accessibilityLabel(leftSidebarVisible ? "Hide Sidebar" : "Show Sidebar")
            }

            ToolbarItemGroup(placement: .principal) {
                ForEach(ContextMode.allCases) { mode in
                    Toggle(isOn: Binding(
                        get: { viewModel.contextMode == mode },
                        set: { if $0 { viewModel.contextMode = mode } }
                    )) {
                        Label(mode.displayName, systemImage: mode.systemImage)
                    }
                    .help(mode.toolbarTooltip)
                    .accessibilityLabel(mode.displayName)
                }
            }
        }
        .modifier(StudioDialogsModifier(viewModel: viewModel, fixtureMode: fixtureMode))
    }
}

private struct StudioDialogsModifier: ViewModifier {
    @Bindable var viewModel: StudioViewModel
    var fixtureMode: Bool = false
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $viewModel.isImportingForeground,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        viewModel.importForeground(from: url)
                    }
                case .failure(let error):
                    viewModel.errorMessage = error.localizedDescription
                }
            }
            .fileImporter(
                isPresented: $viewModel.isSamplingBackground,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        viewModel.sampleBackground(from: url, undoManager: undoManager)
                    }
                case .failure(let error):
                    viewModel.errorMessage = error.localizedDescription
                }
            }
            .fileImporter(
                isPresented: $viewModel.isImportingCustomTray,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        viewModel.importCustomTray(from: url)
                    }
                case .failure(let error):
                    viewModel.errorMessage = error.localizedDescription
                }
            }
            .sheet(isPresented: $viewModel.isShowingExportSheet) {
                ExportSheetView(viewModel: viewModel, fixtureMode: fixtureMode)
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
        case .icon: "App Icon Lens (⌘4 / ⇧⌘I)"
        }
    }
}

private extension ContextMode {
    var toolbarTooltip: String {
        switch self {
        case .studio: "Studio (⌘1)"
        case .macOS: "macOS (⌘2)"
        case .windows: "Windows (⌘3)"
        case .linux: "Linux (⌘4)"
        case .iOS: "iOS (⌘5)"
        case .android: "Android (⌘6)"
        case .web: "Web (⌘7)"
        case .optical: "Optical Sizes (⌘8)"
        }
    }
}
