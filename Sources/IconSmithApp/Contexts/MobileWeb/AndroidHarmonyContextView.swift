import IconSmithCore
import SwiftUI

/// Six adaptive launcher mask modes covering Android OEMs, Material You, and HarmonyOS NEXT.
enum AndroidHarmonyMaskMode: String, CaseIterable, Identifiable, Sendable {
    case circle
    case squircle
    case roundedSquare
    case teardrop
    case materialYouThemed
    case harmonyOSLayered

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .circle: return "Circle"
        case .squircle: return "Squircle"
        case .roundedSquare: return "Rounded Square"
        case .teardrop: return "Teardrop"
        case .materialYouThemed: return "Material You Themed"
        case .harmonyOSLayered: return "HarmonyOS Layered"
        }
    }

    var shortLabel: String {
        switch self {
        case .circle: return "Circle"
        case .squircle: return "Squircle"
        case .roundedSquare: return "Rounded"
        case .teardrop: return "Teardrop"
        case .materialYouThemed: return "Material You"
        case .harmonyOSLayered: return "HarmonyOS"
        }
    }

    var platformCaption: String {
        switch self {
        case .circle:
            return "Pixel / Stock Android · Circular adaptive mask (108 dp canvas, 66 dp safe zone)"
        case .squircle:
            return "Samsung One UI · Continuous superellipse adaptive mask"
        case .roundedSquare:
            return "MIUI / HyperOS / ColorOS · Rounded square adaptive mask"
        case .teardrop:
            return "Android Adaptive Teardrop · 3 circular corners + tight bottom-right radius"
        case .materialYouThemed:
            return "Android 13+ Material You · Monochrome foreground tinted on dynamic pastel pill"
        case .harmonyOSLayered:
            return "HarmonyOS NEXT · Layered foreground + background depth with soft specular sheen"
        }
    }

    var usesMonochromeTint: Bool {
        self == .materialYouThemed
    }

    var usesLayeredDepth: Bool {
        self == .harmonyOSLayered
    }
}

/// Custom SwiftUI `Shape` implementing all 6 Android Adaptive & HarmonyOS mask silhouettes.
struct AndroidAdaptiveMaskShape: Shape, Sendable {
    let mode: AndroidHarmonyMaskMode

    func path(in rect: CGRect) -> Path {
        switch mode {
        case .circle, .materialYouThemed:
            return Path(ellipseIn: rect)
        case .squircle, .harmonyOSLayered:
            return Path(IconCompositor.makeAppleSquirclePath(in: rect))
        case .roundedSquare:
            let radius = min(rect.width, rect.height) * MobileWebMetrics.androidRoundedSquareRatio
            return Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        case .teardrop:
            let side = min(rect.width, rect.height)
            let largeRadius = side * MobileWebMetrics.androidTeardropLargeCornerRatio
            let tightRadius = side * MobileWebMetrics.androidTeardropTightCornerRatio
            let radii = RectangleCornerRadii(
                topLeading: largeRadius,
                bottomLeading: largeRadius,
                bottomTrailing: tightRadius,
                topTrailing: largeRadius
            )
            return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
        }
    }
}

/// Realistic Android / HarmonyOS launcher neighbor apps that dynamically morph to the selected mask mode.
enum AndroidNeighborApp: String, CaseIterable, Identifiable, Sendable {
    case phone
    case messages
    case browser
    case camera
    case gallery
    case clock
    case settings

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .phone: return "Phone"
        case .messages: return "Messages"
        case .browser: return "Chrome"
        case .camera: return "Camera"
        case .gallery: return "Photos"
        case .clock: return "Clock"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .phone: return "phone.fill"
        case .messages: return "message.fill"
        case .browser: return "globe"
        case .camera: return "camera.fill"
        case .gallery: return "photo.fill"
        case .clock: return "clock.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var plateColor: Color {
        switch self {
        case .phone: return .green
        case .messages: return .blue
        case .browser: return .teal
        case .camera: return .indigo
        case .gallery: return .orange
        case .clock: return .cyan
        case .settings: return .gray
        }
    }
}

