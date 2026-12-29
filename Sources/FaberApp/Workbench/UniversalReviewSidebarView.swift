import FaberPluginHostUI
import FaberProtocol
import SwiftUI

/// Native left-sidebar packet list for the Artifacts lens (`⌘5`), bound directly to the
/// shared `UniversalReviewModel` owned by `ArtifactsReviewPluginUI`.
struct UniversalReviewSidebarView: View {
    @Bindable var model: UniversalReviewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Text("Artifacts")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 0)
                Text("\(model.packets.count)")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                    .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                    .background(
                        Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: Capsule()
                    )
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceSM)

            Picker("Artifact Filter", selection: $model.sidebarFilter) {
                Text("All (\(model.packets.count))").tag(UniversalReviewSidebarFilter.all)
                Text("Attention (\(model.attentionCount))").tag(UniversalReviewSidebarFilter.attention)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.bottom, WorkbenchMetrics.spaceSM)

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: WorkbenchMetrics.hairlineWidth)

            if model.displayedPackets.isEmpty {
                VStack(spacing: WorkbenchMetrics.spaceSM) {
                    Spacer(minLength: 0)
                    if model.sidebarFilter == .attention {
                        Image(systemName: model.attentionQueue == nil ? "exclamationmark.triangle" : "checkmark.circle")
                            .font(.title2)
                            .foregroundStyle(model.attentionQueue == nil ? Color.orange : Color.green)
                        Text(model.attentionQueue == nil ? "Queue Unavailable" : "All Clear")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(model.attentionQueue == nil ? "Refresh to load the exceptions queue." : "No artifacts need founder attention.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    } else {
                        Image(systemName: "doc.viewfinder")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text("No Artifacts")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("Open a file or bundle to start reviewing.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                        Button {
                            model.isShowingImporter = true
                        } label: {
                            Label("Open…", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .padding(WorkbenchMetrics.spaceLG)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        ForEach(model.displayedPackets, id: \.packetId) { packet in
                            let isSelected = model.activePacket?.packetId == packet.packetId
                            let attention = model.attentionItem(for: packet.packetId)
                            Button {
                                Task { await model.selectPacket(packet) }
                            } label: {
                                HStack(spacing: WorkbenchMetrics.spaceSM) {
                                    Image(systemName: model.symbolName(for: packet.bladeId))
                                        .font(.callout)
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                        .frame(width: WorkbenchMetrics.targetIconWidth)
                                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                        Text(packet.sourceTitle ?? model.bladeDisplayName(for: packet.bladeId))
                                            .font(.callout.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text("\(model.bladeDisplayName(for: packet.bladeId)) · R\(packet.round)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        if model.sidebarFilter == .attention, let attention {
                                            attentionReasonStrip(attention)
                                        }
                                    }
                                    Spacer(minLength: WorkbenchMetrics.spaceXXS)
                                    statusDot(model.checkStatus(for: packet))
                                }
                                .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                .padding(.vertical, WorkbenchMetrics.spaceSMTight)
                                .background(
                                    isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                )
                                .overlay {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                            .strokeBorder(
                                                Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity),
                                                lineWidth: WorkbenchMetrics.borderWidth
                                            )
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Inspect \(packet.sourceTitle ?? packet.packetId)")
                        }
                    }
                    .padding(WorkbenchMetrics.spaceSM)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: WorkbenchMetrics.hairlineWidth)

            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Circle()
                    .fill(model.engineSource.dotColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text("\(model.blades.count) \(model.blades.count == 1 ? "blade" : "blades") registered")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceSM)
        }
    }

    private func attentionReasonStrip(_ item: ReviewAttentionItemV2) -> some View {
        HStack(spacing: WorkbenchMetrics.spaceXS) {
            if item.blockingCount > 0 {
                Text("\(item.blockingCount) blocking")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.red)
            } else if item.checkFailed {
                Text("Failed")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
            }
            if !item.approved {
                Text("Unapproved")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.orange)
            }
            if item.openIssuesCount > 0 {
                Text("\(item.openIssuesCount) open")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }

    private func statusDot(_ status: ReviewCheckStatus) -> some View {
        Circle()
            .fill(status == .pass ? Color.green : (status == .fail ? Color.red : Color.orange))
            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
    }
}

