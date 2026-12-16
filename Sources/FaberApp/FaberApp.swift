import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26+ Faber Studio dashboard.
/// Permanent full-height 3-column workspace with native macOS 26+ unified toolbar traffic lights.
/// Supports compile-time `#if FABER_APP_STORE` split (sandboxed Icon Studio only vs unsandboxed 4-mode Faber Studio).
@main
struct FaberApp: App {
    @State private var viewModel = StudioViewModel()
    #if !FABER_APP_STORE
    @State private var workbenchViewModel = WorkbenchViewModel()
    @State private var liveWallViewModel = LiveWallViewModel()
    #endif
    @AppStorage("faber.ui.leftSidebarVisible") private var leftSidebarVisible: Bool = true
    @AppStorage("faber.ui.inspectorPresented") private var isInspectorPresented: Bool = true

    var body: some Scene {
        WindowGroup(WorkbenchMode.applicationDisplayTitle) {
            #if FABER_APP_STORE
            StudioWorkspaceView(
                viewModel: viewModel,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented
            )
            .frame(
                minWidth: StudioMetrics.windowMinWidth,
                minHeight: StudioMetrics.windowMinHeight
            )
            #else
            FaberStudioRootView(
                studioViewModel: viewModel,
                workbenchViewModel: workbenchViewModel,
                liveWallViewModel: liveWallViewModel,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented
            )
            .frame(
                minWidth: StudioMetrics.windowMinWidth,
                minHeight: StudioMetrics.windowMinHeight
            )
            #endif
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(
            width: StudioMetrics.windowDefaultWidth,
            height: StudioMetrics.windowDefaultHeight
        )
        .commands {
            SidebarCommands()

            CommandGroup(after: .newItem) {
                Button("Import Foreground…") {
                    viewModel.isImportingForeground = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Sample Background Texture…") {
                    viewModel.isSamplingBackground = true
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Divider()

                Button("Export All Platforms…") {
                    viewModel.isShowingExportSheet = true
                }
                .keyboardShortcut("e", modifiers: .command)
            }

            CommandGroup(after: .toolbar) {
                Toggle("Show Inspector", isOn: $isInspectorPresented)
                    .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                #if !FABER_APP_STORE
                ForEach(WorkbenchMode.allCases) { mode in
                    Button(mode.displayName) {
                        workbenchViewModel.selectMode(mode)
                    }
                    .keyboardShortcut(mode.shortcutKey, modifiers: [.command, .option])
                }

                Divider()
                #endif

                ForEach(ContextMode.allCases) { mode in
                    Button(mode.displayName) {
                        viewModel.contextMode = mode
                    }
                    .keyboardShortcut(mode.shortcutDigit, modifiers: .command)
                }

                Divider()

                Toggle("Show Apple Keyline Grid", isOn: $viewModel.showKeylineGrid)
                    .keyboardShortcut("g", modifiers: .command)
            }
        }
    }
}

/// Shared pure-SwiftUI 3-column workspace shell using native `NavigationSplitView` + `.inspector(isPresented:)`.
struct FaberSplitWorkspaceShell<Sidebar: View, Detail: View, Inspector: View>: View {
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    var sidebarMinWidth: CGFloat = StudioMetrics.sidebarMinWidth
    var sidebarIdealWidth: CGFloat = StudioMetrics.sidebarWidth
    var sidebarMaxWidth: CGFloat = StudioMetrics.sidebarMaxWidth
    var inspectorMinWidth: CGFloat = StudioMetrics.inspectorMinWidth
    var inspectorIdealWidth: CGFloat = StudioMetrics.inspectorWidth
    var inspectorMaxWidth: CGFloat = StudioMetrics.inspectorMaxWidth
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let inspector: () -> Inspector

    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { leftSidebarVisible ? .all : .detailOnly },
            set: { newValue in
                leftSidebarVisible = (newValue != .detailOnly)
            }
        )
    }

    var body: some View {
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
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Toggle Inspector", systemImage: "sidebar.right")
                }
                .help("Toggle Inspector (⌥⌘I)")
            }
        }
    }
}

#if !FABER_APP_STORE
/// Unsandboxed Developer / Homebrew 5-mode Faber Studio root shell.
/// Preserves native SwiftUI 3-column NavigationSplitView + Inspector across Icon Studio, Token Smith, Shell Smith, Audit Matrix, and Live Wall.
struct FaberStudioRootView: View {
    @Bindable var studioViewModel: StudioViewModel
    @Bindable var workbenchViewModel: WorkbenchViewModel
    @Bindable var liveWallViewModel: LiveWallViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool

