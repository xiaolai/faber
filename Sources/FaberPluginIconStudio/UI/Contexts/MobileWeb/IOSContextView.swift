import FaberIconCore
import FaberCore
import SwiftUI

/// Built-in iOS neighbor apps rendered alongside the user's icon at exact 60×60 pt scale,
/// backed by real macOS/Apple system icons (`SystemIconProvider.iosFullBleedIcon(for:)`).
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
        systemAppIcon.iosDisplayName
    }

    var systemAppIcon: SystemAppIcon {
        switch self {
        case .calendar: return .calendar
        case .photos: return .photos
        case .mail: return .mail
        case .notes: return .notes
        case .weather: return .weather
        case .music: return .music
        case .settings: return .systemSettings
        }
    }
}

/// Photorealistic iOS Home Screen mounted inside `HardwareDeviceFrame(.iPhoneDuoFolded)`
/// with real Apple system icons (`824→1024` full-bleed crop), bundled editorial wallpapers,
/// Liquid Glass Dock capsule, and companion Settings (`29 pt`) & Notification (`20 pt`) strip.
struct IOSContextView: View {
    @Bindable var viewModel: StudioViewModel

    private let gridColumns = Array(
        repeating: GridItem(.fixed(MobileWebMetrics.iosAppIconSize), spacing: MobileWebMetrics.iosHomeGridSpacingX),
        count: 4
    )

    var body: some View {
        ScrollView(.vertical) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: StudioMetrics.spaceLG) {
                    iosHardwarePhone
                    iosSmallContextStrip
                }

