import FaberIconCore
import FaberCore
import SwiftUI

/// SwiftUI `Shape` wrapping `IconCompositor.makePlatformMaskPath(for:in:flippedForUI: true)`
/// so OS mask rendering in `FullBleedMaskInspectorView` stays geometry-identical to `FaberCore`.
struct PlatformMaskShape: Shape, Sendable {
    let platform: FullBleedMaskPlatform

    func path(in rect: CGRect) -> Path {
        Path(IconCompositor.makePlatformMaskPath(for: platform, in: rect, flippedForUI: true))
    }
}

/// Pure declarative SwiftUI Full-Bleed → OS Mask Inspector for the Studio stage (Decision `#210`).
/// Exposes interactive **OS Masked**, **Split Wipe**, and **X-Ray Bleed** inspection modes,
/// live platform mask switching across Apple/Android/HarmonyOS/Windows/Web,
/// HIG safe-zone keylines, and optical ink / bleed-margin telemetry.
struct FullBleedMaskInspectorView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        let heroSize = StudioMetrics.canvasHeroSquircleSize
        let platform = viewModel.selectedMaskPlatform

        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer(minLength: 0)

            VStack(spacing: StudioMetrics.spaceSM) {
                if viewModel.maskInspectionMode == .splitWipe {
                    splitWipeHeaderRow(heroSize: heroSize, platform: platform)
                }

                ZStack {
                    switch viewModel.maskInspectionMode {
                    case .osMasked:
                        osMaskedStage(heroSize: heroSize, platform: platform)
                    case .splitWipe:
                        splitWipeStage(heroSize: heroSize, platform: platform)
                    case .xRayBleed:
                        xRayBleedStage(heroSize: heroSize, platform: platform)
                    }

                    if viewModel.showKeylineGrid {
                        safeZoneOverlay(for: platform)
                            .frame(width: heroSize, height: heroSize)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: heroSize, height: heroSize)
                .padding(StudioMetrics.studioMatPadding)
                .background {
                    studioMatBackdrop
                }
            }

            telemetryReadout(for: platform)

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

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }

    // MARK: - Studio Mat & Split Header

    private var studioMatBackdrop: some View {
        let shape = RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous)
        return TransparencyCheckerboardView()
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    Color.primary.opacity(StudioMetrics.studioMatBorderOpacity),
                    lineWidth: 1
                )
            )
    }

    private func splitWipeHeaderRow(heroSize: CGFloat, platform: FullBleedMaskPlatform) -> some View {
        let ratio = viewModel.maskSplitWipePosition
        let splitPercent = Int((ratio * 100.0).rounded())
        let leftOpacity = ratio < StudioMetrics.splitWipeBadgeEdgeFadeThreshold
            ? StudioMetrics.splitWipeBadgeDimmedOpacity
            : 1.0
        let rightOpacity = (1.0 - ratio) < StudioMetrics.splitWipeBadgeEdgeFadeThreshold
            ? StudioMetrics.splitWipeBadgeDimmedOpacity
            : 1.0

        return HStack(spacing: StudioMetrics.spaceSM) {
            splitBadgeLabel("Full-Bleed")
                .opacity(leftOpacity)

            Spacer(minLength: StudioMetrics.spaceXS)

            Text("\(splitPercent)%")
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Spacer(minLength: StudioMetrics.spaceXS)

            splitBadgeLabel(maskEdgeLabel(for: platform))
                .opacity(rightOpacity)
        }
        .frame(width: splitRowWidth(for: heroSize))
        .allowsHitTesting(false)
    }

    private func splitRowWidth(for size: CGFloat) -> CGFloat {
        size + StudioMetrics.studioMatPadding * 2
    }

    private func extendedHitWidth(for size: CGFloat) -> CGFloat {
        size + StudioMetrics.controlIconWidth
    }

    private func maskEdgeLabel(for platform: FullBleedMaskPlatform) -> String {
        switch platform {
        case .appleSquircle:
            return "Apple Squircle"
        default:
            return platform.shortLabel
        }
    }

    private func platformTarget(for platform: FullBleedMaskPlatform) -> PlatformTarget {
        switch platform {
        case .appleSquircle:
            return .apple
        case .androidCircle, .androidSquircle, .androidRoundedSquare, .androidTeardrop:
            return .android
        case .harmonyOS:
            return .harmony
        case .windowsUnplated:
            return .windows
        case .webMaskable:
            return .web
        }
    }

    // MARK: - 1. OS Masked Mode

    @ViewBuilder
    private func osMaskedStage(heroSize: CGFloat, platform: FullBleedMaskPlatform) -> some View {
        let maskShape = PlatformMaskShape(platform: platform)

        if let maskedView = renderedMaskedIcon(heroSize: heroSize, platform: platform, maskShape: maskShape) {
            maskedView
                .shadow(
                    color: Color.black.opacity(StudioMetrics.studioHeroShadowOpacity),
                    radius: StudioMetrics.studioHeroShadowRadius,
                    y: StudioMetrics.studioHeroShadowOffsetY
                )
        } else {
            maskShape
                .fill(.quaternary)
                .frame(width: heroSize, height: heroSize)
        }
    }

    // MARK: - 2. Draggable Split Wipe Mode

    @ViewBuilder
    private func splitWipeStage(heroSize: CGFloat, platform: FullBleedMaskPlatform) -> some View {
        let maskShape = PlatformMaskShape(platform: platform)
        let splitX = heroSize * CGFloat(viewModel.maskSplitWipePosition)
        let handleHalfWidth = StudioMetrics.controlIconWidth * 0.5

        ZStack(alignment: .leading) {
            // Right side: OS-masked output + crisp corner-trim indicator over transparency mat.
            ZStack {
                if let maskedView = renderedMaskedIcon(heroSize: heroSize, platform: platform, maskShape: maskShape) {
                    maskedView
                }

                // Subtle corner-trim zone highlight so trimmed corners pop even on light paper icons.
                Canvas { context, size in
                    let bounds = CGRect(origin: .zero, size: size)
                    let maskPath = Path(
                        IconCompositor.makePlatformMaskPath(for: platform, in: bounds, flippedForUI: true)
                    )
                    var inverseBleed = Path()
                    inverseBleed.addRect(bounds)
                    inverseBleed.addPath(maskPath)
                    context.fill(
                        inverseBleed,
                        with: .color(Color.red.opacity(StudioMetrics.splitWipeCornerTrimOpacity)),
                        style: FillStyle(eoFill: true)
                    )
                    context.stroke(
                        maskPath,
                        with: .color(Color.accentColor.opacity(StudioMetrics.splitWipeCornerStrokeOpacity)),
                        lineWidth: 1
                    )
                }
                .frame(width: heroSize, height: heroSize)
                .allowsHitTesting(false)
            }
            .mask(alignment: .trailing) {
                Rectangle()
                    .frame(width: max(0, heroSize - splitX), height: heroSize)
            }

            // Left side: pure unmasked 1024×1024 full-bleed source.
            if let fullBleed = viewModel.fullBleedCanvasImage(for: platformTarget(for: platform)) ?? viewModel.studioPreviewImage {
                Image(decorative: fullBleed, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: heroSize, height: heroSize)
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: max(0, splitX), height: heroSize)
                    }
            }

            // Crisp full-bleed outer canvas frame hairline.
            Rectangle()
                .strokeBorder(
                    Color.primary.opacity(StudioMetrics.stageSelectionFillOpacity),
                    lineWidth: 1
                )
                .frame(width: heroSize, height: heroSize)
                .allowsHitTesting(false)

            // Interactive vertical split handle (centered on `splitX`, extending cleanly into studioMatPadding at 0% / 100%).
            splitWipeHandle(heroSize: heroSize)
                .offset(x: splitX - handleHalfWidth)
        }
        .frame(width: heroSize, height: heroSize)
        .overlay {
            // Extended horizontal hit target so the circular knob remains fully grabbable at 0% and 100%.
            Color.clear
                .frame(width: extendedHitWidth(for: heroSize), height: heroSize)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard heroSize > 0 else { return }
                            viewModel.setMaskSplitWipePosition(
                                Double((value.location.x - handleHalfWidth) / heroSize)
                            )
                        }
                )
                .onTapGesture(count: 2) {
                    viewModel.setMaskSplitWipePosition(0.5)
                }
        }
        .shadow(
            color: Color.black.opacity(StudioMetrics.studioHeroShadowOpacity),
            radius: StudioMetrics.studioHeroShadowRadius,
            y: StudioMetrics.studioHeroShadowOffsetY
        )
    }

    private func splitBadgeLabel(_ title: String) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.primary)
            .fixedSize()
            .padding(.horizontal, StudioMetrics.spaceSM)
            .padding(.vertical, StudioMetrics.spaceXS)
            .background(
                .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
                in: Capsule()
            )
    }

    private func splitWipeHandle(heroSize: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: StudioMetrics.stageDropBorderLineWidth, height: heroSize)

            Circle()
                .fill(.regularMaterial)
                .frame(width: StudioMetrics.controlIconWidth, height: StudioMetrics.controlIconWidth)
                .overlay(
                    Circle().strokeBorder(Color.accentColor, lineWidth: 1)
                )
                .overlay(
                    Image(systemName: "arrow.left.and.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                )
        }
        .frame(width: StudioMetrics.controlIconWidth, height: heroSize)
        .accessibilityLabel("Split wipe divider")
        .accessibilityValue("\(Int((viewModel.maskSplitWipePosition * 100).rounded())) percent")
    }

    // MARK: - 3. X-Ray Bleed Mode

    @ViewBuilder
    private func xRayBleedStage(heroSize: CGFloat, platform: FullBleedMaskPlatform) -> some View {
        ZStack {
            if let fullBleed = viewModel.fullBleedCanvasImage(for: platformTarget(for: platform)) ?? viewModel.studioPreviewImage {
                Image(decorative: fullBleed, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: heroSize, height: heroSize)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: heroSize, height: heroSize)
            }

            // Vivid translucent crimson/amber trim-zone overlay + diagonal hatch outside live OS mask.
            Canvas { context, size in
                let bounds = CGRect(origin: .zero, size: size)
                let maskPath = Path(
                    IconCompositor.makePlatformMaskPath(for: platform, in: bounds, flippedForUI: true)
                )
                var inverseBleed = Path()
                inverseBleed.addRect(bounds)
                inverseBleed.addPath(maskPath)

                context.fill(
                    inverseBleed,
                    with: .color(Color.red.opacity(StudioMetrics.xRayBleedTrimFillOpacity)),
                    style: FillStyle(eoFill: true)
                )

                // Diagonal trim-zone hatch clipped strictly to the trimmed bleed corners.
                context.drawLayer { layerCtx in
                    layerCtx.clip(to: inverseBleed, style: FillStyle(eoFill: true))
                    var hatch = Path()
                    let step = StudioMetrics.xRayBleedHatchSpacing
                    var offset = -size.height
                    while offset < size.width + size.height {
                        hatch.move(to: CGPoint(x: offset, y: 0))
                        hatch.addLine(to: CGPoint(x: offset + size.height, y: size.height))
                        offset += step
                    }
                    layerCtx.stroke(
                        hatch,
                        with: .color(Color.red.opacity(StudioMetrics.xRayBleedHatchOpacity)),
                        lineWidth: 1
                    )
                }

                context.stroke(
                    maskPath,
                    with: .color(Color.accentColor),
                    lineWidth: StudioMetrics.stageDropBorderLineWidth
                )

                context.stroke(
                    Path(bounds),
                    with: .color(Color.red.opacity(StudioMetrics.splitWipeCornerStrokeOpacity)),
                    style: StrokeStyle(
                        lineWidth: 1,
                        dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                    )
                )
            }
            .frame(width: heroSize, height: heroSize)
            .allowsHitTesting(false)
        }
        .frame(width: heroSize, height: heroSize)
        .shadow(
            color: Color.black.opacity(StudioMetrics.studioHeroShadowOpacity),
            radius: StudioMetrics.studioHeroShadowRadius,
            y: StudioMetrics.studioHeroShadowOffsetY
        )
    }

    // MARK: - Masked Icon Helper (1:1 Full-Bleed ↔ OS Mask Alignment)

    private func renderedMaskedIcon(
        heroSize: CGFloat,
        platform: FullBleedMaskPlatform,
        maskShape: PlatformMaskShape
    ) -> AnyView? {
        // Windows 11 Unplated defaults to a freeform transparent-background foreground subject
        // (no square background plate) unless explicitly overridden to `.platedBackground`.
        if platform == .windowsUnplated && !viewModel.usesBackgroundPlate(for: .windows),
           let freeform = viewModel.freeformDesktopPreviewImage(for: .windows) {
            return AnyView(
                Image(decorative: freeform, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: heroSize, height: heroSize)
            )
        }

        // Clip the exact 1024×1024 full-bleed canvas with the true OS mask geometry so
        // Full-Bleed and OS Masked stay 100% pixel-aligned 1:1 with zero thick white
        // `ictool` outer bezel or scale mismatch (raw `ictool` Dock rendering stays in
        // the macOS Dock Context & live Dock icon where Apple's Liquid Glass bezel belongs).
        guard let sourceImage = viewModel.fullBleedCanvasImage(for: platformTarget(for: platform)) ?? viewModel.studioPreviewImage else {
            return nil
        }

        return AnyView(
            Image(decorative: sourceImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: heroSize, height: heroSize)
                .clipShape(maskShape)
                .overlay(
                    maskShape.stroke(
                        Color.primary.opacity(StudioMetrics.studioHeroHairlineOpacity),
                        lineWidth: StudioMetrics.studioHeroHairlineWidth
                    )
                )
        )
    }

    // MARK: - Safe-Zone Keyline Overlay

    @ViewBuilder
    private func safeZoneOverlay(for platform: FullBleedMaskPlatform) -> some View {
        if platform == .appleSquircle {
            AppleKeylineGridOverlay()
        } else {
            PlatformSafeZoneKeylineOverlay(platform: platform)
        }
    }

    // MARK: - Telemetry Readout

    private func telemetryReadout(for platform: FullBleedMaskPlatform) -> some View {
        let canvasPixels = viewModel.fullBleedCanvasImage.map { "\($0.width)×\($0.height)" }
            ?? "\(IconCompositor.canonicalCanvasSize)×\(IconCompositor.canonicalCanvasSize)"
        let safePercent = Int((Double(platform.safeZoneRatio) * 100.0).rounded())
        let trimPercent = String(format: "%.1f%%", platform.trimmedBleedAreaRatio * 100.0)
        let ink16Percent = Int((viewModel.craftAuditReport.inkCoverage16px * 100.0).rounded())

        return VStack(spacing: StudioMetrics.spaceXS) {
            HStack(spacing: StudioMetrics.spaceSM) {
                telemetryPill(label: "Canvas", value: "\(canvasPixels) px")
                telemetryPill(label: "Safe Zone", value: "\(safePercent)%")
                telemetryPill(label: "Bleed Trim", value: trimPercent)
                telemetryPill(label: "16px Ink", value: "\(ink16Percent)%")

                if let overflow = viewModel.activeMaskOverflow {
                    telemetryPill(
                        label: "Overflow",
                        value: String(format: "%.1f%%", overflow.percent),
                        isWarning: overflow.warning
                    )
                }
            }

            Text(platform.bleedRuleSummary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
    }

    private func telemetryPill(label: String, value: String, isWarning: Bool = false) -> some View {
        HStack(spacing: StudioMetrics.spaceXS) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isWarning ? Color.orange : Color.primary)
        }
        .padding(.horizontal, StudioMetrics.spaceSM)
        .padding(.vertical, StudioMetrics.spaceXS)
        .background(
            .quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity),
            in: Capsule()
        )
    }
}

