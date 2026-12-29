import FaberPluginHostUI
import FaberProtocol
import SwiftUI

/// Single-window 3-column host shell owned by `FaberApp`.
/// Resolves all secondary tool lenses dynamically from `FaberPluginUIRegistry` with zero
/// `import FaberPluginUICraft` and zero hardcoded secondary-tool switches.
struct FaberMainWindowView: View {
    @Bindable var shellState: FaberWorkspaceNavigationState
    let workbenchHost: any FaberWorkbenchHostUI
    var registry: FaberPluginUIRegistry = .shared
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    var userCustomizedWindowFrame: Binding<Bool> = .constant(false)
    var fixtureMode: Bool = false

    private var activeSecondaryPlugin: (any FaberPluginUI)? {
        shellState.activeSecondaryPlugin(in: registry)
    }

    private var hostActions: FaberPluginHostActions {
        let host = workbenchHost
        let state = shellState
        return FaberPluginHostActions(
            projectDisplayName: { host.projectDisplayName },
            projectURL: { host.projectURL },
            primaryBundleIdentifier: { host.primaryBundleIdentifier },
            canReplaceReview: { host.canReplaceReview },
            openProjectImporter: { host.requestOpenProjectImporter() },
            activateHostLens: { lensID in
                state.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                state.selectLens(lensID)
                host.selectLensID(lensID)
            },
            switchToWorkbenchMode: {
                state.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
            },
            activeLensID: { state.activeLensID },
            activeWorkspaceID: { state.activeWorkspaceID }
        )
    }

    /// Registry-driven `Tools` menu entries (used by both the toolbar `Menu` and headless tests).
    func secondaryToolMenuItems() -> [FaberSecondaryToolMenuItem] {
        shellState.secondaryToolMenuItems(in: registry)
    }

    /// Resolves the active sidebar column for headless verification and `FaberSplitWorkspaceShell`.
    func resolvedSidebar(activeSecondaryPlugin: (any FaberPluginUI)?) -> AnyView {
        if let activeSecondaryPlugin {
            return activeSecondaryPlugin.makeSidebarView()
        }
        return workbenchHost.makeWorkspaceSidebarView(workspaceID: shellState.activeWorkspaceID)
    }

