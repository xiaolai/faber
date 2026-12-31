import FaberIconCore
import FaberCore
import SwiftUI

/// Designer-grade Linux GNOME 47+ desktop context preview:
/// - Bundled `linux-adwaita-light/dark.jpg` photographic wallpapers (controlled by `StageEnvironmentBar`)
/// - GNOME 47+ `28pt` Top Bar (`Activities` workspace pill | centered clock | live `22×22px` symbolic tray icon + Quick Settings)
/// - Floating GNOME 47+ Adwaita dark pill Dash with dimensional `AdwaitaVectorIconView` neighbors
///   (`Files`, `Firefox`, `Terminal`, `[User's Live Icon]`, `Software`, `Settings` | `Show Apps` 3×3 grid).
struct LinuxContextView: View {
    @Bindable var viewModel: StudioViewModel
    private let wallpaperProvider = WallpaperProvider.shared

    private var isDarkWallpaper: Bool {
        viewModel.linuxWallpaperDark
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

            captionFooter

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }

    // MARK: - Caption Footer

    private var captionFooter: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Text(
                viewModel.usesBackgroundPlate(for: .linux)
                    ? "48×48 pt GNOME 47 Adwaita Dash · Plated"
                    : "48×48 pt GNOME 47 Adwaita Dash · Freeform Subject"
            )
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

    // MARK: - Simulated GNOME 47 Desktop

    private var desktopViewport: some View {
        ZStack {
            adwaitaWallpaper

            VStack(spacing: 0) {
                gnomeTopPanel
                Spacer(minLength: 0)
                gnomeDash
                    .padding(.bottom, DesktopContextMetrics.gnomeDashBottomPadding)
            }
        }
    }

