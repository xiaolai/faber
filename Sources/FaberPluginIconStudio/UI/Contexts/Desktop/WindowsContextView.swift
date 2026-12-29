import FaberIconCore
import FaberCore
import SwiftUI

/// Designer-grade Windows 11 desktop context preview:
/// - Bundled `windows-bloom-light/dark.jpg` photographic wallpapers (controlled by `StageEnvironmentBar`)
/// - Pixel-accurate `48px` Fluent 2 Mica Taskbar with `40×40pt` buttons, custom `FluentVectorIconView` neighbors,
///   active Fluent accent pill, and bottom-right System Tray (`16×16px` `tray.ico`, Wi-Fi, Volume, Battery, Clock)
/// - Below-viewport `100% / 125% / 150%` DPI crispness inspector strip + `2×` nearest-neighbor `16×16px` tray loupe.
struct WindowsContextView: View {
    @Bindable var viewModel: StudioViewModel
    private let wallpaperProvider = WallpaperProvider.shared

    private var isDarkWallpaper: Bool {
        viewModel.windowsWallpaperDark
    }

    private var activeAppName: String {
        let trimmed = viewModel.project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Faber" : trimmed
    }

    var body: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer(minLength: 0)

            desktopViewport
                .frame(
                    maxWidth: DesktopContextMetrics.desktopViewportMaxWidth,
                    minHeight: DesktopContextMetrics.desktopViewportHeight,
                    maxHeight: DesktopContextMetrics.desktopViewportHeight
                )
                .clipShape(RoundedRectangle(cornerRadius: DesktopContextMetrics.viewportCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesktopContextMetrics.viewportCornerRadius, style: .continuous)
                        .strokeBorder(
                            Color(nsColor: .separatorColor).opacity(DesktopContextMetrics.viewportBorderOpacity),
                            lineWidth: DesktopContextMetrics.viewportBorderWidth
                        )
                )
                .shadow(
                    color: Color.black.opacity(DesktopContextMetrics.viewportShadowOpacity),
                    radius: DesktopContextMetrics.viewportShadowRadius,
                    y: DesktopContextMetrics.viewportShadowOffsetY
                )

