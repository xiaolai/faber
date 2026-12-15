import FaberCore
import SwiftUI
import UniformTypeIdentifiers

/// Center stage of the permanent full-height 3-column Studio dashboard:
/// 8-mode Context Navigator (`Studio`, `macOS`, `Windows`, `Linux`, `iOS`, `Android`, `Web`, `Optical`),
/// Apple Keyline / Safe-Zone Grid overlay, Tray preview strip, and clean status footer.
struct CenterStageView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            stageHeader
                .zIndex(10)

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
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG))
                    .padding(StudioMetrics.spaceMD)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Stage Header

    private var stageHeader: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Spacer(minLength: 0)

            ContextNavigatorBar(viewModel: viewModel)

            Spacer(minLength: 0)

            if viewModel.contextMode == .studio {
                Button {
                    viewModel.showKeylineGrid.toggle()
                } label: {
                    Label(
                        "Grid",
                        systemImage: viewModel.showKeylineGrid ? "grid.circle.fill" : "grid.circle"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Toggle Apple Keyline / Safe-Zone Grid (⌘G)")
            }
        }
        .padding(.top, StudioMetrics.trafficLightClearance)
        .padding(.horizontal, StudioMetrics.spaceXL)
        .padding(.bottom, StudioMetrics.spaceSM)
        .background(Color(nsColor: .textBackgroundColor))
        .contentShape(Rectangle())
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

    // MARK: - 1. Studio Stage (Hero App Icon + Tray Live Strip)

    private var studioStage: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            ZStack {
                if let cgImage = viewModel.previewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: StudioMetrics.canvasHeroSize, height: StudioMetrics.canvasHeroSize)
                } else {
                    RoundedRectangle(cornerRadius: StudioMetrics.radiusXL)
                        .fill(.quaternary)
                        .frame(width: StudioMetrics.canvasHeroSize, height: StudioMetrics.canvasHeroSize)
                }

                if viewModel.showKeylineGrid {
                    AppleKeylineGridOverlay()
                        .frame(width: StudioMetrics.canvasHeroSize, height: StudioMetrics.canvasHeroSize)
                        .allowsHitTesting(false)
                }
            }

            trayLivePreviewStrip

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

    private var trayLivePreviewStrip: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Text("Tray / Menu Bar")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            trayBadgeSwatch(
                image: viewModel.trayPreviewLight,
                size: StudioMetrics.trayPreview18Size,
                isDarkSurface: false,
                caption: "18 pt Light"
            )

            trayBadgeSwatch(
                image: viewModel.trayPreviewDark,
                size: StudioMetrics.trayPreview18Size,
                isDarkSurface: true,
                caption: "18 pt Dark"
            )

            trayBadgeSwatch(
                image: viewModel.trayPreviewLight,
                size: StudioMetrics.trayLoupeSize,
                isDarkSurface: false,
                caption: "2× Loupe"
            )
        }
        .padding(.horizontal, StudioMetrics.spaceMD)
        .padding(.vertical, StudioMetrics.spaceSM)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous))
    }

    private func trayBadgeSwatch(
        image: CGImage?,
        size: CGFloat,
        isDarkSurface: Bool,
        caption: String
    ) -> some View {
        HStack(spacing: StudioMetrics.spaceXS) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "menubar.rectangle")
                        .foregroundStyle(isDarkSurface ? Color.white : Color.primary)
                }
            }
            .frame(width: size, height: size)
            .padding(StudioMetrics.spaceXS)
            .background(
                isDarkSurface ? Color.black.opacity(0.84) : Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
                    .strokeBorder(.separator, lineWidth: 0.5)
            )

            Text(caption)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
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

                // Row 1: 16, 32, 64, 128 px
                HStack(alignment: .bottom, spacing: StudioMetrics.spaceXXL) {
                    ForEach(StudioMetrics.opticalSmallSizes, id: \.self) { px in
                        opticalSizeTile(pixelSize: px, displaySize: CGFloat(px))
                    }
                }
                .frame(maxWidth: .infinity)

                // Row 2: 256 and 512 px — side-by-side when space allows, stacked cleanly if narrowed.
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

                // Row 3: Tray / Menu Bar / Symbolic Crispness Ladder (16, 18, 22, 24, 32 px)
                HStack {
                    Text("Tray & Symbolic Crispness Ladder (16px – 32px)")
                        .font(.headline)
                    Spacer()
                }

                HStack(alignment: .bottom, spacing: StudioMetrics.spaceLG) {
                    ForEach(StudioMetrics.trayOpticalSizes, id: \.self) { px in
                        trayOpticalTile(pixelSize: px)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(StudioMetrics.spaceXXL)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func opticalSizeTile(pixelSize: Int, displaySize: CGFloat) -> some View {
        VStack(spacing: StudioMetrics.spaceSM) {
            if let cgImage = viewModel.previewImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: displaySize, height: displaySize)
            } else {
                RoundedRectangle(cornerRadius: StudioMetrics.radiusSM)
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
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD))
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
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM))
                }
                if let dark = viewModel.trayPreviewDark {
                    Image(decorative: dark, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: displaySize, height: displaySize)
                        .padding(StudioMetrics.spaceXS)
                        .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM))
                }
            }

            Text("\(pixelSize)×\(pixelSize) px")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: StudioMetrics.trayOpticalTileMinWidth)
        .padding(StudioMetrics.spaceMD)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD))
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
/// continuous `824×824` squircle frame, and center crosshairs).
struct AppleKeylineGridOverlay: View {
    var body: some View {
        Canvas { context, size in
            let inset = size.width * StudioMetrics.canvasSquircleInsetRatio
            let boxSize = size.width * StudioMetrics.canvasSquircleBoxRatio
            let squircleRect = CGRect(x: inset, y: inset, width: boxSize, height: boxSize)

            // 1. Continuous Apple squircle perimeter
            let squirclePath = Path(IconCompositor.makeAppleSquirclePath(in: squircleRect))
            context.stroke(
                squirclePath,
                with: .color(Color.cyan.opacity(0.75)),
                lineWidth: 1
            )

            // 2. 80% safe-zone square inside squircle
            let safeSize = boxSize * StudioMetrics.canvasKeylineSafeRatio
            let safeOrigin = (size.width - safeSize) * 0.5
            let safeRect = CGRect(x: safeOrigin, y: safeOrigin, width: safeSize, height: safeSize)
            context.stroke(
                Path(roundedRect: safeRect, cornerRadius: safeSize * StudioMetrics.radiusIOSIconRatio),
                with: .color(Color.orange.opacity(0.8)),
                style: StrokeStyle(
                    lineWidth: 1,
                    dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                )
            )

            // 3. 68% optical keyline circle
            let circleSize = boxSize * StudioMetrics.canvasKeylineCircleRatio
            let circleOrigin = (size.width - circleSize) * 0.5
            let circleRect = CGRect(x: circleOrigin, y: circleOrigin, width: circleSize, height: circleSize)
            context.stroke(
                Path(ellipseIn: circleRect),
                with: .color(Color.accentColor.opacity(0.85)),
                lineWidth: 1
            )

            // 4. Center crosshairs
            var crosshairs = Path()
            crosshairs.move(to: CGPoint(x: size.width * 0.5, y: inset))
            crosshairs.addLine(to: CGPoint(x: size.width * 0.5, y: size.height - inset))
            crosshairs.move(to: CGPoint(x: inset, y: size.height * 0.5))
            crosshairs.addLine(to: CGPoint(x: size.width - inset, y: size.height * 0.5))
            context.stroke(
                crosshairs,
                with: .color(Color.primary.opacity(0.25)),
                style: StrokeStyle(
                    lineWidth: 0.5,
                    dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                )
            )
        }
    }
}