                VStack(spacing: StudioMetrics.spaceXL) {
                    iosHardwarePhone
                    iosSmallContextStrip
                }
            }
            .frame(maxWidth: MobileWebMetrics.stageMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, StudioMetrics.spaceLG)
            .padding(.vertical, StudioMetrics.spaceMD)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - iPhone Duo (Folded) Hardware Chassis + Live iOS Home Screen

    private var iosHardwarePhone: some View {
        HardwareDeviceFrame(device: .iPhoneDuoFolded) {
            ZStack {
                iosWallpaperLayer

                VStack(spacing: MobileWebMetrics.zeroSpacing) {
                    iosStatusBar
                        .padding(.top, MobileWebMetrics.iosStatusBarTopPadding)
                        .padding(.horizontal, MobileWebMetrics.iosStatusBarHorizontalPadding)

                    Spacer()
                        .frame(height: MobileWebMetrics.iosTopBreathingRoom)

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
                    .padding(.horizontal, MobileWebMetrics.iosHomeGridHorizontalPadding)

                    Spacer(minLength: StudioMetrics.spaceLG)

                    iosSearchPill
                        .padding(.bottom, MobileWebMetrics.iosSearchPillBottomPadding)

                    iosDockCapsule
                        .padding(.horizontal, MobileWebMetrics.iosDockHorizontalInset)
                        .padding(.bottom, MobileWebMetrics.iosDockBottomPadding)

                    Capsule()
                        .fill(statusBarForeground.opacity(MobileWebMetrics.iosClearRimOpacity))
                        .frame(
                            width: MobileWebMetrics.iosHomeIndicatorWidth,
                            height: MobileWebMetrics.iosHomeIndicatorHeight
                        )
                        .padding(.bottom, MobileWebMetrics.iosHomeIndicatorBottomPadding)
                }
            }
        }
    }

    private var activeWallpaperKind: OSWallpaperKind {
        viewModel.iosWallpaperDark ? .iOSDark : .iOSLight
    }

    private var iosWallpaperLayer: some View {
        ZStack(alignment: .top) {
            if let cgImage = WallpaperProvider.shared.image(for: activeWallpaperKind) {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(
                        width: HardwareDeviceKind.iPhoneDuoFolded.screenSize.width,
                        height: HardwareDeviceKind.iPhoneDuoFolded.screenSize.height
                    )
                    .clipped()
            } else {
                Color(nsColor: .windowBackgroundColor)
            }

            if viewModel.selectedAppearance == .tinted {
                MobileWebMetrics.iosTintedAccent
                    .opacity(MobileWebMetrics.iosTintedWallpaperOverlayOpacity)
            }

            // Subtle top status-bar gradient scrim for legible status icons over editorial photography
            LinearGradient(
                colors: [
                    (viewModel.iosWallpaperDark ? Color.black : Color.white)
                        .opacity(MobileWebMetrics.iosStatusScrimOpacity),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: MobileWebMetrics.statusScrimHeight)
        }
    }

    private var statusBarForeground: Color {
        viewModel.iosWallpaperDark ? .white : MobileWebMetrics.iosLightText
    }

    private var labelShadowColor: Color {
        viewModel.iosWallpaperDark
            ? Color.black.opacity(MobileWebMetrics.iosLabelDarkShadowOpacity)
            : Color.white.opacity(MobileWebMetrics.iosLabelLightShadowOpacity)
    }

    private var iosStatusBar: some View {
        HStack {
            Text("9:41")
                .font(.system(size: MobileWebMetrics.iosStatusBarFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(statusBarForeground)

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

    private var iosSearchPill: some View {
        HStack(spacing: StudioMetrics.spaceXS) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: MobileWebMetrics.iosStatusIconSize, weight: .semibold))
            Text("Search")
                .font(.system(size: MobileWebMetrics.iosSearchPillFontSize, weight: .medium))
        }
        .foregroundStyle(statusBarForeground.opacity(MobileWebMetrics.notificationBannerOpacity))
        .frame(width: MobileWebMetrics.iosSearchPillWidth, height: MobileWebMetrics.iosSearchPillHeight)
        .background(
            (viewModel.iosWallpaperDark ? Color.black : Color.white)
                .opacity(
                    viewModel.iosWallpaperDark
                        ? MobileWebMetrics.iosSearchPillDarkOpacity
                        : MobileWebMetrics.iosSearchPillLightOpacity
                ),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    Color.white.opacity(MobileWebMetrics.iosClearPlateOpacity),
                    lineWidth: MobileWebMetrics.hairlineStroke
                )
        )
    }

    // MARK: - User App Icon Tile (60×60 pt + Optional Badge)

    private var userAppIconTile: some View {
        VStack(spacing: MobileWebMetrics.microPadding) {
            ZStack(alignment: .topTrailing) {
                userIconImage(size: MobileWebMetrics.iosAppIconSize)
                    .overlay(iconAppearanceRim(size: MobileWebMetrics.iosAppIconSize))
                    .shadow(
                        color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                        radius: MobileWebMetrics.iconDropShadowRadius,
                        y: MobileWebMetrics.iconDropShadowOffsetY
                    )

                if let badgeText = viewModel.previewBadgeMode.badgeText {
                    Text(badgeText)
                        .font(.system(size: MobileWebMetrics.iosBadgeFontSize, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, badgeText.count > 1 ? MobileWebMetrics.iosBadgeHorizontalPadding : 0)
                        .frame(
                            minWidth: MobileWebMetrics.iosBadgeDiameter,
                            minHeight: MobileWebMetrics.iosBadgeDiameter
                        )
                        .background(Color.red, in: Capsule())
                        .offset(
                            x: badgeText.count > 1 ? MobileWebMetrics.iosBadgeOffsetX + 4 : MobileWebMetrics.iosBadgeOffsetX,
                            y: MobileWebMetrics.iosBadgeOffsetY
                        )
                }
            }

            Text(viewModel.project.name)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(statusBarForeground)
                .shadow(
                    color: labelShadowColor,
                    radius: MobileWebMetrics.iosLabelShadowRadius,
                    y: MobileWebMetrics.iosLabelShadowOffsetY
                )
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    @ViewBuilder
    private func userIconImage(size: CGFloat) -> some View {
        let cornerRadius = size * StudioMetrics.radiusIOSIconRatio
        if let cgImage = viewModel.fullBleedPreviewImage(for: .apple) {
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
        if viewModel.selectedAppearance == .clear || viewModel.selectedAppearance == .tinted {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(MobileWebMetrics.iosClearRimOpacity),
                            Color.white.opacity(MobileWebMetrics.iosClearRimTailOpacity),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: MobileWebMetrics.rimStroke
                )
        }
    }

    // MARK: - Real Apple System Icons (824→1024 Full-Bleed Crop + Authentic Appearance Adaptation)

    private func neighborIconTile(_ app: IOSNeighborApp) -> some View {
        VStack(spacing: MobileWebMetrics.microPadding) {
            realAppleIconView(app.systemAppIcon, size: MobileWebMetrics.iosAppIconSize)

            Text(app.displayName)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(statusBarForeground)
                .shadow(
                    color: labelShadowColor,
                    radius: MobileWebMetrics.iosLabelShadowRadius,
                    y: MobileWebMetrics.iosLabelShadowOffsetY
                )
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    private func realAppleIconView(_ app: SystemAppIcon, size: CGFloat) -> some View {
        let cornerRadius = size * StudioMetrics.radiusIOSIconRatio
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let cgImage = SystemIconProvider.shared.iosFullBleedIcon(for: app)

        return ZStack {
            switch viewModel.selectedAppearance {
            case .defaultLight:
                if let cgImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                }

            case .dark:
                MobileWebMetrics.iosDarkIconPlate
                if let cgImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .saturation(MobileWebMetrics.iosDarkSaturation)
                        .brightness(MobileWebMetrics.iosDarkBrightness)
                }
                LinearGradient(
                    colors: [
                        Color.black.opacity(MobileWebMetrics.iosDarkVignetteOpacity),
                        Color.clear,
                        Color.black.opacity(MobileWebMetrics.iosDarkVignetteOpacity),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

            case .clear:
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.white.opacity(MobileWebMetrics.iosClearPlateOpacity))
                if let cgImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .saturation(0)
                        .opacity(MobileWebMetrics.iosClearIconOpacity)
                }

            case .tinted:
                MobileWebMetrics.iosTintedPlate
                if let cgImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .saturation(0)
                        .colorMultiply(MobileWebMetrics.iosTintedAccent)
                        .opacity(MobileWebMetrics.iosTintedIconOpacity)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(iconAppearanceRim(size: size))
        .shadow(
            color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
            radius: MobileWebMetrics.iconDropShadowRadius,
            y: MobileWebMetrics.iconDropShadowOffsetY
        )
    }

    // MARK: - Liquid Glass iOS Dock Capsule

    private var iosDockCapsule: some View {
        let dockShape = RoundedRectangle(cornerRadius: MobileWebMetrics.iosDockCornerRadius, style: .continuous)
        return HStack(spacing: MobileWebMetrics.iosDockIconSpacing) {
            realAppleIconView(.phone, size: MobileWebMetrics.iosDockIconSize)
            realAppleIconView(.safari, size: MobileWebMetrics.iosDockIconSize)
            realAppleIconView(.messages, size: MobileWebMetrics.iosDockIconSize)
            userIconImage(size: MobileWebMetrics.iosDockIconSize)
                .overlay(iconAppearanceRim(size: MobileWebMetrics.iosDockIconSize))
                .shadow(
                    color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                    radius: MobileWebMetrics.iconDropShadowRadius,
                    y: MobileWebMetrics.iconDropShadowOffsetY
                )
        }
        .frame(maxWidth: .infinity)
        .frame(height: MobileWebMetrics.iosDockHeight)
        .modifier(IOSDockGlassModifier(shape: dockShape, isDarkWallpaper: viewModel.iosWallpaperDark))
        .overlay(
            dockShape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(MobileWebMetrics.iosClearRimOpacity),
                            Color.white.opacity(MobileWebMetrics.iosClearRimTailOpacity),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: MobileWebMetrics.rimStroke
                )
        )
    }

    // MARK: - Companion Small-Size Legibility Column (Settings 29 pt & Notification 20 pt)

    private var iosSmallContextStrip: some View {
        VStack(alignment: .leading, spacing: MobileWebMetrics.sectionGap) {
            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                Text("Small-Size Legibility Strip")
                    .font(.headline)
                Text("Verify crispness at iOS Settings (29 pt) and Notification (20 pt) slots.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 1. Authentic iOS Settings Grouped List (3 rows, 29×29 pt)
            VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                Text("SETTINGS GROUPED LIST · 29×29 PT")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                VStack(spacing: MobileWebMetrics.zeroSpacing) {
                    settingsRow(title: "General", isHighlighted: false) {
                        realAppleIconView(.systemSettings, size: MobileWebMetrics.iosSettingsIconSize)
                    }

                    settingsInsetDivider

                    settingsRow(title: viewModel.project.name, isHighlighted: true) {
                        userIconImage(size: MobileWebMetrics.iosSettingsIconSize)
                    }

                    settingsInsetDivider

                    settingsRow(title: "Notifications", isHighlighted: false) {
                        ZStack {
                            MobileWebMetrics.iosSettingsBellRed
                            Image(systemName: "bell.badge.fill")
                                .font(.system(size: MobileWebMetrics.iosNotificationBellGlyphSize, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(
                            width: MobileWebMetrics.iosSettingsIconSize,
                            height: MobileWebMetrics.iosSettingsIconSize
                        )
                        .clipShape(
                            RoundedRectangle(
                                cornerRadius: MobileWebMetrics.iosSettingsIconSize * MobileWebMetrics.iosSettingsIconRadiusRatio,
                                style: .continuous
                            )
                        )
                    }
                }
                .background(
                    .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
                    in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
                )
            }

            // 2. Authentic iOS Notification Banner over Blurred Wallpaper Swatch (20×20 pt)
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

                    Text("Export bundle compiled for iOS 26 & iPadOS with Liquid Glass layers.")
                        .font(.callout)
                        .lineLimit(2)
                }
                .padding(StudioMetrics.spaceMD)
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(MobileWebMetrics.iosClearPlateOpacity),
                            lineWidth: MobileWebMetrics.hairlineStroke
                        )
                )
                .padding(MobileWebMetrics.compactPadding)
                .background {
                    if let cgImage = WallpaperProvider.shared.image(for: activeWallpaperKind) {
                        Image(decorative: cgImage, scale: 1.0)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .blur(radius: MobileWebMetrics.iosNotificationWallpaperBlur)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous))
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

    private func settingsRow<Icon: View>(
        title: String,
        isHighlighted: Bool,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        HStack(spacing: StudioMetrics.spaceMD) {
            icon()

            Text(title)
                .font(isHighlighted ? .body.weight(.semibold) : .body)

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, StudioMetrics.spaceMD)
        .padding(.vertical, MobileWebMetrics.compactPadding)
    }

    private var settingsInsetDivider: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: MobileWebMetrics.hairlineStroke)
            .padding(.leading, MobileWebMetrics.iosSettingsDividerLeading)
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
            Spacer(minLength: MobileWebMetrics.zeroSpacing)
        }
        .padding(MobileWebMetrics.compactPadding)
        .background(
            .quaternary.opacity(MobileWebMetrics.dimSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct IOSDockGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    let isDarkWallpaper: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(
                    (isDarkWallpaper ? Color.black : Color.white).opacity(MobileWebMetrics.dockGlassOpacity),
                    in: shape
                )
        }
    }
}
