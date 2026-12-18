#if DirectStudio && !FABER_APP_STORE
import FaberProtocol
import SwiftUI

/// Confirm-first Smart Pin Popover (`P` + frame click).
/// Proposes up to 3 frontmost stacked AX/DOM nodes plus `"Area / Human Taste"` and an optional 1-line note.
struct PinConfirmPopover: View {
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        if let draft = viewModel.pendingPinDraft {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
                HStack {
                    Label("Confirm Pin Target", systemImage: "mappin.and.ellipse")
                        .font(.headline)
                    Spacer(minLength: 0)
                    Text(String(format: "(%.2f, %.2f)", draft.nx, draft.ny))
                        .font(.caption2)
                        .monospaced()
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    ForEach(Array(draft.candidateNodes.enumerated()), id: \.offset) { idx, node in
                        candidateRow(
                            isSelected: draft.selectedNodeIndex == idx,
                            title: "\(node.ref ?? "@node") · \(node.role)",
                            subtitle: nodeSummary(node)
                        ) {
                            viewModel.pendingPinDraft?.selectedNodeIndex = idx
                        }
                    }

                    candidateRow(
                        isSelected: draft.selectedNodeIndex == nil,
                        title: "Area / Human Taste",
                        subtitle: "Pin visual region without locking to a DOM/AX node"
                    ) {
                        viewModel.pendingPinDraft?.selectedNodeIndex = nil
                    }
                }

                Spacer(minLength: 0)

                TextField(
                    "Optional 1-line note for AI brief…",
                    text: Binding(
                        get: { viewModel.pendingPinDraft?.note ?? "" },
                        set: { newValue in
                            let singleLine = newValue.replacingOccurrences(of: "\n", with: " ")
                            viewModel.pendingPinDraft?.note = singleLine
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)

                HStack {
                    Button("Cancel") {
                        viewModel.pendingPinDraft = nil
                    }
                    .keyboardShortcut(.escape, modifiers: [])

                    Spacer(minLength: 0)

                    Button("Confirm Pin") {
                        _ = viewModel.confirmPendingPin()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
                }
            }
            .padding(WorkbenchMetrics.spaceLG)
            .frame(width: WorkbenchMetrics.pinPopoverWidth, height: WorkbenchMetrics.pinPopoverHeight, alignment: .topLeading)
            .transaction { $0.animation = nil }
        } else {
            EmptyView()
        }
    }

    private func candidateRow(
        isSelected: Bool,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(WorkbenchMetrics.spaceSM)
            .background(
                isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
            )
            .overlay {
                RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    .strokeBorder(
                        isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity) : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                        lineWidth: WorkbenchMetrics.borderWidth
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func nodeSummary(_ node: InspectNode) -> String {
        let label = node.name.isEmpty ? "(unnamed)" : "\"\(node.name)\""
        return "\(label) · \(Int(node.bounds.width))×\(Int(node.bounds.height))"
    }
}
#endif