/// Platform-aware HIG safe-zone keyline overlay for non-Apple OS masks
/// (Android 66/108dp safe circle, HarmonyOS 72% squircle, Windows 84% margin, Web 80% maskable circle).
struct PlatformSafeZoneKeylineOverlay: View {
    let platform: FullBleedMaskPlatform

    var body: some View {
        Canvas { context, size in
            let boxSize = min(size.width, size.height)
            let canvasRect = CGRect(
                x: (size.width - boxSize) * 0.5,
                y: (size.height - boxSize) * 0.5,
                width: boxSize,
                height: boxSize
            )

            let maskPath = Path(
                IconCompositor.makePlatformMaskPath(for: platform, in: canvasRect, flippedForUI: true)
            )
            context.stroke(
                maskPath,
                with: .color(Color.cyan.opacity(StudioMetrics.stageKeylineSquircleOpacity)),
                lineWidth: 1
            )

            let safeRect = platform.safeZoneRect(in: canvasRect)
            let safePath: Path
            if platform.safeZoneIsCircular {
                safePath = Path(ellipseIn: safeRect)
            } else if platform.cornerRadiusRatio > 0 {
                safePath = Path(
                    roundedRect: safeRect,
                    cornerRadius: safeRect.width * platform.cornerRadiusRatio,
                    style: .continuous
                )
            } else {
                safePath = Path(safeRect)
            }

            context.stroke(
                safePath,
                with: .color(Color.orange.opacity(StudioMetrics.stageKeylineSafeOpacity)),
                style: StrokeStyle(
                    lineWidth: 1,
                    dash: [StudioMetrics.keylineDashLength, StudioMetrics.keylineDashGap]
                )
            )

            var crosshairs = Path()
            crosshairs.move(to: CGPoint(x: canvasRect.midX, y: canvasRect.minY))
            crosshairs.addLine(to: CGPoint(x: canvasRect.midX, y: canvasRect.maxY))
            crosshairs.move(to: CGPoint(x: canvasRect.minX, y: canvasRect.midY))
            crosshairs.addLine(to: CGPoint(x: canvasRect.maxX, y: canvasRect.midY))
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

/// Subtle adaptive neutral transparency checkerboard studio mat for Light & Dark modes.
struct TransparencyCheckerboardView: View {
    var body: some View {
        Canvas { context, size in
            let tile = StudioMetrics.checkerboardTileSize
            let lightColor = Color.primary.opacity(StudioMetrics.checkerboardLightTileOpacity)
            let darkColor = Color.primary.opacity(StudioMetrics.checkerboardDarkTileOpacity)

            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(lightColor))

            var darkTiles = Path()
            let columns = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for row in 0..<rows {
                for col in 0..<columns where (row + col).isMultiple(of: 2) {
                    darkTiles.addRect(
                        CGRect(
                            x: CGFloat(col) * tile,
                            y: CGFloat(row) * tile,
                            width: tile,
                            height: tile
                        )
                    )
                }
            }
            context.fill(darkTiles, with: .color(darkColor))
        }
    }
}
