import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26+ Faber Studio dashboard.
/// Permanent full-height all-white 3-column workspace with native macOS 26+ unified toolbar traffic lights.
@main
struct FaberApp: App {
    @State private var viewModel = StudioViewModel()

    var body: some Scene {
        WindowGroup("Faber") {
            StudioWorkspaceView(viewModel: viewModel)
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

/// Permanent full-height all-white 3-column Studio dashboard: Left Sidebar + Center Stage + Right Inspector.
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(viewModel: viewModel)
                .frame(width: StudioMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)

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
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .scrollEdgeEffectStyle(.none, for: .top)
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
                    viewModel.sampleBackground(from: url)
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

    private var columnSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(StudioMetrics.columnSeparatorOpacity))
            .frame(width: 1)
            .ignoresSafeArea(.container, edges: .top)
    }
}
