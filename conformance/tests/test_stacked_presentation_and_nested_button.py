"""Regression tests for SWIFT-STACKED-PRESENTATION and SWIFT-NESTED-BUTTON (#3664)."""

from pathlib import Path

from conformance.analyzers.swift_ast import analyze_swift


def test_stacked_presentation_catches_prefix_studio_dialogs_modifier(tmp_path: Path) -> None:
    target = tmp_path / "IconStudioPluginUI.swift"
    bad_src = """
import SwiftUI

private struct StudioDialogsModifier: ViewModifier {
    @Bindable var viewModel: StudioViewModel
    var fixtureMode: Bool = false

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $viewModel.isImportingForeground,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                _ = result
            }
            .fileImporter(
                isPresented: $viewModel.isSamplingBackground,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                _ = result
            }
            .fileImporter(
                isPresented: $viewModel.isImportingTextureOverlay,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                _ = result
            }
            .fileImporter(
                isPresented: $viewModel.isImportingCustomTray,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                _ = result
            }
            .fileImporter(
                isPresented: $viewModel.isImportingComparisonIcons,
                allowedContentTypes: [.image],
                allowsMultipleSelection: true
            ) { result in
                _ = result
            }
            .sheet(isPresented: $viewModel.isShowingExportSheet) {
                ExportSheetView(viewModel: viewModel, fixtureMode: fixtureMode)
                    .frame(minWidth: 480, idealWidth: 520, minHeight: 360, idealHeight: 420)
            }
    }
}
"""
    hits = [f for f in analyze_swift(target, bad_src, platform="macos") if f.rule_id == "SWIFT-STACKED-PRESENTATION"]
    assert len(hits) == 1
    assert hits[0].severity == "error"
    assert ".fileImporter" in hits[0].message
    assert ".sheet" in hits[0].message
    assert "L17" in hits[0].message
    assert "L45" in hits[0].message


def test_stacked_presentation_catches_prefix_universal_review_detail_view(tmp_path: Path) -> None:
    target = tmp_path / "UniversalReviewDetailView.swift"
    bad_src = """
import SwiftUI

struct UniversalReviewView: View {
    @Bindable var model: UniversalReviewModel

    var body: some View {
        VStack(spacing: 0) {
            Text("Review")
        }
        .task {
            await model.refreshAll()
        }
        .fileImporter(
            isPresented: $model.isShowingImporter,
            allowedContentTypes: [.item, .folder],
            allowsMultipleSelection: false
        ) { result in
            _ = result
        }
        .sheet(isPresented: $model.showPatchSheet) {
            Text("Patch")
                .frame(minWidth: 520, idealWidth: 600, minHeight: 380, idealHeight: 440)
        }
        .sheet(isPresented: $model.showScarSheet) {
            Text("Scar")
                .frame(minWidth: 520, idealWidth: 600, minHeight: 380, idealHeight: 440)
        }
    }
}
"""
    hits = [f for f in analyze_swift(target, bad_src, platform="macos") if f.rule_id == "SWIFT-STACKED-PRESENTATION"]
    assert len(hits) == 1
    assert hits[0].severity == "error"
    assert ".fileImporter" in hits[0].message
    assert ".sheet" in hits[0].message


def test_stacked_presentation_catches_prefix_stage_studio_plugin_ui(tmp_path: Path) -> None:
    target = tmp_path / "StageStudioPluginUI.swift"
    bad_src = """
import SwiftUI

private struct StageStudioHeaderBar: View {
    @Bindable var viewModel: StageStudioViewModel
    @State private var isExportingSwiftFile = false

    var body: some View {
        HStack(spacing: 0) {
            Button("Open Mock JSON…") {
                viewModel.isShowingMockImporter = true
            }
            Button("Export SwiftUI…") {
                isExportingSwiftFile = true
            }
        }
        .padding(.horizontal)
        .fileImporter(
            isPresented: $viewModel.isShowingMockImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            _ = result
        }
        .fileExporter(
            isPresented: $isExportingSwiftFile,
            document: doc,
            contentType: .swiftSource,
            defaultFilename: "Stage.swift"
        ) { result in
            _ = result
        }
    }
}
"""
    hits = [f for f in analyze_swift(target, bad_src, platform="macos") if f.rule_id == "SWIFT-STACKED-PRESENTATION"]
    assert len(hits) == 1
    assert hits[0].severity == "error"
    assert ".fileImporter" in hits[0].message
    assert ".fileExporter" in hits[0].message


