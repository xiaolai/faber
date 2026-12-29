import FaberIconCore
import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Stable accessibility identifiers exposed by `ExportSheetView` for independent native scene
/// observation (`AXNormalizer.extractObservedRoute`, `extractObservedFixture`, and `SelectionSnapshot`).
enum ExportSheetAccessibilityID {
    static let sheet = "export.sheet"
    static let route = "faber.route"
    static let routeValue = "icon-studio.export-sheet"
    static let fixture = "faber.fixture"
    static let subtitle = "export.subtitle"
    static let toggleAll = "export.toggleAll"
    static let closeButton = "export.close"
    static let exportButton = "export.action"

    static func platformToggle(_ target: PlatformTarget) -> String {
        target.rawValue
    }
}

/// Native macOS `.sheet` for exporting universal all-platform icon packs to a chosen folder
/// and revealing the output directory in Finder.
struct ExportSheetView: View {
    @Bindable var viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var state: ExportSheetSelectionState

    init(viewModel: StudioViewModel, fixtureMode: Bool = false) {
        self.viewModel = viewModel
        let selection = fixtureMode ? FaberDesignFixtureLaunchConfig.current().selectedTargets : Set(PlatformTarget.allCases)
        _state = State(initialValue: ExportSheetSelectionState(selectedTargets: selection, fixtureMode: fixtureMode))
    }

    var isFixtureMode: Bool { state.fixtureMode }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: StudioMetrics.separatorHairlineHeight)

            Form {
                Section {
                    ForEach(PlatformTarget.allCases, id: \.self) { target in
                        Toggle(isOn: binding(for: target)) {
                            HStack(spacing: StudioMetrics.spaceMD) {
                                Image(systemName: target.systemImage)
                                    .frame(width: StudioMetrics.controlIconWidth)
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(target.displayName)
                                        .font(.callout.weight(.medium))
                                    Text(target.outputDescription)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier(ExportSheetAccessibilityID.platformToggle(target))
                    }
                } header: {
                    HStack {
                        Text("Platform Targets")
                        Spacer()
                        Button(state.toggleAllButtonTitle) {
                            state.toggleAll()
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier(ExportSheetAccessibilityID.toggleAll)
                    }
                }

                if let exportError = state.exportError {
                    Section("Error") {
                        Text(exportError)
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }

                if let exportResult = state.exportResult {
                    Section("Export Complete") {
                        VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                            Text("Exported \(exportResult.totalFiles) files across \(exportResult.exportedPlatforms.count) platforms.")
                                .font(.callout.weight(.medium))
                            Text(exportResult.outputDirectory.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)

                            if !exportResult.warnings.isEmpty {
                                ForEach(exportResult.warnings, id: \.self) { warning in
                                    Text(warning)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }

                            Button {
                                viewModel.revealInFinder(exportResult.outputDirectory)
                            } label: {
                                Label("Reveal in Finder", systemImage: "folder")
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: StudioMetrics.separatorHairlineHeight)
            footer
        }
        // Give the sheet a container of its own so its identifier cannot replace
        // the IDs on the title, subtitle, and actions in the macOS AX tree.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ExportSheetAccessibilityID.sheet)
        .overlay(alignment: .topLeading) {
            Text(ExportSheetAccessibilityID.routeValue)
                .font(.system(size: StudioMetrics.axRouteHiddenFontSize))
                .opacity(0.001)
                .allowsHitTesting(false)
                .accessibilityLabel(ExportSheetAccessibilityID.routeValue)
                .accessibilityValue(ExportSheetAccessibilityID.routeValue)
                .accessibilityIdentifier(ExportSheetAccessibilityID.route)
        }
        .frame(
            minWidth: StudioMetrics.exportSheetMinWidth,
            idealWidth: StudioMetrics.exportSheetIdealWidth,
            minHeight: StudioMetrics.exportSheetMinHeight,
            idealHeight: StudioMetrics.exportSheetIdealHeight
        )
        .fileImporter(
            isPresented: $state.isChoosingFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let folderURL = urls.first else { return }
                runExport(to: folderURL)
            case .failure(let error):
                state.exportError = error.localizedDescription
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                Text("Export All Platforms")
                    .font(.title3.weight(.semibold))
                Text(ExportSheetSelectionState.headerSubtitle(
                    projectName: viewModel.project.name,
                    appearance: viewModel.selectedAppearance
                ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(ExportSheetAccessibilityID.subtitle)
            }
            Spacer()
        }
        .padding(StudioMetrics.spaceLG)
    }

    private var footer: some View {
        HStack {
            Button("Close") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier(ExportSheetAccessibilityID.closeButton)

            Spacer()

            if viewModel.isExporting {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, StudioMetrics.spaceSM)
            }

            Button {
                _ = state.requestFolderPicker()
            } label: {
                Label("Choose Folder & Export…", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(state.isExportDisabled(isExporting: viewModel.isExporting))
            .accessibilityIdentifier(ExportSheetAccessibilityID.exportButton)
        }
        .padding(StudioMetrics.spaceLG)
    }

    private func binding(for target: PlatformTarget) -> Binding<Bool> {
        Binding(
            get: { state.selectedTargets.contains(target) },
            set: { included in
                state.setTarget(target, selected: included)
            }
        )
    }

    private func runExport(to directory: URL) {
        guard let targetsToExport = state.beginExportIfAuthorized() else { return }

        Task {
            do {
                let summary = try await viewModel.exportPlatforms(targetsToExport, to: directory, revealInFinder: true)
                state.exportResult = summary
            } catch {
                state.exportError = error.localizedDescription
            }
        }
    }
}
