import FaberPluginHostUI
import AppKit
import FaberProtocol
import SwiftUI

/// `⌘2` Compare Stage Lens:
/// 2–3 side-by-side columns within the same device class (`Desktop` or `Phone`).
/// Cross-class comparison requires explicit opt-in with warning; adding a 4th column opens a dedicated window.
struct CompareStageView: View {
    @Bindable var viewModel: WorkbenchViewModel
    var showSegmentPicker: Bool = true
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            compareHeaderBar

            if viewModel.allowCrossClassCompare {
                crossClassWarningBanner
            }

            HStack(spacing: WorkbenchMetrics.spaceMD) {
                ForEach(viewModel.orderedCompareTargets) { target in
                    CompareColumn(viewModel: viewModel, target: target, inline: true)
                        .frame(minWidth: WorkbenchMetrics.compareColumnFlexibleMinWidth, idealWidth: WorkbenchMetrics.compareColumnMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.top, WorkbenchMetrics.spaceLG)
        .padding(.bottom, bottomHUDClearance)
        .transaction { $0.animation = nil }
    }

    private var bottomHUDClearance: CGFloat {
        WorkbenchMetrics.spaceLG + WorkbenchMetrics.stageHUDReservedHeight
    }

    private var compareHeaderBar: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            if showSegmentPicker {
                Picker("Compare", selection: Binding(
                    get: { viewModel.activeCompareSegment },
                    set: { viewModel.selectCompareSegment($0) }
                )) {
                    ForEach(WorkbenchCompareSegment.allCases) { segment in
                        Text(segment.displayName).tag(segment)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: WorkbenchMetrics.compareSegmentPickerWidth)
            }

            Text("\(viewModel.orderedCompareTargets.count)/\(WorkbenchMetrics.compareMaxInlineColumns) columns")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            if viewModel.selectedDeviceClass == .phone {
                Text(viewModel.phoneClassCompareCaption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            StageScaleModeToggle(scaleMode: $viewModel.scaleMode)

            if !viewModel.linuxCompareIDs.isEmpty && viewModel.selectedDeviceClass == .desktop {
                Button("GNOME + KDE") { viewModel.compareLinuxDesktops() }
                    .controlSize(.small)
                    .help("Compare Linux previews side by side and apply changes to both")
                    .accessibilityLabel("Compare GNOME and KDE Plasma previews")
            }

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
                            Text(isFull ? "Open \(candidate.displayTitle) in New Window" : "Add \(candidate.displayTitle)")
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

}

private struct CompareColumn: View {
    let viewModel: WorkbenchViewModel
    let target: WorkbenchTargetState
    let inline: Bool
    @State private var readout: String?

    var body: some View {
        let isFocused = viewModel.focusedTargetId == target.id
        let targetPins = viewModel.visiblePins(for: target)
        let pinPopoverBinding = Binding(
            get: { viewModel.pendingPinDraft?.targetId == target.id },
            set: { presented in
                if !presented && viewModel.pendingPinDraft?.targetId == target.id {
                    viewModel.pendingPinDraft = nil
                }
            }
        )

        let statusWord = viewModel.effectiveStatusWord(for: target)
        return VStack(spacing: 0) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Circle()
                    .fill(statusWord.badgeColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text(viewModel.quietTileHeader(for: target.id))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if viewModel.disclosesPosture(for: target) {
                    Text(postureTitle(viewModel.selectedPosture))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let readout {
                    Text(readout)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                TargetHeaderLifecycleControls(target: target, viewModel: viewModel)
                if inline, viewModel.compareTargetIds.count > 1 {
                    Button {
                        viewModel.removeCompareTarget(target.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Remove \(target.displayTitle) from comparison")
                    .accessibilityLabel("Remove \(target.displayTitle) Column")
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

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: WorkbenchMetrics.hairlineWidth)

            let fallbackImage = loadFallbackImage(path: target.fallbackImagePath)
            let hasFrame = target.lastGoodFrame != nil || fallbackImage != nil
            MediaSocketFrameView(
                platform: target.platform,
                targetTitle: target.displayTitle,
                frame: target.lastGoodFrame,
                fallbackImage: fallbackImage,
                statusWord: statusWord,
                scaleMode: viewModel.scaleMode,
                overlayMode: viewModel.inspectionOverlay,
                isApplying: target.isApplying,
                isAsleep: target.isAsleep,
                isBusy: target.isBusy || target.waitingForFirstFrame,
                busyLabel: target.busyLabel,
                needsProvisioning: target.needsProvisioning && !viewModel.isRemoteTarget(target),
                isRemote: viewModel.isRemoteTarget(target),
                remediationMessage: target.runtimeRemediation,
                errorMessage: target.lastError,
                isHeld: viewModel.isLiveFrameHeld && isFocused,
                isPinModeEnabled: viewModel.isPinModeEnabled,
                observation: target.latestObservation,
                hoveredNode: isFocused ? viewModel.hoveredNode : nil,
                pins: targetPins,
                emptyMessage: "Start a live \(target.displayTitle) session via faberd.",
                onWake: {
                    Task { await viewModel.startTarget(target.id) }
                },
                onStart: {
                    Task { await viewModel.startTarget(target.id) }
                },
                onProvision: viewModel.isRemoteTarget(target) ? nil : {
                    Task { await viewModel.provisionTarget(target.id) }
                },
                onHoverNormalized: { point in
                    if isFocused {
                        viewModel.updateHover(normalizedX: point?.0, normalizedY: point?.1, for: target.id)
                    }
                },
                onPinTap: { nx, ny in
                    viewModel.focusTarget(target.id)
                    Task { @MainActor in
                        await Task.yield()
                        await viewModel.placePin(targetId: target.id, normalizedX: nx, normalizedY: ny)
                    }
                },
                inputSource: viewModel.previewInputSource(for: target.id),
                onGuestKeyFocus: viewModel.guestKeyFocus,
                onPreviewInput: { action, source in viewModel.enqueuePreviewInput(action, from: source) },
                onSelectPreview: { viewModel.focusTarget(target.id) },
                onViewportReadoutChange: { value in
                    if value != readout { readout = value }
                }
            )
            .consoleSurface(target: target, viewModel: viewModel)

            if target.lastError != nil && hasFrame {
                TargetErrorBannerView(target: target, viewModel: viewModel)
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
        .popover(
            isPresented: pinPopoverBinding,
            attachmentAnchor: .point(
                UnitPoint(
                    x: min(
                        max(viewModel.pendingPinDraft?.nx ?? WorkbenchMetrics.pinPopoverAnchorDefaultX, WorkbenchMetrics.pinPopoverAnchorMinX),
                        WorkbenchMetrics.pinPopoverAnchorMaxX
                    ),
                    y: min(
                        max(viewModel.pendingPinDraft?.ny ?? WorkbenchMetrics.pinPopoverAnchorDefaultY, WorkbenchMetrics.pinPopoverAnchorMinY),
                        WorkbenchMetrics.pinPopoverAnchorMaxY
                    )
                )
            ),
            arrowEdge: .bottom
        ) {
            PinConfirmPopover(viewModel: viewModel)
                .frame(width: WorkbenchMetrics.pinPopoverWidth, height: WorkbenchMetrics.pinPopoverHeight)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("faber.workbench.pin-confirm-popover")
        }
    }

    private func postureTitle(_ posture: FaberPosture) -> String {
        switch posture {
        case .desktop: "Desktop"
        case .phone: "Phone"
        case .tablet: "Tablet"
        case .folded: "Folded"
        case .halfOpen: "Half-Open"
        case .unfolded: "Unfolded"
        }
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
            CompareColumn(viewModel: viewModel, target: target, inline: false)
                .frame(minWidth: WorkbenchMetrics.compareOverflowWidth, minHeight: WorkbenchMetrics.compareOverflowHeight)
        } else {
            ContentUnavailableView("Target Unavailable", systemImage: "macwindow")
        }
    }
}
