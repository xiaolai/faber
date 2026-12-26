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
/// Mounts all first-party Tier-2 plugins strictly through `FaberPluginBootstrap` and
/// `FaberPluginHostUI` (`FaberPluginUI` / `FaberWorkbenchHostUI`).
@main
struct FaberApp: App {
    private let fixtureOutcome: FaberPluginFixtureOutcome
    private let iconPlugin: any FaberPluginUI
    private let uiCraftPlugin: any FaberWorkbenchHostUI
    private let stagePlugin: any FaberPluginUI
    private let reviewFallbackProvider: any FaberReviewFallbackProviding
    private let guiErrorMirror: any FaberGUIErrorMirroring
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
        let fixturePlugin = registered.iconStudio as? any FixtureCapablePlugin
        let outcome = fixturePlugin?.parseFixtureLaunch(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        ) ?? .inactive
        if let validationError = outcome.validationError {
            FileHandle.standardError.write(Data("FaberApp: \(validationError)\n".utf8))
            Foundation.exit(2)
        }
        if outcome.active {
            fixturePlugin?.configureFixtureMode(true)
        }
        let defaults = FaberAppPreferences.resolveDefaults(
            profile: FaberRuntimeProfile.current,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            isExportSheetFixture: outcome.active,
            isolatedFixtureDefaultsProvider: { fixturePlugin?.makeIsolatedFixtureDefaults() }
        )
        registered.uiCraft.configure(
            defaults: defaults,
            isExportSheetFixture: outcome.active,
            fixtureTargetLensID: outcome.targetLensID
        )
        self.fixtureOutcome = outcome
        self.iconPlugin = registered.iconStudio
        self.uiCraftPlugin = registered.uiCraft
        self.stagePlugin = registered.stageStudio
        self.reviewFallbackProvider = registered.reviewFallbackProvider
        self.guiErrorMirror = registered.guiErrorMirror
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
        let uiCraft = uiCraftPlugin
        return FaberPluginHostActions(
            projectDisplayName: { uiCraft.projectDisplayName },
            projectURL: { uiCraft.projectURL },
            primaryBundleIdentifier: { uiCraft.primaryBundleIdentifier },
            canReplaceReview: { uiCraft.canReplaceReview },
            openProjectImporter: { uiCraft.requestOpenProjectImporter() },
            activateHostLens: { lensID in uiCraft.selectLensID(lensID) },
            switchToWorkbenchMode: { uiCraft.selectWorkspaceID("workbench") },
            activeLensID: { uiCraft.activeLensID },
            activeWorkspaceID: { uiCraft.activeWorkspaceID }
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
        )

