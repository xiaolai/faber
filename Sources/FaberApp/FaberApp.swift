import AppKit
import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26+ Faber application shell.
/// Under `-DFABER_APP_STORE`: compiles strictly Icon Studio (`"Faber - an icon smith"`) with zero daemon/runtime coupling.
/// Direct build: single-window 3-column shell switching in-place between Workbench (`⌘0`), Icon Studio (`⇧⌘I`), and Design Atlas (`⇧⌘H`).
@main
struct FaberApp: App {
    @State private var viewModel = StudioViewModel()
    #if !FABER_APP_STORE
    @State private var workbenchViewModel = WorkbenchViewModel()
    @State private var atlasViewModel = HIGAtlasViewModel()
    @AppStorage("faber.ui.activeWorkspace") private var activeWorkspaceRaw: String = WorkbenchMode.workbench.rawValue
    #endif
    @AppStorage("faber.ui.leftSidebarVisible") private var leftSidebarVisible: Bool = true
    @AppStorage("faber.ui.inspectorPresented") private var isInspectorPresented: Bool = true

    #if !FABER_APP_STORE
    private var activeWorkspace: WorkbenchMode {
        WorkbenchMode(rawValue: activeWorkspaceRaw) ?? .workbench
    }

    private var activeWorkspaceBinding: Binding<WorkbenchMode> {
        Binding(
            get: { WorkbenchMode(rawValue: activeWorkspaceRaw) ?? .workbench },
            set: { activeWorkspaceRaw = $0.rawValue }
        )
    }
    #endif

