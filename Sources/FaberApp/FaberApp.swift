import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26+ Faber Studio dashboard.
/// Native NavigationSplitView + Inspector workspace with zero hand-rolled AppKit window chrome.
@main
struct FaberApp: App {
    @State private var viewModel = StudioViewModel()
    @State private var isInspectorPresented = true

    var body: some Scene {
        WindowGroup("Faber") {
            StudioWorkspaceView(
                viewModel: viewModel,
                isInspectorPresented: $isInspectorPresented
            )
            .frame(
                minWidth: StudioMetrics.windowMinWidth,
                minHeight: StudioMetrics.windowMinHeight
            )
        }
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

                Toggle("Show Inspector", isOn: $isInspectorPresented)
                    .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
    }
}

/// Native 3-column Studio dashboard: NavigationSplitView (Sidebar + Center Stage) + native Inspector.
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel
    @Binding var isInspectorPresented: Bool
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(viewModel: viewModel)
                .navigationSplitViewColumnWidth(
                    min: StudioMetrics.sidebarMinWidth,
                    ideal: StudioMetrics.sidebarWidth,
                    max: StudioMetrics.sidebarMaxWidth
                )
        } detail: {
            CenterStageView(viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .inspector(isPresented: $isInspectorPresented) {
            InspectorView(viewModel: viewModel)
                .inspectorColumnWidth(
                    min: StudioMetrics.inspectorMinWidth,
                    ideal: StudioMetrics.inspectorWidth,
                    max: StudioMetrics.inspectorMaxWidth
                )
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
}
