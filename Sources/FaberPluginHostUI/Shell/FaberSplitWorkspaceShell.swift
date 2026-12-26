import SwiftUI

/// Shared pure declarative SwiftUI 3-column workspace shell (Decision #210):
/// Uses native macOS 26/27 `NavigationSplitView` (sidebar + detail) and `.inspector(isPresented:)`
/// (trailing inspector) with native Liquid Glass behavior — zero `NSWindow`, zero `CADisplayLink`,
/// and zero `NSViewRepresentable` window-frame loops.
public struct FaberSplitWorkspaceShell<Sidebar: View, Detail: View, Inspector: View>: View {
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

    public init(
        leftSidebarVisible: Binding<Bool>,
        isInspectorPresented: Binding<Bool>,
        toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconAndText),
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
    }

    public static func resolvedColumnVisibility(leftSidebarVisible: Bool) -> NavigationSplitViewVisibility {
        leftSidebarVisible ? .all : .detailOnly
    }

    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { Self.resolvedColumnVisibility(leftSidebarVisible: leftSidebarVisible) },
            set: { newValue in
                let shouldShow = (newValue != .detailOnly)
                if leftSidebarVisible != shouldShow {
                    leftSidebarVisible = shouldShow
                }
            }
        )
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            sidebar()
                .navigationSplitViewColumnWidth(
                    min: sidebarMinWidth,
                    ideal: sidebarIdealWidth,
                    max: sidebarMaxWidth
                )
        } detail: {
            detail()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .inspector(isPresented: $isInspectorPresented) {
            inspector()
                .inspectorColumnWidth(
                    min: inspectorMinWidth,
                    ideal: inspectorIdealWidth,
                    max: inspectorMaxWidth
                )
        }
        .environment(\.faberToolbarDisplayMode, toolbarDisplayMode)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                        .faberToolbarLabelStyle(toolbarDisplayMode)
                }
                .help("Toggle Inspector (⌥⌘I)")
                .accessibilityLabel(isInspectorPresented ? "Hide Inspector" : "Show Inspector")
            }
        }
    }
}