    private var adwaitaWallpaper: some View {
        GeometryReader { proxy in
            if let cgImage = wallpaperProvider.image(for: isDarkWallpaper ? .linuxDark : .linuxLight) {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else {
                Rectangle()
                    .fill(DesktopContextMetrics.gnomeTopBarColor)
            }
        }
    }

    // MARK: - GNOME 47+ Top Bar

    private var gnomeTopPanel: some View {
        ZStack {
            // Centered GNOME Clock
            Text("Tue Dec 15  09:41")
                .font(.system(size: DesktopContextMetrics.gnomeTopBarFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)

            HStack(spacing: 0) {
                // Left: Activities Workspace Pill
                HStack(spacing: DesktopContextMetrics.gnomeActivitiesDotSpacing) {
                    Capsule()
                        .fill(Color.white.opacity(DesktopContextMetrics.gnomeActivitiesActiveOpacity))
                        .frame(
                            width: DesktopContextMetrics.gnomeActivitiesDotWidth,
                            height: DesktopContextMetrics.gnomeActivitiesDotHeight
                        )
                    Circle()
                        .fill(Color.white.opacity(DesktopContextMetrics.gnomeActivitiesDimOpacity))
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

                // Right: Live 22×22 px Symbolic Tray Icon + Quick Settings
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
        .background(DesktopContextMetrics.gnomeTopBarColor.opacity(DesktopContextMetrics.gnomeTopBarBackgroundOpacity))
    }

    @ViewBuilder
    private var gnomeSymbolicTrayIcon: some View {
        let showAlertDot = viewModel.previewBadgeMode.isEnabled
        let trayImage: CGImage? = {
            if viewModel.project.trayIcon.renderingMode == .fullColor {
                let primary = showAlertDot ? viewModel.trayPreviewColorAttention : viewModel.trayPreviewColor
                let fallback = showAlertDot ? viewModel.trayPreviewDarkAttention : viewModel.trayPreviewDark
                return primary ?? fallback
            }
            return showAlertDot
                ? (viewModel.trayPreviewDarkAttention ?? viewModel.trayPreviewDark)
                : viewModel.trayPreviewDark
        }()

        if let trayImage {
            Image(decorative: trayImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: DesktopContextMetrics.gnomeTopBarTraySize, height: DesktopContextMetrics.gnomeTopBarTraySize)
                .help(showAlertDot ? "Live 22×22 px GNOME Attention Symbolic Tray Icon" : "Live 22×22 px GNOME Symbolic Tray Icon")
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: DesktopContextMetrics.gnomeTopBarSymbolSize))
                .foregroundStyle(.white)
                .frame(width: DesktopContextMetrics.gnomeTopBarTraySize, height: DesktopContextMetrics.gnomeTopBarTraySize)
        }
    }

    // MARK: - GNOME 47+ Floating Adwaita Dark Pill Dash

    private var gnomeDash: some View {
        let dashShape = RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashCornerRadius, style: .continuous)

        return HStack(alignment: .center, spacing: DesktopContextMetrics.gnomeDashItemSpacing) {
            gnomeDashTile(isActive: false) {
                AdwaitaVectorIconView(kind: .files, size: DesktopContextMetrics.gnomeDashIconSize)
            }
            gnomeDashTile(isActive: false) {
                AdwaitaVectorIconView(kind: .firefox, size: DesktopContextMetrics.gnomeDashIconSize)
            }
            gnomeDashTile(isActive: false) {
                AdwaitaVectorIconView(kind: .terminal, size: DesktopContextMetrics.gnomeDashIconSize)
            }

            gnomeDashTile(isActive: true) {
                liveUserDashIcon
            }

            gnomeDashTile(isActive: false) {
                AdwaitaVectorIconView(kind: .software, size: DesktopContextMetrics.gnomeDashIconSize)
            }
            gnomeDashTile(isActive: false) {
                AdwaitaVectorIconView(kind: .settings, size: DesktopContextMetrics.gnomeDashIconSize)
            }

            Rectangle()
                .fill(Color.white.opacity(DesktopContextMetrics.gnomeDashDividerOpacity))
                .frame(
                    width: DesktopContextMetrics.gnomeDashDividerWidth,
                    height: DesktopContextMetrics.gnomeDashDividerHeight
                )

            gnomeDashTile(isActive: false) {
                gnomeShowAppsGrid
            }
        }
        .padding(.horizontal, DesktopContextMetrics.gnomeDashHorizontalPadding)
        .padding(.vertical, DesktopContextMetrics.gnomeDashVerticalPadding)
        .background(
            DesktopContextMetrics.gnomeDashColor.opacity(DesktopContextMetrics.gnomeDashBackgroundOpacity),
            in: dashShape
        )
        .overlay(
            dashShape
                .strokeBorder(
                    Color.white.opacity(DesktopContextMetrics.gnomeDashRimOpacity),
                    lineWidth: DesktopContextMetrics.specularRimWidth
                )
        )
        .shadow(
            color: Color.black.opacity(DesktopContextMetrics.gnomeDashShadowOpacity),
            radius: DesktopContextMetrics.gnomeDashShadowRadius,
            y: DesktopContextMetrics.gnomeDashShadowOffsetY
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
                .fill(DesktopContextMetrics.gnomeDashActiveDotColor)
                .frame(width: DesktopContextMetrics.gnomeDashDotSize, height: DesktopContextMetrics.gnomeDashDotSize)
                .opacity(isActive ? 1 : 0)
        }
    }

    @ViewBuilder
    private var liveUserDashIcon: some View {
        let usePlate = viewModel.usesBackgroundPlate(for: .linux)
        ZStack(alignment: .topTrailing) {
            if usePlate {
                let platedSize = DesktopContextMetrics.gnomeDashIconSize * DesktopContextMetrics.gnomeDashAppIconScale
                let platedRadius = DesktopContextMetrics.gnomeDashIconRadius * DesktopContextMetrics.gnomeDashAppIconScale
                if let cgImage = viewModel.fullBleedPreviewImage(for: .linux) {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: platedSize, height: platedSize)
                        .clipShape(RoundedRectangle(cornerRadius: platedRadius, style: .continuous))
                        .shadow(
                            color: Color.black.opacity(DesktopContextMetrics.gnomeDashPlatedShadowOpacity),
                            radius: DesktopContextMetrics.gnomeDashPlatedShadowRadius,
                            y: DesktopContextMetrics.gnomeDashPlatedShadowOffsetY
                        )
                        .frame(width: DesktopContextMetrics.gnomeDashIconSize, height: DesktopContextMetrics.gnomeDashIconSize)
                        .help("\(activeAppName) (48×48 pt GNOME Dash · Plated)")
                } else {
                    RoundedRectangle(cornerRadius: platedRadius, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: platedSize, height: platedSize)
                        .frame(width: DesktopContextMetrics.gnomeDashIconSize, height: DesktopContextMetrics.gnomeDashIconSize)
                }
            } else {
                if let cgImage = viewModel.freeformDesktopPreviewImage(for: .linux) {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: DesktopContextMetrics.gnomeDashIconSize, height: DesktopContextMetrics.gnomeDashIconSize)
                        .shadow(color: Color.black.opacity(0.32), radius: 3, y: 1.5)
                        .help("\(activeAppName) (48×48 pt GNOME Dash · Freeform hicolor)")
                } else {
                    RoundedRectangle(cornerRadius: DesktopContextMetrics.gnomeDashIconRadius, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: DesktopContextMetrics.gnomeDashIconSize, height: DesktopContextMetrics.gnomeDashIconSize)
                }
            }

            if let badgeText = viewModel.previewBadgeMode.badgeText {
                let hPad: CGFloat = badgeText.count > 1 ? DesktopContextMetrics.gnomeBadgeHorizontalPadding : 0
                Text(badgeText)
                    .font(.system(size: DesktopContextMetrics.gnomeBadgeFontSize, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, hPad)
                    .frame(minWidth: DesktopContextMetrics.gnomeBadgeMinSize, minHeight: DesktopContextMetrics.gnomeBadgeMinSize)
                    .background(DesktopContextMetrics.gnomeBadgeBackgroundColor, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(DesktopContextMetrics.gnomeDashColor, lineWidth: 1.25)
                    )
                    .offset(x: DesktopContextMetrics.gnomeBadgeOffsetX, y: DesktopContextMetrics.gnomeBadgeOffsetY)
            }
        }
    }

    private var gnomeShowAppsGrid: some View {
        VStack(spacing: DesktopContextMetrics.gnomeShowAppsDotSpacing) {
            ForEach(DesktopContextMetrics.gnomeShowAppsGridRange, id: \.self) { _ in
                HStack(spacing: DesktopContextMetrics.gnomeShowAppsDotSpacing) {
                    ForEach(DesktopContextMetrics.gnomeShowAppsGridRange, id: \.self) { _ in
                        Circle()
                            .fill(Color.white.opacity(DesktopContextMetrics.gnomeShowAppsDotOpacity))
                            .frame(
                                width: DesktopContextMetrics.gnomeShowAppsDotSize,
                                height: DesktopContextMetrics.gnomeShowAppsDotSize
                            )
                    }
                }
            }
        }
        .accessibilityLabel("Show Apps")
        .help("Show Apps")
    }
}
