import AppKit
import FaberConformance
import FaberSpecRegistry
import FaberUICompiler
import SwiftUI

/// Audit Matrix 3-column workbench mode:
/// Left: Immutable run history & target/cell selector
/// Center: 8-cell contact sheet & live `GateBridge` run panel
/// Right: Empirical scar-rule receipts (`PASS`/`FAIL`/`SKIPPED`) & `faber.lock.json` provenance SHA readout
struct AuditMatrixView: View {
    @Bindable var workbench: WorkbenchViewModel

    var body: some View {
        HStack(spacing: 0) {
            runHistorySidebar
                .frame(width: WorkbenchMetrics.sidebarWidth)
                .frame(maxHeight: .infinity)
                .clipped()

            columnSeparator

            contactSheetStage
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            columnSeparator

            receiptsInspector
                .frame(width: WorkbenchMetrics.inspectorWidth)
                .frame(maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .scrollEdgeEffectStyle(.none, for: .top)
    }

    // MARK: - Left Column: Immutable Run History & Target Selector

    private var runHistorySidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                    sectionHeader("Target Platform")
                    Picker("Audit Target", selection: $workbench.selectedAuditTarget) {
                        ForEach(PlatformID.allCases) { platform in
                            Text(platform.displayName).tag(platform)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    sectionHeader("Immutable Run History (\(workbench.runHistory.count))")

                    if workbench.runHistory.isEmpty {
                        Text("No audit runs yet. Run Strict Gate or Tier 2 Visual Audit to generate verifiable receipts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, WorkbenchMetrics.spaceXS)
                    } else {
                        ForEach(workbench.runHistory) { run in
                            let selected = workbench.selectedRun?.id == run.id
                            Button {
                                workbench.selectedRunID = run.id
                            } label: {
                                HStack(spacing: WorkbenchMetrics.spaceSM) {
                                    Circle()
                                        .fill(run.passed ? Color.green : Color.red)
                                        .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                        Text("\(run.targetPlatform.displayName) · \(run.verdictLabel)")
                                            .font(.caption.weight(selected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                        Text("\(run.filesScanned) files · \(String(run.provenanceSHA.prefix(WorkbenchMetrics.shaPrefixLength)))")
                                            .font(.caption2)
                                            .monospaced()
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, WorkbenchMetrics.spaceXS)
                                .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                .background(
                                    selected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .padding(.top, WorkbenchMetrics.topClearance)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.bottom, WorkbenchMetrics.spaceLG)
        }
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Center Column: Live GateBridge Panel & 8-Cell Contact Sheet

    private var contactSheetStage: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXL) {
                gateRunPanel
                contactSheetGrid
            }
            .padding(.top, WorkbenchMetrics.topClearance)
            .padding(.horizontal, WorkbenchMetrics.spaceXXL)
            .padding(.bottom, WorkbenchMetrics.spaceXXL)
        }
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var gateRunPanel: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    Text("Conformance Gate Matrix")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Fail-closed 3-tier static AST & SHA-256 provenance audit via GateBridge")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Button {
                        workbench.runVisualAuditOnCurrentSpike()
                    } label: {
                        Label(
                            workbench.isRunningVisualAudit ? "Auditing…" : "Run Tier 2 Audit",
                            systemImage: "camera.viewfinder"
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(workbench.isRunningVisualAudit)

                    Button {
                        workbench.runGateOnCurrentSpike()
                    } label: {
                        Label(
                            workbench.isRunningGate ? "Running Gate…" : "Run Strict Gate",
                            systemImage: "play.fill"
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(workbench.isRunningGate)
                }
            }

            HStack(spacing: WorkbenchMetrics.spaceSM) {
                TextField("Remote SSH Host for Tier 2 Audit (empty = local)", text: $workbench.auditRemoteHost)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }

            if let run = workbench.selectedRun {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    tierPill(title: "Tier 0 Provenance", value: run.tierSummary["tier0"] ?? "SKIPPED")
                    tierPill(title: "Tier 1 AST Gate", value: run.tierSummary["tier1"] ?? "SKIPPED")
                    tierPill(title: "Tier 2 Visual", value: run.tierSummary["tier2"] ?? "SKIPPED")
                }
            } else {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    tierPill(title: "Tier 0 Provenance", value: "PENDING")
                    tierPill(title: "Tier 1 AST Gate", value: "PENDING")
                    tierPill(title: "Tier 2 Visual", value: "PENDING")
                }
            }

            if let error = workbench.gateError ?? workbench.visualAuditError {
                HStack(spacing: 0) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Spacer(minLength: 0)
                }
                .padding(WorkbenchMetrics.spaceSM)
                .background(
                    Color.red.opacity(WorkbenchMetrics.warningFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                )
            }
        }
    }

    private var contactSheetGrid: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            sectionHeader("8-Cell Sparse Verification Contact Sheet")

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: WorkbenchMetrics.contactCellMinWidth), spacing: WorkbenchMetrics.spaceMD)],
                spacing: WorkbenchMetrics.spaceMD
            ) {
                ForEach(workbench.uiDocument.fixtures) { cell in
                    let selected = workbench.selectedCellID == cell.id
                    Button {
                        workbench.selectedCellID = cell.id
                    } label: {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                            ZStack(alignment: .topLeading) {
                                if let artifactPath = workbench.artifactPath(forCellID: cell.id),
                                   let capturedImage = NSImage(contentsOfFile: artifactPath) {
                                    Image(nsImage: capturedImage)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: WorkbenchMetrics.contactCellPreviewHeight)
                                        .background(cell.appearance == .dark ? WorkbenchMetrics.cellDarkSurface : WorkbenchMetrics.cellLightSurface)
                                        .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
                                        )
                                } else {
                                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                        .fill(cell.appearance == .dark ? WorkbenchMetrics.cellDarkSurface : WorkbenchMetrics.cellLightSurface)
                                        .frame(height: WorkbenchMetrics.contactCellPreviewHeight)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
                                        )

                                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                        Text(cell.state.displayTitle)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(cell.appearance == .dark ? WorkbenchMetrics.cellDarkPrimaryText : WorkbenchMetrics.cellLightPrimaryText)
                                        Text(cell.locale)
                                            .font(.caption2)
                                            .monospaced()
                                            .foregroundStyle(cell.appearance == .dark ? WorkbenchMetrics.cellDarkSecondaryText : WorkbenchMetrics.cellLightSecondaryText)
                                    }
                                    .padding(WorkbenchMetrics.spaceSM)
                                }
                            }

                            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                Text(cell.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(WorkbenchViewModel.displayName(for: cell.viewport))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(WorkbenchMetrics.spaceSM)
                        .background(
                            selected
                                ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity)
                                : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Right Column: Scar-Rule Receipts & Provenance SHA

    private var receiptsInspector: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.sectionSpacing) {
                if let run = workbench.selectedRun {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                        sectionHeader("faber.lock.json Provenance SHA")
                        Text(run.provenanceSHA)
                            .font(.caption2)
                            .monospaced()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    if let auditReceipt = run.auditReceipt {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                            sectionHeader("Tier 2 Visual Audit Artifacts (\(auditReceipt.artifacts.count))")
                            if !auditReceipt.lifecycle.isEmpty {
                                ForEach(auditReceipt.lifecycle, id: \.phase) { phase in
                                    HStack {
                                        Text(phase.phase)
                                            .font(.caption2.weight(.medium))
                                            .monospaced()
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("\(phase.status) · \(phase.durationMS)ms")
                                            .font(.caption2)
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            ForEach(auditReceipt.artifacts.keys.sorted(), id: \.self) { key in
                                if let path = auditReceipt.artifacts[key] {
                                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                        Text(key)
                                            .font(.caption2.weight(.semibold))
                                            .monospaced()
                                            .foregroundStyle(.primary)
                                        Text(path)
                                            .font(.caption2)
                                            .monospaced()
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                        let passCount = run.scarRuleReceipts.filter { $0.status == .pass }.count
                        let failCount = run.scarRuleReceipts.filter { $0.status == .fail }.count
                        let skipCount = run.scarRuleReceipts.filter { $0.status == .skipped }.count

                        HStack {
                            sectionHeader("Scar-Rule Receipts")
                            Spacer()
                            Text("\(passCount)P · \(failCount)F · \(skipCount)S")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(failCount == 0 ? Color.secondary : Color.red)
                        }

                        ForEach(run.scarRuleReceipts) { item in
                            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                                HStack {
                                    Text(item.rule.id)
                                        .font(.caption2.weight(.semibold))
                                        .monospaced()
                                        .foregroundStyle(.primary)
                                    Text(item.rule.title)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    scarStatusBadge(item.status)
                                }

                                if item.status == .fail, let message = item.findingMessage {
                                    Text(message)
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                        .lineLimit(WorkbenchMetrics.compactLineLimit)
                                }
                            }
                            .padding(WorkbenchMetrics.spaceSM)
                            .background(
                                Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            )
                        }
                    }
                } else {
                    Text("No audit runs recorded yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, WorkbenchMetrics.inspectorTopPadding)
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.bottom, WorkbenchMetrics.spaceLG)
        }
        .controlSize(.small)
        .scrollEdgeEffectStyle(.none, for: .top)
        .scrollEdgeEffectStyle(.none, for: .bottom)
        .background(Color(nsColor: .textBackgroundColor))
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }

    private func tierPill(title: String, value: String) -> some View {
        let color: Color = switch value.uppercased() {
        case "PASS": .green
        case "FAIL": .red
        default: .secondary
        }
        return HStack(spacing: WorkbenchMetrics.spaceXS) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceSM)
        .padding(.vertical, WorkbenchMetrics.spaceXS)
        .background(
            color.opacity(WorkbenchMetrics.badgeFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
    }

    private func scarStatusBadge(_ status: ScarRuleStatus) -> some View {
        let color: Color = switch status {
        case .pass: .green
        case .fail: .red
        case .skipped: .secondary
        }
        return Text(status.rawValue)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
            .background(
                color.opacity(WorkbenchMetrics.badgeFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
            )
    }

    private var columnSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(WorkbenchMetrics.columnSeparatorOpacity))
            .frame(width: 1)
            .ignoresSafeArea(.container, edges: .top)
    }
}
