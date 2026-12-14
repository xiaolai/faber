import IconSmithCore
import SwiftUI

/// Built-in iOS neighbor apps rendered alongside the user's icon at exact 60×60 pt scale.
enum IOSNeighborApp: String, CaseIterable, Identifiable, Sendable {
    case calendar
    case photos
    case mail
    case notes
    case weather
    case music
    case settings

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .calendar: return "Calendar"
        case .photos: return "Photos"
        case .mail: return "Mail"
        case .notes: return "Notes"
        case .weather: return "Weather"
        case .music: return "Music"
        case .settings: return "Settings"
        }
    }
}

/// Realistic iOS/iPadOS Home Screen (Light/Dark/Clear/Tinted) + Settings (29 pt) & Notification (20 pt) legibility strip.
struct IOSContextView: View {
    @Bindable var viewModel: StudioViewModel

    private let gridColumns = Array(
        repeating: GridItem(.fixed(MobileWebMetrics.iosAppIconSize), spacing: MobileWebMetrics.iosHomeGridSpacingX),
        count: 4
    )

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: StudioMetrics.spaceLG) {
                controlsBar

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: StudioMetrics.spaceXXL) {
                        iosHomeScreenFrame
                        iosSmallContextStrip
                    }

                    VStack(spacing: StudioMetrics.spaceXL) {
                        iosHomeScreenFrame
                        iosSmallContextStrip
                    }
                }
                .frame(maxWidth: MobileWebMetrics.stageMaxWidth)
            }
            .frame(maxWidth: .infinity)
            .padding(StudioMetrics.spaceXL)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Controls Bar

    private var controlsBar: some View {
        HStack(spacing: MobileWebMetrics.controlBarSpacing) {
            Picker("Wallpaper", selection: $viewModel.iosWallpaperDark) {
                Text("Light Wallpaper").tag(false)
                Text("Dark Wallpaper").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Picker("Appearance", selection: $viewModel.selectedAppearance) {
                ForEach(IconAppearance.allCases, id: \.self) { appearance in
                    Text(appearance.displayName).tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Toggle("Badge", isOn: $viewModel.showIOSBadge)
                .toggleStyle(.checkbox)
                .controlSize(.small)
        }
    }

    // MARK: - iOS Home Screen Frame (316×446 pt)

    private var iosHomeScreenFrame: some View {
        ZStack {
            iosWallpaper

            VStack(spacing: 0) {
                iosStatusBar
                    .padding(.top, StudioMetrics.spaceSM)
                    .padding(.horizontal, StudioMetrics.spaceLG)

                Spacer(minLength: StudioMetrics.spaceLG)

                // 4×2 Home Screen Grid (exact 60×60 pt continuous squircles)
                LazyVGrid(columns: gridColumns, spacing: MobileWebMetrics.iosHomeGridSpacingY) {
                    neighborIconTile(.calendar)
                    neighborIconTile(.photos)
                    neighborIconTile(.mail)
                    userAppIconTile
                    neighborIconTile(.notes)
                    neighborIconTile(.weather)
                    neighborIconTile(.music)
                    neighborIconTile(.settings)
                }
                .padding(.horizontal, StudioMetrics.spaceLG)

                Spacer()

                iosDockStrip
                    .padding(.horizontal, StudioMetrics.spaceMD)
                    .padding(.bottom, StudioMetrics.spaceSM)

                Capsule()
                    .fill(statusBarForeground.opacity(MobileWebMetrics.iosClearRimOpacity))
                    .frame(
                        width: MobileWebMetrics.iosHomeIndicatorWidth,
                        height: MobileWebMetrics.iosHomeIndicatorHeight
                    )
                    .padding(.bottom, StudioMetrics.spaceSM)
            }
        }
        .frame(width: MobileWebMetrics.iosDeviceWidth, height: MobileWebMetrics.iosDeviceHeight)
        .clipShape(RoundedRectangle(cornerRadius: MobileWebMetrics.iosDeviceCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MobileWebMetrics.iosDeviceCornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: MobileWebMetrics.subtleStroke)
        )
        .shadow(
            color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
            radius: StudioMetrics.spaceMD,
            y: StudioMetrics.spaceXS
        )
    }

    private var iosWallpaper: some View {
        let colors: [Color] = viewModel.iosWallpaperDark
            ? [
                MobileWebMetrics.iosDarkWallpaperTop,
                MobileWebMetrics.iosDarkWallpaperMid,
                MobileWebMetrics.iosDarkWallpaperBottom,
            ]
            : [
                MobileWebMetrics.iosLightWallpaperTop,
                MobileWebMetrics.iosLightWallpaperMid,
                MobileWebMetrics.iosLightWallpaperBottom,
            ]

        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                if viewModel.selectedAppearance == .tinted {
                    MobileWebMetrics.iosTintedAccent.opacity(MobileWebMetrics.dimSurfaceOpacity)
                }
            }
    }

    private var statusBarForeground: Color {
        viewModel.iosWallpaperDark ? .white : Color(red: 0.10, green: 0.11, blue: 0.14)
    }

    private var iosStatusBar: some View {
        HStack {
            Text("9:41")
                .font(.system(size: MobileWebMetrics.iosStatusBarFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(statusBarForeground)

            Spacer()

            Capsule()
                .fill(Color.black)
                .frame(
                    width: MobileWebMetrics.iosDynamicIslandWidth,
                    height: MobileWebMetrics.iosDynamicIslandHeight
                )

            Spacer()

            HStack(spacing: StudioMetrics.spaceXS) {
                Image(systemName: "cellularbars")
                Image(systemName: "wifi")
                Image(systemName: "battery.100percent")
            }
            .font(.system(size: MobileWebMetrics.iosStatusIconSize, weight: .semibold))
            .foregroundStyle(statusBarForeground)
        }
    }

    // MARK: - User App Icon Tile (60×60 pt + Optional Badge)

    private var userAppIconTile: some View {
        VStack(spacing: MobileWebMetrics.microPadding) {
            ZStack(alignment: .topTrailing) {
                userIconImage(size: MobileWebMetrics.iosAppIconSize)
                    .overlay(iconAppearanceRim(size: MobileWebMetrics.iosAppIconSize))

                if viewModel.showIOSBadge {
                    Text("3")
                        .font(.system(size: MobileWebMetrics.iosBadgeFontSize, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(
                            width: MobileWebMetrics.iosBadgeDiameter,
                            height: MobileWebMetrics.iosBadgeDiameter
                        )
                        .background(Color.red, in: Circle())
                        .offset(x: MobileWebMetrics.iosBadgeOffsetX, y: MobileWebMetrics.iosBadgeOffsetY)
                }
            }

            Text(viewModel.project.name)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(statusBarForeground)
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    @ViewBuilder
    private func userIconImage(size: CGFloat) -> some View {
        let cornerRadius = size * StudioMetrics.radiusIOSIconRatio
        if let cgImage = viewModel.fullBleedPreviewImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.quaternary)
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func iconAppearanceRim(size: CGFloat) -> some View {
        let cornerRadius = size * StudioMetrics.radiusIOSIconRatio
        if viewModel.selectedAppearance == .clear {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    Color.white.opacity(MobileWebMetrics.iosClearRimOpacity),
                    lineWidth: MobileWebMetrics.subtleStroke
                )
        }
    }

    // MARK: - Neighbor System Icons (60×60 pt, Adapting to Light / Dark / Clear / Tinted)

    private func neighborIconTile(_ app: IOSNeighborApp) -> some View {
        VStack(spacing: MobileWebMetrics.microPadding) {
            neighborIconArtwork(app, size: MobileWebMetrics.iosAppIconSize)

            Text(app.displayName)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(statusBarForeground)
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    private func neighborIconArtwork(_ app: IOSNeighborApp, size: CGFloat) -> some View {
        let cornerRadius = size * StudioMetrics.radiusIOSIconRatio
        let appearance = viewModel.selectedAppearance

        return ZStack {
            neighborPlate(for: app, appearance: appearance)
            neighborGlyph(for: app, appearance: appearance, size: size)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(iconAppearanceRim(size: size))
    }

    @ViewBuilder
    private func neighborPlate(for app: IOSNeighborApp, appearance: IconAppearance) -> some View {
        switch appearance {
        case .clear:
            Color.white.opacity(MobileWebMetrics.iosClearPlateOpacity)
                .background(.ultraThinMaterial)
        case .tinted:
            MobileWebMetrics.iosTintedPlate
        case .dark:
            MobileWebMetrics.iosDarkIconPlate
        case .defaultLight:
            switch app {
            case .calendar, .photos:
                Color.white
            case .mail:
                LinearGradient(
                    colors: [Color.blue, Color.cyan],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .notes:
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color.yellow, Color.orange],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: MobileWebMetrics.iosNotesHeaderHeight)
                    Color.white
                }
            case .weather:
                LinearGradient(
                    colors: [Color.blue.opacity(0.85), Color.cyan.opacity(0.95)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            case .music:
                LinearGradient(
                    colors: [Color.pink, Color.red],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            case .settings:
                LinearGradient(
                    colors: [Color.gray.opacity(0.65), Color.gray.opacity(0.92)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }

    @ViewBuilder
    private func neighborGlyph(for app: IOSNeighborApp, appearance: IconAppearance, size: CGFloat) -> some View {
        let isSpecial = appearance != .defaultLight
        let glyphTint: Color = {
            switch appearance {
            case .defaultLight: return .white
            case .dark: return .white
            case .clear: return statusBarForeground
            case .tinted: return MobileWebMetrics.iosTintedAccent
            }
        }()

        switch app {
        case .calendar:
            VStack(spacing: 0) {
                Text("MON")
                    .font(.system(size: MobileWebMetrics.iosCalendarDayFontSize, weight: .bold))
                    .foregroundStyle(appearance == .tinted ? MobileWebMetrics.iosTintedAccent : Color.red)
                Text("14")
                    .font(.system(size: MobileWebMetrics.iosCalendarDateFontSize, weight: .light))
                    .monospacedDigit()
                    .foregroundStyle(appearance == .defaultLight ? Color.black : glyphTint)
            }
        case .photos:
            ZStack {
                ForEach(0..<8, id: \.self) { index in
                    Capsule()
                        .fill(photoPetalColor(index: index, appearance: appearance))
                        .frame(
                            width: MobileWebMetrics.iosPhotosPetalWidth,
                            height: MobileWebMetrics.iosPhotosPetalHeight
                        )
                        .offset(y: -MobileWebMetrics.iosPhotosPetalOffset)
                        .rotationEffect(.degrees(Double(index) * 45.0))
                }
            }
        case .mail:
            Image(systemName: "envelope.fill")
                .font(.system(size: MobileWebMetrics.iosNeighborGlyphSize))
                .foregroundStyle(isSpecial ? glyphTint : Color.white)
        case .notes:
            VStack(spacing: MobileWebMetrics.iosNotesLineSpacing) {
                if isSpecial {
                    Image(systemName: "note.text")
                        .font(.system(size: MobileWebMetrics.iosNeighborGlyphSize))
                        .foregroundStyle(appearance == .dark ? Color.yellow : glyphTint)
                } else {
                    Spacer(minLength: MobileWebMetrics.iosNotesHeaderHeight)
                    Capsule().fill(Color.gray.opacity(MobileWebMetrics.dimSurfaceOpacity)).frame(height: MobileWebMetrics.subtleStroke)
                    Capsule().fill(Color.gray.opacity(MobileWebMetrics.dimSurfaceOpacity)).frame(height: MobileWebMetrics.subtleStroke)
                    Capsule().fill(Color.gray.opacity(MobileWebMetrics.dimSurfaceOpacity)).frame(height: MobileWebMetrics.subtleStroke)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, StudioMetrics.spaceSM)
        case .weather:
            Image(systemName: "cloud.sun.fill")
                .font(.system(size: MobileWebMetrics.iosNeighborGlyphSize))
                .symbolRenderingMode(isSpecial ? .monochrome : .multicolor)
                .foregroundStyle(glyphTint)
        case .music:
            Image(systemName: "music.note")
                .font(.system(size: MobileWebMetrics.iosNeighborGlyphSize, weight: .semibold))
                .foregroundStyle(appearance == .dark ? Color.pink : glyphTint)
        case .settings:
            Image(systemName: "gearshape.fill")
                .font(.system(size: MobileWebMetrics.iosNeighborGlyphSize))
                .foregroundStyle(isSpecial ? glyphTint : Color.white.opacity(0.92))
        }
    }

    private func photoPetalColor(index: Int, appearance: IconAppearance) -> Color {
        switch appearance {
        case .tinted:
            return MobileWebMetrics.iosTintedAccent.opacity(0.65)
        case .clear:
            return statusBarForeground.opacity(0.55)
        case .defaultLight, .dark:
            let palette: [Color] = [.orange, .yellow, .green, .mint, .cyan, .blue, .purple, .pink]
            return palette[index % palette.count].opacity(0.85)
        }
    }

    private var iosDockStrip: some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            dockGlyphTile(systemImage: "phone.fill", plate: .green)
            dockGlyphTile(systemImage: "safari.fill", plate: .blue)
            dockGlyphTile(systemImage: "message.fill", plate: .green)
            userIconImage(size: MobileWebMetrics.iosDockIconSize)
        }
        .padding(.horizontal, StudioMetrics.spaceMD)
        .frame(maxWidth: .infinity)
        .frame(height: MobileWebMetrics.iosDockHeight)
        .background(
            Color.white.opacity(MobileWebMetrics.dockGlassOpacity),
            in: RoundedRectangle(cornerRadius: MobileWebMetrics.iosDockCornerRadius, style: .continuous)
        )
    }

    private func dockGlyphTile(systemImage: String, plate: Color) -> some View {
        let size = MobileWebMetrics.iosDockIconSize
        let cornerRadius = size * StudioMetrics.radiusIOSIconRatio
        let effectivePlate: Color = {
            switch viewModel.selectedAppearance {
            case .defaultLight: return plate
            case .dark: return MobileWebMetrics.iosDarkIconPlate
            case .clear: return Color.white.opacity(MobileWebMetrics.iosClearPlateOpacity)
            case .tinted: return MobileWebMetrics.iosTintedPlate
            }
        }()
        let glyphColor: Color = {
            switch viewModel.selectedAppearance {
            case .defaultLight: return .white
            case .dark: return plate
            case .clear: return statusBarForeground
            case .tinted: return MobileWebMetrics.iosTintedAccent
            }
        }()

        return ZStack {
            effectivePlate
            Image(systemName: systemImage)
                .font(.system(size: MobileWebMetrics.androidNeighborGlyphSize))
                .foregroundStyle(glyphColor)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    // MARK: - Dedicated iOS Small Context Strip (Settings 29 pt & Notification 20 pt)

    private var iosSmallContextStrip: some View {
        VStack(alignment: .leading, spacing: MobileWebMetrics.sectionGap) {
            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                Text("Small-Size Legibility Strip")
                    .font(.headline)
                Text("Verify crispness at iOS Settings (29 pt) and Notification (20 pt) slots.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 1. iOS Settings Row (29×29 pt)
            VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                Text("SETTINGS ROW · 29×29 PT")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: StudioMetrics.spaceMD) {
                    userIconImage(size: MobileWebMetrics.iosSettingsIconSize)

                    Text(viewModel.project.name)
                        .font(.body)

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, StudioMetrics.spaceMD)
                .padding(.vertical, MobileWebMetrics.compactPadding)
                .background(
                    .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
                    in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
                )
            }

            // 2. iOS Notification Banner (20×20 pt)
            VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                Text("NOTIFICATION BANNER · 20×20 PT")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                    HStack(spacing: StudioMetrics.spaceSM) {
                        userIconImage(size: MobileWebMetrics.iosNotificationIconSize)

                        Text(viewModel.project.name.uppercased())
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text("now")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    Text("Export bundle compiled for iOS 26 & iPadOS.")
                        .font(.callout)
                        .lineLimit(2)
                }
                .padding(StudioMetrics.spaceMD)
                .background(
                    .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
                    in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous)
                )
            }

            // 3. Summary Spec Readout
            HStack(spacing: StudioMetrics.spaceMD) {
                iosMetricBadge(title: "Home", value: "60 pt")
                iosMetricBadge(title: "Settings", value: "29 pt")
                iosMetricBadge(title: "Alert", value: "20 pt")
            }
        }
        .frame(width: MobileWebMetrics.iosCompanionWidth, alignment: .leading)
    }

    private func iosMetricBadge(title: String, value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: MobileWebMetrics.tinyPadding) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(MobileWebMetrics.compactPadding)
        .background(
            .quaternary.opacity(MobileWebMetrics.dimSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
