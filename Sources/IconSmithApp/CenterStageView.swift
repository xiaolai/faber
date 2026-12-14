import IconSmithCore
import SwiftUI
import UniformTypeIdentifiers

/// Center stage of the permanent 3-column Studio dashboard:
/// Context Wall (`Canvas`, `macOS Dock`, `iOS Home`, `Optical Sizes`),
/// Apple Keyline / Safe-Zone Grid overlay, and clean status footer.
struct CenterStageView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDropTargeted = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            stageHeader
            stageBody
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
        ZStack {
            Picker("Context Mode", selection: $viewModel.contextMode) {
                ForEach(ContextMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: StudioMetrics.toolbarPickerWidth)

            HStack {
                Spacer()
                if viewModel.contextMode == .canvas {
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
        }
        .padding(.top, StudioMetrics.spaceMD)
        .padding(.horizontal, StudioMetrics.spaceXL)
        .padding(.bottom, StudioMetrics.spaceSM)
    }

    // MARK: - Stage Body

    @ViewBuilder
    private var stageBody: some View {
        switch viewModel.contextMode {
        case .canvas:
            canvasStage
        case .macOSDock:
            macOSDockStage
        case .iOSHome:
            iOSHomeStage
        case .opticalSizes:
            opticalSizesStage
        }
    }

    // MARK: - 1. Canvas Stage

    private var canvasStage: some View {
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

    // MARK: - 2. macOS Dock Context Wall

    private var macOSDockStage: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            HStack {
                Toggle("Dark Wallpaper", isOn: $viewModel.dockWallpaperDark)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Text("1:1 macOS Dock Scale (52 pt)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: StudioMetrics.dockWallpaperMaxWidth)

            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous)
                    .fill(dockWallpaperGradient)
                    .overlay(
                        RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 1)
                    )
                    .frame(
                        maxWidth: StudioMetrics.dockWallpaperMaxWidth,
                        minHeight: StudioMetrics.dockWallpaperHeight,
                        maxHeight: StudioMetrics.dockWallpaperHeight
                    )

                dockTray
                    .padding(.bottom, StudioMetrics.spaceXL)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }

    @ViewBuilder
    private var dockTray: some View {
        let iconsRow = HStack(spacing: StudioMetrics.dockIconSpacing) {
            dockNeighborTile(symbol: "face.smiling", topColor: .blue, bottomColor: .cyan)
            dockNeighborTile(symbol: "safari.fill", topColor: .cyan, bottomColor: .blue)
            dockNeighborTile(symbol: "message.fill", topColor: .green, bottomColor: .mint)
            dockLiveAppTile
            dockNeighborTile(symbol: "note.text", topColor: .yellow, bottomColor: .orange)
            dockNeighborTile(symbol: "gearshape.fill", topColor: .gray, bottomColor: .secondary)
        }
        .padding(.horizontal, StudioMetrics.dockTrayHorizontalPadding)
        .padding(.vertical, StudioMetrics.dockTrayVerticalPadding)

        if #available(macOS 26, *), !reduceTransparency {
            iconsRow
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: StudioMetrics.radiusDockTray, style: .continuous))
        } else {
            iconsRow
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: StudioMetrics.radiusDockTray, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: StudioMetrics.radiusDockTray, style: .continuous)
                        .strokeBorder(.separator, lineWidth: 1)
                )
        }
    }

    private var dockLiveAppTile: some View {
        VStack(spacing: StudioMetrics.spaceXS) {
            Group {
                if let cgImage = viewModel.previewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(
                        cornerRadius: StudioMetrics.dockIconSize * StudioMetrics.radiusIOSIconRatio,
                        style: .continuous
                    )
                    .fill(.quaternary)
                    .frame(width: StudioMetrics.dockIconSize, height: StudioMetrics.dockIconSize)
                }
            }
            .frame(width: StudioMetrics.dockTileFrameSize, height: StudioMetrics.dockTileFrameSize)

            Circle()
                .fill(viewModel.dockWallpaperDark ? Color.white.opacity(0.85) : Color.black.opacity(0.65))
                .frame(width: StudioMetrics.dockDotSize, height: StudioMetrics.dockDotSize)
        }
    }

    private func dockNeighborTile(symbol: String, topColor: Color, bottomColor: Color) -> some View {
        let squircleSize = StudioMetrics.dockIconSize
        let cornerRadius = squircleSize * StudioMetrics.radiusIOSIconRatio
        return VStack(spacing: StudioMetrics.spaceXS) {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom))
                    .frame(width: squircleSize, height: squircleSize)
                    .shadow(color: Color.black.opacity(0.22), radius: StudioMetrics.spaceXS, y: StudioMetrics.spaceXS)
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(.white)
            }
            .frame(width: StudioMetrics.dockTileFrameSize, height: StudioMetrics.dockTileFrameSize)

            Circle()
                .fill(Color.clear)
                .frame(width: StudioMetrics.dockDotSize, height: StudioMetrics.dockDotSize)
        }
    }

    private var dockWallpaperGradient: LinearGradient {
        if viewModel.dockWallpaperDark {
            return LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.11, blue: 0.18),
                    Color(red: 0.14, green: 0.18, blue: 0.29),
                    Color(red: 0.06, green: 0.08, blue: 0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(red: 0.76, green: 0.87, blue: 0.98),
                    Color(red: 0.92, green: 0.88, blue: 0.96),
                    Color(red: 0.96, green: 0.93, blue: 0.89),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    // MARK: - 3. iOS Home Screen Context Wall

    private var iOSHomeStage: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            HStack(spacing: StudioMetrics.spaceLG) {
                Toggle("Dark Wallpaper", isOn: $viewModel.iosWallpaperDark)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Toggle("Notification Badge", isOn: $viewModel.showIOSBadge)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Text("iOS 26+ Home Grid")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: StudioMetrics.dockWallpaperMaxWidth)

            ZStack {
                RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous)
                    .fill(iosWallpaperGradient)
                    .overlay(
                        RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous)
                            .strokeBorder(.separator, lineWidth: 1)
                    )
                    .frame(width: StudioMetrics.iosScreenWidth, height: StudioMetrics.iosScreenHeight)

                VStack(spacing: StudioMetrics.iosGridSpacing) {
                    HStack(spacing: StudioMetrics.iosGridSpacing) {
                        iosNeighborIcon(title: "Calendar", symbol: "calendar", color: .red)
                        iosNeighborIcon(title: "Photos", symbol: "photo.fill", color: .orange)
                        iosNeighborIcon(title: "Weather", symbol: "cloud.sun.fill", color: .blue)
                        iosLiveAppIcon
                    }
                    HStack(spacing: StudioMetrics.iosGridSpacing) {
                        iosNeighborIcon(title: "Notes", symbol: "note.text", color: .yellow)
                        iosNeighborIcon(title: "Mail", symbol: "envelope.fill", color: .cyan)
                        iosNeighborIcon(title: "Music", symbol: "music.note", color: .pink)
                        iosNeighborIcon(title: "Files", symbol: "folder.fill", color: .indigo)
                    }
                    Spacer()
                }
                .padding(.top, StudioMetrics.spaceXXL)
                .frame(width: StudioMetrics.iosScreenWidth, height: StudioMetrics.iosScreenHeight)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }

    private var iosLiveAppIcon: some View {
        let size = StudioMetrics.iosIconSize
        let radius = size * StudioMetrics.radiusIOSIconRatio
        return VStack(spacing: StudioMetrics.spaceXS) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let cgImage = viewModel.fullBleedPreviewImage {
                        Image(decorative: cgImage, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Color.secondary.opacity(0.2)
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.24), radius: StudioMetrics.spaceXS, y: StudioMetrics.spaceXS)

                if viewModel.showIOSBadge {
                    Text("3")
                        .font(.system(size: StudioMetrics.iosIconLabelSize, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(width: StudioMetrics.iosBadgeSize, height: StudioMetrics.iosBadgeSize)
                        .background(Color.red, in: Circle())
                        .offset(x: StudioMetrics.iosBadgeOffset, y: -StudioMetrics.iosBadgeOffset)
                }
            }

            Text(viewModel.project.name)
                .font(.system(size: StudioMetrics.iosIconLabelSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(viewModel.iosWallpaperDark ? .white : .primary)
                .frame(width: size)
        }
    }

    private func iosNeighborIcon(title: String, symbol: String, color: Color) -> some View {
        let size = StudioMetrics.iosIconSize
        let radius = size * StudioMetrics.radiusIOSIconRatio
        return VStack(spacing: StudioMetrics.spaceXS) {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(color.gradient)
                    .frame(width: size, height: size)
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(.white)
            }
            .shadow(color: Color.black.opacity(0.20), radius: StudioMetrics.spaceXS, y: StudioMetrics.spaceXS)

            Text(title)
                .font(.system(size: StudioMetrics.iosIconLabelSize, weight: .medium))
                .lineLimit(1)
                .foregroundStyle(viewModel.iosWallpaperDark ? .white : .primary)
                .frame(width: size)
        }
    }

    private var iosWallpaperGradient: LinearGradient {
        if viewModel.iosWallpaperDark {
            return LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.09, blue: 0.16),
                    Color(red: 0.15, green: 0.12, blue: 0.24),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(red: 0.85, green: 0.91, blue: 0.99),
                    Color(red: 0.95, green: 0.92, blue: 0.96),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    // MARK: - 4. Optical Sizes Ladder (Zero Overlap Responsive 2-Row Layout)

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
