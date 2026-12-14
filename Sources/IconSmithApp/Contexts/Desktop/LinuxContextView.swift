import IconSmithCore
import SwiftUI

/// Authentic Linux GNOME desktop context preview:
/// - GNOME Adwaita Light & Dark geometric wave wallpaper switcher
/// - GNOME Top Panel (`Activities` left | Clock center | live `22×22px` symbolic tray icon + Network/Volume/Power right)
/// - Floating GNOME Dash/Dock with Files, Browser, Terminal, Settings icons + live app icon at exact `48×48pt` Dash scale with active dot.
struct LinuxContextView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var isDarkWallpaper = true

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
            Text("Linux GNOME Desktop")
                .font(.headline)

            Spacer(minLength: 0)

            Picker("Wallpaper", selection: $isDarkWallpaper) {
                Text("Adwaita Light").tag(false)
                Text("Adwaita Dark").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: DesktopContextMetrics.controlsPickerWidth + StudioMetrics.spaceXXL)
        }
        .frame(maxWidth: StudioMetrics.contextViewportMaxWidth)
    }

    private var captionFooter: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Text("48×48 pt GNOME Dash")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Text("•")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Text("22×22 px Symbolic Top Panel Status Icon")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Simulated GNOME Desktop

    private var desktopViewport: some View {
        ZStack {
            adwaitaWallpaper(isDark: isDarkWallpaper)

            VStack(spacing: 0) {
                gnomeTopPanel
                Spacer(minLength: 0)
                gnomeDash
                    .padding(.bottom, DesktopContextMetrics.gnomeDashBottomPadding)
            }
        }
    }

    private func adwaitaWallpaper(isDark: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.08, green: 0.11, blue: 0.19),
                        Color(red: 0.11, green: 0.17, blue: 0.30),
                        Color(red: 0.07, green: 0.10, blue: 0.16),
                    ]
                    : [
                        Color(red: 0.72, green: 0.86, blue: 0.96),
                        Color(red: 0.56, green: 0.78, blue: 0.94),
                        Color(red: 0.84, green: 0.92, blue: 0.98),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Geometric Adwaita diagonal ribbons
            RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [Color(red: 0.16, green: 0.32, blue: 0.58).opacity(0.62), Color(red: 0.10, green: 0.22, blue: 0.42).opacity(0.38)]
                            : [Color(red: 0.22, green: 0.54, blue: 0.86).opacity(0.45), Color(red: 0.42, green: 0.74, blue: 0.94).opacity(0.32)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: DesktopContextMetrics.adwaitaRibbonWidth, height: DesktopContextMetrics.adwaitaRibbonHeight)
                .rotationEffect(.degrees(DesktopContextMetrics.adwaitaRibbonAngleA))
                .offset(x: -DesktopContextMetrics.wallpaperOffsetNear, y: -DesktopContextMetrics.wallpaperOffsetVertical)

            RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [Color(red: 0.18, green: 0.46, blue: 0.64).opacity(0.48), Color(red: 0.09, green: 0.16, blue: 0.28).opacity(0.55)]
                            : [Color(red: 0.96, green: 0.98, blue: 1.0).opacity(0.55), Color(red: 0.36, green: 0.66, blue: 0.92).opacity(0.40)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: DesktopContextMetrics.adwaitaRibbonWidth, height: DesktopContextMetrics.adwaitaRibbonHeight)
                .rotationEffect(.degrees(DesktopContextMetrics.adwaitaRibbonAngleB))
                .offset(x: DesktopContextMetrics.wallpaperOffsetNear, y: DesktopContextMetrics.wallpaperOffsetVertical)
        }
    }

    // MARK: - GNOME Top Panel

    private var gnomeTopPanel: some View {
        ZStack {
            // Centered GNOME Clock
            Text("Dec 14  09:41")
                .font(.system(size: DesktopContextMetrics.gnomeTopBarFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)

            HStack(spacing: 0) {
                // Left: Activities Workspace Pill
                HStack(spacing: DesktopContextMetrics.gnomeActivitiesDotSpacing) {
                    Capsule()
                        .fill(Color.white.opacity(0.92))
                        .frame(
                            width: DesktopContextMetrics.gnomeActivitiesDotWidth,
                            height: DesktopContextMetrics.gnomeActivitiesDotHeight
                        )
                    Circle()
                        .fill(Color.white.opacity(0.45))
                        .frame(
                            width: DesktopContextMetrics.gnomeActivitiesSecondaryDotSize,
                            height: DesktopContextMetrics.gnomeActivitiesSecondaryDotSize
                        )
                    Text("Activities")
                        .font(.system(size: DesktopContextMetrics.gnomeTopBarFontSize, weight: .medium))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, DesktopContextMetrics.gnomeActivitiesPillHorizontalPadding)
                .padding(.vertical, DesktopContextMetrics.gnomeActivitiesPillVerticalPadding)

                Spacer(minLength: 0)

                // Right: Live 22×22 px Symbolic Tray Icon + Network / Volume / Power
                HStack(spacing: DesktopContextMetrics.gnomeTopBarStatusSpacing) {
                    gnomeSymbolicTrayIcon

                    Image(systemName: "wifi")
                        .font(.system(size: DesktopContextMetrics.gnomeTopBarSymbolSize, weight: .medium))
                        .foregroundStyle(.white)

                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: DesktopContextMetrics.gnomeTopBarSymbolSize, weight: .medium))
                        .foregroundStyle(.white)

                    Image(systemName: "power")
                        .font(.system(size: DesktopContextMetrics.gnomeTopBarSymbolSize, weight: .medium))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, DesktopContextMetrics.gnomeTopBarHorizontalPadding)
        }
        .frame(height: DesktopContextMetrics.gnomeTopBarHeight)
        .background(Color.black.opacity(0.84))
    }

    @ViewBuilder
    private var gnomeSymbolicTrayIcon: some View {
        let trayImage: CGImage? = {
            if viewModel.project.trayIcon.renderingMode == .fullColor {
                return viewModel.trayPreviewColor ?? viewModel.trayPreviewDark
            }
            return viewModel.trayPreviewDark
        }()

        if let trayImage {
            Image(decorative: trayImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: StudioMetrics.trayPreview22Size, height: StudioMetrics.trayPreview22Size)
                .help("Live 22×22 px GNOME Symbolic Tray Icon")
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: DesktopContextMetrics.gnomeTopBarSymbolSize))
                .foregroundStyle(.white)
                .frame(width: StudioMetrics.trayPreview22Size, height: StudioMetrics.trayPreview22Size)
        }
    }

    // MARK: - GNOME Dash / Dock

    private var gnomeDash: some View {
        HStack(alignment: .center, spacing: DesktopContextMetrics.gnomeDashItemSpacing) {
            gnomeDashTile(isActive: false) {
                gnomeVectorIcon(
                    symbol: "folder.fill",
                    topColor: Color(red: 0.24, green: 0.62, blue: 0.94),
                    bottomColor: Color(red: 0.14, green: 0.44, blue: 0.80)
                )
            }
            gnomeDashTile(isActive: false) {
                gnomeVectorIcon(
                    symbol: "safari.fill",
                    topColor: Color(red: 0.22, green: 0.72, blue: 0.96),
                    bottomColor: Color(red: 0.10, green: 0.44, blue: 0.84)
                )
            }
            gnomeDashTile(isActive: false) {
                gnomeTerminalIcon
            }

            gnomeDashTile(isActive: true) {
                liveUserDashIcon
            }

            gnomeDashTile(isActive: false) {
                gnomeVectorIcon(
                    symbol: "gearshape.fill",
                    topColor: Color(red: 0.50, green: 0.54, blue: 0.60),
                    bottomColor: Color(red: 0.28, green: 0.31, blue: 0.36)
                )
            }
        }
        .padding(.horizontal, DesktopContextMetrics.gnomeDashHorizontalPadding)
        .padding(.vertical, DesktopContextMetrics.gnomeDashVerticalPadding)
        .background(
            Color(red: 0.12, green: 0.13, blue: 0.16).opacity(0.80),
            in: RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashCornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }

    private func gnomeDashTile<Content: View>(
        isActive: Bool,
        @ViewBuilder icon: () -> Content
    ) -> some View {
        VStack(spacing: DesktopContextMetrics.gnomeDashDotSpacing) {
            icon()
                .frame(width: DesktopContextMetrics.gnomeDashIconSize, height: DesktopContextMetrics.gnomeDashIconSize)

            Circle()
                .fill(Color(red: 0.24, green: 0.66, blue: 0.98))
                .frame(width: DesktopContextMetrics.gnomeDashDotSize, height: DesktopContextMetrics.gnomeDashDotSize)
                .opacity(isActive ? 1 : 0)
        }
    }

    @ViewBuilder
    private var liveUserDashIcon: some View {
        if let cgImage = viewModel.fullBleedPreviewImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: DesktopContextMetrics.gnomeDashIconSize, height: DesktopContextMetrics.gnomeDashIconSize)
                .clipShape(RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashIconRadius, style: .continuous))
                .help("\(viewModel.project.name) (48×48 pt GNOME Dash)")
        } else {
            RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashIconRadius, style: .continuous)
                .fill(.quaternary)
                .frame(width: DesktopContextMetrics.gnomeDashIconSize, height: DesktopContextMetrics.gnomeDashIconSize)
        }
    }

    private func gnomeVectorIcon(symbol: String, topColor: Color, bottomColor: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashIconRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [topColor, bottomColor],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: symbol)
                .font(.system(size: DesktopContextMetrics.gnomeDashVectorSymbolSize, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    private var gnomeTerminalIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashIconRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.24, green: 0.26, blue: 0.30),
                            Color(red: 0.12, green: 0.13, blue: 0.16),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Text("$_")
                .font(.system(size: DesktopContextMetrics.gnomeDashTerminalFontSize, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
        }
    }
}
