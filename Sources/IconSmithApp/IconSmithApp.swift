import IconSmithCore
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI macOS 26+ Icon Smith Studio dashboard.
/// Permanent 3-column layout with native macOS unified toolbar and zero sidebar/inspector toggles.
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
        .windowToolbarStyle(.unified)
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
                Button("Canvas") {
                    viewModel.contextMode = .canvas
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("macOS Dock") {
                    viewModel.contextMode = .macOSDock
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("iOS Home") {
                    viewModel.contextMode = .iOSHome
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Optical Sizes") {
                    viewModel.contextMode = .opticalSizes
                }
                .keyboardShortcut("4", modifiers: .command)

                Divider()

                Toggle("Show Apple Keyline Grid", isOn: $viewModel.showKeylineGrid)
                    .keyboardShortcut("g", modifiers: .command)
            }
        }
    }
}

/// Always-open 3-column Studio dashboard: Left Sidebar (`240pt`) + Center Stage + Right Inspector (`272pt`).
struct StudioWorkspaceView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(viewModel: viewModel)
                .frame(width: StudioMetrics.sidebarWidth)

            Divider()

            CenterStageView(viewModel: viewModel)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            InspectorView(viewModel: viewModel)
                .frame(width: StudioMetrics.inspectorWidth)
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Context Mode", selection: $viewModel.contextMode) {
                    ForEach(ContextMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: StudioMetrics.toolbarPickerWidth)
            }

            ToolbarItem(placement: .primaryAction) {
                if viewModel.contextMode == .canvas {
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
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.isShowingExportSheet = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export All Platforms (⌘E)")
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
