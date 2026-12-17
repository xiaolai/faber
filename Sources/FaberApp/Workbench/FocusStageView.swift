#if !FABER_APP_STORE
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

    var body: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            if let diffState = viewModel.activeDiffState {
                diffStageCard(diffState: diffState)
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
        .padding(WorkbenchMetrics.spaceLG)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                if viewModel.isLiveFrameHeld {
                    Text("Frozen (Space)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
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
                isHeld: viewModel.isLiveFrameHeld,
                isPinModeEnabled: viewModel.isPinModeEnabled,
                observation: target.latestObservation,
                hoveredNode: viewModel.hoveredNode,
                pins: targetPins,
                emptyMessage: "Waiting for \(target.platform.displayTitle) stream from faberd",
                onWake: {
                    Task { await viewModel.wakeTarget(target.id) }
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
                }
            )
            .frame(minHeight: WorkbenchMetrics.focusStageMinHeight)
            .popover(isPresented: pinPopoverBinding, arrowEdge: .trailing) {
                PinConfirmPopover(viewModel: viewModel)
                    .frame(width: WorkbenchMetrics.pinPopoverWidth, height: WorkbenchMetrics.pinPopoverHeight)
            }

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
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceXS)
                .background(Color.red.opacity(WorkbenchMetrics.errorFillOpacity))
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

    // MARK: - Review Diff Surface (Split Wipe + Onion-Skin + Heatmap + Structural Bounds)

    private func diffStageCard(diffState: DiffComparisonState) -> some View {
        let cell = diffState.cell
        let beforeImg = loadFallbackImage(path: cell.beforeImagePath)
        let afterImg = loadFallbackImage(path: cell.afterImagePath) ?? viewModel.focusedTarget?.lastGoodFrame?.image
        let heatmapImg = loadFallbackImage(path: cell.heatmapImagePath)

        return VStack(spacing: 0) {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                Text("\(cell.platform.displayTitle) · \(cell.screenTitle) · Diff")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)

                Picker("Diff Mode", selection: Binding(
                    get: { viewModel.activeDiffState?.mode ?? .splitWipe },
                    set: { viewModel.activeDiffState?.mode = $0 }
                )) {
                    ForEach(DiffViewMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                if diffState.mode == .splitWipe {
                    Slider(
                        value: Binding(
                            get: { viewModel.activeDiffState?.splitRatio ?? WorkbenchMetrics.diffDefaultSplit },
                            set: { viewModel.activeDiffState?.splitRatio = $0 }
                        ),
                        in: 0...1
                    )
                    .frame(maxWidth: WorkbenchMetrics.filmstripTileWidth)
                    .accessibilityLabel("Split Wipe Position")
                } else {
                    Slider(
                        value: Binding(
                            get: { viewModel.activeDiffState?.onionOpacity ?? WorkbenchMetrics.diffDefaultOnionOpacity },
                            set: { viewModel.activeDiffState?.onionOpacity = $0 }
                        ),
                        in: 0...1
                    )
                    .frame(maxWidth: WorkbenchMetrics.filmstripTileWidth)
                    .accessibilityLabel("Onion Skin Opacity")
                }

                Toggle("Heatmap", isOn: Binding(
                    get: { viewModel.activeDiffState?.showHeatmap ?? false },
                    set: { viewModel.activeDiffState?.showHeatmap = $0 }
                ))
                .toggleStyle(.button)
                .controlSize(.small)

                Toggle("Bounds", isOn: Binding(
                    get: { viewModel.activeDiffState?.showStructuralBounds ?? false },
                    set: { viewModel.activeDiffState?.showStructuralBounds = $0 }
                ))
                .toggleStyle(.button)
                .controlSize(.small)

                Spacer(minLength: 0)

                if let ssim = cell.ssim {
                    Text(String(format: "SSIM %.3f", ssim))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(cell.passed ? Color.green : Color.red)
                }

                Button("Close Diff") {
                    viewModel.activeDiffState = nil
                    viewModel.isLiveFrameHeld = false
                }
                .controlSize(.small)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceSM)
            .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity))

            Divider()

            GeometryReader { proxy in
                ZStack {
                    diffCanvasLayer(
                        beforeImg: beforeImg,
                        afterImg: afterImg,
                        heatmapImg: heatmapImg,
                        diffState: diffState,
                        size: proxy.size
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
    }

    @ViewBuilder
    private func diffCanvasLayer(
        beforeImg: NSImage?,
        afterImg: NSImage?,
        heatmapImg: NSImage?,
        diffState: DiffComparisonState,
        size: CGSize
    ) -> some View {
        ZStack {
            if let beforeImg {
                Image(nsImage: beforeImg)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
            } else {
                Text("Baseline image unavailable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let afterImg {
                if diffState.mode == .splitWipe {
                    let splitX = size.width * CGFloat(diffState.splitRatio)
                    Image(nsImage: afterImg)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size.width, height: size.height)
                        .mask(alignment: .trailing) {
                            Rectangle()
                                .frame(width: max(0, size.width - splitX))
                        }

                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: WorkbenchMetrics.diffDividerWidth, height: size.height)
                        .position(x: splitX, y: size.height * 0.5)
                } else {
                    Image(nsImage: afterImg)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size.width, height: size.height)
                        .opacity(diffState.onionOpacity)
                }
            }

            if diffState.showHeatmap, let heatmapImg {
                Image(nsImage: heatmapImg)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
                    .opacity(WorkbenchMetrics.diffHeatmapOpacity)
            }

            if diffState.showStructuralBounds,
               let obs = diffState.cell.observation ?? viewModel.focusedTarget?.latestObservation {
                let fitted = LiveSurfaceCoordinateMapper.aspectFitRect(
                    containerSize: size,
                    imageSize: CGSize(width: obs.frame.clean.px[0], height: obs.frame.clean.px[1])
                )
                ForEach(Array(obs.nodes.enumerated()), id: \.offset) { _, node in
                    let mapped = MediaSocketFrameView.mapNodeRect(node.bounds, observation: obs, into: fitted)
                    Rectangle()
                        .strokeBorder(Color.cyan, lineWidth: 1)
                        .frame(width: max(mapped.width, 1), height: max(mapped.height, 1))
                        .position(x: mapped.midX, y: mapped.midY)
                }
            }
        }
    }

    private func loadFallbackImage(path: String?) -> NSImage? {
        guard let path, !path.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return NSImage(data: data)
    }
}
#endif
