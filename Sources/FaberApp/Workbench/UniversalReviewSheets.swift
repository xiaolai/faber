import FaberPluginHostUI
import FaberProtocol
import SwiftUI

extension UniversalReviewView {
    var tracePopoverView: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Label("1-ID Trace", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    .font(.headline)
                if let matchedBy = model.activeTrace?.matchedBy {
                    Text(matchedBy)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
                }
                Spacer(minLength: 0)
                Button("Close") {
                    model.showTracePopover = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: WorkbenchMetrics.hairlineWidth)
            if model.isLoadingTrace {
                ProgressView("Loading trace timeline…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.traceError {
                ContentUnavailableView(
                    "Trace Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let trace = model.activeTrace {
                Text("\(trace.outputId) → \(trace.packetId) → \(trace.revisionId)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
                    .textSelection(.enabled)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                        traceStageCount("Revisions", count: trace.revisions.count)
                        traceStageCount("Checks", count: trace.checkReceipts.count)
                        traceStageCount("Findings", count: trace.findings.count)
                        traceStageCount("Patches", count: trace.patches.count)
                        traceStageCount("Decisions", count: trace.decisions.count)
                        traceStageCount("Scars", count: trace.scars.count)
                    }
                }

                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                        ForEach(trace.timeline) { event in
                            HStack(alignment: .top, spacing: WorkbenchMetrics.spaceSM) {
                                Image(systemName: traceStageSymbol(event.stage))
                                    .font(.caption)
                                    .foregroundStyle(traceStageColor(event.stage, status: event.status))
                                    .frame(width: WorkbenchMetrics.targetIconWidth)
                                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                                        Text(event.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if let status = event.status, !status.isEmpty {
                                            Text(status)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(traceStageColor(event.stage, status: status))
                                        }
                                    }
                                    if let detail = event.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(WorkbenchMetrics.compactLineLimit)
                                    }
                                    if let ref = event.referenceId, !ref.isEmpty {
                                        Text(ref)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(WorkbenchMetrics.spaceSM)
                            .background(
                                Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            )
                        }
                    }
                }
            } else {
                Text("Select an artifact to inspect its trace timeline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
    }


    // MARK: - Sheets

    var patchPreviewSheet: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            HStack {
                Label("Dry-Run Patch Preview", systemImage: "square.and.pencil")
                    .font(.headline)
                Spacer(minLength: 0)
                Text("Zero Silent Mutation")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                    .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                    .background(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
            }
            if let patch = model.pendingPatch {
                Text("Base Digest: \(patch.baseDigest.prefix(WorkbenchMetrics.shaPrefixLength))…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Text(patch.previewSummary)
                    .font(.callout)
                if let snippet = patch.afterSnippet {
                    ScrollView {
                        HStack(spacing: 0) {
                            Text(snippet)
                                .font(.caption.monospaced())
                            Spacer(minLength: 0)
                        }
                        .padding(WorkbenchMetrics.spaceSM)
                        .background(
                            Color.green.opacity(WorkbenchMetrics.warningFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                        )
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { model.cancelPendingPatch() }
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                Button("Commit to CAS Candidate") {
                    Task { await model.commitPendingPatch() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.pendingPatch == nil)
            }
        }
        .padding(WorkbenchMetrics.spaceXL)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("faber.review.patch-preview-sheet")
    }

    var scarPromotionSheet: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            Label("Promote Issue to Scar", systemImage: "shield.lefthalf.filled.badge.checkmark")
                .font(.headline)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Text("Rule Tier")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Rule Tier", selection: $model.scarTier) {
                    Text("Project Rule (.faber/scars/)").tag("project_rule")
                    Text("Spec Rule (official citation)").tag("spec_rule")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if let packet = model.activePacket {
                Text("Originating Blade: \(model.bladeDisplayName(for: packet.bladeId))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField("Rule ID (optional)", text: $model.scarRuleId)
                .textFieldStyle(.roundedBorder)
            TextField("Detection pattern (optional regex)", text: $model.scarDetectPattern)
                .textFieldStyle(.roundedBorder)
            TextField("Rationale / producer invariant…", text: $model.scarRationale, axis: .vertical)
                .lineLimit(WorkbenchMetrics.compactLineLimit...WorkbenchMetrics.detailLineLimit)
                .textFieldStyle(.roundedBorder)
            if let scarStatusText = model.scarStatusText {
                Text(scarStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Close") { model.showScarSheet = false }
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                Button("Submit to Stage B") {
                    Task { await model.promoteScar() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(WorkbenchMetrics.spaceXL)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("faber.review.scar-promotion-sheet")
    }
}
