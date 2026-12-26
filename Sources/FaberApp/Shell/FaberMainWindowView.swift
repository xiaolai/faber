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
    var toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconAndText)
    var userCustomizedWindowFrame: Binding<Bool> = .constant(false)
    var resetStageRequestCount: Int = 0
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
                        Divider()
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

    /// Resolves the trailing toolbar items; suppresses host-primary items (PNG/Browser notes)
    /// while a secondary tool plugin is mounted so unrelated controls never leak across lenses.
    func resolvedTrailingToolbar(activeSecondaryPlugin: (any FaberPluginUI)?) -> AnyView {
        if activeSecondaryPlugin != nil {
            return AnyView(EmptyView())
        }
        return workbenchHost.makeWorkspaceTrailingToolbarItems(
            workspaceID: shellState.activeWorkspaceID,
            isInspectorPresented: $isInspectorPresented,
            toolbarDisplayMode: toolbarDisplayMode
        )
    }

    /// Single tuple factory consumed by `FaberMainWindowView.body` to build all 3 split columns
    /// and trailing toolbar items from the active registry plugin.
    func makeShellColumns() -> (
        sidebar: AnyView,
        stage: AnyView,
        inspector: AnyView,
        trailingToolbar: AnyView
    ) {
        let secondary = activeSecondaryPlugin
        return (
            sidebar: resolvedSidebar(activeSecondaryPlugin: secondary),
            stage: resolvedStage(activeSecondaryPlugin: secondary),
            inspector: resolvedInspector(activeSecondaryPlugin: secondary),
            trailingToolbar: resolvedTrailingToolbar(activeSecondaryPlugin: secondary)
        )
    }

    var body: some View {
        let secondary = activeSecondaryPlugin
        let columns = makeShellColumns()
        let menuItems = secondaryToolMenuItems()
        let activeToolLabel = shellState.activeToolsMenuLabel(in: registry)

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
            columns.sidebar
        } detail: {
            columns.stage
        } inspector: {
            columns.inspector
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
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
                        .faberToolbarLabelStyle(toolbarDisplayMode.wrappedValue)
                }
                .help("Switch secondary tool or workspace")
                .accessibilityLabel("Workspaces & Tools: \(activeToolLabel.title)")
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
                ForEach(workbenchHost.availableLensDescriptors) { lens in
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
                            .faberToolbarLabelStyle(toolbarDisplayMode.wrappedValue)
                    }
                    .help(lens.tooltip)
                    .accessibilityLabel(lens.displayName)
                }
            }

            ToolbarItem(placement: .automatic) {
                workbenchHost.makeHealthToolbarButton()
            }

            ToolbarItemGroup(placement: .automatic) {
                columns.trailingToolbar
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
