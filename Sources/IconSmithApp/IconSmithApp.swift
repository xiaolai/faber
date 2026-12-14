import IconSmithCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26+ Icon Smith Studio dashboard.
/// Permanent full-height 3-column layout on a unified clean surface with zero horizontal lines.
@main
struct IconSmithApp: App {
    @State private var viewModel = StudioViewModel()

    var body: some Scene {
        WindowGroup("Icon Smith") {
            StudioWorkspaceView(viewModel: viewModel)
                .frame(
                    minWidth: StudioMetrics.windowMinWidth,
                    minHeight: StudioMetrics.windowMinHeight
                )
        }
        .windowStyle(.hiddenTitleBar)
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

/// Always-open full-height 3-column Studio dashboard: Left Sidebar (`240pt`) + Center Stage + Right Inspector (`272pt`).
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(viewModel: viewModel)
                .frame(width: StudioMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)

            columnSeparator

            CenterStageView(viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            columnSeparator

            InspectorView(viewModel: viewModel)
                .frame(width: StudioMetrics.inspectorWidth)
                .frame(maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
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
