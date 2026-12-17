#if !FABER_APP_STORE
import AppKit
import FaberProtocol
import SwiftUI

/// `⌘3` Review Stage Lens:
/// Contact sheet of project-declared scenarios from the latest `faber matrix` / `faber diff` run.
/// Never wakes VMs. Clicking any cell opens Focus frozen on that capture with Diff active.
struct ReviewStageView: View {
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("Scenario Matrix Contact Sheet")
                    .font(.headline)
                Text("(\(viewModel.reviewCells.count))")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    Task { await viewModel.runMatrixFromDaemon() }
                } label: {
                    Label("Run Matrix", systemImage: "square.grid.3x2")
                }
                .controlSize(.small)
                .disabled(!viewModel.daemonConnected)
            }

            if viewModel.reviewKeepsDiffInline, viewModel.activeDiffState != nil {
                ReviewDiffOverlay(viewModel: viewModel)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: WorkbenchMetrics.focusStageMinHeight)
            }

            if viewModel.reviewCells.isEmpty {
                ContentUnavailableView(
                    "No Matrix Captures Yet",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("Run `faber matrix` or click Run Matrix when faberd is connected.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(
                        columns: [
                            GridItem(.adaptive(minimum: WorkbenchMetrics.reviewCellMinWidth), spacing: WorkbenchMetrics.spaceMD),
                        ],
                        spacing: WorkbenchMetrics.spaceMD
                    ) {
                        ForEach(viewModel.reviewCells) { cell in
                            reviewCellCard(cell)
                        }
                    }
                    .padding(.bottom, WorkbenchMetrics.spaceLG)
                }
            }
        }
        .padding(WorkbenchMetrics.spaceLG)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reviewCellCard(_ cell: ReviewScenarioCell) -> some View {
        Button {
            viewModel.previewReviewDiff(cell.id)
        } label: {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                ZStack {
                    if let img = loadPreviewImage(cell: cell) {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        VStack(spacing: WorkbenchMetrics.spaceXS) {
                            Image(systemName: cell.platform.symbolName)
                                .font(.title3)
                                .foregroundStyle(.secondary)
                            Text("Settled Still")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: WorkbenchMetrics.reviewCellPreviewHeight)
                .background(
                    Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                )
                .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))

                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Circle()
                        .fill(cell.passed ? Color.green : Color.red)
                        .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                    Text("\(cell.platform.displayTitle) · \(cell.screenTitle)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Text("\(cell.scenarioName) · \(cell.appearance.displayName)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if cell.findingTag == .eraShift {
                        Text(cell.findingTag.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    } else if let ssim = cell.ssim {
                        Text(String(format: "%.3f", ssim))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(cell.passed ? Color.secondary : Color.red)
                    }
                }
            }
            .padding(WorkbenchMetrics.spaceMD)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
            )
            .overlay {
                RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                    .strokeBorder(
                        cell.passed
                            ? Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity)
                            : Color.red.opacity(WorkbenchMetrics.errorBorderOpacity),
                        lineWidth: WorkbenchMetrics.borderWidth
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open in Focus") {
                viewModel.openReviewCellInDiff(cell.id)
            }
        }
        .help("Split Wipe, Onion-Skin, Heatmap, and Structural Bounds. Use Open in Focus to freeze the capture.")
    }

    private func loadPreviewImage(cell: ReviewScenarioCell) -> NSImage? {
        for candidate in [cell.afterImagePath, cell.beforeImagePath] {
            if let path = candidate, !path.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) {
                return NSImage(data: data)
            }
        }
        return nil
    }
}

