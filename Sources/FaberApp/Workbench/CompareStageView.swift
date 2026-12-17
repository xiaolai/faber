#if !FABER_APP_STORE
import AppKit
import FaberProtocol
import SwiftUI

/// `⌘2` Compare Stage Lens:
/// 2–3 side-by-side columns within the same device class (`Desktop` or `Phone`).
/// Cross-class comparison requires explicit opt-in with warning; adding a 4th column opens a dedicated window.
struct CompareStageView: View {
    @Bindable var viewModel: WorkbenchViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            compareHeaderBar

            if viewModel.allowCrossClassCompare {
                crossClassWarningBanner
            }

            HStack(spacing: WorkbenchMetrics.spaceMD) {
                ForEach(viewModel.orderedCompareTargets) { target in
                    compareColumnCard(target: target)
                        .frame(minWidth: WorkbenchMetrics.compareColumnMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(WorkbenchMetrics.spaceLG)
    }

    private var compareHeaderBar: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            Text("\(viewModel.selectedDeviceClass.displayName) Class · \(viewModel.orderedCompareTargets.count)/\(WorkbenchMetrics.compareMaxInlineColumns) columns")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            Menu {
                let eligible = viewModel.allowCrossClassCompare ? viewModel.targets : viewModel.filteredTargetsForActiveClass
                let addable = eligible.filter { !viewModel.compareTargetIds.contains($0.id) }
                if addable.isEmpty {
                    Text("No more \(viewModel.selectedDeviceClass.displayName) targets available")
                } else {
                    ForEach(addable) { candidate in
                        Button {
                            if let overflow = viewModel.addCompareTarget(candidate.id) {
                                openWindow(id: "compare-overflow", value: overflow)
                            }
                        } label: {
                            let isFull = viewModel.compareTargetIds.count >= WorkbenchMetrics.compareMaxInlineColumns
                            Text(isFull ? "Open \(candidate.platform.displayTitle) in New Window" : "Add \(candidate.platform.displayTitle)")
                        }
                    }
                }
                Divider()
                Toggle("Allow Cross-Class Comparison", isOn: $viewModel.allowCrossClassCompare)
            } label: {
                Label(
                    viewModel.compareTargetIds.count >= WorkbenchMetrics.compareMaxInlineColumns ? "Open 4th in Window" : "Add Column",
                    systemImage: "plus.rectangle.on.rectangle"
                )
                .font(.caption.weight(.medium))
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
        }
    }

    private var crossClassWarningBanner: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("Cross-class comparison enabled: Desktop and Phone targets use different layout breakpoints and hit-target floors.")
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Button("Restore \(viewModel.selectedDeviceClass.displayName) Only") {
                viewModel.allowCrossClassCompare = false
                viewModel.selectDeviceClass(viewModel.selectedDeviceClass)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceMD)
        .padding(.vertical, WorkbenchMetrics.spaceSM)
        .background(Color.orange.opacity(WorkbenchMetrics.warningFillOpacity), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
    }

    private func compareColumnCard(target: WorkbenchTargetState) -> some View {
        let isFocused = viewModel.focusedTargetId == target.id
        let targetPins = viewModel.pins.filter { $0.targetId == target.id && $0.screenId == viewModel.selectedScreenId }
        let pinPopoverBinding = Binding(
            get: { viewModel.pendingPinDraft?.targetId == target.id },
            set: { presented in
                if !presented && viewModel.pendingPinDraft?.targetId == target.id {
                    viewModel.pendingPinDraft = nil
                }
            }
        )

        return VStack(spacing: 0) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Circle()
                    .fill(target.statusWord.badgeColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text(viewModel.quietTileHeader(for: target.id))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if viewModel.compareTargetIds.count > 1 {
                    Button {
                        viewModel.removeCompareTarget(target.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(target.platform.displayTitle) Column")
                }
            }
            .padding(.horizontal, WorkbenchMetrics.spaceSM)
            .frame(height: WorkbenchMetrics.headerHeight)
            .background(
                isFocused
                    ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity)
                    : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                viewModel.focusTarget(target.id)
            }

            Divider()

            MediaSocketFrameView(
                platform: target.platform,
                frame: target.lastGoodFrame,
                fallbackImage: loadFallbackImage(path: target.fallbackImagePath),
                statusWord: target.statusWord,
                scaleMode: viewModel.scaleMode,
                overlayMode: viewModel.inspectionOverlay,
                isApplying: target.isApplying,
                isAsleep: target.isAsleep,
                isHeld: viewModel.isLiveFrameHeld && isFocused,
                isPinModeEnabled: viewModel.isPinModeEnabled,
                observation: target.latestObservation,
                hoveredNode: isFocused ? viewModel.hoveredNode : nil,
                pins: targetPins,
                emptyMessage: "No stream for \(target.platform.displayTitle)",
                onWake: {
                    Task { await viewModel.wakeTarget(target.id) }
                },
                onHoverNormalized: { point in
                    if isFocused {
                        viewModel.updateHover(normalizedX: point?.0, normalizedY: point?.1, for: target.id)
                    }
                },
                onPinTap: { nx, ny in
                    viewModel.focusTarget(target.id)
                    _ = viewModel.beginSmartPin(targetId: target.id, normalizedX: nx, normalizedY: ny)
                },
                onInteractiveTap: { nx, ny in
                    viewModel.focusTarget(target.id)
                    Task {
                        await viewModel.forwardInteractiveTap(
                            targetId: target.id,
                            normalizedX: nx,
                            normalizedY: ny
                        )
                    }
                }
            )
            .popover(isPresented: pinPopoverBinding, arrowEdge: .trailing) {
                PinConfirmPopover(viewModel: viewModel)
                    .frame(width: WorkbenchMetrics.pinPopoverWidth, height: WorkbenchMetrics.pinPopoverHeight)
            }
        }
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(
                    isFocused ? Color.accentColor : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                    lineWidth: WorkbenchMetrics.borderWidth
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
    }

    private func loadFallbackImage(path: String?) -> NSImage? {
        guard let path, !path.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return NSImage(data: data)
    }
}

/// Separate macOS window opened automatically when comparing a 4th+ target instead of squeezing columns.
struct CompareOverflowWindowView: View {
    @Bindable var viewModel: WorkbenchViewModel
    let targetId: String

    var body: some View {
        if let target = viewModel.targetState(id: targetId) {
            VStack(spacing: 0) {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Circle()
                        .fill(target.statusWord.badgeColor)
                        .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                    Text(viewModel.quietTileHeader(for: target.id))
                        .font(.callout.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .frame(height: WorkbenchMetrics.headerHeight)
                .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity))

                Divider()

                MediaSocketFrameView(
                    platform: target.platform,
                    frame: target.lastGoodFrame,
                    statusWord: target.statusWord,
                    scaleMode: viewModel.scaleMode,
                    overlayMode: viewModel.inspectionOverlay,
                    isApplying: target.isApplying,
                    isAsleep: target.isAsleep,
                    observation: target.latestObservation,
                    onWake: {
                        Task { await viewModel.wakeTarget(target.id) }
                    }
                )
            }
            .frame(minWidth: WorkbenchMetrics.compareOverflowWidth, minHeight: WorkbenchMetrics.compareOverflowHeight)
        } else {
            ContentUnavailableView("Target Unavailable", systemImage: "macwindow")
        }
    }
}
#endif
