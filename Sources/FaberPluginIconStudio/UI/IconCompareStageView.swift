import FaberIconCore
import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Multi-icon side-by-side comparison stage (`⌘9`) in Icon Studio.
/// Supports unlimited comparison tiles (4, 6, 8, 12+ icons) in a responsive adaptive grid
/// with synchronized OS mask, backdrop, keylines, layout density, pinning, and multi-file drag-and-drop.
struct IconCompareStageView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDropTargeted = false

    private var orderedItems: [IconCompareItem] {
        viewModel.orderedComparisonItems
    }

    private var pinnedCount: Int {
        orderedItems.filter(\.isPinned).count
    }

    private var hasUnpinnedItems: Bool {
        orderedItems.contains { !$0.isPinned }
    }

    private var gridColumns: [GridItem] {
        [
            GridItem(
                .adaptive(minimum: viewModel.compareDensity.minColumnWidth),
                spacing: StudioMetrics.spaceMD
            )
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            compareActionBar
                .padding(.horizontal, StudioMetrics.spaceXL)
                .padding(.top, StudioMetrics.spaceMD)
                .padding(.bottom, StudioMetrics.spaceSM)

            ScrollView(.vertical) {
                LazyVGrid(columns: gridColumns, spacing: StudioMetrics.spaceMD) {
                    ForEach(orderedItems) { item in
                        compareTileCard(item)
                    }
                }
                .padding(.horizontal, StudioMetrics.spaceXL)
                .padding(.vertical, StudioMetrics.spaceMD)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if viewModel.comparisonItems.isEmpty {
                _ = viewModel.loadComparisonBoardState()
            } else {
                viewModel.ensureLiveComparisonItem()
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedComparisonFiles(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: StudioMetrics.radiusLG)
                    .strokeBorder(Color.accentColor, lineWidth: StudioMetrics.stageDropBorderLineWidth)
                    .background(
                        Color.accentColor.opacity(StudioMetrics.stageDropFillOpacity),
                        in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG)
                    )
                    .padding(StudioMetrics.spaceMD)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Action Bar

    private var compareActionBar: some View {
        HStack(spacing: StudioMetrics.spaceSM) {
            HStack(spacing: StudioMetrics.spaceXS) {
                Text("\(orderedItems.count) icon\(orderedItems.count == 1 ? "" : "s")")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)

                if pinnedCount > 0 {
                    Text("· \(pinnedCount) pinned")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, StudioMetrics.spaceSM)
            .padding(.vertical, StudioMetrics.spaceXS)
            .background(
                .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
                in: Capsule()
            )

            Text("Drop multiple PNG/JPG/ICNS files to compare side-by-side")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Spacer(minLength: StudioMetrics.spaceXS)

            Button {
                viewModel.captureComparisonSnapshot()
            } label: {
                Label("Snapshot", systemImage: "camera.aperture")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Capture current live icon as a comparison snapshot")

            Button {
                viewModel.isImportingComparisonIcons = true
            } label: {
                Label("Add Icons…", systemImage: "plus.rectangle.on.rectangle")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Import multiple icons into the comparison grid")

            if !viewModel.discoveredProjectIcons.isEmpty {
                Button {
                    _ = viewModel.addAllDiscoveredProjectIconsToCompare()
                } label: {
                    Label("Project Icons", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Add all \(viewModel.discoveredProjectIcons.count) discovered project icons to Compare")
            }

            if hasUnpinnedItems {
                Button {
                    viewModel.clearUnpinnedComparisonItems()
                } label: {
                    Image(systemName: "trash")
                        .accessibilityLabel("Clear Unpinned Icons")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Remove all unpinned comparison icons")
            }
        }
    }

    // MARK: - Comparison Tile Card

    private func compareTileCard(_ item: IconCompareItem) -> some View {
        let isSelected = viewModel.selectedCompareItemID == item.id
        let iconSize = viewModel.compareDensity.iconSize
        let platform = viewModel.selectedMaskPlatform
        let maskShape = PlatformMaskShape(platform: platform)
        let cgImage = viewModel.comparisonImage(for: item)

        return VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
            HStack(spacing: StudioMetrics.spaceXS) {
                if item.source.isLiveStudio {
                    Text("LIVE")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, StudioMetrics.spaceSMTight)
                        .padding(.vertical, StudioMetrics.spaceXXS)
                        .background(
                            Color.accentColor.opacity(StudioMetrics.stageSelectionFillOpacity),
                            in: Capsule()
                        )
                }

                Spacer(minLength: 0)

                Button {
                    viewModel.togglePinComparisonItem(item.id)
                } label: {
                    Image(systemName: item.isPinned ? "pin.fill" : "pin")
                        .font(.caption2)
                        .foregroundStyle(item.isPinned ? Color.accentColor : .secondary)
                        .frame(width: StudioMetrics.controlIconWidth, height: StudioMetrics.controlIconWidth)
                        .contentShape(Rectangle())
                        .accessibilityLabel(item.isPinned ? "Unpin \(item.title)" : "Pin \(item.title)")
                }
                .buttonStyle(.plain)
                .help(item.isPinned ? "Unpin from front" : "Pin to front")

                if !item.source.isLiveStudio {
                    Button {
                        viewModel.removeComparisonItem(item.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: StudioMetrics.controlIconWidth, height: StudioMetrics.controlIconWidth)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Remove \(item.title)")
                    }
                    .buttonStyle(.plain)
                    .help("Remove from comparison")
                }
            }

            ZStack {
                tileBackdrop

                if let cgImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: iconSize, height: iconSize)
                        .clipShape(maskShape)
                        .overlay(
                            maskShape.stroke(
                                Color.primary.opacity(StudioMetrics.studioHeroHairlineOpacity),
                                lineWidth: StudioMetrics.studioHeroHairlineWidth
                            )
                        )
                        .shadow(
                            color: Color.black.opacity(StudioMetrics.opticalTileShadowOpacity),
                            radius: StudioMetrics.opticalTileShadowRadius,
                            y: StudioMetrics.opticalTileShadowOffsetY
                        )
                } else {
                    maskShape
                        .fill(.quaternary)
                        .frame(width: iconSize, height: iconSize)
                }

                if viewModel.showKeylineGrid {
                    tileKeylineOverlay(size: iconSize)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: matFrameHeight(for: iconSize))
            .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(StudioMetrics.studioMatBorderOpacity),
                        lineWidth: 1
                    )
            )

            VStack(alignment: .leading, spacing: StudioMetrics.spaceXXS) {
                Text(item.title)
                    .font(.callout.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: StudioMetrics.spaceXS) {
                    Text(item.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: StudioMetrics.spaceXXS)

                    Text(item.pixelDimensions)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(StudioMetrics.compareCardPadding)
        .background(
            Color.primary.opacity(StudioMetrics.compareCardFillOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
                .strokeBorder(
                    isSelected
                        ? Color.accentColor
                        : Color.primary.opacity(StudioMetrics.compareCardBorderOpacity),
                    lineWidth: isSelected ? StudioMetrics.compareCardSelectedBorderWidth : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            viewModel.selectedCompareItemID = item.id
        }
        .contextMenu {
            Button(item.isPinned ? "Unpin" : "Pin to Front") {
                viewModel.togglePinComparisonItem(item.id)
            }

            if item.source.canOpenInStudio {
                Button("Open in Studio") {
                    viewModel.loadComparisonItemIntoStudio(item.id)
                }
            }

            if !item.source.isLiveStudio {
                Divider()

                Button("Remove", role: .destructive) {
                    viewModel.removeComparisonItem(item.id)
                }
            }
        }
    }

    @ViewBuilder
    private var tileBackdrop: some View {
        switch viewModel.compareBackdrop {
        case .checkerboard:
            TransparencyCheckerboardView()
        case .light:
            Color(red: 0.96, green: 0.96, blue: 0.97)
        case .dark:
            Color.black.opacity(StudioMetrics.stageSwatchDarkOpacity)
        case .wallpaper:
            if let wp = WallpaperProvider.shared.image(
                for: viewModel.selectedAppearance == .dark ? .macOSDark : .macOSLight
            ) {
                Image(decorative: wp, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Color.black.opacity(StudioMetrics.stageSwatchDarkOpacity)
            }
        }
    }

    private func matFrameHeight(for size: CGFloat) -> CGFloat {
        size + StudioMetrics.compareMatInset * 2
    }

    private func scaledCornerRadius(for size: CGFloat) -> CGFloat {
        size * StudioMetrics.radiusIOSIconRatio
    }

    private func scaledSafeSize(for size: CGFloat) -> CGFloat {
        size * StudioMetrics.canvasKeylineSafeRatio
    }

    private func scaledCircleSize(for size: CGFloat) -> CGFloat {
        size * StudioMetrics.canvasKeylineCircleRatio
    }

    private func tileKeylineOverlay(size: CGFloat) -> some View {
        let safeSize = scaledSafeSize(for: size)
        let circleSize = scaledCircleSize(for: size)
        return ZStack {
            RoundedRectangle(
                cornerRadius: scaledCornerRadius(for: size),
                style: .continuous
            )
            .stroke(
                Color.accentColor.opacity(StudioMetrics.stageKeylineSafeOpacity),
                style: StrokeStyle(
                    lineWidth: 1,
                    dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                )
            )
            .frame(width: safeSize, height: safeSize)

            Circle()
                .stroke(
                    Color.orange.opacity(StudioMetrics.stageKeylineCircleOpacity),
                    lineWidth: 1
                )
                .frame(width: circleSize, height: circleSize)
        }
    }

    // MARK: - Multi-File Drop Helper

    private func handleDroppedComparisonFiles(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    _ = viewModel.addComparisonIcons(from: [url])
                }
            }
        }
        return accepted
    }
}