    var body: some View {
        FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented,
            sidebarIdealWidth: currentSidebarIdealWidth,
            inspectorIdealWidth: currentInspectorIdealWidth
        ) {
            currentSidebar
        } detail: {
            currentDetail
        } inspector: {
            currentInspector
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker(
                    "Workspace Mode",
                    selection: Binding(
                        get: { workbenchViewModel.activeMode },
                        set: { workbenchViewModel.selectMode($0) }
                    )
                ) {
                    ForEach(WorkbenchMode.availableModes) { mode in
                        Image(systemName: mode.symbolName)
                            .accessibilityLabel(mode.displayName)
                            .help("\(mode.displayName) (⌥⌘\(String(mode.shortcutKey.character)))")
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.regular)
            }
        }
        .modifier(StudioDialogsModifier(viewModel: studioViewModel))
        .modifier(LiveWallSceneModifier(viewModel: liveWallViewModel, isActive: workbenchViewModel.activeMode == .liveWall))
    }

    private var currentSidebarIdealWidth: CGFloat {
        switch workbenchViewModel.activeMode {
        case .iconStudio: StudioMetrics.sidebarWidth
        case .tokenSmith, .shellSmith, .auditMatrix: WorkbenchMetrics.sidebarWidth
        case .liveWall: LiveWallMetrics.sidebarWidth
        }
    }

    private var currentInspectorIdealWidth: CGFloat {
        switch workbenchViewModel.activeMode {
        case .iconStudio: StudioMetrics.inspectorWidth
        case .tokenSmith, .shellSmith, .auditMatrix: WorkbenchMetrics.inspectorWidth
        case .liveWall: LiveWallMetrics.inspectorWidth
        }
    }

    @ViewBuilder
    private var currentSidebar: some View {
        switch workbenchViewModel.activeMode {
        case .iconStudio:
            SidebarView(viewModel: studioViewModel)
        case .tokenSmith:
            TokenSmithSidebarView(workbench: workbenchViewModel)
        case .shellSmith:
            ShellSmithSidebarView(workbench: workbenchViewModel)
        case .auditMatrix:
            AuditMatrixSidebarView(workbench: workbenchViewModel)
        case .liveWall:
            LiveWallSidebarView(viewModel: liveWallViewModel)
        }
    }

    @ViewBuilder
    private var currentDetail: some View {
        switch workbenchViewModel.activeMode {
        case .iconStudio:
            CenterStageView(viewModel: studioViewModel)
        case .tokenSmith:
            TokenSmithStageView(workbench: workbenchViewModel)
        case .shellSmith:
            ShellSmithStageView(workbench: workbenchViewModel)
        case .auditMatrix:
            AuditMatrixStageView(workbench: workbenchViewModel)
        case .liveWall:
            LiveWallStageView(viewModel: liveWallViewModel)
        }
    }

    @ViewBuilder
    private var currentInspector: some View {
        switch workbenchViewModel.activeMode {
        case .iconStudio:
            InspectorView(viewModel: studioViewModel)
        case .tokenSmith:
            TokenSmithInspectorView(workbench: workbenchViewModel)
        case .shellSmith:
            ShellSmithInspectorView(workbench: workbenchViewModel)
        case .auditMatrix:
            AuditMatrixInspectorView(workbench: workbenchViewModel)
        case .liveWall:
            LiveWallInspectorView(viewModel: liveWallViewModel)
        }
    }
}

private struct LiveWallSceneModifier: ViewModifier {
    @Bindable var viewModel: LiveWallViewModel
    let isActive: Bool

    private var launchPreferredColorScheme: ColorScheme? {
        guard isActive else { return nil }
        switch ProcessInfo.processInfo.environment["FABER_LAUNCH_APPEARANCE"]?.lowercased() {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
    }

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(launchPreferredColorScheme)
            .fileImporter(
                isPresented: $viewModel.isShowingRepoImporter,
                allowedContentTypes: [.folder, .json],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        let granted = url.startAccessingSecurityScopedResource()
                        defer {
                            if granted { url.stopAccessingSecurityScopedResource() }
                        }
                        viewModel.loadRepository(at: url)
                    }
                case .failure(let error):
                    viewModel.recordRepositoryImportError(error.localizedDescription)
                }
            }
            .task(id: isActive) {
                guard isActive else { return }
                if viewModel.statusReport == nil {
                    await viewModel.refreshStatus()
                }
                await viewModel.runLiveSyncLoop()
            }
    }
}
#endif

/// Native macOS 3-column Studio dashboard: Left Sidebar + Center Stage + Right Inspector.
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool

    var body: some View {
        FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented
        ) {
            SidebarView(viewModel: viewModel)
        } detail: {
            CenterStageView(viewModel: viewModel)
        } inspector: {
            InspectorView(viewModel: viewModel)
        }
        #if FABER_APP_STORE
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Platform Context", selection: $viewModel.contextMode) {
                    ForEach(ContextMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.regular)
            }
        }
        #endif
        .modifier(StudioDialogsModifier(viewModel: viewModel))
    }
}

private struct StudioDialogsModifier: ViewModifier {
    @Bindable var viewModel: StudioViewModel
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
                ExportSheetView(viewModel: viewModel)
            }
    }
}
