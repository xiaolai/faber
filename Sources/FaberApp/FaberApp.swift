import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26+ Faber application shell.
/// Under `-DFABER_APP_STORE`: compiles strictly Icon Studio (`"Faber - an icon smith"`) with zero daemon/runtime coupling.
/// Direct build: opens Faber Operate Workbench (`Window("Faber")`, `⌘0`), Icon Studio (`⇧⌘I`), and HIG Pattern Atlas (`⇧⌘H`).
@main
struct FaberApp: App {
    @State private var viewModel = StudioViewModel()
    #if !FABER_APP_STORE
    @State private var workbenchViewModel = WorkbenchViewModel()
    #endif
    @AppStorage("faber.ui.leftSidebarVisible") private var leftSidebarVisible: Bool = true
    @AppStorage("faber.ui.inspectorPresented") private var isInspectorPresented: Bool = true
    #if !FABER_APP_STORE
    @Environment(\.openWindow) private var openWindow
    #endif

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
                Toggle("Show Inspector", isOn: $isInspectorPresented)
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
            FaberWorkbenchView(
                viewModel: workbenchViewModel,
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
                    workbenchViewModel.isShowingProjectImporter = true
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button("Import Foreground…") {
                    viewModel.isImportingForeground = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Sample Background Texture…") {
                    viewModel.isSamplingBackground = true
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("Export All Platforms…") {
                    viewModel.isShowingExportSheet = true
                }
                .keyboardShortcut("e", modifiers: .command)
            }

            CommandGroup(after: .toolbar) {
                Toggle("Show Inspector", isOn: $isInspectorPresented)
                    .keyboardShortcut("i", modifiers: [.command, .option])

                Divider()

                ForEach(WorkbenchLens.allCases) { lens in
                    Button(lens.displayName) {
                        workbenchViewModel.selectLens(lens)
                    }
                    .keyboardShortcut(lens.shortcutKey, modifiers: .command)
                }

                Divider()

                Button("Faber Workbench") {
                    openWindow(id: "workbench")
                }
                .keyboardShortcut("0", modifiers: .command)

                Button("Icon Studio") {
                    openWindow(id: "icon-studio")
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button {
                    openWindow(id: "hig-atlas")
                } label: {
                    if workbenchViewModel.higAtlasNeedsAttention {
                        Label("HIG Pattern Atlas", systemImage: "circle.fill")
                    } else {
                        Text("HIG Pattern Atlas")
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Divider()

                Toggle("Show Apple Keyline Grid", isOn: $viewModel.showKeylineGrid)
                    .keyboardShortcut("g", modifiers: .command)
            }
        }

        Window("Icon Studio", id: "icon-studio") {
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

        Window("HIG Pattern Atlas", id: "hig-atlas") {
            HIGAtlasWindowView(workbench: workbenchViewModel)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(
            width: WorkbenchMetrics.atlasDefaultWidth,
            height: WorkbenchMetrics.atlasDefaultHeight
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
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    GeometryReader { proxy in
                        inspector()
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    }
                }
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

/// Native macOS 3-column Studio dashboard: Left Sidebar + Center Stage + Right Inspector.
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    #if !FABER_APP_STORE
    @Environment(\.openWindow) private var openWindow
    #endif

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

            #if !FABER_APP_STORE
            ToolbarItemGroup(placement: .automatic) {
                Button {
                    openWindow(id: "workbench")
                } label: {
                    Label("Workbench", systemImage: "macwindow.on.rectangle")
                }
                .help("Return to Faber Workbench (⌘0)")

                Button {
                    openWindow(id: "hig-atlas")
                } label: {
                    Label("HIG Atlas", systemImage: "book.closed")
                }
                .help("Open HIG Pattern Atlas (⇧⌘H)")
            }
            #endif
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
