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
            inspectorControlsBar

            Spacer(minLength: 0)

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

    // MARK: - Top Controls Bar

    private var inspectorControlsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: StudioMetrics.spaceMD) {
                modePicker
                platformPicker
                keylineToggle
            }

            VStack(spacing: StudioMetrics.spaceSM) {
                modePicker
                HStack(spacing: StudioMetrics.spaceSM) {
                    platformPicker
                    keylineToggle
                }
            }
        }
    }

    private var modePicker: some View {
        Picker("Inspection Mode", selection: $viewModel.maskInspectionMode) {
            ForEach(FullBleedInspectionMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Inspect OS-masked output, drag a Split Wipe over full-bleed source, or view X-Ray Bleed")
    }

    private var platformPicker: some View {
        Picker("OS Mask", selection: $viewModel.selectedMaskPlatform) {
            ForEach(FullBleedMaskPlatform.allCases) { platform in
                Text(platform.displayName).tag(platform)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .help("Switch live OS mask geometry across macOS/iOS, Android, HarmonyOS, Windows, and Web")
    }

    private var keylineToggle: some View {
        Toggle(isOn: $viewModel.showKeylineGrid) {
            Label(
                "Keylines",
                systemImage: viewModel.showKeylineGrid ? "grid.circle.fill" : "grid.circle"
            )
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .help("Toggle live HIG safe-zone & optical keyline overlay (⌘G)")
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

        ZStack(alignment: .leading) {
            // Subtle neutral backing behind trimmed OS corners on the right side.
            Rectangle()
                .fill(.quaternary.opacity(StudioMetrics.stageTileBackgroundOpacity))
                .frame(width: heroSize, height: heroSize)

            // Right side: OS-masked output.
            if let maskedView = renderedMaskedIcon(heroSize: heroSize, platform: platform, maskShape: maskShape) {
                maskedView
                    .mask(alignment: .trailing) {
                        Rectangle()
                            .frame(width: max(0, heroSize - splitX), height: heroSize)
                    }
            }

            // Left side: pure unmasked 1024×1024 full-bleed source.
            if let fullBleed = viewModel.fullBleedCanvasImage ?? viewModel.studioPreviewImage {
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

            // Side badges inside the canvas.
            HStack {
                splitBadgeLabel("Full-Bleed")
                Spacer(minLength: 0)
                splitBadgeLabel(platform.shortLabel)
            }
            .padding(StudioMetrics.spaceSM)
            .frame(width: heroSize, height: heroSize, alignment: .top)
            .allowsHitTesting(false)

            // Interactive vertical split handle.
            splitWipeHandle(heroSize: heroSize)
                .offset(x: splitX - StudioMetrics.controlIconWidth * 0.5)
        }
        .frame(width: heroSize, height: heroSize)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard heroSize > 0 else { return }
                    viewModel.setMaskSplitWipePosition(Double(value.location.x / heroSize))
                }
        )
        .onTapGesture(count: 2) {
            viewModel.setMaskSplitWipePosition(0.5)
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
            .padding(.horizontal, StudioMetrics.spaceSM)
            .padding(.vertical, StudioMetrics.spaceXS)
            .background(.ultraThinMaterial, in: Capsule())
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
            if let fullBleed = viewModel.fullBleedCanvasImage ?? viewModel.studioPreviewImage {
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

            // Translucent trimmed bleed region outside the live OS mask (even-odd inverse fill).
            Canvas { context, size in
                let bounds = CGRect(origin: .zero, size: size)
                var inverseBleed = Path()
                inverseBleed.addRect(bounds)
                inverseBleed.addPath(
                    Path(IconCompositor.makePlatformMaskPath(for: platform, in: bounds, flippedForUI: true))
                )
                context.fill(
                    inverseBleed,
                    with: .color(Color.black.opacity(StudioMetrics.stageHiddenLayerOpacity)),
                    style: FillStyle(eoFill: true)
                )

                let maskPath = Path(
                    IconCompositor.makePlatformMaskPath(for: platform, in: bounds, flippedForUI: true)
                )
                context.stroke(
                    maskPath,
                    with: .color(Color.accentColor),
                    lineWidth: StudioMetrics.stageDropBorderLineWidth
                )

                context.stroke(
                    Path(bounds),
                    with: .color(Color.primary.opacity(StudioMetrics.stageKeylineCrosshairOpacity)),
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

    // MARK: - Masked Icon Helper (Zero Double-Clipping, Decision #215)

    private func renderedMaskedIcon(
        heroSize: CGFloat,
        platform: FullBleedMaskPlatform,
        maskShape: PlatformMaskShape
    ) -> AnyView? {
        // When Apple Squircle is active and native `ictool` Liquid Glass rendered `studioPreviewImage`,
        // display it untouched with zero secondary squircle clip (Decision #215).
        if platform == .appleSquircle,
           viewModel.usedNativeIctool,
           let nativeIctoolImage = viewModel.studioPreviewImage {
            return AnyView(
                Image(decorative: nativeIctoolImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: heroSize, height: heroSize)
            )
        }

        guard let sourceImage = viewModel.fullBleedCanvasImage ?? viewModel.studioPreviewImage else {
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

                if let overflow = viewModel.activeMaskSafeZoneOverflowPercent {
                    telemetryPill(
                        label: "Overflow",
                        value: String(format: "%.1f%%", overflow),
                        isWarning: overflow > OpticalCraftAuditor.maxSafeZoneOverflowRatio * 100.0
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
