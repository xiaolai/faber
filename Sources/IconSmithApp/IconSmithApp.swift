import IconSmithCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26/27 Icon Smith Studio (`Decision #210`).
/// Zero hand-written AppKit window chrome; native `NavigationSplitView`, `.inspector`, `.toolbar`, and `.sheet`.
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
                Toggle("Show Apple Keyline Grid", isOn: $viewModel.showKeylineGrid)
                    .keyboardShortcut("g", modifiers: .command)
            }
        }
    }
}

/// 3-column Studio shell: Sidebar (Presets & Layers) + Center Stage (Context Wall) + Trailing Inspector.
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        NavigationSplitView {
            SidebarView(viewModel: viewModel)
        } detail: {
            CenterStageView(viewModel: viewModel)
        }
        .inspector(isPresented: $viewModel.isInspectorPresented) {
            InspectorView(viewModel: viewModel)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.isImportingForeground = true
                } label: {
                    Label("Import Foreground", systemImage: "plus.square.on.square")
                }
                .help("Import Foreground Artwork (⌘I)")
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.showKeylineGrid.toggle()
                } label: {
                    Label(
                        "Keyline Grid",
                        systemImage: viewModel.showKeylineGrid ? "grid.circle.fill" : "grid.circle"
                    )
                }
                .help("Toggle Apple Keyline / Safe-Zone Grid (⌘G)")
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.isShowingExportSheet = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export All Platforms (⌘E)")
            }

            ToolbarItem(placement: .automatic) {
                Button {
                    viewModel.isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Toggle Inspector")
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
        .sheet(isPresented: $viewModel.isShowingExportSheet) {
            ExportSheetView(viewModel: viewModel)
        }
    }
}
