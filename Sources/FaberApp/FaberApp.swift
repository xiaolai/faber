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
        return FaberEnvironment.defaultUserDefaults
    }
}

/// Pure declarative SwiftUI macOS 26+ Faber microkernel application shell.
/// Owns `FaberWorkspaceNavigationState`, `FaberMainWindowView`, and the registry-driven
/// `Tools` switcher; mounts all first-party plugins strictly through `FaberPluginBootstrap`
/// and `FaberPluginUIRegistry`.
@main
struct FaberApp: App {
    private let fixtureOutcome: FaberPluginFixtureOutcome
    private let workbenchHost: any FaberWorkbenchHostUI
    private let shellState: FaberWorkspaceNavigationState
    private let appStorageDefaults: UserDefaults
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var updateController: FaberUpdateController
    @AppStorage private var leftSidebarVisible: Bool
    @AppStorage private var isInspectorPresented: Bool
    @AppStorage private var toolbarDisplayModeRaw: String
    @AppStorage private var userCustomizedWindowFrame: Bool
    @State private var resetStageRequestCount: Int = 0

    init() {
        let registered = FaberPluginBootstrap.registerFirstPartyPlugins(fixtureMode: false)
        let fixturePlugins = FaberPluginUIRegistry.shared.allPlugins().compactMap { $0 as? any FixtureCapablePlugin }
        var outcome: FaberPluginFixtureOutcome = .inactive
        var matchedFixturePlugin: (any FixtureCapablePlugin)?
        for candidate in fixturePlugins {
            let parsed = candidate.parseFixtureLaunch(
                arguments: ProcessInfo.processInfo.arguments,
                environment: ProcessInfo.processInfo.environment
            )
            if let validationError = parsed.validationError {
                FileHandle.standardError.write(Data("FaberApp: \(validationError)\n".utf8))
                Foundation.exit(2)
            }
            if parsed.active {
                outcome = parsed
                matchedFixturePlugin = candidate
                candidate.configureFixtureMode(true)
                break
            }
        }
        let defaults = FaberAppPreferences.resolveDefaults(
            profile: FaberRuntimeProfile.current,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            isExportSheetFixture: outcome.active,
            isolatedFixtureDefaultsProvider: { matchedFixturePlugin?.makeIsolatedFixtureDefaults() }
        )
        registered.primaryHost.configure(
            defaults: defaults,
            isExportSheetFixture: outcome.active,
            fixtureTargetLensID: outcome.targetLensID
        )
        let shell = FaberWorkspaceNavigationState(
            defaults: defaults,
            isExportSheetFixture: outcome.active,
            fixtureTargetLensID: outcome.targetLensID
        )
        let primaryHost = registered.primaryHost
        primaryHost.activeLensIDProvider = { shell.activeLensID }
        primaryHost.onOpenSecondaryLensRequested = { lensID in
            shell.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
            shell.selectLens(lensID)
        }
        primaryHost.onExternalNavigationRequested = { workspaceID, lensID in
            if let workspaceID {
                shell.selectWorkspace(workspaceID)
            }
            if let lensID {
                shell.selectLens(lensID)
            }
        }
        primaryHost.onHostProjectChanged = { name, bundleIdentifier, projectURL, forceReload in
            for plugin in FaberPluginUIRegistry.shared.allPlugins() {
                (plugin as? any ProjectSyncPlugin)?.syncFromHostProject(
                    name: name,
                    bundleIdentifier: bundleIdentifier,
                    projectURL: projectURL,
                    forceReload: forceReload
                )
            }
        }
        self.fixtureOutcome = outcome
        self.workbenchHost = primaryHost
        self.shellState = shell
        self.appStorageDefaults = defaults
        _updateController = State(initialValue: FaberUpdateController(updateProvider: registered.daemonUpdateProvider))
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
            wrappedValue: FaberToolbarDisplayMode.defaultMode.rawValue,
            "faber.ui.toolbarDisplayMode",
            store: defaults
        )
        _userCustomizedWindowFrame = AppStorage(
            wrappedValue: false,
            "faber.ui.userCustomizedWindowFrame",
            store: defaults
        )
    }

    private var toolbarDisplayModeBinding: Binding<FaberToolbarDisplayMode> {
        Binding(
            get: { FaberToolbarDisplayMode.resolve(rawValue: toolbarDisplayModeRaw) },
            set: { toolbarDisplayModeRaw = $0.rawValue }
        )
    }

    private func makeHostActions() -> FaberPluginHostActions {
        let host = workbenchHost
        let shell = shellState
        return FaberPluginHostActions(
            projectDisplayName: { host.projectDisplayName },
            projectURL: { host.projectURL },
            primaryBundleIdentifier: { host.primaryBundleIdentifier },
            canReplaceReview: { host.canReplaceReview },
            openProjectImporter: { host.requestOpenProjectImporter() },
            activateHostLens: { lensID in
                shell.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                shell.selectLens(lensID)
                host.selectLensID(lensID)
            },
            switchToWorkbenchMode: {
                shell.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
            },
            activeLensID: { shell.activeLensID },
            activeWorkspaceID: { shell.activeWorkspaceID }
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
<<<<<<< HEAD
        let shellHost = FaberWorkbenchShellHost(
            makeArtifactsLens: { [uiCraftPlugin, reviewFallbackProvider, guiErrorMirror] projectRootURL in
                AnyView(
                    UniversalReviewView(
                        transport: uiCraftPlugin.reviewV2Transport,
                        projectRootURL: projectRootURL,
                        fallbackProvider: reviewFallbackProvider,
                        errorMirror: guiErrorMirror
                    )
                )
            },
            isFixtureMode: fixtureOutcome.active,
            iconPlugin: iconPlugin,
            stagePlugin: stagePlugin
||||||| parent of 1ce2144 (feat(shell): extract FaberMainWindowView and navigation state into FaberApp/Shell with registry-driven Tools switcher (Wave D2, #3291))
        let shellHost = FaberWorkbenchShellHost(
            makeArtifactsLens: { [uiCraftPlugin] projectRootURL in
                AnyView(UniversalReviewView(transport: uiCraftPlugin.reviewV2Transport, projectRootURL: projectRootURL))
            },
            isFixtureMode: fixtureOutcome.active,
            iconPlugin: iconPlugin,
            stagePlugin: stagePlugin
=======
        let secondaryTools = FaberPluginUIRegistry.shared.resolvedSecondaryToolShortcuts()
        let dynamicLensChords = Set(
            workbenchHost.availableLensDescriptors.map {
                FaberShortcutChord(key: KeyEquivalent($0.shortcutDigit), modifiers: .command)
            } + secondaryTools.compactMap { entry in
                entry.digit.map { FaberShortcutChord(key: KeyEquivalent($0), modifiers: .command) }
            }
>>>>>>> 1ce2144 (feat(shell): extract FaberMainWindowView and navigation state into FaberApp/Shell with registry-driven Tools switcher (Wave D2, #3291))
        )

        Window(workbenchHost.appDisplayTitle, id: "workbench") {
            FaberMainWindowView(
                shellState: shellState,
                workbenchHost: workbenchHost,
                registry: .shared,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented,
                toolbarDisplayMode: toolbarDisplayModeBinding,
                userCustomizedWindowFrame: $userCustomizedWindowFrame,
                resetStageRequestCount: resetStageRequestCount,
                fixtureMode: fixtureOutcome.active
            )
            .onAppear {
                let allPlugins = FaberPluginUIRegistry.shared.allPlugins()
                if fixtureOutcome.active {
                    updateController.startPeriodicChecksIfNeeded(fixtureMode: true)
                    shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                    if let targetLens = fixtureOutcome.targetLensID {
                        shellState.selectLens(targetLens)
                    }
                    for plugin in allPlugins {
                        (plugin as? any FixtureCapablePlugin)?.applyFixtureIfActive()
                    }
                } else if let launchedPlugin = shellState.applyLaunchEnvironment(
                    ProcessInfo.processInfo.environment,
                    registry: .shared
                ) {
                    (launchedPlugin as? any ProjectSyncPlugin)?.applyStartupPolicy(
                        hasProject: workbenchHost.projectURL != nil,
                        restoredPendingUpdate: false,
                        projectName: workbenchHost.projectDisplayName,
                        bundleIdentifier: workbenchHost.primaryBundleIdentifier,
                        projectURL: workbenchHost.projectURL
                    )
                } else {
                    let snapshotPlugins = allPlugins.compactMap { $0 as? any UpdateSnapshotPlugin }
                    var restoredPlugin = false
                    for snapshotPlugin in snapshotPlugins {
                        if snapshotPlugin.restorePendingUpdateSnapshotIfPresent() {
                            restoredPlugin = true
                        }
                    }
                    workbenchHost.restorePendingUpdatePinsIfPresent()
                    for syncPlugin in allPlugins.compactMap({ $0 as? any ProjectSyncPlugin }) {
                        syncPlugin.applyStartupPolicy(
                            hasProject: workbenchHost.projectURL != nil,
                            restoredPendingUpdate: restoredPlugin,
                            projectName: workbenchHost.projectDisplayName,
                            bundleIdentifier: workbenchHost.primaryBundleIdentifier,
                            projectURL: workbenchHost.projectURL
                        )
                    }
                    let activeHost = workbenchHost
                    updateController.onBeforeTermination = {
                        try activeHost.savePendingUpdatePinsSnapshot()
                        for snapshotPlugin in snapshotPlugins {
                            try snapshotPlugin.savePendingUpdateSnapshot()
                        }
                    }
                    updateController.onCancelTermination = {
                        activeHost.clearPendingUpdatePinsSnapshot()
                        for snapshotPlugin in snapshotPlugins {
                            snapshotPlugin.clearPendingUpdateSnapshot()
                        }
                    }
                    updateController.startPeriodicChecksIfNeeded(fixtureMode: false) {
                        NSApp?.activate(ignoringOtherApps: true)
                        openSettings()
                    }
                    if ProcessInfo.processInfo.environment["FABER_OPEN_SETTINGS"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            NSApp?.activate(ignoringOtherApps: true)
                            openSettings()
                        }
                    } else if let rawHealthTab = ProcessInfo.processInfo.environment["FABER_OPEN_HEALTH_TAB"],
                              !rawHealthTab.isEmpty {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            NSApp?.activate(ignoringOtherApps: true)
                            workbenchHost.openOnboardingHealth()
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
            CommandGroup(after: .appInfo) {
                Button("Onboarding & Health…") {
                    NSApp?.activate(ignoringOtherApps: true)
                    openWindow(id: "workbench")
                    workbenchHost.openOnboardingHealth()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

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

            CommandGroup(after: .newItem) {
                Button("Open Project or PNG…") {
                    workbenchHost.requestOpenProjectImporter()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!workbenchHost.canReplaceReview)

                Button("Run Static & Asset Audit") {
                    Task { await workbenchHost.runStaticAndAssetAudit() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!workbenchHost.hasProjectURL || workbenchHost.isRunningStaticAudit)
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

                ForEach(workbenchHost.availableLensDescriptors) { lens in
                    Button(lens.displayName) {
                        shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                        shellState.selectLens(lens.id)
                        workbenchHost.selectLensID(lens.id)
                    }
                    .keyboardShortcut(KeyEquivalent(lens.shortcutDigit), modifiers: .command)
                }

                ForEach(secondaryTools, id: \.plugin.plugin.id) { entry in
                    if let digit = entry.digit {
                        Button(entry.plugin.displayName) {
                            shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                            shellState.selectLens(entry.plugin.lensID)
                        }
                        .keyboardShortcut(KeyEquivalent(digit), modifiers: .command)
                    } else {
                        Button(entry.plugin.displayName) {
                            shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                            shellState.selectLens(entry.plugin.lensID)
                        }
                    }
                }

                Divider()

                Button("Workbench") {
                    shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                }
                .keyboardShortcut("0", modifiers: .command)

                if let iconTool = FaberPluginUIRegistry.shared.plugin(forLensID: "icon") {
                    Button(iconTool.displayName) {
                        shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                        shellState.selectLens(iconTool.lensID)
                    }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                }

                Button {
                    shellState.selectWorkspace(FaberWorkspaceNavigationState.designAtlasWorkspaceID)
                } label: {
                    if workbenchHost.higAtlasNeedsAttention {
                        Label("Design Atlas", systemImage: "circle.fill")
                    } else {
                        Text("Design Atlas")
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            }

            FaberDynamicPluginCommands(
                activeWorkspaceID: shellState.activeWorkspaceID,
                activeLensID: shellState.activeLensID,
                reservedLensChords: dynamicLensChords,
                hostActions: hostActions,
                registry: .shared
            )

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
                workbenchHost.makeCompareOverflowView(targetId: targetId)
            } else {
                ContentUnavailableView("Select a Target", systemImage: "macwindow")
            }
        }
        .defaultSize(
            width: WorkbenchMetrics.compareOverflowWidth,
            height: WorkbenchMetrics.compareOverflowHeight
        )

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

            Button("Onboarding & Health…") {
                NSApp?.activate(ignoringOtherApps: true)
                openWindow(id: "workbench")
                workbenchHost.openOnboardingHealth()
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

        Settings {
            FaberSettingsView(
                permissionsManager: workbenchHost.permissionsManager,
                workbenchHost: workbenchHost,
                updateController: updateController
            )
        }
    }
}

/// Evaluates all registered `MenuCommandsPlugin` sections dynamically against the active
/// workspace and lens, resolving keyboard shortcut collisions deterministically so host
/// shell shortcuts take precedence over plugin shortcuts.
struct FaberDynamicPluginCommands: Commands {
    let activeWorkspaceID: String
    let activeLensID: String
    let reservedLensChords: Set<FaberShortcutChord>
    let hostActions: FaberPluginHostActions
    var registry: FaberPluginUIRegistry = .shared

    @MainActor
    static func resolvedSections(
        reservedLensChords: Set<FaberShortcutChord>,
        hostActions: FaberPluginHostActions,
        registry: FaberPluginUIRegistry = .shared
    ) -> [FaberPluginCommandSection] {
        FaberPluginCommandResolver.resolveSections(
            from: registry.allPlugins(),
            host: hostActions,
            additionalReservedChords: reservedLensChords
        )
    }

    var body: some Commands {
        let _ = activeWorkspaceID
        let _ = activeLensID
        let sections = Self.resolvedSections(
            reservedLensChords: reservedLensChords,
            hostActions: hostActions,
            registry: registry
        )
        let newItemSections = sections.filter { $0.placement == .afterNewItem }
        let toolbarSections = sections.filter { $0.placement == .afterToolbar }

        CommandGroup(after: .newItem) {
            ForEach(Array(newItemSections.enumerated()), id: \.element.id) { index, section in
                if index > 0 {
                    Divider()
                }
                render(section.items)
            }
        }

        CommandGroup(after: .toolbar) {
            ForEach(Array(toolbarSections.enumerated()), id: \.element.id) { index, section in
                if index > 0 {
                    Divider()
                }
                render(section.items)
            }
        }
    }

    @ViewBuilder
    private func render(_ items: [FaberPluginCommandItem]) -> some View {
        ForEach(items) { item in
            switch item.kind {
            case .divider:
                Divider()
            case .button(let action):
                if let key = item.shortcutKey, !item.isDisabled {
                    Button(item.title, action: action)
                        .keyboardShortcut(key, modifiers: item.shortcutModifiers)
                        .disabled(false)
                        .id("\(item.id)-active")
                } else {
                    Button(item.title, action: action)
                        .disabled(item.isDisabled)
                        .id("\(item.id)-inactive")
                }
            case .toggle(let isOn):
                if let key = item.shortcutKey, !item.isDisabled {
                    Toggle(item.title, isOn: isOn)
                        .keyboardShortcut(key, modifiers: item.shortcutModifiers)
                        .disabled(false)
                        .id("\(item.id)-active")
                } else {
                    Toggle(item.title, isOn: isOn)
                        .disabled(item.isDisabled)
                        .id("\(item.id)-inactive")
                }
            }
        }
    }
}