            dpiCrispnessStrip
                .frame(maxWidth: DesktopContextMetrics.desktopViewportMaxWidth)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }

    // MARK: - Simulated Windows 11 Desktop

    private var desktopViewport: some View {
        ZStack {
            windowsBloomWallpaper

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                windowsTaskbar
            }
        }
    }

    private var windowsBloomWallpaper: some View {
        GeometryReader { proxy in
            if let cgImage = wallpaperProvider.image(for: isDarkWallpaper ? .windowsDark : .windowsLight) {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else {
                Rectangle()
                    .fill(isDarkWallpaper ? DesktopContextMetrics.winMicaDarkSurface : DesktopContextMetrics.winMicaLightSurface)
            }
        }
    }

    // MARK: - Pixel-Accurate 48px Fluent 2 Mica Taskbar

    private var windowsTaskbar: some View {
        let inkColor: Color = isDarkWallpaper
            ? .white
            : Color.black.opacity(DesktopContextMetrics.winTaskbarInkLightOpacity)
        let activeTileFill: Color = isDarkWallpaper
            ? Color.white.opacity(DesktopContextMetrics.winActiveTileDarkOpacity)
            : Color.white.opacity(DesktopContextMetrics.winActiveTileLightOpacity)
        let activePillColor: Color = isDarkWallpaper
            ? DesktopContextMetrics.winAccentDark
            : DesktopContextMetrics.winAccentLight

        return ZStack {
            // Centered Fluent 2 App Icons
            HStack(spacing: DesktopContextMetrics.winTaskbarItemSpacing) {
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    FluentVectorIconView(kind: .start, size: DesktopContextMetrics.winTaskbarIconSize)
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    FluentVectorIconView(kind: .fileExplorer, size: DesktopContextMetrics.winTaskbarIconSize)
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    FluentVectorIconView(kind: .edge, size: DesktopContextMetrics.winTaskbarIconSize)
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    FluentVectorIconView(kind: .terminal, size: DesktopContextMetrics.winTaskbarIconSize)
                }
                taskbarButton(isActive: true, activeFill: activeTileFill, pillColor: activePillColor) {
                    liveUserTaskbarIcon(size: DesktopContextMetrics.winTaskbarIconSize, showBadgeOverlay: true)
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    FluentVectorIconView(kind: .settings, size: DesktopContextMetrics.winTaskbarIconSize)
                }
            }

            // Bottom-Right System Tray
            HStack(spacing: 0) {
                Spacer(minLength: 0)

                HStack(spacing: DesktopContextMetrics.winTraySpacing) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize, weight: .medium))
                        .foregroundStyle(inkColor.opacity(DesktopContextMetrics.winTaskbarSecondaryInkOpacity))

                    windowsTrayIcon(size: DesktopContextMetrics.winTrayIconSize, nearestNeighbor: false)

                    Image(systemName: "wifi")
                        .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize, weight: .medium))
                        .foregroundStyle(inkColor)

                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize, weight: .medium))
                        .foregroundStyle(inkColor)

                    Image(systemName: "battery.100percent")
                        .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize, weight: .medium))
                        .foregroundStyle(inkColor)

                    systemTrayClock(inkColor: inkColor)
                }
                .padding(.trailing, DesktopContextMetrics.winTaskbarHorizontalPadding)
            }
        }
        .frame(height: DesktopContextMetrics.winTaskbarHeight)
        .background(
            isDarkWallpaper
                ? DesktopContextMetrics.winMicaDarkSurface.opacity(DesktopContextMetrics.winMicaDarkOpacity)
                : DesktopContextMetrics.winMicaLightSurface.opacity(DesktopContextMetrics.winMicaLightOpacity)
        )
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(
                    isDarkWallpaper
                        ? Color.white.opacity(DesktopContextMetrics.winTaskbarBorderDarkOpacity)
                        : Color.black.opacity(DesktopContextMetrics.winTaskbarBorderLightOpacity)
                )
                .frame(height: DesktopContextMetrics.hairlineWidth)
        }
    }

    private func systemTrayClock(inkColor: Color) -> some View {
        VStack(alignment: .trailing, spacing: DesktopContextMetrics.winTrayClockSpacing) {
            Text("9:41 AM")
                .font(.system(size: DesktopContextMetrics.winTrayClockFontSize, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(inkColor)
            Text("12/15/2026")
                .font(.system(size: DesktopContextMetrics.winTrayClockFontSize, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(inkColor.opacity(DesktopContextMetrics.winTaskbarSecondaryInkOpacity))
        }
    }

    private func taskbarButton<Content: View>(
        isActive: Bool,
        activeFill: Color,
        pillColor: Color,
        @ViewBuilder icon: () -> Content
    ) -> some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: DesktopContextMetrics.winTaskbarButtonRadius, style: .continuous)
                .fill(isActive ? activeFill : .clear)
                .overlay(
                    RoundedRectangle(cornerRadius: DesktopContextMetrics.winTaskbarButtonRadius, style: .continuous)
                        .strokeBorder(
                            isActive
                                ? Color.white.opacity(
                                    isDarkWallpaper
                                        ? DesktopContextMetrics.winActiveTileRimDarkOpacity
                                        : DesktopContextMetrics.winActiveTileRimLightOpacity
                                )
                                : .clear,
                            lineWidth: DesktopContextMetrics.hairlineWidth
                        )
                )

            icon()
                .frame(width: DesktopContextMetrics.winTaskbarIconSize, height: DesktopContextMetrics.winTaskbarIconSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isActive {
                Capsule()
                    .fill(pillColor)
                    .frame(
                        width: DesktopContextMetrics.winActivePillWidth,
                        height: DesktopContextMetrics.winActivePillHeight
                    )
                    .padding(.bottom, DesktopContextMetrics.winActivePillBottomInset)
            }
        }
        .frame(width: DesktopContextMetrics.winTaskbarButtonSize, height: DesktopContextMetrics.winTaskbarButtonSize)
    }

    @ViewBuilder
    private func liveUserTaskbarIcon(size: CGFloat, showBadgeOverlay: Bool = false) -> some View {
        let usePlate = viewModel.usesBackgroundPlate(for: .windows)
        let cornerRadius = size * DesktopContextMetrics.winDPIBadgeCornerScaleRatio
        ZStack(alignment: .bottomTrailing) {
            if usePlate {
                if let cgImage = viewModel.fullBleedPreviewImage(for: .windows) {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .help("\(activeAppName) (\(Int(size))×\(Int(size)) px Taskbar · Plated)")
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: size, height: size)
                }
            } else {
                if let cgImage = viewModel.freeformDesktopPreviewImage(for: .windows) {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size, height: size)
                        .shadow(
                            color: Color.black.opacity(isDarkWallpaper ? 0.36 : 0.16),
                            radius: max(1.0, size * 0.06),
                            y: max(0.5, size * 0.03)
                        )
                        .help("\(activeAppName) (\(Int(size))×\(Int(size)) px Taskbar · Unplated Freeform)")
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: size, height: size)
                }
            }

            if showBadgeOverlay, let badgeText = viewModel.previewBadgeMode.badgeText {
                windowsTaskbarBadgeOverlay(text: badgeText)
                    .offset(x: DesktopContextMetrics.winBadgeOffsetX, y: DesktopContextMetrics.winBadgeOffsetY)
            }
        }
    }

    private func windowsTaskbarBadgeOverlay(text: String) -> some View {
        let accent: Color = isDarkWallpaper
            ? DesktopContextMetrics.winAccentDark
            : DesktopContextMetrics.winAccentLight
        let hPad: CGFloat = text.count > 1 ? DesktopContextMetrics.winBadgeHorizontalPadding : 0
        return Text(text)
            .font(.system(size: text.count > 1 ? DesktopContextMetrics.winBadgeMultiFontSize : DesktopContextMetrics.winBadgeSingleFontSize, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(isDarkWallpaper ? Color.black : Color.white)
            .padding(.horizontal, hPad)
            .frame(minWidth: DesktopContextMetrics.winBadgeMinSize, minHeight: DesktopContextMetrics.winBadgeMinSize)
            .background(accent, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isDarkWallpaper ? DesktopContextMetrics.winMicaDarkSurface : DesktopContextMetrics.winMicaLightSurface,
                        lineWidth: 1.25
                    )
            )
    }

    @ViewBuilder
    private func windowsTrayIcon(size: CGFloat, nearestNeighbor: Bool) -> some View {
        let showAlertDot = viewModel.previewBadgeMode.isEnabled
        let trayImage: CGImage? = {
            if viewModel.project.trayIcon.renderingMode == .fullColor {
                let primary = showAlertDot ? viewModel.trayPreviewColorAttention : viewModel.trayPreviewColor
                let fallback = showAlertDot
                    ? (isDarkWallpaper ? viewModel.trayPreviewDarkAttention : viewModel.trayPreviewLightAttention)
                    : (isDarkWallpaper ? viewModel.trayPreviewDark : viewModel.trayPreviewLight)
                return primary ?? fallback
            }
            if showAlertDot {
                return isDarkWallpaper
                    ? (viewModel.trayPreviewDarkAttention ?? viewModel.trayPreviewDark)
                    : (viewModel.trayPreviewLightAttention ?? viewModel.trayPreviewLight)
            }
            return isDarkWallpaper ? viewModel.trayPreviewDark : viewModel.trayPreviewLight
        }()

        if let trayImage {
            Image(decorative: trayImage, scale: 1.0)
                .resizable()
                .interpolation(nearestNeighbor ? .none : .high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .help("Live 16×16 px Windows System Tray Icon (tray.ico)")
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize))
                .frame(width: size, height: size)
        }
    }

    // MARK: - DPI Crispness Inspector Strip (100% / 125% / 150% + 2× 16px Tray Loupe)

    private var dpiCrispnessStrip: some View {
        HStack(spacing: StudioMetrics.spaceLG) {
            HStack(spacing: StudioMetrics.spaceMD) {
                ForEach(WindowsDPIScale.allCases) { scale in
                    dpiScaleBadge(scale)
                }
            }

            Spacer(minLength: StudioMetrics.spaceSM)

            HStack(spacing: StudioMetrics.spaceSM) {
                ZStack {
                    RoundedRectangle(cornerRadius: DesktopContextMetrics.winTrayLoupeRadius, style: .continuous)
                        .fill(
                            isDarkWallpaper
                                ? DesktopContextMetrics.winMicaDarkSurface
                                : DesktopContextMetrics.winMicaLightSurface
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DesktopContextMetrics.winTrayLoupeRadius, style: .continuous)
                                .strokeBorder(
                                    Color.primary.opacity(DesktopContextMetrics.winDPIStripBorderOpacity),
                                    lineWidth: DesktopContextMetrics.hairlineWidth
                                )
                        )

                    windowsTrayIcon(size: DesktopContextMetrics.winTrayLoupeSize, nearestNeighbor: true)
                }
                .frame(
                    width: DesktopContextMetrics.winTrayLoupeBoxSize,
                    height: DesktopContextMetrics.winTrayLoupeBoxSize
                )

                VStack(alignment: .leading, spacing: DesktopContextMetrics.winTrayClockSpacing) {
                    Text("2× Tray Loupe")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(
                        viewModel.usesBackgroundPlate(for: .windows)
                            ? "16×16 px · Plated .ico"
                            : "16×16 px · Unplated Freeform"
                    )
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, DesktopContextMetrics.winDPIStripHorizontalPadding)
        .padding(.vertical, DesktopContextMetrics.winDPIStripVerticalPadding)
        .background(
            Color(nsColor: .controlBackgroundColor).opacity(DesktopContextMetrics.winDPIStripBackgroundOpacity),
            in: RoundedRectangle(cornerRadius: DesktopContextMetrics.winDPIStripCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesktopContextMetrics.winDPIStripCornerRadius, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(DesktopContextMetrics.winDPIStripBorderOpacity),
                    lineWidth: DesktopContextMetrics.hairlineWidth
                )
        )
    }

    private func dpiScaleBadge(_ scale: WindowsDPIScale) -> some View {
        let isSelected = viewModel.windowsDPIScale == scale
        let accent: Color = isDarkWallpaper ? DesktopContextMetrics.winAccentDark : DesktopContextMetrics.winAccentLight

        return HStack(spacing: StudioMetrics.spaceSM) {
            ZStack {
                RoundedRectangle(cornerRadius: DesktopContextMetrics.winDPIBadgeRadius, style: .continuous)
                    .fill(
                        isDarkWallpaper
                            ? DesktopContextMetrics.winMicaDarkSurface
                            : DesktopContextMetrics.winMicaLightSurface
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DesktopContextMetrics.winDPIBadgeRadius, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? accent.opacity(DesktopContextMetrics.winDPIActiveBorderOpacity)
                                    : Color.primary.opacity(DesktopContextMetrics.winDPIStripBorderOpacity),
                                lineWidth: isSelected ? DesktopContextMetrics.viewportBorderWidth : DesktopContextMetrics.hairlineWidth
                            )
                    )

                liveUserTaskbarIcon(size: scale.taskbarIconPoints)
            }
            .frame(
                width: DesktopContextMetrics.winDPIBadgeSlotSize,
                height: DesktopContextMetrics.winDPIBadgeSlotSize
            )

            VStack(alignment: .leading, spacing: DesktopContextMetrics.winTrayClockSpacing) {
                Text(scale.displayName)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text("\(Int(scale.taskbarIconPoints)) px")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal, StudioMetrics.spaceSM)
        .padding(.vertical, StudioMetrics.spaceXS)
        .background(
            isSelected ? accent.opacity(DesktopContextMetrics.winDPIActiveAccentOpacity) : .clear,
            in: RoundedRectangle(cornerRadius: DesktopContextMetrics.winDPIBadgeRadius, style: .continuous)
        )
    }
}
