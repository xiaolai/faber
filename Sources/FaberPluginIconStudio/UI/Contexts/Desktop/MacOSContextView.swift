import FaberIconCore
import FaberCore
import SwiftUI

/// Designer-grade macOS 26/27 desktop context preview:
/// - Bundled `macos-tahoe-light/dark.jpg` photographic wallpapers + optional live `NSWorkspace` Desktop wallpaper
/// - Translucent `26pt` Menu Bar with active app name, standard menus, live `18×18pt` Tray icon, and status cluster
/// - Floating macOS 26/27 Liquid Glass Dock with `0.75pt` top-specular inner rim, subtle hover lift,
///   and real `NSWorkspace` neighbor icons (`Finder`, `Safari`, `Messages`, `Notes`, `Terminal` | `System Settings`)
///   side-by-side with the user's live app icon at exact 1:1 `52×52pt` scale.
struct MacOSContextView: View {
    @Bindable var viewModel: StudioViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var liveDesktopWallpaper: CGImage?
    @State private var hoveredTileID: String?

    private let iconProvider = SystemIconProvider.shared
    private let wallpaperProvider = WallpaperProvider.shared

    private var isDarkChrome: Bool {
        viewModel.macWallpaperMode != .light
    }

    private var activeAppName: String {
        let trimmed = viewModel.project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Faber" : trimmed
    }

    private var wallpaperCaption: String {
        switch viewModel.macWallpaperMode {
        case .light: return "Tahoe Light"
        case .dark: return "Tahoe Dark"
        case .desktop: return "Mac Wallpaper"
        }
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
        .onAppear {
            iconProvider.preloadAll()
        }
        .task(id: viewModel.macWallpaperMode) {
            guard viewModel.macWallpaperMode == .desktop else { return }
            liveDesktopWallpaper = await wallpaperProvider.loadLiveDesktopWallpaper()
        }
    }

    // MARK: - Caption Footer

