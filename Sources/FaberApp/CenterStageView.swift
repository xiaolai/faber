import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Center stage of the permanent full-height 3-column Studio dashboard:
/// Single unified `StageEnvironmentBar` (Appearance + context pills), pure hero Studio canvas,
/// multi-platform context previews, Optical Sizes Ladder, and clean status footer.
struct CenterStageView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            StageEnvironmentBar(viewModel: viewModel)
                .padding(.top, StudioMetrics.trafficLightClearance)
                .zIndex(1)

            stageBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .contentShape(Rectangle())
                .scrollEdgeEffectStyle(.none, for: .top)

            statusFooter
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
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

    // MARK: - Stage Body

    @ViewBuilder
    private var stageBody: some View {
        switch viewModel.contextMode {
        case .studio:
            studioStage
        case .macOS:
            MacOSContextView(viewModel: viewModel)
        case .windows:
            WindowsContextView(viewModel: viewModel)
        case .linux:
            LinuxContextView(viewModel: viewModel)
        case .iOS:
            IOSContextView(viewModel: viewModel)
        case .android:
            AndroidHarmonyContextView(viewModel: viewModel)
        case .web:
            WebContextView(viewModel: viewModel)
        case .optical:
            opticalSizesStage
        }
    }

    // MARK: - 1. Studio Stage (Pure Gallery Hero App Icon)

    private var studioStage: some View {
        let heroSize = StudioMetrics.canvasHeroSquircleSize
        let heroShape = RoundedRectangle(
            cornerRadius: heroSize * StudioMetrics.radiusIOSIconRatio,
            style: .continuous
        )

        return VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            ZStack {
                if let cgImage = viewModel.studioPreviewImage {
                    let heroImage = Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: heroSize, height: heroSize)

                    Group {
                        if viewModel.usedNativeIctool {
                            heroImage
                        } else {
                            heroImage
                                .clipShape(heroShape)
                                .overlay(
                                    heroShape.strokeBorder(
                                        Color.primary.opacity(StudioMetrics.studioHeroHairlineOpacity),
                                        lineWidth: StudioMetrics.studioHeroHairlineWidth
                                    )
                                )
                        }
                    }
                    .shadow(
                        color: Color.black.opacity(StudioMetrics.studioHeroShadowOpacity),
                        radius: StudioMetrics.studioHeroShadowRadius,
                        y: StudioMetrics.studioHeroShadowOffsetY
                    )
                } else {
                    heroShape
                        .fill(.quaternary)
                        .frame(width: heroSize, height: heroSize)
                }

                if viewModel.showKeylineGrid {
                    AppleKeylineGridOverlay()
                        .frame(width: heroSize, height: heroSize)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: StudioMetrics.spaceMD) {
                Label("Canvas & Live Dock Synced", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("•")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Text("\(viewModel.selectedAppearance.displayName) Appearance")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }

    // MARK: - 8. Optical Sizes Ladder (App Icon 16–512px + Tray Icon 16–32px)

    private var opticalSizesStage: some View {
        ScrollView(.vertical) {
            VStack(alignment: .center, spacing: StudioMetrics.spaceXXL) {
                HStack {
                    Text("Optical Legibility Ladder (16px – 512px)")
                        .font(.headline)
                    Spacer()
                }

                HStack(alignment: .bottom, spacing: StudioMetrics.spaceXXL) {
                    ForEach(StudioMetrics.opticalSmallSizes, id: \.self) { px in
                        opticalSizeTile(pixelSize: px, displaySize: CGFloat(px))
                    }
                }
                .frame(maxWidth: .infinity)

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: StudioMetrics.spaceXXL) {
                        ForEach(StudioMetrics.opticalLargeSizes, id: \.self) { px in
                            opticalSizeTile(
                                pixelSize: px,
                                displaySize: px >= StudioMetrics.opticalLargeThreshold
                                    ? StudioMetrics.opticalLargeDisplay512
                                    : StudioMetrics.opticalLargeDisplay256
                            )
                        }
                    }

                    VStack(spacing: StudioMetrics.spaceXXL) {
                        ForEach(StudioMetrics.opticalLargeSizes, id: \.self) { px in
                            opticalSizeTile(
                                pixelSize: px,
                                displaySize: px >= StudioMetrics.opticalLargeThreshold
                                    ? StudioMetrics.opticalLargeDisplay512
                                    : StudioMetrics.opticalLargeDisplay256
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                HStack {
                    Text("Tray & Symbolic Crispness Ladder (16px – 32px)")
                        .font(.headline)
                    Spacer()
                    Text(viewModel.trayOpticalSummary)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, StudioMetrics.spaceSM)
                        .padding(.vertical, StudioMetrics.spaceXS)
                        .background(
                            .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
                            in: Capsule()
                        )
                }

                HStack(alignment: .bottom, spacing: StudioMetrics.spaceLG) {
                    ForEach(StudioMetrics.trayOpticalSizes, id: \.self) { px in
                        trayOpticalTile(pixelSize: px)
                    }
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: StudioMetrics.spaceLG) {
                    androidNotifyOpticalCard
                    windowsDualTrayOpticalCard
                }
                .frame(maxWidth: .infinity)
            }
            .padding(StudioMetrics.spaceXXL)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func opticalSizeTile(pixelSize: Int, displaySize: CGFloat) -> some View {
        let tileShape = RoundedRectangle(
            cornerRadius: displaySize * StudioMetrics.radiusIOSIconRatio,
            style: .continuous
        )

        return VStack(spacing: StudioMetrics.spaceSM) {
            if let cgImage = viewModel.studioPreviewImage {
                let tileImage = Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: displaySize, height: displaySize)

                Group {
                    if viewModel.usedNativeIctool {
                        tileImage
                    } else {
                        tileImage.clipShape(tileShape)
                    }
                }
                .shadow(
                    color: Color.black.opacity(
                        pixelSize >= StudioMetrics.opticalShadowThresholdPx
                            ? StudioMetrics.opticalTileShadowOpacity
                            : 0
                    ),
                    radius: StudioMetrics.opticalTileShadowRadius,
                    y: StudioMetrics.opticalTileShadowOffsetY
                )
            } else {
                tileShape
                    .fill(.quaternary)
                    .frame(width: displaySize, height: displaySize)
            }

            Text("\(pixelSize)×\(pixelSize) px")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: StudioMetrics.opticalTileMinWidth)
        .padding(StudioMetrics.spaceMD)
        .background(
            .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD)
        )
    }

    private func trayOpticalTile(pixelSize: Int) -> some View {
        let displaySize = CGFloat(pixelSize)
        return VStack(spacing: StudioMetrics.spaceSM) {
            HStack(spacing: StudioMetrics.spaceXS) {
                if let light = viewModel.trayPreviewLight {
                    Image(decorative: light, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: displaySize, height: displaySize)
                        .padding(StudioMetrics.spaceXS)
                        .background(
                            Color(nsColor: .textBackgroundColor),
                            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                        )
                }
                if let dark = viewModel.trayPreviewDark {
                    Image(decorative: dark, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: displaySize, height: displaySize)
                        .padding(StudioMetrics.spaceXS)
                        .background(
                            Color.black.opacity(StudioMetrics.stageSwatchDarkOpacity),
                            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                        )
                }
            }

            Text("\(pixelSize)×\(pixelSize) px")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: StudioMetrics.trayOpticalTileMinWidth)
        .padding(StudioMetrics.spaceMD)
        .background(
            .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD)
        )
    }

    private var androidNotifyOpticalCard: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            HStack(spacing: StudioMetrics.spaceXS) {
                notifyOpticalSwatch(isDark: false)
                notifyOpticalSwatch(isDark: true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Android 24 dp Notification")
                    .font(.caption.weight(.semibold))
                Text("ic_stat_notify.png · monochrome")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(StudioMetrics.spaceMD)
        .background(
            .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD)
        )
    }

    private func notifyOpticalSwatch(isDark: Bool) -> some View {
        Group {
            if let img = viewModel.androidNotifyPreviewImage {
                Image(decorative: img, scale: 1.0)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(isDark ? Color.white : Color.black)
                    .frame(width: 20, height: 20)
            } else {
                Image(systemName: "bell.fill")
                    .foregroundStyle(isDark ? Color.white : Color.black)
            }
        }
        .frame(width: 30, height: 30)
        .background(
            isDark ? Color.black.opacity(StudioMetrics.stageSwatchDarkOpacity) : Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
        )
    }

    private var windowsDualTrayOpticalCard: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            HStack(spacing: StudioMetrics.spaceXS) {
                if let light = viewModel.trayPreviewLight {
                    Image(decorative: light, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                        .frame(width: 30, height: 30)
                        .background(
                            Color(nsColor: .textBackgroundColor),
                            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                        )
                }
                if let dark = viewModel.trayPreviewDark {
                    Image(decorative: dark, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                        .frame(width: 30, height: 30)
                        .background(
                            Color.black.opacity(StudioMetrics.stageSwatchDarkOpacity),
                            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
                        )
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Windows 16 px Dual Tray")
                    .font(.caption.weight(.semibold))
                Text("tray-light.ico · tray-dark.ico")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(StudioMetrics.spaceMD)
        .background(
            .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD)
        )
    }

    // MARK: - Footer Status Bar

    private var statusFooter: some View {
        HStack(spacing: StudioMetrics.spaceSM) {
            if let error = viewModel.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(error)
                    .font(.caption)
                    .lineLimit(1)
                Button("Dismiss") {
                    viewModel.errorMessage = nil
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            } else if let status = viewModel.statusMessage {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: StudioMetrics.spaceSM) {
                Circle()
                    .fill(viewModel.isIctoolSynced ? Color.green : Color.orange)
                    .frame(width: StudioMetrics.statusDotSize, height: StudioMetrics.statusDotSize)
                Text(viewModel.syncBadgeTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, StudioMetrics.spaceLG)
        .padding(.vertical, StudioMetrics.spaceMD)
    }

    // MARK: - Drop Helper

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in
                        viewModel.importForeground(from: url)
                    }
                }
            }
        }
        return accepted
    }
}