    /// Resolves the active center stage column for headless verification and `FaberSplitWorkspaceShell`.
    func resolvedStage(activeSecondaryPlugin: (any FaberPluginUI)?) -> AnyView {
        if let activeSecondaryPlugin {
            if activeSecondaryPlugin.showsStageHeaderBar {
                return AnyView(
                    VStack(spacing: 0) {
                        activeSecondaryPlugin.makeStageHeaderBar(host: hostActions)
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor))
                            .frame(height: WorkbenchMetrics.hairlineWidth)
                        activeSecondaryPlugin.makeStageView()
                    }
                )
            }
            return activeSecondaryPlugin.makeStageView()
        }
        return workbenchHost.makeWorkspaceStageView(
            workspaceID: shellState.activeWorkspaceID,
            onSwitchProject: { url in
                workbenchHost.applyProjectSwitch(
                    url: url,
                    workspace: nil,
                    lens: nil,
                    requestSeq: nil,
                    fromExternal: false
                )
            }
        )
    }

    /// Resolves the active inspector column for headless verification and `FaberSplitWorkspaceShell`.
    func resolvedInspector(activeSecondaryPlugin: (any FaberPluginUI)?) -> AnyView {
        if let activeSecondaryPlugin {
            return activeSecondaryPlugin.makeInspectorView()
        }
        return workbenchHost.makeWorkspaceInspectorView(workspaceID: shellState.activeWorkspaceID)
    }

    /// Resolves the trailing toolbar item; returns `nil` when no contextual action applies
    /// or while a secondary tool plugin is mounted so unrelated controls never leak across lenses.
    func resolvedTrailingToolbar(activeSecondaryPlugin: (any FaberPluginUI)?) -> AnyView? {
        if activeSecondaryPlugin != nil {
            return nil
        }
        return workbenchHost.makeWorkspaceTrailingToolbarItems(
            workspaceID: shellState.activeWorkspaceID,
            isInspectorPresented: $isInspectorPresented
        )
    }

    /// Single tuple factory consumed by `FaberMainWindowView.body` to build all 3 split columns
    /// and optional contextual trailing toolbar item from the active registry plugin.
    func makeShellColumns() -> (
        sidebar: AnyView,
        stage: AnyView,
        inspector: AnyView,
        trailingToolbar: AnyView?
    ) {
        let secondary = activeSecondaryPlugin
        return (
            sidebar: resolvedSidebar(activeSecondaryPlugin: secondary),
            stage: resolvedStage(activeSecondaryPlugin: secondary),
            inspector: resolvedInspector(activeSecondaryPlugin: secondary),
            trailingToolbar: resolvedTrailingToolbar(activeSecondaryPlugin: secondary)
        )
    }

    private func lensDescriptor(id: String) -> FaberWorkbenchLensDescriptor? {
        workbenchHost.availableLensDescriptors.first { $0.id == id }
    }

    @ToolbarContentBuilder
    private func lensToolbarItem(id: String, lens: FaberWorkbenchLensDescriptor) -> some CustomizableToolbarContent {
        ToolbarItem(id: id, placement: .principal) {
            Toggle(isOn: Binding(
                get: {
                    shellState.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID
                        && shellState.activeLensID == lens.id
                },
                set: { isSelected in
                    if isSelected {
                        shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                        shellState.selectLens(lens.id)
                        workbenchHost.selectLensID(lens.id)
                    }
                }
            )) {
                Label(lens.displayName, systemImage: lens.symbolName)
            }
            .help(lens.tooltip)
            .accessibilityLabel(lens.displayName)
        }
    }

    @ViewBuilder
    private func sidebarColumn(secondary: (any FaberPluginUI)?) -> some View {
        if let secondary {
            secondary.makeSidebarView()
                .id("sidebar-\(secondary.plugin.id)")
        } else {
            workbenchHost.makeWorkspaceSidebarView(workspaceID: shellState.activeWorkspaceID)
                .id("sidebar-host-\(shellState.activeWorkspaceID)")
        }
    }

    @ViewBuilder
    private func stageColumn(secondary: (any FaberPluginUI)?) -> some View {
        if let secondary {
            if secondary.showsStageHeaderBar {
                VStack(spacing: 0) {
                    secondary.makeStageHeaderBar(host: hostActions)
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(height: WorkbenchMetrics.hairlineWidth)
                    secondary.makeStageView()
                }
                .id("stage-\(secondary.plugin.id)")
            } else {
                secondary.makeStageView()
                    .id("stage-\(secondary.plugin.id)")
            }
        } else {
            workbenchHost.makeWorkspaceStageView(
                workspaceID: shellState.activeWorkspaceID,
                onSwitchProject: { url in
                    workbenchHost.applyProjectSwitch(
                        url: url,
                        workspace: nil,
                        lens: nil,
                        requestSeq: nil,
                        fromExternal: false
                    )
                }
            )
            .id("stage-host-\(shellState.activeWorkspaceID)")
        }
    }

    @ViewBuilder
    private func inspectorColumn(secondary: (any FaberPluginUI)?) -> some View {
        if let secondary {
            secondary.makeInspectorView()
                .id("inspector-\(secondary.plugin.id)")
        } else {
            workbenchHost.makeWorkspaceInspectorView(workspaceID: shellState.activeWorkspaceID)
                .id("inspector-host-\(shellState.activeWorkspaceID)")
        }
    }

    var body: some View {
        let secondary = activeSecondaryPlugin
        let menuItems = secondaryToolMenuItems()
        let activeToolLabel = shellState.activeToolsMenuLabel(in: registry)

        let baseShell = FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented,
            userCustomizedWindowFrame: userCustomizedWindowFrame,
            sidebarMinWidth: WorkbenchMetrics.sidebarMinWidth,
            sidebarIdealWidth: WorkbenchMetrics.sidebarWidth,
            sidebarMaxWidth: WorkbenchMetrics.sidebarMaxWidth,
            inspectorMinWidth: WorkbenchMetrics.inspectorMinWidth,
            inspectorIdealWidth: WorkbenchMetrics.inspectorWidth,
            inspectorMaxWidth: WorkbenchMetrics.inspectorMaxWidth
        ) {
            sidebarColumn(secondary: secondary)
        } detail: {
            stageColumn(secondary: secondary)
        } inspector: {
            inspectorColumn(secondary: secondary)
        }
        .accessibilityIdentifier("faber.workspace.root")
        .toolbar(id: "faber.main.toolbar") {
            ToolbarItem(id: "faber.tools", placement: .navigation) {
                Menu {
                    ForEach(menuItems) { item in
                        Button {
                            shellState.selectWorkspace(FaberWorkspaceNavigationState.workbenchWorkspaceID)
                            shellState.selectLens(item.lensID)
                        } label: {
                            Label(
                                item.isActive ? "\(item.displayName) (Active)" : item.displayName,
                                systemImage: item.symbolName
                            )
                        }
                    }
                    Divider()
                    Button {
                        shellState.selectWorkspace(FaberWorkspaceNavigationState.designAtlasWorkspaceID)
                    } label: {
                        Label(
                            shellState.activeWorkspaceID == FaberWorkspaceNavigationState.designAtlasWorkspaceID
                                ? "Design Atlas (Active)"
                                : "Design Atlas",
                            systemImage: "book.closed"
                        )
                    }
                } label: {
                    Label(activeToolLabel.title, systemImage: activeToolLabel.symbol)
                }
                .help("Switch secondary tool or workspace")
                .accessibilityLabel("Workspaces & Tools: \(activeToolLabel.title)")
                .accessibilityIdentifier("faber.toolbar.tools-menu")
            }

            if FaberRuntimeProfile.current.isDev {
                ToolbarItem(id: "faber.dev-badge", placement: .navigation) {
                    Text("DEV")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                        .padding(.horizontal, WorkbenchMetrics.spaceSMTight)
                        .padding(.vertical, WorkbenchMetrics.spaceXXS)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(nsColor: .systemOrange).opacity(WorkbenchMetrics.devBadgeFillOpacity))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(
                                    Color(nsColor: .systemOrange).opacity(WorkbenchMetrics.devBadgeStrokeOpacity),
                                    lineWidth: WorkbenchMetrics.devBadgeStrokeWidth
                                )
                        )
                        .help("Faber Dev (isolated profile: ~/.faber-dev)")
                        .accessibilityLabel("Faber Dev Profile")
                        .accessibilityIdentifier("faber.toolbar.dev-badge")
                }
                .sharedBackgroundVisibility(.hidden)
                .customizationBehavior(.disabled)
            }

            if let focusLens = lensDescriptor(id: "focus") {
                lensToolbarItem(id: "faber.lens.focus", lens: focusLens)
            }

            if let compareLens = lensDescriptor(id: "compare") {
                lensToolbarItem(id: "faber.lens.compare", lens: compareLens)
            }

            if let reviewLens = lensDescriptor(id: "review") {
                lensToolbarItem(id: "faber.lens.review", lens: reviewLens)
            }

            if secondary == nil,
               let trailingToolbar = workbenchHost.makeWorkspaceTrailingToolbarItems(
                   workspaceID: shellState.activeWorkspaceID,
                   isInspectorPresented: $isInspectorPresented
               ) {
                ToolbarItem(id: "faber.workspace-notes", placement: .primaryAction) {
                    trailingToolbar
                }
            }

            ToolbarItem(id: "faber.health", placement: .primaryAction) {
                workbenchHost.makeHealthToolbarButton()
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItem(id: "faber.inspector", placement: .primaryAction) {
                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help("Toggle Inspector (⌥⌘I)")
                .accessibilityLabel(isInspectorPresented ? "Hide Inspector" : "Show Inspector")
                .accessibilityIdentifier("faber.toolbar.inspector-toggle")
            }
        }
        .onAppear {
            guard !fixtureMode else { return }
            for plugin in registry.allPlugins() {
                (plugin as? any LiveWatchPlugin)?.startLiveWatch()
            }
        }
        .onDisappear {
            for plugin in registry.allPlugins() {
                (plugin as? any LiveWatchPlugin)?.stopLiveWatch()
            }
        }
        .onKeyPress { press in
            guard shellState.activeWorkspaceID == FaberWorkspaceNavigationState.workbenchWorkspaceID,
                  secondary == nil,
                  !workbenchHost.isFocusedPNGActive else { return .ignored }
            return workbenchHost.handleStageKeyPress(press)
        }

        let withWorkbenchChrome = workbenchHost.attachWorkbenchChrome(
            to: AnyView(baseShell),
            activeWorkspaceID: shellState.workspaceBinding,
            activeLensID: shellState.lensBinding,
            fixtureMode: fixtureMode
        )

        registry.allPlugins()
            .compactMap { $0 as? any DialogAttachingPlugin }
            .reduce(withWorkbenchChrome) { view, plugin in
                plugin.attachDialogs(to: view, fixtureMode: fixtureMode)
            }
    }
}
