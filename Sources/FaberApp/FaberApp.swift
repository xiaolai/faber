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
    private let initialRoute: FaberAppRoute?
    private let workbenchHost: any FaberWorkbenchHostUI
    private let shellState: FaberWorkspaceNavigationState
    private let appStorageDefaults: UserDefaults
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var updateController: FaberUpdateController
    @State private var didDispatchInitialLaunchAction = false
    @AppStorage private var leftSidebarVisible: Bool
    @AppStorage private var isInspectorPresented: Bool
    @AppStorage private var userCustomizedWindowFrame: Bool

    init() {
        let routeParsed = FaberAppRoute.parse(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        )
        if let routeError = routeParsed.error {
            FileHandle.standardError.write(Data("FaberApp: \(routeError)\n".utf8))
            Foundation.exit(2)
        }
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
        FaberAppShellWiring.bind(
            workbenchHost: primaryHost,
            shellState: shell,
            registry: .shared
        )
        self.fixtureOutcome = outcome
        self.initialRoute = routeParsed.route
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
        _userCustomizedWindowFrame = AppStorage(
            wrappedValue: false,
            "faber.ui.userCustomizedWindowFrame",
            store: defaults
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
        let secondaryTools = FaberPluginUIRegistry.shared.resolvedSecondaryToolShortcuts()
        let dynamicLensChords = Set(
            workbenchHost.availableLensDescriptors.map {
                FaberShortcutChord(key: KeyEquivalent($0.shortcutDigit), modifiers: .command)
            } + secondaryTools.compactMap { entry in
                entry.digit.map { FaberShortcutChord(key: KeyEquivalent($0), modifiers: .command) }
            }
        )

        Window(workbenchHost.appDisplayTitle, id: "workbench") {
            FaberMainWindowView(
                shellState: shellState,
                workbenchHost: workbenchHost,
                registry: .shared,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented,
                userCustomizedWindowFrame: $userCustomizedWindowFrame,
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
                } else {
                    let launchOutcome = shellState.applyLaunchEnvironment(
                        ProcessInfo.processInfo.environment,
                        registry: .shared
                    )
                    if case .secondaryPlugin(let launchedPlugin) = launchOutcome {
                        (launchedPlugin as? any ProjectSyncPlugin)?.applyStartupPolicy(
                            hasProject: workbenchHost.projectURL != nil,
                            restoredPendingUpdate: false,
                            projectName: workbenchHost.projectDisplayName,
                            bundleIdentifier: workbenchHost.primaryBundleIdentifier,
                            projectURL: workbenchHost.projectURL
                        )
                    } else {
                        if case .coreLens(let lensID) = launchOutcome {
                            workbenchHost.selectLensID(lensID)
                        }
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
                    }
                }
            }
            .task {
                guard !didDispatchInitialLaunchAction else { return }
                didDispatchInitialLaunchAction = true
                // Yield once so SwiftUI scenes (Settings / sheets) finish registering before dispatch.
                await Task.yield()
                if let route = initialRoute {
                    dispatchAppRoute(route)
                } else if !fixtureOutcome.active {
                    let env = ProcessInfo.processInfo.environment
                    if env["FABER_OPEN_SETTINGS"] == "1" {
                        NSApp?.activate(ignoringOtherApps: true)
                        openSettings()
                    } else if let rawHealthTab = env["FABER_OPEN_HEALTH_TAB"],
                              !rawHealthTab.isEmpty {
                        NSApp?.activate(ignoringOtherApps: true)
                        workbenchHost.openOnboardingHealth(tab: rawHealthTab)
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

                ForEach(workbenchHost.availableLensDescriptors) { lens in
                    Toggle(lens.displayName, isOn: Binding(
                        get: {
                            shellState.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID
                                && shellState.activeLensID == lens.id
                        },
                        set: { isSelected in
                            guard isSelected else { return }
                            shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                            shellState.selectLens(lens.id)
                            workbenchHost.selectLensID(lens.id)
                        }
                    ))
                    .keyboardShortcut(KeyEquivalent(lens.shortcutDigit), modifiers: .command)
                }

                ForEach(secondaryTools, id: \.plugin.plugin.id) { entry in
                    let isSelected = Binding(
                        get: {
                            shellState.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID
                                && shellState.activeLensID == entry.plugin.lensID
                        },
                        set: { next in
                            guard next else { return }
                            shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                            shellState.selectLens(entry.plugin.lensID)
                        }
                    )
                    if let digit = entry.digit {
                        Toggle(entry.plugin.displayName, isOn: isSelected)
                            .keyboardShortcut(KeyEquivalent(digit), modifiers: .command)
                    } else {
                        Toggle(entry.plugin.displayName, isOn: isSelected)
                    }
                }

                Divider()

                Toggle("Workbench", isOn: Binding(
                    get: { shellState.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID },
                    set: { isSelected in
                        guard isSelected else { return }
                        shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                    }
                ))
                .keyboardShortcut("0", modifiers: .command)

                if let iconTool = FaberPluginUIRegistry.shared.plugin(forLensID: "icon") {
                    Toggle(iconTool.displayName, isOn: Binding(
                        get: {
                            shellState.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID
                                && shellState.activeLensID == iconTool.lensID
                        },
                        set: { isSelected in
                            guard isSelected else { return }
                            shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                            shellState.selectLens(iconTool.lensID)
                        }
                    ))
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                }

                Toggle(isOn: Binding(
                    get: { shellState.activeWorkspaceID == FaberWorkspaceNavigationState.designAtlasWorkspaceID },
                    set: { isSelected in
                        guard isSelected else { return }
                        shellState.selectWorkspace(FaberWorkspaceNavigationState.designAtlasWorkspaceID)
                    }
                )) {
                    if workbenchHost.higAtlasNeedsAttention {
                        Label("Design Atlas", systemImage: "exclamationmark.circle")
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
                registry: .shared,
                pluginStateSnapshot: FaberDynamicPluginCommands.commandStateSnapshot(registry: .shared)
            )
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
                updateController: updateController,
                requestedTab: Binding(
                    get: { shellState.requestedSettingsTab },
                    set: { shellState.requestedSettingsTab = $0 }
                )
            )
        }
    }

    private func dispatchAppRoute(_ route: FaberAppRoute) {
        shellState.applyRoute(route)
        switch route {
        case .workspace:
            workbenchHost.selectLensID(FaberWorkspaceNavigationState.defaultLensID)
        case .settingsPermissions, .settingsUpdates:
            NSApp?.activate(ignoringOtherApps: true)
            openSettings()
        case .healthDoctorSheet:
            NSApp?.activate(ignoringOtherApps: true)
            workbenchHost.openOnboardingHealth(tab: ProcessInfo.processInfo.environment["FABER_OPEN_HEALTH_TAB"])
        case .exportSheet:
            if let iconPlugin = FaberPluginUIRegistry.shared.plugin(forLensID: "icon") as? any FixtureCapablePlugin {
                iconPlugin.applyFixtureIfActive()
            }
            if let openExport = (FaberPluginUIRegistry.shared.plugin(forLensID: "icon") as? any ExportSheetOpeningPlugin) {
                openExport.openExportSheet()
            }
        case .screenSharingSheet:
            workbenchHost.handleAppRoute(route.rawValue)
        case .stageRenderer, .designAtlas:
            break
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
    var pluginStateSnapshot: [String] = []

    @MainActor
    static func commandStateSnapshot(registry: FaberPluginUIRegistry = .shared) -> [String] {
        registry.allPlugins().flatMap { plugin -> [String] in
            guard let menuPlugin = plugin as? any MenuCommandsPlugin else { return [] }
            return menuPlugin.commandStateSnapshot
        }
    }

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
        let _ = pluginStateSnapshot
        let _ = Self.commandStateSnapshot(registry: registry)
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
