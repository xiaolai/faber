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

    var body: some Scene {
        WindowGroup(WorkbenchMode.applicationDisplayTitle) {
            #if FABER_APP_STORE
            StudioWorkspaceView(viewModel: viewModel)
                .frame(
                    minWidth: StudioMetrics.windowMinWidth,
                    minHeight: StudioMetrics.windowMinHeight
                )
            #else
            FaberStudioRootView(
                studioViewModel: viewModel,
                workbenchViewModel: workbenchViewModel,
                liveWallViewModel: liveWallViewModel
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

#if !FABER_APP_STORE
/// Unsandboxed Developer / Homebrew 4-mode Faber Studio root shell.
/// Preserves the permanent 3-column Liquid Glass layout across Icon Studio, Token Smith, Shell Smith, and Audit Matrix.
struct FaberStudioRootView: View {
    @Bindable var studioViewModel: StudioViewModel
    @Bindable var workbenchViewModel: WorkbenchViewModel
    @Bindable var liveWallViewModel: LiveWallViewModel

    var body: some View {
        Group {
            switch workbenchViewModel.activeMode {
            case .iconStudio:
                StudioWorkspaceView(viewModel: studioViewModel)
            case .tokenSmith:
                TokenSmithView(workbench: workbenchViewModel)
            case .shellSmith:
                ShellSmithView(workbench: workbenchViewModel)
            case .auditMatrix:
                AuditMatrixView(workbench: workbenchViewModel)
            case .liveWall:
                LiveWallView(viewModel: liveWallViewModel)
            }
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
    }
}
#endif

/// Permanent full-height all-white 3-column Studio dashboard: Left Sidebar + Center Stage + Right Inspector.
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(viewModel: viewModel)
                .frame(width: StudioMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)
                .clipped()

            columnSeparator

            CenterStageView(viewModel: viewModel)
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            columnSeparator

            InspectorView(viewModel: viewModel)
                .frame(width: StudioMetrics.inspectorWidth)
                .frame(maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .top) {
            topTranslucentChromeMask
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .scrollEdgeEffectStyle(.soft, for: .top)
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

    private var topTranslucentChromeMask: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(StudioMetrics.topChromeMaskOpacity)
            Rectangle()
                .fill(Color(nsColor: .textBackgroundColor).opacity(StudioMetrics.topChromeTintOpacity))
        }
        .frame(height: StudioMetrics.topChromeMaskHeight)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: StudioMetrics.topChromeMaskSolidStop),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea(.container, edges: .top)
        .allowsHitTesting(false)
    }

    private var columnSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(StudioMetrics.columnSeparatorOpacity))
            .frame(width: 1)
            .ignoresSafeArea(.container, edges: .top)
    }
}