def test_stacked_presentation_catches_confirmation_dialog_with_sheet_and_message_closure(tmp_path: Path) -> None:
    target = tmp_path / "ConfirmSheet.swift"
    bad_src = """
import SwiftUI

struct ConfirmSheet: View {
    @State private var confirm = false
    @State private var showSheet = false

    var body: some View {
        Text("Host")
            .confirmationDialog("Use these rules?", isPresented: $confirm) {
                Button("OK") {}
            } message: {
                Text("Details")
            }
            .sheet(isPresented: $showSheet) {
                Text("Sheet")
                    .frame(minWidth: 400, minHeight: 300)
            }
    }
}
"""
    hits = [f for f in analyze_swift(target, bad_src, platform="ios") if f.rule_id == "SWIFT-STACKED-PRESENTATION"]
    assert len(hits) == 1
    assert ".confirmationDialog" in hits[0].message
    assert ".sheet" in hits[0].message


def test_stacked_presentation_allows_sibling_background_anchors_and_single_sheet_item(tmp_path: Path) -> None:
    target = tmp_path / "CleanAnchors.swift"
    good_src = """
import SwiftUI

struct CleanHost: View {
    @State private var showImporter = false
    @State private var showExporter = false
    @State private var activeSheet: ActiveSheet?
    @State private var confirm = false

    enum ActiveSheet: String, Identifiable {
        case patch, scar
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Main")
        }
        .background {
            ZStack {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .fileImporter(isPresented: $showImporter, allowedContentTypes: [.image]) { _ in }
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .fileExporter(
                        isPresented: $showExporter,
                        document: doc,
                        contentType: .plainText,
                        defaultFilename: "out.txt"
                    ) { _ in }
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .confirmationDialog("Confirm?", isPresented: $confirm) {
                        Button("OK") {}
                    } message: {
                        Text("Detail")
                    }
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .sheet(item: $activeSheet) { sheet in
                        Group {
                            switch sheet {
                            case .patch: Text("Patch")
                            case .scar: Text("Scar")
                            }
                        }
                        .frame(minWidth: 520, idealWidth: 600, minHeight: 380, idealHeight: 440)
                    }
            }
        }
    }
}
"""
    hits = [f for f in analyze_swift(target, good_src, platform="macos") if f.rule_id == "SWIFT-STACKED-PRESENTATION"]
    assert hits == []


def test_nested_button_catches_prefix_review_cell_card(tmp_path: Path) -> None:
    target = tmp_path / "ReviewStageView.swift"
    bad_src = """
import SwiftUI

struct ReviewStageView: View {
    func reviewCellCard(_ cell: ReviewScenarioCell) -> some View {
        Button {
            viewModel.previewReviewDiff(cell.id)
        } label: {
            VStack(alignment: .leading) {
                Text(cell.screenTitle)
                if !cardState.isFormallyPassed && cardState.hasReadableAfter {
                    HStack {
                        Spacer(minLength: 0)
                        Button(cardState.isIncomparable ? "Save as Baseline" : "Promote Candidate") {
                            _ = viewModel.saveReviewCellBaseline(cell.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
"""
    hits = [f for f in analyze_swift(target, bad_src, platform="macos") if f.rule_id == "SWIFT-NESTED-BUTTON"]
    assert len(hits) == 1
    assert hits[0].severity == "error"
    assert hits[0].line == 14


def test_nested_button_allows_sibling_footer_and_context_menu_actions(tmp_path: Path) -> None:
    target = tmp_path / "CleanCard.swift"
    good_src = """
import SwiftUI

struct ReviewStageView: View {
    func reviewCellCard(_ cell: ReviewScenarioCell) -> some View {
        VStack(alignment: .leading) {
            Button {
                viewModel.previewReviewDiff(cell.id)
            } label: {
                VStack(alignment: .leading) {
                    Text(cell.screenTitle)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !cardState.isFormallyPassed && cardState.hasReadableAfter {
                HStack {
                    Spacer(minLength: 0)
                    Button(cardState.isIncomparable ? "Save as Baseline" : "Promote Candidate") {
                        _ = viewModel.saveReviewCellBaseline(cell.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .contextMenu {
            Button("Open in Focus") {
                viewModel.openReviewCellInDiff(cell.id)
            }
        }
    }

    func contextMenuInsideLabel() -> some View {
        Button {
            open()
        } label: {
            Text("Item")
                .contextMenu {
                    Button("Copy") { copy() }
                }
        }
    }
}
"""
    hits = [f for f in analyze_swift(target, good_src, platform="macos") if f.rule_id == "SWIFT-NESTED-BUTTON"]
    assert hits == []
