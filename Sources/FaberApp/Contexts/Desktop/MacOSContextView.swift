import FaberCore
import SwiftUI

/// Authentic macOS desktop context preview:
/// - Light & Dark multi-stop aurora/mesh wallpaper switcher
/// - Top Menu Bar with Apple logo, `Finder  File  Edit  View`, live `18×18pt` Menu Bar Tray icon, Wi-Fi, Battery, Control Center, and Clock
/// - Bottom Liquid Glass Dock with real `NSWorkspace` Finder, Safari, Terminal, Notes, and System Settings icons
///   side-by-side with the user's live app icon at exact 1:1 `52×52pt` scale.
struct MacOSContextView: View {
    @Bindable var viewModel: StudioViewModel
    private let iconProvider = SystemIconProvider.shared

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
        .onAppear {
            iconProvider.preloadAll()
        }
    }

    // MARK: - Controls & Caption

    private var controlsBar: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            Text("macOS Desktop")
                .font(.headline)

            Spacer(minLength: 0)

            Picker("Wallpaper", selection: $viewModel.dockWallpaperDark) {
                Text("Light").tag(false)
                Text("Dark").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: DesktopContextMetrics.controlsPickerWidth)
        }
        .frame(maxWidth: StudioMetrics.contextViewportMaxWidth)
    }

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
        }
    }

    // MARK: - Simulated macOS Desktop

    private var desktopViewport: some View {
        ZStack {
            macOSWallpaper(isDark: viewModel.dockWallpaperDark)

            VStack(spacing: 0) {
                topMenuBar
                Spacer(minLength: 0)
                bottomDock
                    .padding(.bottom, DesktopContextMetrics.macDockBottomPadding)
            }
        }
    }

    private func macOSWallpaper(isDark: Bool) -> some View {
        ZStack {
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.05, green: 0.07, blue: 0.16),
                        Color(red: 0.09, green: 0.14, blue: 0.28),
                        Color(red: 0.13, green: 0.24, blue: 0.36),
                        Color(red: 0.06, green: 0.10, blue: 0.18),
                    ]
                    : [
                        Color(red: 0.56, green: 0.78, blue: 0.96),
                        Color(red: 0.73, green: 0.87, blue: 0.97),
                        Color(red: 0.94, green: 0.86, blue: 0.78),
                        Color(red: 0.64, green: 0.79, blue: 0.88),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Circle()
                .fill(
                    RadialGradient(
                        colors: isDark
                            ? [Color(red: 0.18, green: 0.64, blue: 0.72).opacity(0.65), .clear]
                            : [Color(red: 0.98, green: 0.76, blue: 0.52).opacity(0.75), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: DesktopContextMetrics.wallpaperOrbLarge * 0.5
                    )
                )
                .frame(width: DesktopContextMetrics.wallpaperOrbLarge, height: DesktopContextMetrics.wallpaperOrbLarge)
                .offset(x: -DesktopContextMetrics.wallpaperOffsetMid, y: -DesktopContextMetrics.wallpaperOffsetVertical)
                .blur(radius: DesktopContextMetrics.wallpaperBlurLarge)

            Circle()
                .fill(
                    RadialGradient(
                        colors: isDark
                            ? [Color(red: 0.54, green: 0.24, blue: 0.74).opacity(0.55), .clear]
                            : [Color(red: 0.32, green: 0.64, blue: 0.96).opacity(0.58), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: DesktopContextMetrics.wallpaperOrbMedium * 0.5
                    )
                )
                .frame(width: DesktopContextMetrics.wallpaperOrbMedium, height: DesktopContextMetrics.wallpaperOrbMedium)
                .offset(x: DesktopContextMetrics.wallpaperOffsetFar, y: -DesktopContextMetrics.wallpaperOffsetVertical * 0.5)
                .blur(radius: DesktopContextMetrics.wallpaperBlurLarge)

            Ellipse()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [
                                Color(red: 0.90, green: 0.36, blue: 0.52).opacity(0.32),
                                Color(red: 0.12, green: 0.44, blue: 0.62).opacity(0.42),
                            ]
                            : [
                                Color(red: 0.28, green: 0.56, blue: 0.76).opacity(0.40),
                                Color(red: 0.96, green: 0.80, blue: 0.68).opacity(0.45),
                            ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(maxWidth: StudioMetrics.contextViewportMaxWidth)
                .frame(height: DesktopContextMetrics.wallpaperOrbSmall)
                .offset(y: DesktopContextMetrics.wallpaperOffsetMid)
                .blur(radius: DesktopContextMetrics.wallpaperBlurMedium)
        }
    }

    // MARK: - Top Menu Bar

    private var topMenuBar: some View {
        let isDark = viewModel.dockWallpaperDark
        let inkColor: Color = isDark ? .white : Color.black.opacity(0.88)

        return HStack(spacing: DesktopContextMetrics.macMenuBarItemSpacing) {
            Image(systemName: "apple.logo")
                .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .semibold))
                .foregroundStyle(inkColor)

            Text("Finder")
                .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .semibold))
                .foregroundStyle(inkColor)

            Text("File")
                .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
                .foregroundStyle(inkColor.opacity(0.92))

            Text("Edit")
                .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
                .foregroundStyle(inkColor.opacity(0.92))

            Text("View")
                .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .regular))
                .foregroundStyle(inkColor.opacity(0.92))

            Spacer(minLength: 0)

            HStack(spacing: DesktopContextMetrics.macMenuBarStatusSpacing) {
                menuBarTrayIcon(isDark: isDark)

                Image(systemName: "wifi")
                    .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                    .foregroundStyle(inkColor)

                Image(systemName: "battery.100percent")
                    .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                    .foregroundStyle(inkColor)

                Image(systemName: "switch.2")
                    .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                    .foregroundStyle(inkColor)

                Text("Tue 9:41 AM")
                    .font(.system(size: DesktopContextMetrics.macMenuBarFontSize, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(inkColor)
            }
        }
        .padding(.horizontal, DesktopContextMetrics.macMenuBarHorizontalPadding)
        .frame(height: DesktopContextMetrics.macMenuBarHeight)
        .background(isDark ? Color.black.opacity(0.32) : Color.white.opacity(0.55))
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private func menuBarTrayIcon(isDark: Bool) -> some View {
        let trayImage: CGImage? = {
            if viewModel.project.trayIcon.renderingMode == .fullColor {
                return viewModel.trayPreviewColor ?? (isDark ? viewModel.trayPreviewDark : viewModel.trayPreviewLight)
            }
            return isDark ? viewModel.trayPreviewDark : viewModel.trayPreviewLight
        }()

        if let trayImage {
            Image(decorative: trayImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: StudioMetrics.trayPreview18Size, height: StudioMetrics.trayPreview18Size)
                .help("Live 18×18 pt Menu Bar Icon")
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: DesktopContextMetrics.macMenuBarSymbolSize, weight: .medium))
                .foregroundStyle(isDark ? Color.white : Color.black)
                .frame(width: StudioMetrics.trayPreview18Size, height: StudioMetrics.trayPreview18Size)
        }
    }

    // MARK: - Bottom Liquid Glass Dock

    private var bottomDock: some View {
        let dockContent = HStack(alignment: .center, spacing: StudioMetrics.dockIconSpacing) {
            systemDockTile(.finder, isActive: true)
            systemDockTile(.safari, isActive: false)
            systemDockTile(.terminal, isActive: false)

            liveUserDockTile

            systemDockTile(.notes, isActive: false)
            systemDockTile(.systemSettings, isActive: false)
        }
        .padding(.horizontal, StudioMetrics.dockTrayHorizontalPadding)
        .padding(.vertical, StudioMetrics.dockTrayVerticalPadding)

        return Group {
            if #available(macOS 26, *) {
                dockContent
                    .glassEffect(
                        .regular,
                        in: RoundedRectangle(cornerRadius: StudioMetrics.radiusDockTray, style: .continuous)
                    )
            } else {
                dockContent
                    .background(
                        .ultraThinMaterial,
                        in: RoundedRectangle(cornerRadius: StudioMetrics.radiusDockTray, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: StudioMetrics.radiusDockTray, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5)
                    )
            }
        }
        .shadow(
            color: Color.black.opacity(viewModel.dockWallpaperDark ? 0.36 : 0.18),
            radius: DesktopContextMetrics.macDockShadowRadius,
            y: DesktopContextMetrics.macDockShadowOffsetY
        )
    }

    private func systemDockTile(_ app: SystemAppIcon, isActive: Bool) -> some View {
        VStack(spacing: DesktopContextMetrics.macDockDotSpacing) {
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
        .help(app.displayName)
    }

    private var liveUserDockTile: some View {
        VStack(spacing: DesktopContextMetrics.macDockDotSpacing) {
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

            dockRunningDot(isActive: true)
        }
        .help("\(viewModel.project.name) (Live 52×52 pt)")
    }

    private func dockRunningDot(isActive: Bool) -> some View {
        Circle()
            .fill(viewModel.dockWallpaperDark ? Color.white.opacity(0.88) : Color.black.opacity(0.75))
            .frame(width: StudioMetrics.dockDotSize, height: StudioMetrics.dockDotSize)
            .opacity(isActive ? 1 : 0)
    }
}