    private var animatedInspectorBinding: Binding<Bool> {
        Binding(
            get: { isInspectorPresented },
            set: { newValue in
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduceMotion ? nil : .default) {
                    isInspectorPresented = newValue
                }
            }
        )
    }

    var body: some Scene {
        #if FABER_APP_STORE
        WindowGroup(WorkbenchMode.applicationDisplayTitle) {
            StudioWorkspaceView(
                viewModel: viewModel,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented
            )
            .frame(
                minWidth: StudioMetrics.windowMinWidth,
                minHeight: StudioMetrics.windowMinHeight
            )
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
                Toggle("Show Inspector", isOn: animatedInspectorBinding)
                    .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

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
        #else
        Window(WorkbenchMode.applicationDisplayTitle, id: "workbench") {
            FaberMainWindowView(
                activeWorkspace: activeWorkspaceBinding,
                workbenchViewModel: workbenchViewModel,
                studioViewModel: viewModel,
                atlasViewModel: atlasViewModel,
                leftSidebarVisible: $leftSidebarVisible,
                isInspectorPresented: $isInspectorPresented
            )
            .frame(
                minWidth: WorkbenchMetrics.windowMinWidth,
                minHeight: WorkbenchMetrics.windowMinHeight
            )
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(
            width: WorkbenchMetrics.windowDefaultWidth,
            height: WorkbenchMetrics.windowDefaultHeight
        )
        .commands {
            SidebarCommands()

            CommandGroup(after: .newItem) {
                Button("Open Project…") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                    workbenchViewModel.isShowingProjectImporter = true
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button("Import Foreground…") {
                    activeWorkspaceRaw = WorkbenchMode.iconStudio.rawValue
                    viewModel.isImportingForeground = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Sample Background Texture…") {
                    activeWorkspaceRaw = WorkbenchMode.iconStudio.rawValue
                    viewModel.isSamplingBackground = true
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("Export All Platforms…") {
                    activeWorkspaceRaw = WorkbenchMode.iconStudio.rawValue
                    viewModel.isShowingExportSheet = true
                }
                .keyboardShortcut("e", modifiers: .command)
            }

            CommandGroup(after: .toolbar) {
                Toggle("Show Inspector", isOn: animatedInspectorBinding)
                    .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                if activeWorkspace == .iconStudio {
                    ForEach(ContextMode.allCases) { mode in
                        Button(mode.displayName) {
                            viewModel.contextMode = mode
                        }
                        .keyboardShortcut(mode.shortcutDigit, modifiers: .command)
                    }
                } else {
                    ForEach(WorkbenchLens.allCases) { lens in
                        Button(lens.displayName) {
                            activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                            workbenchViewModel.selectLens(lens)
                        }
                        .keyboardShortcut(lens.shortcutKey, modifiers: .command)
                    }
                }

                Divider()

                Button("Workbench") {
                    activeWorkspaceRaw = WorkbenchMode.workbench.rawValue
                }
                .keyboardShortcut("0", modifiers: .command)

                Button("Icon Studio") {
                    activeWorkspaceRaw = WorkbenchMode.iconStudio.rawValue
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
        #endif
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(reduceMotion ? nil : .default) {
                        isInspectorPresented.toggle()
                    }
                } label: {
                    Label("Toggle Inspector", systemImage: "sidebar.right")
                }
                .help("Toggle Inspector (⌥⌘I)")
            }
        }
    }
}

#if !FABER_APP_STORE
/// Single-window 3-column shell hosting Workbench, Icon Studio, and Design Atlas inside ONE persistent `FaberSplitWorkspaceShell`.
struct FaberMainWindowView: View {
    @Binding var activeWorkspace: WorkbenchMode
    @Bindable var workbenchViewModel: WorkbenchViewModel
    @Bindable var studioViewModel: StudioViewModel
    @Bindable var atlasViewModel: HIGAtlasViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool

    @State private var selectedAtlasPlatformFilter: String?
    @State private var pendingEraAdoption: FaberEraTargetEditor.Adoption?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        FaberSplitWorkspaceShell(
            leftSidebarVisible: $leftSidebarVisible,
            isInspectorPresented: $isInspectorPresented,
            sidebarMinWidth: WorkbenchMetrics.sidebarMinWidth,
            sidebarIdealWidth: WorkbenchMetrics.sidebarWidth,
            sidebarMaxWidth: WorkbenchMetrics.sidebarMaxWidth,
            inspectorMinWidth: WorkbenchMetrics.inspectorMinWidth,
            inspectorIdealWidth: WorkbenchMetrics.inspectorWidth,
            inspectorMaxWidth: WorkbenchMetrics.inspectorMaxWidth
        ) {
            switch activeWorkspace {
            case .workbench:
                FaberWorkbenchSidebarView(viewModel: workbenchViewModel)
            case .iconStudio:
                SidebarView(viewModel: studioViewModel)
            case .designAtlas:
                DesignAtlasSidebarView(viewModel: atlasViewModel)
            }
        } detail: {
            switch activeWorkspace {
            case .workbench:
                FaberWorkbenchStageView(viewModel: workbenchViewModel)
            case .iconStudio:
                CenterStageView(viewModel: studioViewModel)
            case .designAtlas:
                DesignAtlasDetailView(
                    viewModel: atlasViewModel,
                    selectedPlatformFilter: $selectedAtlasPlatformFilter
                )
            }
        } inspector: {
            switch activeWorkspace {
            case .workbench:
                HIGInspectorCard(viewModel: workbenchViewModel)
            case .iconStudio:
                InspectorView(viewModel: studioViewModel)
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
                Picker("Workspace", selection: $activeWorkspace) {
                    ForEach(WorkbenchMode.availableModes) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.regular)
            }

            if activeWorkspace == .designAtlas {
                ToolbarItem(placement: .principal) {
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityHidden(true)
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) {
                    switch activeWorkspace {
                    case .workbench:
                        Picker("Stage Lens", selection: Binding(
                            get: { workbenchViewModel.activeLens },
                            set: { workbenchViewModel.selectLens($0) }
                        )) {
                            ForEach(WorkbenchLens.allCases) { lens in
                                Label(lens.displayName, systemImage: lens.symbolName)
                                    .accessibilityLabel(lens.displayName)
                                    .tag(lens)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.regular)
                    case .iconStudio:
                        Picker("Platform Context", selection: $studioViewModel.contextMode) {
                            ForEach(ContextMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.regular)
                    case .designAtlas:
                        EmptyView()
                    }
                }
            }

            ToolbarItemGroup(placement: .automatic) {
                switch activeWorkspace {
                case .workbench:
                    Picker("Scale Mode", selection: $workbenchViewModel.scaleMode) {
                        ForEach(StageScaleMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                case .iconStudio:
                    EmptyView()
                case .designAtlas:
                    Button {
                        withAnimation(reduceMotion ? nil : .default) {
                            isInspectorPresented.toggle()
                        }
                    } label: {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            Image(systemName: "clock")
                            Text("Era & Runtime")
                            if atlasViewModel.atlasNeedsAttention {
                                Circle()
                                    .fill(Color.accentColor)
                                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                            }
                        }
                    }
                    .help("Toggle Era & Runtime Inspector")
                    .accessibilityLabel(atlasViewModel.atlasNeedsAttention ? "Era & Runtime, needs attention" : "Era & Runtime")
                }
            }
        }
        .fileImporter(
            isPresented: $workbenchViewModel.isShowingProjectImporter,
            allowedContentTypes: [.folder, .yaml, .json],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }
                workbenchViewModel.loadProject(at: url)
                reloadAtlasDigest()
            }
        }
        .modifier(StudioDialogsModifier(viewModel: studioViewModel))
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
            guard activeWorkspace == .workbench else { return .ignored }
            return FaberWorkbenchStageView.handleStageKeyPress(press, viewModel: workbenchViewModel)
        }
    }

    private func reloadAtlasDigest() {
        atlasViewModel.reloadDigest(projectYAML: workbenchViewModel.projectYAMLForAtlas)
        workbenchViewModel.higAtlasNeedsAttention = atlasViewModel.atlasNeedsAttention
    }
}
#endif

/// Native macOS 3-column Studio dashboard: Left Sidebar + Center Stage + Right Inspector (Mac App Store scene).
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