        Window(uiCraftPlugin.appDisplayTitle, id: "workbench") {
            uiCraftPlugin.makeMainWindowView(
                host: shellHost,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented,
                toolbarDisplayMode: toolbarDisplayModeBinding,
                userCustomizedWindowFrame: $userCustomizedWindowFrame,
                resetStageRequestCount: resetStageRequestCount
            )
            .onAppear {
                if fixtureOutcome.active {
                    updateController.startPeriodicChecksIfNeeded(fixtureMode: true)
                    uiCraftPlugin.selectWorkspaceID("workbench")
                    if let targetLens = fixtureOutcome.targetLensID {
                        uiCraftPlugin.selectLensID(targetLens)
                    }
                    (iconPlugin as? any FixtureCapablePlugin)?.applyFixtureIfActive()
                } else if ProcessInfo.processInfo.environment["FABER_OPEN_LENS"] == "artifacts"
                    || ProcessInfo.processInfo.environment["FABER_UNIVERSAL_SCENE"] != nil {
                    uiCraftPlugin.selectWorkspaceID("workbench")
                    uiCraftPlugin.selectLensID("artifacts")
                } else if ProcessInfo.processInfo.environment["FABER_OPEN_LENS"] == "icon" {
                    uiCraftPlugin.selectWorkspaceID("workbench")
                    uiCraftPlugin.selectLensID("icon")
                    uiCraftPlugin.syncIconPluginOnLaunch(restoredPendingUpdate: false)
                } else if ProcessInfo.processInfo.environment["FABER_OPEN_LENS"] == "stage" {
                    uiCraftPlugin.selectWorkspaceID("workbench")
                    uiCraftPlugin.selectLensID("stage")
                } else {
                    var restoredPlugin = false
                    restoredPlugin = (iconPlugin as? any UpdateSnapshotPlugin)?.restorePendingUpdateSnapshotIfPresent() ?? false
                    uiCraftPlugin.restorePendingUpdatePinsIfPresent()
                    uiCraftPlugin.syncIconPluginOnLaunch(restoredPendingUpdate: restoredPlugin)
                    let activeSnapshotPlugin = iconPlugin as? any UpdateSnapshotPlugin
                    let activeUICraft = uiCraftPlugin
                    updateController.onBeforeTermination = {
                        try activeUICraft.savePendingUpdatePinsSnapshot()
                        try activeSnapshotPlugin?.savePendingUpdateSnapshot()
                    }
                    updateController.onCancelTermination = {
                        activeUICraft.clearPendingUpdatePinsSnapshot()
                        activeSnapshotPlugin?.clearPendingUpdateSnapshot()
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
                            uiCraftPlugin.openOnboardingHealth()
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
                    uiCraftPlugin.openOnboardingHealth()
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
                    uiCraftPlugin.requestOpenProjectImporter()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(!uiCraftPlugin.canReplaceReview)

                Button("Run Static & Asset Audit") {
                    Task { await uiCraftPlugin.runStaticAndAssetAudit() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!uiCraftPlugin.hasProjectURL || uiCraftPlugin.isRunningStaticAudit)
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

                ForEach(uiCraftPlugin.availableLensDescriptors) { lens in
                    Button(lens.displayName) {
                        uiCraftPlugin.selectWorkspaceID("workbench")
                        uiCraftPlugin.selectLensID(lens.id)
                    }
                    .keyboardShortcut(KeyEquivalent(lens.shortcutDigit), modifiers: .command)
                }

                Divider()

                Button("Workbench") {
                    uiCraftPlugin.selectWorkspaceID("workbench")
                }
                .keyboardShortcut("0", modifiers: .command)

                Button(iconPlugin.displayName) {
                    uiCraftPlugin.selectWorkspaceID("workbench")
                    uiCraftPlugin.selectLensID(iconPlugin.lensID)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button {
                    uiCraftPlugin.selectWorkspaceID("designAtlas")
                } label: {
                    if uiCraftPlugin.higAtlasNeedsAttention {
                        Label("Design Atlas", systemImage: "circle.fill")
                    } else {
                        Text("Design Atlas")
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            }

            FaberDynamicPluginCommands(
                uiCraftPlugin: uiCraftPlugin,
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
                uiCraftPlugin.makeCompareOverflowView(targetId: targetId)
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
                uiCraftPlugin.openOnboardingHealth()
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
                permissionsManager: uiCraftPlugin.permissionsManager,
                workbenchHost: uiCraftPlugin,
                updateController: updateController
            )
        }
    }
}

/// Evaluates all registered `MenuCommandsPlugin` sections dynamically against the active
/// workspace and lens, resolving keyboard shortcut collisions deterministically so host
/// shell shortcuts take precedence over plugin shortcuts.
struct FaberDynamicPluginCommands: Commands {
    let uiCraftPlugin: any FaberWorkbenchHostUI
    let hostActions: FaberPluginHostActions
    var registry: FaberPluginUIRegistry = .shared

    @MainActor
    static func resolvedSections(
        uiCraftPlugin: any FaberWorkbenchHostUI,
        hostActions: FaberPluginHostActions,
        registry: FaberPluginUIRegistry = .shared
    ) -> [FaberPluginCommandSection] {
        let lensChords = Set(
            uiCraftPlugin.availableLensDescriptors.map {
                FaberShortcutChord(key: KeyEquivalent($0.shortcutDigit), modifiers: .command)
            }
        )
        return FaberPluginCommandResolver.resolveSections(
            from: registry.allPlugins(),
            host: hostActions,
            additionalReservedChords: lensChords
        )
    }

    var body: some Commands {
        let _ = uiCraftPlugin.activeWorkspaceID
        let _ = uiCraftPlugin.activeLensID
        let sections = Self.resolvedSections(
            uiCraftPlugin: uiCraftPlugin,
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
