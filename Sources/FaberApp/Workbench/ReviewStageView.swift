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
            viewModel.openReviewCellInDiff(cell.id)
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
                    if let ssim = cell.ssim {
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
#endif
