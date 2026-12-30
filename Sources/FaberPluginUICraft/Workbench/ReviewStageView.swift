import FaberPluginHostUI
import AppKit
import FaberProtocol
import SwiftUI
import UniformTypeIdentifiers

/// `⌘3` Review Stage Lens:
/// Contact sheet of project-declared scenarios from the latest `faber matrix` / `faber diff` run.
/// Never wakes VMs. Clicking any cell opens Focus frozen on that capture with Diff active.
struct ReviewStageView: View {
    @Bindable var viewModel: WorkbenchViewModel
    @State private var isShowingCompareImporter = false

    var body: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("Scenario Matrix Contact Sheet")
                    .font(.headline)
                Text("(\(viewModel.filteredReviewCells.count)\(viewModel.filteredReviewCells.count == viewModel.reviewCells.count ? "" : "/\(viewModel.reviewCells.count)"))")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)

                if !viewModel.availableReviewTargets.isEmpty {
                    Picker("Target", selection: $viewModel.reviewTargetFilter) {
                        Text("All Targets").tag("")
                        ForEach(viewModel.availableReviewTargets, id: \.self) { tid in
                            Text(viewModel.targetState(id: tid).map { viewModel.targetDisplayTitle(for: $0) } ?? tid).tag(tid)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: WorkbenchMetrics.reviewFilterPickerWidth)
                }

                if !viewModel.availableReviewScenarios.isEmpty {
                    Picker("Scenario", selection: $viewModel.reviewScenarioFilter) {
                        Text("All Scenarios").tag("")
                        ForEach(viewModel.availableReviewScenarios, id: \.self) { sc in
                            Text(sc).tag(sc)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: WorkbenchMetrics.reviewFilterPickerWidth)
                }

                Button {
                    presentComparePNGsPanel()
                } label: {
                    Label("Compare Two PNGs…", systemImage: "photo.on.rectangle")
                }
                .controlSize(.small)
                .disabled(!viewModel.daemonConnected)
                .help(viewModel.daemonConnected ? "Pick two PNG files to run an A/B visual diff" : "Daemon offline — start faberd to diff two PNGs")

                Button {
                    Task { await viewModel.runMatrixFromDaemon() }
                } label: {
                    Label("Run Matrix", systemImage: "square.grid.3x2")
                }
                .controlSize(.small)
                .disabled(!viewModel.daemonConnected)
                .help(viewModel.daemonConnected ? "Run declared matrix captures via faberd" : "Daemon offline — start faberd to run matrix")
            }

            if !viewModel.daemonConnected {
                Label("Daemon offline — start faberd to run matrix captures or compare arbitrary PNGs.", systemImage: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let err = viewModel.reviewError, !err.isEmpty {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Button("Dismiss") {
                        viewModel.reviewError = nil
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceXS)
                .background(Color.red.opacity(WorkbenchMetrics.errorFillOpacity), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
            } else if let message = viewModel.reviewStatusMessage, !message.isEmpty {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Dismiss") {
                        viewModel.reviewStatusMessage = nil
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceXS)
                .background(Color.accentColor.opacity(WorkbenchMetrics.cardFillOpacity), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
            }

            if viewModel.reviewKeepsDiffInline, viewModel.activeDiffState != nil {
                ReviewDiffOverlay(viewModel: viewModel)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: WorkbenchMetrics.focusStageMinHeight)
            }

            if viewModel.filteredReviewCells.isEmpty {
                ContentUnavailableView(
                    viewModel.reviewCells.isEmpty ? "No Matrix Captures Yet" : "No Matching Captures",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text(viewModel.reviewCells.isEmpty
                        ? "Run `faber matrix` or click Run Matrix when faberd is connected."
                        : "Adjust the target or scenario filter to see captures.")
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
                        ForEach(viewModel.filteredReviewCells) { cell in
                            reviewCellCard(cell)
                        }
                    }
                    .padding(.bottom, WorkbenchMetrics.spaceLG)
                }
            }
        }
        .padding(WorkbenchMetrics.spaceLG)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileImporter(
            isPresented: $isShowingCompareImporter,
            allowedContentTypes: [.png],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                guard urls.count == 2 else {
                    if !urls.isEmpty {
                        viewModel.reviewError = "Select exactly two PNG files to compare."
                    }
                    return
                }
                Task { await viewModel.compareTwoPNGs(beforeURL: urls[0], afterURL: urls[1]) }
            case .failure(let error):
                viewModel.reviewError = FaberErrorCatalog.describe(error).summary
            }
        }
    }

    private func reviewCellCard(_ cell: ReviewScenarioCell) -> some View {
        let cardState = Self.evidenceState(for: cell)
        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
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
                                Text("Preview unavailable")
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
                            .fill(statusDotColor(for: cell))
                            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                        Text("\(cellHeaderTitle(cell)) · \(cell.screenTitle)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(Self.displayBadgeLabel(for: cell))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(statusDotColor(for: cell))
                    }

                    HStack(alignment: .top, spacing: WorkbenchMetrics.spaceXS) {
                        Text(cellSubtitle(cell, state: cardState))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if !cardState.isIncomparable && cell.findingTag == .eraShift {
                            Text(cell.findingTag.rawValue)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        } else if !cardState.isIncomparable, let ssim = cell.ssim {
                            Text(String(format: "%.3f", ssim))
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(cardState.isFormallyPassed ? Color.secondary : Color.red)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !cardState.isFormallyPassed && cardState.hasReadableAfter {
                HStack {
                    Spacer(minLength: 0)
                    Button(cardState.isIncomparable ? "Save as Baseline" : "Promote Candidate") {
                        _ = viewModel.saveReviewCellBaseline(cell.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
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
                    Self.cardBorderIsError(cell)
                        ? Color.red.opacity(WorkbenchMetrics.errorBorderOpacity)
                        : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                    lineWidth: WorkbenchMetrics.borderWidth
                )
        }
        .contextMenu {
            Button("Open in Focus") {
                viewModel.openReviewCellInDiff(cell.id)
            }
            let menuState = Self.evidenceState(for: cell)
            if menuState.hasReadableAfter {
                Button(menuState.isIncomparable ? "Save as Baseline" : "Promote Candidate") {
                    _ = viewModel.saveReviewCellBaseline(cell.id)
                }
            }
        }
        .help("Split Wipe, Onion-Skin, Heatmap, and Structural Bounds. Use Open in Focus to freeze the capture.")
    }

    private func cellHeaderTitle(_ cell: ReviewScenarioCell) -> String {
        if let product = cell.browserProduct, !product.isEmpty {
            if let version = cell.browserVersion, !version.isEmpty {
                return "\(product) \(version)"
            }
            return product
        }
        return viewModel.targetState(id: cell.targetId)?.displayTitle ?? cell.platform.displayTitle
    }

    private func cellSubtitle(_ cell: ReviewScenarioCell, state: ReviewEvidenceAvailability.CellEvidenceState) -> String {
        if let reason = state.incomparableReason, !reason.isEmpty {
            return reason.replacingOccurrences(of: "Incomparable: ", with: "")
        }
        return "\(cell.scenarioName) · \(cell.appearance.displayName)"
    }

    static func evidenceState(for cell: ReviewScenarioCell) -> ReviewEvidenceAvailability.CellEvidenceState {
        ReviewEvidenceAvailability.evaluateCell(
            passed: cell.passed,
            evidenceStatus: cell.evidenceStatus,
            incomparableReason: cell.incomparableReason,
            beforeImagePath: cell.beforeImagePath,
            afterImagePath: cell.afterImagePath
        )
    }

    /// A cell is formally PASS only when both A & B captures exist and decode on disk via `ImageIO`,
    /// no incomparable/missing reason is present, evidenceStatus is not capture-only/skipped/incomplete/incomparable,
    /// and `cell.passed` is explicitly `true`.
    static func isFormallyPassed(_ cell: ReviewScenarioCell) -> Bool {
        evidenceState(for: cell).isFormallyPassed
    }

    static func cardBorderIsError(_ cell: ReviewScenarioCell) -> Bool {
        let state = evidenceState(for: cell)
        return !state.isFormallyPassed && !state.isIncomparable
    }

    static func displayBadgeLabel(for cell: ReviewScenarioCell) -> String {
        evidenceState(for: cell).badgeLabel
    }

    private func statusDotColor(for cell: ReviewScenarioCell) -> Color {
        let state = Self.evidenceState(for: cell)
        if state.isFormallyPassed {
            return Color.green
        }
        let status = cell.evidenceStatus?.lowercased() ?? ""
        if status == "observed" {
            return Color.secondary
        }
        if state.isIncomparable {
            return Color.orange
        }
        return Color.red
    }

    private func presentComparePNGsPanel() {
        isShowingCompareImporter = true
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
        // Strict A/B evidence rule: share the exact same ImageIO readability check as cards, summary, and history.
        // NEVER borrow the other side's frame or a recent live frame when Baseline (A) or Candidate (B) is missing.
        let evidenceState = ReviewStageView.evidenceState(for: cell)
        let afterImg = evidenceState.hasReadableAfter ? loadImage(path: cell.afterImagePath) : nil
        let beforeImg = evidenceState.hasReadableBefore ? loadImage(path: cell.beforeImagePath) : nil
        let heatmapImg = loadImage(path: cell.heatmapImagePath)
        let incomparableMessage = Self.incomparableDescription(
            cell: cell,
            hasBefore: evidenceState.hasReadableBefore && beforeImg != nil,
            hasAfter: evidenceState.hasReadableAfter && afterImg != nil
        )

        return VStack(spacing: 0) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("\(diffHeaderTitle(cell)) · \(cell.screenTitle) · Diff")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)

                if incomparableMessage != nil {
                    Text("Incomparable")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(Color.orange.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
                } else if cell.findingTag == .eraShift {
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

                if let ssim = cell.ssim, incomparableMessage == nil, !evidenceState.isIncomparable {
                    Text(String(format: "SSIM %.3f", ssim))
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(evidenceState.isFormallyPassed ? Color.green : Color.red)
                }

                if evidenceState.hasReadableAfter {
                    Button(evidenceState.isIncomparable ? "Save as Baseline" : "Promote Candidate") {
                        _ = viewModel.saveReviewCellBaseline(cell: cell)
                    }
                    .controlSize(.small)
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

            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: WorkbenchMetrics.hairlineWidth)

            if let incomparableMessage {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.orange)
                    Text(incomparableMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceXS)
                .background(Color.orange.opacity(WorkbenchMetrics.cardFillOpacity))
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: WorkbenchMetrics.hairlineWidth)
            }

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

    private func splitDividerOffset(splitX: CGFloat) -> CGFloat {
        splitX - WorkbenchMetrics.diffDividerWidth * 0.5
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
                        .offset(x: splitDividerOffset(splitX: splitX), y: 0)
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
            } else {
                Text("Candidate (B) image unavailable — Incomparable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: canvasW, height: canvasH, alignment: .bottom)
                    .padding(.bottom, WorkbenchMetrics.spaceMD)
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

    private func diffHeaderTitle(_ cell: ReviewScenarioCell) -> String {
        if let product = cell.browserProduct, !product.isEmpty {
            var title = product
            if let version = cell.browserVersion, !version.isEmpty {
                title += " \(version)"
            }
            if let driverVer = cell.driverVersion, !driverVer.isEmpty {
                title += " (driver \(driverVer))"
            }
            return title
        }
        return viewModel.targetState(id: cell.targetId)?.displayTitle ?? cell.platform.displayTitle
    }

    static func incomparableDescription(
        cell: ReviewScenarioCell,
        hasBefore: Bool,
        hasAfter: Bool
    ) -> String? {
        if let explicit = cell.incomparableReason, !explicit.isEmpty {
            return explicit
        }
        if !hasBefore && !hasAfter {
            return "Incomparable: Missing both Baseline (A) and Candidate (B) captures."
        }
        if !hasBefore {
            return "Incomparable: Missing Baseline (A) capture — never borrowing Candidate (B) or recent live frame."
        }
        if !hasAfter {
            return "Incomparable: Missing Candidate (B) capture — never borrowing Baseline (A) or recent live frame."
        }
        return nil
    }

    private func loadImage(path: String?) -> NSImage? {
        guard ReviewEvidenceAvailability.isReadableImage(at: path),
              let path,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path))
        else {
            return nil
        }
        return NSImage(data: data)
    }
}