    private var captionFooter: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Label("Real NSWorkspace System Icons", systemImage: "checkmark.seal")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("•")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Text("52 pt 1:1 Dock Scale")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Text("•")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Text("18 pt Menu Bar Tray")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Text("•")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Text(wallpaperCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Simulated macOS Desktop

    private var desktopViewport: some View {
        ZStack {
            macOSWallpaper

            VStack(spacing: 0) {
                topMenuBar
                Spacer(minLength: 0)
                bottomDock
                    .padding(.bottom, DesktopContextMetrics.macDockBottomPadding)
            }
        }
    }

    private var resolvedWallpaperImage: CGImage? {
        switch viewModel.macWallpaperMode {
        case .light:
            return wallpaperProvider.image(for: .macOSLight)
        case .dark:
            return wallpaperProvider.image(for: .macOSDark)
        case .desktop:
            return liveDesktopWallpaper ?? wallpaperProvider.image(for: .macOSDark)
        }
    }

    private var macOSWallpaper: some View {
        GeometryReader { proxy in
            if let cgImage = resolvedWallpaperImage {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else {
                Rectangle()
                    .fill(isDarkChrome ? Color.black : Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    // MARK: - Translucent 26pt Menu Bar

    private var topMenuBar: some View {
        let inkColor: Color = isDarkChrome
            ? .white
            : Color.black.opacity(DesktopContextMetrics.macMenuBarInkLightOpacity)

        return HStack(spacing: DesktopContextMetrics.macMenuBarItemSpacing) {
            Image(systemName: "apple.logo")
                .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                .foregroundStyle(inkColor)

            menuBarAppLabels(inkColor: inkColor)

            Spacer(minLength: 0)

            HStack(spacing: DesktopContextMetrics.macMenuBarStatusSpacing) {
                menuBarTrayIcon

                Image(systemName: "wifi")
                    .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                    .foregroundStyle(inkColor)

                Image(systemName: "magnifyingglass")
                    .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                    .foregroundStyle(inkColor)

                Image(systemName: "switch.2")
                    .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                    .foregroundStyle(inkColor)

                Image(systemName: "battery.100percent")
                    .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                    .foregroundStyle(inkColor)

                Text("Tue Dec 15  9:41 AM")
                    .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(inkColor)
            }
        }
        .padding(.horizontal, DesktopContextMetrics.macMenuBarHorizontalPadding)
        .frame(height: DesktopContextMetrics.macMenuBarHeight)
        .background(
            isDarkChrome
                ? Color.black.opacity(DesktopContextMetrics.macMenuBarDarkTintOpacity)
                : Color.white.opacity(DesktopContextMetrics.macMenuBarLightTintOpacity)
        )
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(
                    isDarkChrome
                        ? Color.white.opacity(DesktopContextMetrics.macMenuBarHairlineDarkOpacity)
                        : Color.black.opacity(DesktopContextMetrics.macMenuBarHairlineLightOpacity)
                )
                .frame(height: DesktopContextMetrics.hairlineWidth)
        }
    }

    @ViewBuilder
    private func menuBarAppLabels(inkColor: Color) -> some View {
        Text(activeAppName)
            .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .semibold))
            .foregroundStyle(inkColor)
            .lineLimit(1)

        Text("File")
            .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
            .foregroundStyle(inkColor.opacity(DesktopContextMetrics.macMenuBarItemSecondaryOpacity))

        Text("Edit")
            .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
            .foregroundStyle(inkColor.opacity(DesktopContextMetrics.macMenuBarItemSecondaryOpacity))

        Text("View")
            .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
            .foregroundStyle(inkColor.opacity(DesktopContextMetrics.macMenuBarItemSecondaryOpacity))

        Text("Window")
            .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
            .foregroundStyle(inkColor.opacity(DesktopContextMetrics.macMenuBarItemSecondaryOpacity))

        Text("Help")
            .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
            .foregroundStyle(inkColor.opacity(DesktopContextMetrics.macMenuBarItemSecondaryOpacity))
    }

    @ViewBuilder
    private var menuBarTrayIcon: some View {
        let showAlertDot = viewModel.previewBadgeMode.isEnabled
        let trayImage: CGImage? = {
            if viewModel.project.trayIcon.renderingMode == .fullColor {
                let primary = showAlertDot ? viewModel.trayPreviewColorAttention : viewModel.trayPreviewColor
                let fallback = showAlertDot
                    ? (isDarkChrome ? viewModel.trayPreviewDarkAttention : viewModel.trayPreviewLightAttention)
                    : (isDarkChrome ? viewModel.trayPreviewDark : viewModel.trayPreviewLight)
                return primary ?? fallback
            }
            if showAlertDot {
                return isDarkChrome
                    ? (viewModel.trayPreviewDarkAttention ?? viewModel.trayPreviewDark)
                    : (viewModel.trayPreviewLightAttention ?? viewModel.trayPreviewLight)
            }
            return isDarkChrome ? viewModel.trayPreviewDark : viewModel.trayPreviewLight
        }()

        if let trayImage {
            Image(decorative: trayImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: StudioMetrics.trayPreview18Size, height: StudioMetrics.trayPreview18Size)
                .help(showAlertDot ? "Live 18×18 pt Menu Bar Icon (Active Alert Dot)" : "Live 18×18 pt Menu Bar Icon")
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                .foregroundStyle(isDarkChrome ? Color.white : Color.black)
                .frame(width: StudioMetrics.trayPreview18Size, height: StudioMetrics.trayPreview18Size)
        }
    }

    // MARK: - Bottom Liquid Glass Dock

    private var bottomDock: some View {
        let dockShape = RoundedRectangle(cornerRadius: DesktopContextMetrics.macDockCornerRadius, style: .continuous)
        let dockContent = HStack(alignment: .center, spacing: StudioMetrics.dockIconSpacing) {
            systemDockTile(.finder, isActive: true)
            systemDockTile(.safari, isActive: false)
            systemDockTile(.messages, isActive: false)
            systemDockTile(.notes, isActive: false)

            liveUserDockTile

            systemDockTile(.terminal, isActive: false)

            dockDivider

            systemDockTile(.systemSettings, isActive: false)
        }
        .padding(.horizontal, StudioMetrics.dockTrayHorizontalPadding)
        .padding(.vertical, StudioMetrics.dockTrayVerticalPadding)

        return Group {
            if #available(macOS 26, *) {
                dockContent
                    .glassEffect(.regular, in: dockShape)
            } else {
                dockContent
                    .background(.ultraThinMaterial, in: dockShape)
            }
        }
        .overlay {
            dockShape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(DesktopContextMetrics.macDockSpecularTopOpacity),
                            Color.white.opacity(DesktopContextMetrics.macDockSpecularBottomOpacity),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: DesktopContextMetrics.specularRimWidth
                )
        }
        .shadow(
            color: Color.black.opacity(
                isDarkChrome
                    ? DesktopContextMetrics.macDockShadowDarkOpacity
                    : DesktopContextMetrics.macDockShadowLightOpacity
            ),
            radius: DesktopContextMetrics.macDockShadowRadius,
            y: DesktopContextMetrics.macDockShadowOffsetY
        )
    }

    private var dockDivider: some View {
        Rectangle()
            .fill(
                isDarkChrome
                    ? Color.white.opacity(DesktopContextMetrics.macDockSeparatorDarkOpacity)
                    : Color.black.opacity(DesktopContextMetrics.macDockSeparatorLightOpacity)
            )
            .frame(
                width: DesktopContextMetrics.macDockSeparatorWidth,
                height: DesktopContextMetrics.macDockSeparatorHeight
            )
            .padding(.horizontal, DesktopContextMetrics.macDockSeparatorHorizontalPadding)
    }

    private func systemDockTile(_ app: SystemAppIcon, isActive: Bool) -> some View {
        let tileID = app.id
        let isHovered = hoveredTileID == tileID

        return VStack(spacing: DesktopContextMetrics.macDockDotSpacing) {
            if let cgImage = iconProvider.icon(for: app) {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: StudioMetrics.dockTileFrameSize, height: StudioMetrics.dockTileFrameSize)
            } else {
                RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: StudioMetrics.dockIconSize, height: StudioMetrics.dockIconSize)
            }

            dockRunningDot(isActive: isActive)
        }
        .scaleEffect(isHovered && !reduceMotion ? DesktopContextMetrics.macDockHoverScale : 1.0, anchor: .bottom)
        .animation(
            reduceMotion ? nil : .spring(duration: DesktopContextMetrics.macDockHoverDuration),
            value: isHovered
        )
        .onHover { hovering in
            hoveredTileID = hovering ? tileID : (hoveredTileID == tileID ? nil : hoveredTileID)
        }
        .help(app.displayName)
    }

    private var liveUserDockTile: some View {
        let tileID = "faber.live.user.icon"
        let isHovered = hoveredTileID == tileID

        return VStack(spacing: DesktopContextMetrics.macDockDotSpacing) {
            ZStack(alignment: .topTrailing) {
                if let cgImage = viewModel.previewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: StudioMetrics.dockTileFrameSize, height: StudioMetrics.dockTileFrameSize)
                } else {
                    RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: StudioMetrics.dockIconSize, height: StudioMetrics.dockIconSize)
                }

                if let badgeText = viewModel.previewBadgeMode.badgeText {
                    macOSDockBadgePill(text: badgeText)
                        .offset(x: DesktopContextMetrics.macDockBadgeOffsetX, y: DesktopContextMetrics.macDockBadgeOffsetY)
                }
            }

            dockRunningDot(isActive: true)
        }
        .scaleEffect(isHovered && !reduceMotion ? DesktopContextMetrics.macDockHoverScale : 1.0, anchor: .bottom)
        .animation(
            reduceMotion ? nil : .spring(duration: DesktopContextMetrics.macDockHoverDuration),
            value: isHovered
        )
        .onHover { hovering in
            hoveredTileID = hovering ? tileID : (hoveredTileID == tileID ? nil : hoveredTileID)
        }
        .help("\(activeAppName) (Live 52×52 pt)")
    }

    private func macOSDockBadgePill(text: String) -> some View {
        let hPad: CGFloat = text.count > 1 ? DesktopContextMetrics.macDockBadgeHorizontalPadding : 0
        return Text(text)
            .font(.system(size: DesktopContextMetrics.macDockBadgeFontSize, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, hPad)
            .frame(minWidth: DesktopContextMetrics.macDockBadgeMinSize, minHeight: DesktopContextMetrics.macDockBadgeMinSize)
            .background(DesktopContextMetrics.macDockBadgeBackgroundColor, in: Capsule())
            .shadow(color: Color.black.opacity(0.28), radius: 2, y: 1)
    }

    private func dockRunningDot(isActive: Bool) -> some View {
        Circle()
            .fill(
                isDarkChrome
                    ? Color.white.opacity(DesktopContextMetrics.macDockRunningDotDarkOpacity)
                    : Color.black.opacity(DesktopContextMetrics.macDockRunningDotLightOpacity)
            )
            .frame(width: StudioMetrics.dockDotSize, height: StudioMetrics.dockDotSize)
            .opacity(isActive ? 1 : 0)
    }
}