/// Split Wipe, Onion-Skin, Heatmap, and Structural Bounds. Review shows it inline. Focus reuses it when a cell is frozen.
struct ReviewDiffOverlay: View {
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        if let diffState = viewModel.activeDiffState {
            diffStage(diffState)
        }
    }

    private func diffStage(_ diffState: DiffComparisonState) -> some View {
        let cell = diffState.cell
        let cellTarget = viewModel.targetState(id: cell.targetId)
        let afterImg = loadImage(path: cell.afterImagePath)
            ?? cellTarget?.lastGoodFrame?.image
            ?? viewModel.focusedTarget?.lastGoodFrame?.image
        let beforeImg = loadImage(path: cell.beforeImagePath)
            ?? cellTarget?.lastGoodFrame?.image
            ?? viewModel.focusedTarget?.lastGoodFrame?.image
        let heatmapImg = loadImage(path: cell.heatmapImagePath)

        return VStack(spacing: 0) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("\(cell.platform.displayTitle) · \(cell.screenTitle) · Diff")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)

                if cell.findingTag == .eraShift {
                    Text(cell.findingTag.rawValue)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
                }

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

                if diffState.mode == .splitWipe {
                    Slider(
                        value: Binding(
                            get: { viewModel.activeDiffState?.splitRatio ?? WorkbenchMetrics.diffDefaultSplit },
                            set: { viewModel.activeDiffState?.splitRatio = $0 }
                        ),
                        in: 0...1
                    )
                    .frame(width: WorkbenchMetrics.diffSliderWidth)
                    .accessibilityLabel("Split Wipe Position")
                } else {
                    Slider(
                        value: Binding(
                            get: { viewModel.activeDiffState?.onionOpacity ?? WorkbenchMetrics.diffDefaultOnionOpacity },
                            set: { viewModel.activeDiffState?.onionOpacity = $0 }
                        ),
                        in: 0...1
                    )
                    .frame(width: WorkbenchMetrics.diffSliderWidth)
                    .accessibilityLabel("Onion Skin Opacity")
                }

                Toggle("Heatmap", isOn: Binding(
                    get: { viewModel.activeDiffState?.showHeatmap ?? false },
                    set: { viewModel.activeDiffState?.showHeatmap = $0 }
                ))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Heatmap (H)")

                Toggle("Bounds", isOn: Binding(
                    get: { viewModel.activeDiffState?.showStructuralBounds ?? false },
                    set: { viewModel.activeDiffState?.showStructuralBounds = $0 }
                ))
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Structural Bounds (B)")

                Spacer(minLength: 0)

                if let ssim = cell.ssim {
                    Text(String(format: "SSIM %.3f", ssim))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(cell.passed ? Color.green : Color.red)
                }

                Button("Close Diff") {
                    viewModel.activeDiffState = nil
                    viewModel.reviewKeepsDiffInline = false
                    viewModel.isLiveFrameHeld = false
                }
                .controlSize(.small)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .frame(height: WorkbenchMetrics.stageHUDHeight)
            .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity))

            Divider()

            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    GeometryReader { proxy in
                        diffCanvas(
                            beforeImg: beforeImg,
                            afterImg: afterImg,
                            heatmapImg: heatmapImg,
                            diffState: diffState,
                            size: proxy.size
                        )
                    }
                }
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
        .clipShape(RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
        .focusable()
        .onKeyPress(phases: .down) { press in
            switch press.characters.lowercased() {
            case "h":
                viewModel.toggleReviewHeatmap()
                return .handled
            case "b":
                viewModel.toggleReviewStructuralBounds()
                return .handled
            default:
                return .ignored
            }
        }
    }

    private func diffCanvas(
        beforeImg: NSImage?,
        afterImg: NSImage?,
        heatmapImg: NSImage?,
        diffState: DiffComparisonState,
        size: CGSize
    ) -> some View {
        let baseSize = (afterImg ?? beforeImg)?.size ?? size
        let fitted = LiveSurfaceCoordinateMapper.aspectFitRect(containerSize: size, imageSize: baseSize)
        let canvasW = max(size.width, 1)
        let canvasH = max(size.height, 1)
        let splitX = canvasW * CGFloat(diffState.splitRatio)
        return ZStack(alignment: .topLeading) {
            if let beforeImg {
                let beforeRect = LiveSurfaceCoordinateMapper.aspectFitRect(containerSize: size, imageSize: beforeImg.size)
                Image(nsImage: beforeImg)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: max(beforeRect.width, 1), height: max(beforeRect.height, 1))
                    .offset(x: beforeRect.minX, y: beforeRect.minY)
                    .frame(width: canvasW, height: canvasH, alignment: .topLeading)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(
                                width: diffState.mode == .splitWipe ? max(0, splitX) : canvasW,
                                height: canvasH
                            )
                    }
            } else {
                Text("Baseline image unavailable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: canvasW, height: canvasH)
            }

            if let afterImg {
                let afterRect = LiveSurfaceCoordinateMapper.aspectFitRect(containerSize: size, imageSize: afterImg.size)
                if diffState.mode == .splitWipe {
                    Image(nsImage: afterImg)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(afterRect.width, 1), height: max(afterRect.height, 1))
                        .offset(x: afterRect.minX, y: afterRect.minY)
                        .frame(width: canvasW, height: canvasH, alignment: .topLeading)
                        .mask(alignment: .trailing) {
                            Rectangle()
                                .frame(width: max(0, canvasW - splitX), height: canvasH)
                        }
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: WorkbenchMetrics.diffDividerWidth, height: canvasH)
                        .offset(x: splitX - WorkbenchMetrics.diffDividerWidth * 0.5, y: 0)
                        .allowsHitTesting(false)
                } else {
                    Image(nsImage: afterImg)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(afterRect.width, 1), height: max(afterRect.height, 1))
                        .offset(x: afterRect.minX, y: afterRect.minY)
                        .frame(width: canvasW, height: canvasH, alignment: .topLeading)
                        .opacity(diffState.onionOpacity)
                }
            }

            if diffState.showHeatmap {
                if let heatmapImg {
                    Image(nsImage: heatmapImg)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(fitted.width, 1), height: max(fitted.height, 1))
                        .offset(x: fitted.minX, y: fitted.minY)
                        .opacity(WorkbenchMetrics.diffHeatmapOpacity)
                        .allowsHitTesting(false)
                } else {
                    Text("Heatmap unavailable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, WorkbenchMetrics.spaceSM)
                        .allowsHitTesting(false)
                }
            }

            if diffState.showStructuralBounds,
               let observation = diffState.cell.observation
                   ?? viewModel.targetState(id: diffState.cell.targetId)?.latestObservation
                   ?? viewModel.focusedTarget?.latestObservation {
                let boundRect = LiveSurfaceCoordinateMapper.aspectFitRect(
                    containerSize: size,
                    imageSize: CGSize(width: observation.frame.clean.px[0], height: observation.frame.clean.px[1])
                )
                ForEach(Array(observation.nodes.enumerated()), id: \.offset) { _, node in
                    let mapped = MediaSocketFrameView.mapNodeRect(node.bounds, observation: observation, into: boundRect)
                    Rectangle()
                        .strokeBorder(
                            diffState.cell.findingTag == .eraShift ? Color.accentColor : Color.cyan,
                            lineWidth: WorkbenchMetrics.borderWidth
                        )
                        .frame(width: max(mapped.width, 1), height: max(mapped.height, 1))
                        .offset(x: mapped.minX, y: mapped.minY)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: canvasW, height: canvasH, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard diffState.mode == .splitWipe else { return }
                    let next = min(max(value.location.x / canvasW, 0), 1)
                    viewModel.activeDiffState?.splitRatio = next
                }
        )
    }

    private func loadImage(path: String?) -> NSImage? {
        guard let path, !path.isEmpty, let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return nil
        }
        return NSImage(data: data)
    }
}
#endif
