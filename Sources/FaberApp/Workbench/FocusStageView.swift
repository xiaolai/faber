import AppKit
import FaberProtocol
import SwiftUI

/// `⌘1` Focus Stage Lens:
/// One large interactive tile + quiet filmstrip of same-device-class peers showing settled stills.
/// Supports `Space` frame hold, inline `Wake` over last good frame, Fit vs `1:1`, radio overlays (`0..3`),
/// and frozen Review Diff mode (`Split Wipe` + `Onion-Skin` + `Heatmap` + `Structural Bounds`).
struct FocusStageView: View {
    @Bindable var viewModel: WorkbenchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewportReadouts: [String: String] = [:]

    var body: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            if let guidance = viewModel.liveRuntimeGuidanceBanner {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(guidance)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        viewModel.liveRuntimeGuidanceBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss runtime guidance")
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceSM)
                .background(
                    Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                )
            }

            if viewModel.activeDiffState != nil {
                ReviewDiffOverlay(viewModel: viewModel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let target = viewModel.focusedTarget {
                focusedTileCard(target: target)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "No Target Available",
                    systemImage: "macwindow",
                    description: Text("Open a project with faber.yaml to inspect live targets.")
                )
            }

            if !viewModel.focusPeerTargets.isEmpty {
                peerFilmstrip
            }
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.top, WorkbenchMetrics.spaceLG)
        .padding(.bottom, WorkbenchMetrics.spaceLG + WorkbenchMetrics.stageHUDReservedHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transaction { $0.animation = nil }
    }

    // MARK: - Focused Interactive Tile

    private func focusedTileCard(target: WorkbenchTargetState) -> some View {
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
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Circle()
                    .fill(target.statusWord.badgeColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text(viewModel.quietTileHeader(for: target.id))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let readout = viewportReadouts[target.id] {
                    Text(readout)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if viewModel.isLiveFrameHeld {
                    Text("Frozen (Space)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                TargetHeaderLifecycleControls(target: target, viewModel: viewModel)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .frame(height: WorkbenchMetrics.headerHeight)
            .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity))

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
                isBusy: target.isBusy,
                busyLabel: target.busyLabel,
                needsProvisioning: target.needsProvisioning,
                remediationMessage: target.runtimeRemediation,
                errorMessage: target.lastError,
                isHeld: viewModel.isLiveFrameHeld,
                isPinModeEnabled: viewModel.isPinModeEnabled,
                observation: target.latestObservation,
                hoveredNode: viewModel.hoveredNode,
                pins: targetPins,
                emptyMessage: WorkbenchMode.isAppStoreBuild
                    ? "Sandbox Mode: Run Static & Asset Audit, review artifacts, or use companion Faber CLI for live \(target.platform.displayTitle) streams"
                    : "Start a live \(target.platform.displayTitle) session via faberd.",
                onWake: {
                    Task { await viewModel.startTarget(target.id) }
                },
                onStart: {
                    Task { await viewModel.startTarget(target.id) }
                },
                onProvision: {
                    Task { await viewModel.provisionTarget(target.id) }
                },
                onHoverNormalized: { point in
                    viewModel.updateHover(normalizedX: point?.0, normalizedY: point?.1, for: target.id)
                },
                onPinTap: { nx, ny in
                    _ = viewModel.beginSmartPin(targetId: target.id, normalizedX: nx, normalizedY: ny)
                },
                onInteractiveTap: { nx, ny in
                    Task {
                        await viewModel.forwardInteractiveTap(
                            targetId: target.id,
                            normalizedX: nx,
                            normalizedY: ny
                        )
                    }
                },
                onViewportReadoutChange: { readout in
                    if let readout {
                        if viewportReadouts[target.id] != readout {
                            viewportReadouts[target.id] = readout
                        }
                    } else if viewportReadouts[target.id] != nil {
                        viewportReadouts.removeValue(forKey: target.id)
                    }
                }
            )
            .frame(minHeight: WorkbenchMetrics.focusStageMinHeight)

            if target.lastError != nil {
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
                    viewModel.isPinModeEnabled
                        ? Color.accentColor
                        : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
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
        }
    }

    // MARK: - Quiet Same-Class Peer Filmstrip

    private var peerFilmstrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                ForEach(viewModel.focusPeerTargets) { peer in
                    Button {
                        if reduceMotion {
                            viewModel.focusTarget(peer.id)
                        } else {
                            withAnimation(.snappy) {
                                viewModel.focusTarget(peer.id)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                            ZStack {
                                if let frame = peer.lastGoodFrame {
                                    Image(nsImage: frame.image)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                } else {
                                    Image(systemName: peer.platform.symbolName)
                                        .font(.title3)
                                        .foregroundStyle(.secondary)
                                }

                                if peer.isAsleep {
                                    Color(nsColor: .windowBackgroundColor).opacity(WorkbenchMetrics.asleepScrimOpacity)
                                    Label("Wake", systemImage: "power")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                        .padding(.vertical, WorkbenchMetrics.spaceXXS)
                                        .background(.regularMaterial, in: Capsule())
                                }
                            }
                            .frame(
                                width: WorkbenchMetrics.filmstripTileWidth,
                                height: WorkbenchMetrics.filmstripTileHeight
                            )
                            .background(
                                Color(nsColor: .controlBackgroundColor),
                                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))

                            HStack(spacing: WorkbenchMetrics.spaceXS) {
                                Circle()
                                    .fill(peer.statusWord.badgeColor)
                                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                                Text(viewModel.quietTileHeader(for: peer.id))
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(WorkbenchMetrics.spaceSM)
                        .background(
                            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Promote \(peer.platform.displayTitle) to Focus")
                }
            }
        }
        .frame(height: WorkbenchMetrics.filmstripHeight)
    }

    private func loadFallbackImage(path: String?) -> NSImage? {
        guard let path, !path.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return NSImage(data: data)
    }
}

/// Shared compact `.controlSize(.mini)` lifecycle controls for stage card headers.
struct TargetHeaderLifecycleControls: View {
    let target: WorkbenchTargetState
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        HStack(spacing: WorkbenchMetrics.spaceXS) {
            if target.isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .help(target.busyLabel ?? "Working on \(target.platform.displayTitle)…")
                    .accessibilityLabel(target.busyLabel ?? "Working on \(target.platform.displayTitle)")
            } else if target.sessionId == nil {
                if target.needsProvisioning {
                    Button {
                        Task { await viewModel.provisionTarget(target.id) }
                    } label: {
                        Label("Provision", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Provision \(target.platform.displayTitle) Runtime")
                    .accessibilityLabel("Provision \(target.platform.displayTitle)")
                } else {
                    Button {
                        Task { await viewModel.startTarget(target.id) }
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Start \(target.platform.displayTitle)")
                    .accessibilityLabel("Start \(target.platform.displayTitle)")
                }
            } else {
                Button {
                    Task { await viewModel.restartTarget(target.id) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .help("Restart \(target.platform.displayTitle)")
                .accessibilityLabel("Restart \(target.platform.displayTitle)")

                Button {
                    Task { await viewModel.stopTarget(target.id) }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .help("Stop \(target.platform.displayTitle)")
                .accessibilityLabel("Stop \(target.platform.displayTitle)")
            }
        }
    }
}

/// Shared inline error banner with Retry / Provision actions for Focus, Compare, and Overflow cards.
struct TargetErrorBannerView: View {
    let target: WorkbenchTargetState
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        if let error = target.lastError {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.primary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
                Spacer(minLength: 0)
                if target.needsProvisioning {
                    Button("Provision") {
                        Task { await viewModel.provisionTarget(target.id) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(target.isBusy)
                }
                Button("Retry") {
                    Task { await viewModel.startTarget(target.id) }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(target.isBusy)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceXS)
            .background(Color.red.opacity(WorkbenchMetrics.errorFillOpacity))
        }
    }
}