/// Apple HIG Keyline / Safe-Zone Grid overlay (`68%` optical circle, `80%` safe zone,
/// continuous edge-to-edge squircle frame, and center crosshairs).
struct AppleKeylineGridOverlay: View {
    var body: some View {
        Canvas { context, size in
            let boxSize = min(size.width, size.height)
            let squircleRect = CGRect(
                x: (size.width - boxSize) * 0.5,
                y: (size.height - boxSize) * 0.5,
                width: boxSize,
                height: boxSize
            )

            let squirclePath = Path(IconCompositor.makeAppleSquirclePath(in: squircleRect))
            context.stroke(
                squirclePath,
                with: .color(Color.cyan.opacity(StudioMetrics.stageKeylineSquircleOpacity)),
                lineWidth: 1
            )

            let safeSize = boxSize * StudioMetrics.canvasKeylineSafeRatio
            let safeOriginX = (size.width - safeSize) * 0.5
            let safeOriginY = (size.height - safeSize) * 0.5
            let safeRect = CGRect(x: safeOriginX, y: safeOriginY, width: safeSize, height: safeSize)
            context.stroke(
                Path(roundedRect: safeRect, cornerRadius: safeSize * StudioMetrics.radiusIOSIconRatio),
                with: .color(Color.orange.opacity(StudioMetrics.stageKeylineSafeOpacity)),
                style: StrokeStyle(
                    lineWidth: 1,
                    dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                )
            )

            let circleSize = boxSize * StudioMetrics.canvasKeylineCircleRatio
            let circleOriginX = (size.width - circleSize) * 0.5
            let circleOriginY = (size.height - circleSize) * 0.5
            let circleRect = CGRect(x: circleOriginX, y: circleOriginY, width: circleSize, height: circleSize)
            context.stroke(
                Path(ellipseIn: circleRect),
                with: .color(Color.accentColor.opacity(StudioMetrics.stageKeylineCircleOpacity)),
                lineWidth: 1
            )

            var crosshairs = Path()
            crosshairs.move(to: CGPoint(x: squircleRect.midX, y: squircleRect.minY))
            crosshairs.addLine(to: CGPoint(x: squircleRect.midX, y: squircleRect.maxY))
            crosshairs.move(to: CGPoint(x: squircleRect.minX, y: squircleRect.midY))
            crosshairs.addLine(to: CGPoint(x: squircleRect.maxX, y: squircleRect.midY))
            context.stroke(
                crosshairs,
                with: .color(Color.primary.opacity(StudioMetrics.stageKeylineCrosshairOpacity)),
                style: StrokeStyle(
                    lineWidth: 0.5,
                    dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                )
            )
        }
    }
}
