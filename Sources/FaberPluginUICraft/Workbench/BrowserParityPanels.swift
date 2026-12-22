import FaberPluginHostUI
import FaberCore
import FaberProtocol
import SwiftUI

struct BrowserParitySidebar: View {
    let model: BrowserParityViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
                Text("Browser Comparison")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text((model.shownEvidence?.receipt.mode ?? model.mode) == .preview ? "Live Preview" : "Browser Verification")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(ParityBrowser.allCases, id: \.self) { browser in
                    browserRow(browser)
                }
                if let id = model.boardID {
                    Text(model.isArchived ? "Saved Board ID" : "Board ID").font(.caption.weight(.semibold))
                        .padding(.top, WorkbenchMetrics.spaceSM)
                    Text(id).font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(WorkbenchMetrics.spaceLG)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func browserRow(_ browser: ParityBrowser) -> some View {
        let evidence = model.shownEvidence
        let column = evidence?.receipt.columns.first(where: { $0.browser == browser })
        let isFocused = model.focusedBrowser == browser
        return Button {
            model.focus(browser)
        } label: {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Image(systemName: statusSymbol(column))
                    .foregroundStyle(column?.problem != nil ? Color.orange : Color.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    Text(browser.title(in: evidence?.receipt.mode ?? model.mode)).font(.callout)
                    if let problem = column?.problem {
                        Text(problem)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(WorkbenchMetrics.compactLineLimit)
                    } else if let version = column?.version {
                        Text(version)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(WorkbenchMetrics.spaceSM)
            .background(
                isFocused ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : .clear,
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }

    private func statusSymbol(_ column: ParityColumn?) -> String {
        if column?.problem != nil { return "exclamationmark.triangle" }
        return column?.digest != nil ? "checkmark.circle" : "circle.dotted"
    }
}

struct BrowserParityInspector: View {
    let model: BrowserParityViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceLG) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                    Text("Browser Notes").font(.headline).accessibilityAddTraits(.isHeader)
                    if let notes = model.evidence?.receipt.notes, !notes.isEmpty {
                        ForEach(notes.reversed(), id: \.id) { note in noteRow(note) }
                    } else {
                        Text("Pin a note on a browser capture to save it with the matching evidence.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if model.reviewedNoteID == nil, let findings = model.evidence?.receipt.findings, !findings.isEmpty {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                        Text("Findings").font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                            Label(finding, systemImage: "exclamationmark.magnifyingglass")
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .padding(WorkbenchMetrics.spaceLG)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func noteRow(_ note: ParityNote) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            Label(note.browser.title(in: note.mode), systemImage: "mappin.and.ellipse")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(note.note)
                .font(.callout)
                .textSelection(.enabled)
            if model.reviewedNoteID == note.id {
                Button(model.isArchived ? "Back to Saved Board" : "Back to Browsers") { model.stopReviewing() }
            } else {
                Button("View Evidence") { Task { await model.review(note) } }
                    .disabled(model.isWorking || model.pinDraft != nil)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlSize(.small)
    }
}
