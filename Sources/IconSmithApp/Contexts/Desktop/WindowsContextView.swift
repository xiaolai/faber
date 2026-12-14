import IconSmithCore
import SwiftUI

/// Authentic Windows 11 desktop context preview:
/// - Bloom Light & Dark layered petal wallpaper switcher
/// - Centered Fluent Taskbar with crisp Start, Explorer, Edge, Terminal, Settings vector icons
///   and the user's live app icon at exact `24×24pt` taskbar scale with active underline pill
/// - Bottom-right System Tray with live `16×16px` tray icon, chevron, Wi-Fi, Volume, and Clock.
struct WindowsContextView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDarkWallpaper = false

    var body: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer(minLength: 0)

            controlsBar

            desktopViewport
                .frame(
                    maxWidth: StudioMetrics.contextViewportMaxWidth,
                    minHeight: StudioMetrics.contextViewportHeight,
                    maxHeight: StudioMetrics.contextViewportHeight
                )
                .clipShape(RoundedRectangle(cornerRadius: DesktopContextMetrics.viewportCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesktopContextMetrics.viewportCornerRadius, style: .continuous)
                        .strokeBorder(
                            Color(nsColor: .separatorColor).opacity(0.45),
                            lineWidth: DesktopContextMetrics.viewportBorderWidth
                        )
                )

            captionFooter

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }

    // MARK: - Controls & Caption

    private var controlsBar: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Text("Windows 11 Desktop")
                .font(.headline)

            Spacer(minLength: 0)

            Picker("Wallpaper", selection: $isDarkWallpaper) {
                Text("Bloom Light").tag(false)
                Text("Bloom Dark").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: DesktopContextMetrics.controlsPickerWidth + StudioMetrics.spaceXXL)
        }
        .frame(maxWidth: StudioMetrics.contextViewportMaxWidth)
    }

    private var captionFooter: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Text("24×24 pt Centered Taskbar")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Text("•")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Text("16×16 px System Tray (tray.ico)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Simulated Windows 11 Desktop

    private var desktopViewport: some View {
        ZStack {
            windowsBloomWallpaper(isDark: isDarkWallpaper)

            VStack(spacing: 0) {
                Spacer(minLength: 0)
                windowsTaskbar
            }
        }
    }

    private func windowsBloomWallpaper(isDark: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.03, green: 0.06, blue: 0.14),
                        Color(red: 0.04, green: 0.11, blue: 0.24),
                        Color(red: 0.02, green: 0.05, blue: 0.12),
                    ]
                    : [
                        Color(red: 0.85, green: 0.92, blue: 0.99),
                        Color(red: 0.75, green: 0.87, blue: 0.98),
                        Color(red: 0.88, green: 0.94, blue: 0.99),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Stylized Windows 11 Bloom layered petals
            ZStack {
                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.06, green: 0.32, blue: 0.78), Color(red: 0.12, green: 0.62, blue: 0.95)]
                                : [Color(red: 0.18, green: 0.52, blue: 0.96), Color(red: 0.42, green: 0.78, blue: 0.99)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: DesktopContextMetrics.bloomPetalWidth, height: DesktopContextMetrics.bloomPetalHeight)
                    .rotationEffect(.degrees(DesktopContextMetrics.bloomPetalAngleA))
                    .offset(x: -StudioMetrics.spaceXXL, y: -StudioMetrics.spaceLG)
                    .opacity(isDark ? 0.85 : 0.78)

                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.14, green: 0.48, blue: 0.92), Color(red: 0.04, green: 0.18, blue: 0.46)]
                                : [Color(red: 0.10, green: 0.42, blue: 0.90), Color(red: 0.30, green: 0.66, blue: 0.98)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: DesktopContextMetrics.bloomPetalWidth, height: DesktopContextMetrics.bloomPetalHeight)
                    .rotationEffect(.degrees(DesktopContextMetrics.bloomPetalAngleB))
                    .offset(x: StudioMetrics.spaceXXL, y: StudioMetrics.spaceSM)
                    .opacity(isDark ? 0.82 : 0.74)

                Ellipse()
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.24, green: 0.74, blue: 0.98), Color(red: 0.10, green: 0.36, blue: 0.84)]
                                : [Color(red: 0.52, green: 0.84, blue: 1.0), Color(red: 0.16, green: 0.50, blue: 0.94)],
                            startPoint: .topTrailing,
                            endPoint: .bottomLeading
                        )
                    )
                    .frame(width: DesktopContextMetrics.wallpaperOrbSmall, height: DesktopContextMetrics.bloomPetalHeight)
                    .rotationEffect(.degrees(DesktopContextMetrics.bloomPetalAngleC))
                    .offset(y: -StudioMetrics.spaceSM)
                    .opacity(0.90)
            }
            .blur(radius: StudioMetrics.spaceSM)
        }
    }

    // MARK: - Windows 11 Taskbar & System Tray

    private var windowsTaskbar: some View {
        let inkColor: Color = isDarkWallpaper ? .white : Color.black.opacity(0.86)
        let activeTileFill: Color = isDarkWallpaper ? Color.white.opacity(0.11) : Color.white.opacity(0.65)
        let activePillColor: Color = isDarkWallpaper
            ? Color(red: 0.38, green: 0.80, blue: 1.0)
            : Color(red: 0.00, green: 0.42, blue: 0.82)

        return ZStack {
            // Centered App Icons
            HStack(spacing: DesktopContextMetrics.winTaskbarItemSpacing) {
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    windowsStartIcon
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    windowsExplorerIcon
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    windowsEdgeIcon
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    windowsTerminalIcon
                }
                taskbarButton(isActive: true, activeFill: activeTileFill, pillColor: activePillColor) {
                    liveUserTaskbarIcon
                }
                taskbarButton(isActive: false, activeFill: activeTileFill, pillColor: activePillColor) {
                    windowsSettingsIcon
                }
            }

            // Bottom-Right System Tray
            HStack(spacing: 0) {
                Spacer(minLength: 0)

                HStack(spacing: DesktopContextMetrics.winTraySpacing) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize, weight: .medium))
                        .foregroundStyle(inkColor.opacity(0.85))

                    windowsTrayIcon

                    Image(systemName: "wifi")
                        .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize, weight: .medium))
                        .foregroundStyle(inkColor)

                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize, weight: .medium))
                        .foregroundStyle(inkColor)

                    VStack(alignment: .trailing, spacing: DesktopContextMetrics.winTrayClockSpacing) {
                        Text("9:41 AM")
                            .font(.system(size: DesktopContextMetrics.winTrayClockFontSize, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(inkColor)
                        Text("12/14/2026")
                            .font(.system(size: DesktopContextMetrics.winTrayClockFontSize, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(inkColor.opacity(0.85))
                    }
                }
                .padding(.trailing, DesktopContextMetrics.winTaskbarHorizontalPadding)
            }
        }
        .frame(height: DesktopContextMetrics.winTaskbarHeight)
        .background(isDarkWallpaper ? Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.84) : Color(red: 0.95, green: 0.97, blue: 0.99).opacity(0.82))
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(isDarkWallpaper ? Color.white.opacity(0.12) : Color.black.opacity(0.08))
                .frame(height: 0.5)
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
                            isActive ? Color.white.opacity(isDarkWallpaper ? 0.12 : 0.45) : .clear,
                            lineWidth: 0.5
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
    private var liveUserTaskbarIcon: some View {
        if let cgImage = viewModel.fullBleedPreviewImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: DesktopContextMetrics.winTaskbarIconSize, height: DesktopContextMetrics.winTaskbarIconSize)
                .clipShape(RoundedRectangle(cornerRadius: DesktopContextMetrics.winTaskbarIconCornerRadius, style: .continuous))
                .help("\(viewModel.project.name) (24×24 pt Taskbar)")
        } else {
            RoundedRectangle(cornerRadius: DesktopContextMetrics.winTaskbarIconCornerRadius, style: .continuous)
                .fill(.quaternary)
                .frame(width: DesktopContextMetrics.winTaskbarIconSize, height: DesktopContextMetrics.winTaskbarIconSize)
        }
    }

    @ViewBuilder
    private var windowsTrayIcon: some View {
        let trayImage: CGImage? = {
            if viewModel.project.trayIcon.renderingMode == .fullColor {
                return viewModel.trayPreviewColor ?? (isDarkWallpaper ? viewModel.trayPreviewDark : viewModel.trayPreviewLight)
            }
            return isDarkWallpaper ? viewModel.trayPreviewDark : viewModel.trayPreviewLight
        }()

        if let trayImage {
            Image(decorative: trayImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: DesktopContextMetrics.winTrayIconSize, height: DesktopContextMetrics.winTrayIconSize)
                .help("Live 16×16 px Windows System Tray Icon")
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: DesktopContextMetrics.winTrayStatusSymbolSize))
                .frame(width: DesktopContextMetrics.winTrayIconSize, height: DesktopContextMetrics.winTrayIconSize)
        }
    }

    // MARK: - Crisp Windows 11 Vector Neighbor Icons

    private var windowsStartIcon: some View {
        let paneFill = LinearGradient(
            colors: [
                Color(red: 0.25, green: 0.74, blue: 1.0),
                Color(red: 0.00, green: 0.47, blue: 0.84),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        return VStack(spacing: DesktopContextMetrics.winStartPaneGap) {
            HStack(spacing: DesktopContextMetrics.winStartPaneGap) {
                RoundedRectangle(cornerRadius: DesktopContextMetrics.winStartPaneRadius)
                    .fill(paneFill)
                    .frame(width: DesktopContextMetrics.winStartPaneSize, height: DesktopContextMetrics.winStartPaneSize)
                RoundedRectangle(cornerRadius: DesktopContextMetrics.winStartPaneRadius)
                    .fill(paneFill)
                    .frame(width: DesktopContextMetrics.winStartPaneSize, height: DesktopContextMetrics.winStartPaneSize)
            }
            HStack(spacing: DesktopContextMetrics.winStartPaneGap) {
                RoundedRectangle(cornerRadius: DesktopContextMetrics.winStartPaneRadius)
                    .fill(paneFill)
                    .frame(width: DesktopContextMetrics.winStartPaneSize, height: DesktopContextMetrics.winStartPaneSize)
                RoundedRectangle(cornerRadius: DesktopContextMetrics.winStartPaneRadius)
                    .fill(paneFill)
                    .frame(width: DesktopContextMetrics.winStartPaneSize, height: DesktopContextMetrics.winStartPaneSize)
            }
        }
    }

    private var windowsExplorerIcon: some View {
        VStack(alignment: .leading, spacing: 0) {
            RoundedRectangle(cornerRadius: DesktopContextMetrics.winStartPaneRadius)
                .fill(Color(red: 0.92, green: 0.68, blue: 0.14))
                .frame(width: DesktopContextMetrics.winFolderTabWidth, height: DesktopContextMetrics.winFolderTabHeight)
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: DesktopContextMetrics.winFolderCornerRadius)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 1.0, green: 0.84, blue: 0.30),
                                Color(red: 0.94, green: 0.70, blue: 0.14),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: DesktopContextMetrics.winTaskbarIconSize - StudioMetrics.spaceXS, height: DesktopContextMetrics.winFolderBodyHeight)

                RoundedRectangle(cornerRadius: DesktopContextMetrics.winStartPaneRadius)
                    .fill(Color(red: 0.08, green: 0.48, blue: 0.86))
                    .frame(width: DesktopContextMetrics.winFolderTabWidth, height: DesktopContextMetrics.winActivePillHeight)
                    .padding(.bottom, DesktopContextMetrics.winActivePillBottomInset)
            }
        }
    }

    private var windowsEdgeIcon: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.20, green: 0.86, blue: 0.64),
                            Color(red: 0.06, green: 0.52, blue: 0.90),
                            Color(red: 0.05, green: 0.30, blue: 0.68),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "globe")
                .font(.system(size: DesktopContextMetrics.winVectorSymbolSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
        }
        .frame(width: DesktopContextMetrics.winTaskbarIconSize, height: DesktopContextMetrics.winTaskbarIconSize)
    }

    private var windowsTerminalIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DesktopContextMetrics.winVectorBadgeRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.22, green: 0.24, blue: 0.28),
                            Color(red: 0.10, green: 0.11, blue: 0.14),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Text(">_")
                .font(.system(size: DesktopContextMetrics.winTerminalFontSize, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
        .frame(width: DesktopContextMetrics.winTaskbarIconSize, height: DesktopContextMetrics.winTaskbarIconSize)
    }

    private var windowsSettingsIcon: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.62, green: 0.68, blue: 0.76),
                            Color(red: 0.36, green: 0.42, blue: 0.50),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "gearshape.fill")
                .font(.system(size: DesktopContextMetrics.winVectorSymbolSize, weight: .medium))
                .foregroundStyle(.white)
        }
        .frame(width: DesktopContextMetrics.winTaskbarIconSize, height: DesktopContextMetrics.winTaskbarIconSize)
    }
}