/// Android Adaptive & HarmonyOS NEXT Context Preview with a live 6-mode adaptive mask switcher.
struct AndroidHarmonyContextView: View {
    @Bindable var viewModel: StudioViewModel
    @State var maskMode: AndroidHarmonyMaskMode = .circle
    @State var wallpaperDark: Bool = false
    @State var showSafeZone: Bool = false

    private let gridColumns = Array(
        repeating: GridItem(.fixed(MobileWebMetrics.androidIconSize), spacing: MobileWebMetrics.androidGridSpacingX),
        count: 4
    )

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: StudioMetrics.spaceLG) {
                maskModeSwitcher
                secondaryControlsBar

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: StudioMetrics.spaceXXL) {
                        launcherDeviceFrame
                        maskInspectorPanel
                    }

                    VStack(spacing: StudioMetrics.spaceXL) {
                        launcherDeviceFrame
                        maskInspectorPanel
                    }
                }
                .frame(maxWidth: MobileWebMetrics.stageMaxWidth)
            }
            .frame(maxWidth: .infinity)
            .padding(StudioMetrics.spaceXL)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 6-Mode Adaptive Mask Switcher

    private var maskModeSwitcher: some View {
        HStack(spacing: StudioMetrics.spaceXS) {
            ForEach(AndroidHarmonyMaskMode.allCases) { mode in
                let isSelected = maskMode == mode
                Button {
                    maskMode = mode
                } label: {
                    Text(mode.shortLabel)
                        .font(.caption.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, MobileWebMetrics.modePillHorizontalPadding)
                        .padding(.vertical, MobileWebMetrics.modePillVerticalPadding)
                        .background(
                            isSelected ? Color(nsColor: .textBackgroundColor) : Color.clear,
                            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode.displayName)
            }
        }
        .padding(MobileWebMetrics.tinyPadding)
        .background(
            .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous)
        )
    }

    private var secondaryControlsBar: some View {
        HStack(spacing: MobileWebMetrics.controlBarSpacing) {
            Picker("Wallpaper", selection: $wallpaperDark) {
                Text("Light Wallpaper").tag(false)
                Text("Dark Wallpaper").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Toggle("66 dp Safe Zone", isOn: $showSafeZone)
                .toggleStyle(.checkbox)
                .controlSize(.small)
        }
    }

    // MARK: - Mobile Launcher Frame (316×446 pt)

    private var launcherDeviceFrame: some View {
        ZStack {
            LinearGradient(
                colors: wallpaperDark
                    ? [MobileWebMetrics.androidDarkWallpaperTop, MobileWebMetrics.androidDarkWallpaperBottom]
                    : [MobileWebMetrics.androidLightWallpaperTop, MobileWebMetrics.androidLightWallpaperBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(spacing: 0) {
                androidStatusBar
                    .padding(.top, StudioMetrics.spaceMD)
                    .padding(.horizontal, StudioMetrics.spaceLG)

                searchPillBar
                    .padding(.top, StudioMetrics.spaceLG)
                    .padding(.horizontal, StudioMetrics.spaceLG)

                Spacer(minLength: StudioMetrics.spaceLG)

                LazyVGrid(columns: gridColumns, spacing: MobileWebMetrics.androidGridSpacingY) {
                    neighborTile(.phone)
                    neighborTile(.messages)
                    neighborTile(.browser)
                    userLauncherTile
                    neighborTile(.camera)
                    neighborTile(.gallery)
                    neighborTile(.clock)
                    neighborTile(.settings)
                }
                .padding(.horizontal, StudioMetrics.spaceLG)

                Spacer()

                Capsule()
                    .fill(launcherForeground.opacity(MobileWebMetrics.iosClearRimOpacity))
                    .frame(
                        width: MobileWebMetrics.iosHomeIndicatorWidth,
                        height: MobileWebMetrics.iosHomeIndicatorHeight
                    )
                    .padding(.bottom, StudioMetrics.spaceSM)
            }
        }
        .frame(width: MobileWebMetrics.androidDeviceWidth, height: MobileWebMetrics.androidDeviceHeight)
        .clipShape(RoundedRectangle(cornerRadius: MobileWebMetrics.androidDeviceCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MobileWebMetrics.androidDeviceCornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: MobileWebMetrics.subtleStroke)
        )
        .shadow(
            color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
            radius: StudioMetrics.spaceMD,
            y: StudioMetrics.spaceXS
        )
    }

    private var launcherForeground: Color {
        wallpaperDark ? .white : Color(red: 0.12, green: 0.14, blue: 0.13)
    }

    private var androidStatusBar: some View {
        HStack {
            Text("9:41")
                .font(.system(size: MobileWebMetrics.iosStatusBarFontSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(launcherForeground)

            Spacer()

            HStack(spacing: StudioMetrics.spaceXS) {
                Text(maskMode == .harmonyOSLayered ? "5G" : "5G")
                    .font(.system(size: MobileWebMetrics.iosCalendarDayFontSize, weight: .bold))
                Image(systemName: "wifi")
                Image(systemName: "battery.100percent")
            }
            .font(.system(size: MobileWebMetrics.iosStatusIconSize, weight: .semibold))
            .foregroundStyle(launcherForeground)
        }
    }

    private var searchPillBar: some View {
        HStack(spacing: StudioMetrics.spaceSM) {
            Image(systemName: maskMode == .harmonyOSLayered ? "magnifyingglass" : "sparkle.magnifyingglass")
                .font(.caption)
                .foregroundStyle(launcherForeground.opacity(0.7))

            Text(maskMode == .harmonyOSLayered ? "Search HarmonyOS apps" : "Search apps & web")
                .font(.caption)
                .foregroundStyle(launcherForeground.opacity(0.6))

            Spacer()

            Image(systemName: "mic.fill")
                .font(.caption2)
                .foregroundStyle(launcherForeground.opacity(0.6))
        }
        .padding(.horizontal, StudioMetrics.spaceMD)
        .frame(height: MobileWebMetrics.androidSearchPillHeight)
        .background(
            (wallpaperDark ? Color.white : Color.white).opacity(wallpaperDark ? 0.12 : 0.72),
            in: Capsule()
        )
    }

    // MARK: - User Icon & Neighbor Tiles

    private var userLauncherTile: some View {
        VStack(spacing: MobileWebMetrics.microPadding) {
            renderedUserAdaptiveIcon(size: MobileWebMetrics.androidIconSize)
            Text(viewModel.project.name)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(launcherForeground)
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    private func neighborTile(_ app: AndroidNeighborApp) -> some View {
        let shape = AndroidAdaptiveMaskShape(mode: maskMode)
        let size = MobileWebMetrics.androidIconSize
        let containerFill: Color = maskMode.usesMonochromeTint
            ? (wallpaperDark ? MobileWebMetrics.materialYouDarkContainer : MobileWebMetrics.materialYouLightContainer)
            : app.plateColor
        let glyphFill: Color = maskMode.usesMonochromeTint
            ? (wallpaperDark ? MobileWebMetrics.materialYouDarkGlyph : MobileWebMetrics.materialYouLightGlyph)
            : .white

        return VStack(spacing: MobileWebMetrics.microPadding) {
            ZStack {
                containerFill
                Image(systemName: app.systemImage)
                    .font(.system(size: MobileWebMetrics.androidNeighborGlyphSize, weight: .medium))
                    .foregroundStyle(glyphFill)
                    .offset(y: maskMode.usesLayeredDepth ? MobileWebMetrics.harmonyForegroundOffsetY : 0)
            }
            .frame(width: size, height: size)
            .clipShape(shape)

            Text(app.displayName)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(launcherForeground)
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    @ViewBuilder
    private func renderedUserAdaptiveIcon(size: CGFloat) -> some View {
        let shape = AndroidAdaptiveMaskShape(mode: maskMode)
        ZStack {
            if maskMode.usesMonochromeTint {
                // Material You Themed: dynamic pastel container + monochrome tinted foreground glyph
                (wallpaperDark ? MobileWebMetrics.materialYouDarkContainer : MobileWebMetrics.materialYouLightContainer)

                if let monoImage = viewModel.trayPreviewLight {
                    Image(decorative: monoImage, scale: 1.0)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(
                            wallpaperDark ? MobileWebMetrics.materialYouDarkGlyph : MobileWebMetrics.materialYouLightGlyph
                        )
                        .frame(
                            width: size * MobileWebMetrics.androidMaterialYouGlyphRatio,
                            height: size * MobileWebMetrics.androidMaterialYouGlyphRatio
                        )
                }
            } else if maskMode.usesLayeredDepth {
                // HarmonyOS Layered: full-bleed background + elevated foreground layer with soft specular sheen
                if let bgImage = viewModel.fullBleedPreviewImage {
                    Image(decorative: bgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.secondary.opacity(MobileWebMetrics.dimSurfaceOpacity)
                }

                if let fgImage = viewModel.trayPreviewColor {
                    Image(decorative: fgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(
                            width: size * MobileWebMetrics.androidSafeZoneRatio,
                            height: size * MobileWebMetrics.androidSafeZoneRatio
                        )
                        .offset(y: MobileWebMetrics.harmonyForegroundOffsetY)
                        .shadow(
                            color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                            radius: MobileWebMetrics.harmonyForegroundShadowRadius,
                            y: MobileWebMetrics.harmonyForegroundShadowY
                        )
                }

                LinearGradient(
                    colors: [Color.white.opacity(0.24), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .center
                )
            } else {
                // Standard Adaptive Mask (Circle / Squircle / Rounded Square / Teardrop)
                if let cgImage = viewModel.fullBleedPreviewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.secondary.opacity(MobileWebMetrics.dimSurfaceOpacity)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            if maskMode.usesLayeredDepth {
                shape.stroke(
                    Color.white.opacity(MobileWebMetrics.iosClearPlateOpacity),
                    lineWidth: MobileWebMetrics.subtleStroke
                )
            }
        }
    }

    // MARK: - Side Companion Inspector (108×108 dp Magnified Mask & 66 dp Safe Zone)

    private var maskInspectorPanel: some View {
        VStack(alignment: .leading, spacing: MobileWebMetrics.sectionGap) {
            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                Text(maskMode.displayName)
                    .font(.headline)
                Text(maskMode.platformCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                ZStack {
                    renderedUserAdaptiveIcon(size: MobileWebMetrics.androidInspectorIconSize)

                    if showSafeZone {
                        let safeDiameter = MobileWebMetrics.androidInspectorIconSize * MobileWebMetrics.androidSafeZoneRatio
                        Circle()
                            .stroke(
                                Color.orange,
                                style: StrokeStyle(
                                    lineWidth: MobileWebMetrics.accentStroke,
                                    dash: [MobileWebMetrics.safeZoneDashLength, MobileWebMetrics.safeZoneDashGap]
                                )
                            )
                            .frame(width: safeDiameter, height: safeDiameter)
                    }
                }
                Spacer()
            }
            .padding(StudioMetrics.spaceXL)
            .background(
                .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous)
            )

            VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                specRow(label: "Adaptive Canvas", value: "108 × 108 dp")
                specRow(label: "Safe Zone Circle", value: "66 dp (61%)")
                specRow(
                    label: "Layer Architecture",
                    value: maskMode.usesLayeredDepth
                        ? "Foreground + Background + Depth"
                        : (maskMode.usesMonochromeTint ? "Monochrome + Dynamic Pill" : "Full-Bleed Masked")
                )
            }
        }
        .frame(width: MobileWebMetrics.androidInspectorWidth, alignment: .leading)
    }

    private func specRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .monospacedDigit()
        }
        .padding(.horizontal, MobileWebMetrics.compactPadding)
        .padding(.vertical, MobileWebMetrics.microPadding)
        .background(
            .quaternary.opacity(MobileWebMetrics.dimSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
        )
    }
}
