import FaberIconCore
import FaberCore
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
            return "HarmonyOS NEXT · Layered foreground + background depth with directional specular sheen"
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

/// Realistic Android / HarmonyOS launcher neighbor apps backed by custom vector artwork
/// (`AndroidVectorIconView` + custom Material You Clock), dynamically morphing across all 6 mask modes.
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

    var vectorKind: AndroidVectorIconKind? {
        switch self {
        case .phone: return .phone
        case .messages: return .messages
        case .browser: return .chrome
        case .camera: return .camera
        case .gallery: return .gallery
        case .clock: return nil
        case .settings: return .settings
        }
    }
}

/// Photorealistic Android Adaptive & HarmonyOS NEXT Context Preview mounted inside
/// `HardwareDeviceFrame(.pixel12)` with bundled Material You wallpapers, custom `AndroidVectorIconView`
/// neighbors, interactive 6-shape mask switcher, and true split-layer live parallax drag testing.
struct AndroidHarmonyContextView: View {
    @Bindable var viewModel: StudioViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var parallaxOffset: CGSize = .zero

    private let gridColumns = Array(
        repeating: GridItem(.fixed(MobileWebMetrics.androidIconSize), spacing: MobileWebMetrics.androidGridSpacingX),
        count: 4
    )

    private let maskPillColumns = Array(
        repeating: GridItem(.flexible(), spacing: StudioMetrics.spaceXS),
        count: MobileWebMetrics.androidMaskPillColumns
    )

    private var maskMode: AndroidHarmonyMaskMode { viewModel.androidMaskMode }
    private var wallpaperDark: Bool { viewModel.androidWallpaperDark }
    private var showSafeZone: Bool { viewModel.androidShowSafeZone }

    var body: some View {
        ScrollView(.vertical) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: StudioMetrics.spaceLG) {
                    pixelHardwarePhone
                    maskInspectorPanel
                }

                VStack(spacing: StudioMetrics.spaceXL) {
                    pixelHardwarePhone
                    maskInspectorPanel
                }
            }
            .frame(maxWidth: MobileWebMetrics.stageMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, StudioMetrics.spaceLG)
            .padding(.vertical, StudioMetrics.spaceMD)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Pixel 12 Hardware Chassis + Live Android / HarmonyOS Launcher

    private var pixelHardwarePhone: some View {
        HardwareDeviceFrame(device: .pixel12) {
            ZStack {
                androidWallpaperLayer

                VStack(spacing: MobileWebMetrics.zeroSpacing) {
                    androidStatusBar
                        .padding(.top, MobileWebMetrics.androidStatusBarTopPadding)
                        .padding(.horizontal, MobileWebMetrics.androidStatusBarHorizontalPadding)

                    atAGlanceHeader
                        .padding(.top, MobileWebMetrics.androidAtAGlanceTopPadding)
                        .padding(.horizontal, MobileWebMetrics.androidAtAGlanceHorizontalPadding)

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
                    .padding(.horizontal, MobileWebMetrics.androidGridHorizontalPadding)

                    Spacer(minLength: StudioMetrics.spaceXL)

                    bottomLauncherPill
                        .padding(.horizontal, MobileWebMetrics.androidSearchPillHorizontalInset)
                        .padding(.bottom, MobileWebMetrics.androidSearchPillBottomPadding)

                    Capsule()
                        .fill(launcherForeground.opacity(MobileWebMetrics.iosClearRimOpacity))
                        .frame(
                            width: MobileWebMetrics.iosHomeIndicatorWidth,
                            height: MobileWebMetrics.iosHomeIndicatorHeight
                        )
                        .padding(.bottom, MobileWebMetrics.iosHomeIndicatorBottomPadding)
                }
            }
        }
    }

    private var androidWallpaperLayer: some View {
        ZStack(alignment: .top) {
            if let cgImage = WallpaperProvider.shared.image(for: wallpaperDark ? .androidDark : .androidLight) {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(
                        width: HardwareDeviceKind.pixel12.screenSize.width,
                        height: HardwareDeviceKind.pixel12.screenSize.height
                    )
                    .clipped()
            } else {
                Color(nsColor: .windowBackgroundColor)
            }

            LinearGradient(
                colors: [
                    (wallpaperDark ? Color.black : Color.white)
                        .opacity(MobileWebMetrics.iosStatusScrimOpacity),
                    Color.clear,
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: MobileWebMetrics.statusScrimHeight)
        }
    }

    private var launcherForeground: Color {
        wallpaperDark ? .white : MobileWebMetrics.androidLightText
    }

    private var launcherLabelShadow: Color {
        wallpaperDark
            ? Color.black.opacity(MobileWebMetrics.iosLabelDarkShadowOpacity)
            : Color.white.opacity(MobileWebMetrics.iosLabelLightShadowOpacity)
    }

    private var androidStatusBar: some View {
        HStack {
            HStack(spacing: StudioMetrics.spaceXS) {
                Text("9:41")
                    .font(.system(size: MobileWebMetrics.iosStatusBarFontSize, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(launcherForeground)

                if viewModel.previewBadgeMode.isEnabled,
                   let notifyImage = viewModel.androidNotifyPreviewImage {
                    Image(decorative: notifyImage, scale: 1.0)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(launcherForeground)
                        .frame(width: MobileWebMetrics.androidNotifyStatusIconSize, height: MobileWebMetrics.androidNotifyStatusIconSize)
                        .help("Live 24 dp Android Status Bar Notification Icon (ic_stat_notify)")
                }
            }

            Spacer()

            HStack(spacing: StudioMetrics.spaceXS) {
                Text("5G")
                    .font(.system(size: MobileWebMetrics.iosCalendarDayFontSize, weight: .semibold))
                Image(systemName: "wifi")
                Image(systemName: "battery.100percent")
            }
            .font(.system(size: MobileWebMetrics.iosStatusIconSize, weight: .semibold))
            .foregroundStyle(launcherForeground)
        }
    }

    @ViewBuilder
    private var atAGlanceHeader: some View {
        if maskMode == .harmonyOSLayered {
            VStack(alignment: .leading, spacing: StudioMetrics.spaceXS) {
                Text("09:41")
                    .font(.system(size: MobileWebMetrics.harmonyClockFontSize, weight: .light))
                    .monospacedDigit()
                    .foregroundStyle(launcherForeground)
                    .shadow(
                        color: launcherLabelShadow,
                        radius: MobileWebMetrics.iosLabelShadowRadius,
                        y: MobileWebMetrics.iosLabelShadowOffsetY
                    )

                HStack(spacing: MobileWebMetrics.microPadding) {
                    Text("Tue, Dec 15")
                    Text("·")
                    Image(systemName: "sun.max.fill")
                        .symbolRenderingMode(.multicolor)
                    Text("22°C")
                }
                .font(.system(size: MobileWebMetrics.harmonyDateFontSize, weight: .medium))
                .foregroundStyle(launcherForeground.opacity(MobileWebMetrics.notificationBannerOpacity))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: MobileWebMetrics.microPadding) {
                Text("Tue, Dec 15")
                    .font(.system(size: MobileWebMetrics.androidAtAGlanceDateFontSize, weight: .medium))
                    .foregroundStyle(launcherForeground)
                    .shadow(
                        color: launcherLabelShadow,
                        radius: MobileWebMetrics.iosLabelShadowRadius,
                        y: MobileWebMetrics.iosLabelShadowOffsetY
                    )

                HStack(spacing: MobileWebMetrics.microPadding) {
                    Image(systemName: "sun.max.fill")
                        .symbolRenderingMode(.multicolor)
                    Text("72°F")
                        .monospacedDigit()
                }
                .font(.system(size: MobileWebMetrics.androidAtAGlanceWeatherFontSize, weight: .medium))
                .foregroundStyle(launcherForeground.opacity(MobileWebMetrics.notificationBannerOpacity))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var bottomLauncherPill: some View {
        HStack(spacing: StudioMetrics.spaceSM) {
            if maskMode == .harmonyOSLayered {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(launcherForeground.opacity(MobileWebMetrics.notificationBannerOpacity))

                Text("Search HarmonyOS")
                    .font(.caption)
                    .foregroundStyle(launcherForeground.opacity(MobileWebMetrics.iosClearRimOpacity))

                Spacer()

                Image(systemName: "waveform")
                    .font(.caption)
                    .foregroundStyle(launcherForeground.opacity(MobileWebMetrics.iosClearRimOpacity))
            } else {
                Text("G")
                    .font(.system(size: MobileWebMetrics.androidSearchBadgeFontSize, weight: .bold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [
                                AndroidIconMetrics.chromeBlue,
                                AndroidIconMetrics.chromeRed,
                                AndroidIconMetrics.chromeYellow,
                                AndroidIconMetrics.chromeGreen,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(
                        width: MobileWebMetrics.androidSearchBadgeSize,
                        height: MobileWebMetrics.androidSearchBadgeSize
                    )

                Text("Search")
                    .font(.caption)
                    .foregroundStyle(launcherForeground.opacity(MobileWebMetrics.iosClearRimOpacity))

                Spacer()

                HStack(spacing: StudioMetrics.spaceMD) {
                    Image(systemName: "mic.fill")
                    Image(systemName: "camera.viewfinder")
                }
                .font(.caption)
                .foregroundStyle(launcherForeground.opacity(MobileWebMetrics.notificationBannerOpacity))
            }
        }
        .padding(.horizontal, StudioMetrics.spaceMD)
        .frame(height: MobileWebMetrics.androidSearchPillHeight)
        .background(
            (wallpaperDark ? Color.black : Color.white).opacity(
                wallpaperDark
                    ? MobileWebMetrics.androidSearchPillDarkOpacity
                    : MobileWebMetrics.androidSearchPillLightOpacity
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

    // MARK: - User Icon & Custom Vector Neighbor Tiles

    private var userLauncherTile: some View {
        VStack(spacing: MobileWebMetrics.microPadding) {
            ZStack(alignment: .topTrailing) {
                renderedUserAdaptiveIcon(size: MobileWebMetrics.androidIconSize, dragOffset: .zero)
                    .shadow(
                        color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                        radius: MobileWebMetrics.iconDropShadowRadius,
                        y: MobileWebMetrics.iconDropShadowOffsetY
                    )

                if let badgeText = viewModel.previewBadgeMode.badgeText {
                    if maskMode == .harmonyOSLayered {
                        let hPad: CGFloat = badgeText.count > 1 ? MobileWebMetrics.harmonyBadgeHorizontalPadding : 0
                        Text(badgeText)
                            .font(.system(size: MobileWebMetrics.harmonyBadgeFontSize, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, hPad)
                            .frame(minWidth: MobileWebMetrics.harmonyBadgeMinSize, minHeight: MobileWebMetrics.harmonyBadgeMinSize)
                            .background(MobileWebMetrics.harmonyBadgeBackgroundColor, in: Capsule())
                            .offset(x: MobileWebMetrics.harmonyBadgeOffsetX, y: MobileWebMetrics.harmonyBadgeOffsetY)
                    } else {
                        Circle()
                            .fill(wallpaperDark ? MobileWebMetrics.materialYouDarkGlyph : MobileWebMetrics.materialYouLightGlyph)
                            .frame(width: MobileWebMetrics.androidBadgeDotSize, height: MobileWebMetrics.androidBadgeDotSize)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        wallpaperDark ? Color.black.opacity(0.65) : Color.white.opacity(0.90),
                                        lineWidth: 1.5
                                    )
                            )
                            .offset(x: MobileWebMetrics.androidBadgeDotOffsetX, y: MobileWebMetrics.androidBadgeDotOffsetY)
                    }
                }
            }

            Text(viewModel.project.name)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(launcherForeground)
                .shadow(
                    color: launcherLabelShadow,
                    radius: MobileWebMetrics.iosLabelShadowRadius,
                    y: MobileWebMetrics.iosLabelShadowOffsetY
                )
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    private func neighborTile(_ app: AndroidNeighborApp) -> some View {
        let shape = AndroidAdaptiveMaskShape(mode: maskMode)
        let size = MobileWebMetrics.androidIconSize
        let monoBg = wallpaperDark
            ? MobileWebMetrics.materialYouDarkContainer
            : MobileWebMetrics.materialYouLightContainer
        let monoFg = wallpaperDark
            ? MobileWebMetrics.materialYouDarkGlyph
            : MobileWebMetrics.materialYouLightGlyph

        return VStack(spacing: MobileWebMetrics.microPadding) {
            Group {
                if let vectorKind = app.vectorKind {
                    AndroidVectorIconView(
                        kind: vectorKind,
                        size: size,
                        isMonochrome: maskMode.usesMonochromeTint,
                        monochromeBackground: monoBg,
                        monochromeForeground: monoFg
                    )
                } else {
                    androidClockVectorIcon(
                        size: size,
                        isMonochrome: maskMode.usesMonochromeTint,
                        monochromeBackground: monoBg,
                        monochromeForeground: monoFg
                    )
                }
            }
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay {
                if maskMode.usesLayeredDepth {
                    shape.stroke(
                        Color.white.opacity(MobileWebMetrics.iosClearPlateOpacity),
                        lineWidth: MobileWebMetrics.rimStroke
                    )
                }
            }
            .shadow(
                color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                radius: MobileWebMetrics.iconDropShadowRadius,
                y: MobileWebMetrics.iconDropShadowOffsetY
            )

            Text(app.displayName)
                .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                .foregroundStyle(launcherForeground)
                .shadow(
                    color: launcherLabelShadow,
                    radius: MobileWebMetrics.iosLabelShadowRadius,
                    y: MobileWebMetrics.iosLabelShadowOffsetY
                )
                .lineLimit(1)
                .frame(maxWidth: MobileWebMetrics.iosAppLabelMaxWidth)
        }
    }

    /// Bespoke Material You analog Clock vector icon (matches `AndroidVectorIconView` craft & monochrome support).
    private func androidClockVectorIcon(
        size: CGFloat,
        isMonochrome: Bool,
        monochromeBackground: Color,
        monochromeForeground: Color
    ) -> some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let center = CGPoint(x: s * 0.5, y: s * 0.5)
            let fullRect = CGRect(x: 0, y: 0, width: s, height: s)

            if isMonochrome {
                context.fill(Path(fullRect), with: .color(monochromeBackground))
            } else {
                context.fill(
                    Path(fullRect),
                    with: .linearGradient(
                        Gradient(colors: [MobileWebMetrics.androidClockPlateTop, MobileWebMetrics.androidClockPlateBottom]),
                        startPoint: CGPoint(x: s * 0.5, y: 0),
                        endPoint: CGPoint(x: s * 0.5, y: s)
                    )
                )
            }

            let dialRadius = s * 0.34
            let dialRect = CGRect(
                x: center.x - dialRadius,
                y: center.y - dialRadius,
                width: dialRadius * 2,
                height: dialRadius * 2
            )
            if isMonochrome {
                context.stroke(Path(ellipseIn: dialRect), with: .color(monochromeForeground), lineWidth: s * 0.06)
            } else {
                context.fill(Path(ellipseIn: dialRect), with: .color(.white))
            }

            let handColor: Color = isMonochrome ? monochromeForeground : MobileWebMetrics.androidClockHandDark
            var hourHand = Path()
            hourHand.move(to: center)
            hourHand.addLine(to: CGPoint(x: center.x - s * 0.14, y: center.y - s * 0.08))
            context.stroke(
                hourHand,
                with: .color(handColor),
                style: StrokeStyle(lineWidth: s * 0.065, lineCap: .round)
            )

            var minuteHand = Path()
            minuteHand.move(to: center)
            minuteHand.addLine(to: CGPoint(x: center.x + s * 0.16, y: center.y - s * 0.14))
            context.stroke(
                minuteHand,
                with: .color(isMonochrome ? monochromeForeground : MobileWebMetrics.androidClockAccent),
                style: StrokeStyle(lineWidth: s * 0.055, lineCap: .round)
            )

            let pinRadius = s * 0.045
            let pinRect = CGRect(
                x: center.x - pinRadius,
                y: center.y - pinRadius,
                width: pinRadius * 2,
                height: pinRadius * 2
            )
            context.fill(Path(ellipseIn: pinRect), with: .color(handColor))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Clock")
    }

    // MARK: - Split-Layer Adaptive Icon Renderer (Zero Double-Foreground Ghosting)

    private func monochromeGlyphSize(for size: CGFloat) -> CGFloat {
        size * MobileWebMetrics.androidMaterialYouGlyphRatio
    }

    @ViewBuilder
    private func renderedUserAdaptiveIcon(size: CGFloat, dragOffset: CGSize) -> some View {
        let shape = AndroidAdaptiveMaskShape(mode: maskMode)
        let bgOffset = CGSize(
            width: dragOffset.width * MobileWebMetrics.androidParallaxBackgroundFactor,
            height: dragOffset.height * MobileWebMetrics.androidParallaxBackgroundFactor
        )

        ZStack {
            if maskMode.usesMonochromeTint {
                // Material You Themed: dynamic pastel container + monochrome tinted foreground glyph
                (wallpaperDark ? MobileWebMetrics.materialYouDarkContainer : MobileWebMetrics.materialYouLightContainer)

                if let monoImage = viewModel.trayPreviewLight ?? viewModel.foregroundOnlyPreviewImage {
                    Image(decorative: monoImage, scale: 1.0)
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(
                            wallpaperDark ? MobileWebMetrics.materialYouDarkGlyph : MobileWebMetrics.materialYouLightGlyph
                        )
                        .frame(
                            width: monochromeGlyphSize(for: size),
                            height: monochromeGlyphSize(for: size)
                        )
                        .offset(dragOffset)
                }
            } else if let bgImage = viewModel.backgroundOnlyPreviewImage,
                      let fgImage = viewModel.foregroundOnlyPreviewImage(for: maskMode.usesLayeredDepth ? .harmony : .android) {
                // True Split-Layer Rendering: background shifts at 0.30×, foreground shifts at 1.0× (zero ghosting)
                Image(decorative: bgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .scaleEffect(dragOffset == .zero ? 1.0 : MobileWebMetrics.androidParallaxBackgroundScale)
                    .offset(bgOffset)

                Image(decorative: fgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .offset(
                        x: dragOffset.width,
                        y: dragOffset.height + (maskMode.usesLayeredDepth ? MobileWebMetrics.harmonyForegroundOffsetY : 0)
                    )
                    .shadow(
                        color: Color.black.opacity(
                            maskMode.usesLayeredDepth || dragOffset != .zero ? MobileWebMetrics.shadowOpacity : 0
                        ),
                        radius: MobileWebMetrics.harmonyForegroundShadowRadius,
                        y: MobileWebMetrics.harmonyForegroundShadowY
                    )

                if maskMode.usesLayeredDepth {
                    harmonyDirectionalSheen(dragOffset: dragOffset)
                }
            } else if let cgImage = viewModel.fullBleedPreviewImage(for: maskMode.usesLayeredDepth ? .harmony : .android) {
                // Fallback if split layers are not yet available
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Color.secondary.opacity(MobileWebMetrics.dimSurfaceOpacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay {
            if maskMode.usesLayeredDepth {
                shape.stroke(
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
    }

    private func harmonyDirectionalSheen(dragOffset: CGSize) -> some View {
        let maxShift = MobileWebMetrics.androidParallaxMaxOffset
        let normalizedX = max(-1, min(1, dragOffset.width / maxShift))
        let normalizedY = max(-1, min(1, dragOffset.height / maxShift))
        let startPoint = UnitPoint(x: 0.15 - normalizedX * 0.25, y: 0.10 - normalizedY * 0.25)
        let endPoint = UnitPoint(x: 0.85 - normalizedX * 0.25, y: 0.85 - normalizedY * 0.25)

        return LinearGradient(
            colors: [
                Color.white.opacity(MobileWebMetrics.harmonySpecularMaxOpacity),
                Color.clear,
            ],
            startPoint: startPoint,
            endPoint: endPoint
        )
        .allowsHitTesting(false)
    }

    // MARK: - Side Companion Inspector (6-Shape Switcher + Live Parallax Drag Test + 66 dp Safe Zone)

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

            // Compact 6-Shape Interactive Switcher (synced directly with StageEnvironmentBar)
            LazyVGrid(columns: maskPillColumns, spacing: StudioMetrics.spaceXS) {
                ForEach(AndroidHarmonyMaskMode.allCases) { mode in
                    let isSelected = viewModel.androidMaskMode == mode
                    Button {
                        viewModel.androidMaskMode = mode
                    } label: {
                        Text(mode.shortLabel)
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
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

            // Interactive 120×120 pt Parallax Drag Stage
            VStack(spacing: StudioMetrics.spaceMD) {
                ZStack {
                    renderedUserAdaptiveIcon(
                        size: MobileWebMetrics.androidInspectorIconSize,
                        dragOffset: parallaxOffset
                    )
                    .shadow(
                        color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                        radius: StudioMetrics.spaceMD,
                        y: StudioMetrics.spaceXS
                    )
                    .gesture(parallaxDragGesture)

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
                            .allowsHitTesting(false)
                    }
                }

                Label("Drag icon to test adaptive parallax", systemImage: "hand.draw")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(StudioMetrics.spaceXL)
            .background(
                .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous)
            )

            VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                statusBarNotificationSwatchRow
                specRow(label: "Adaptive Canvas", value: "108 × 108 dp")
                specRow(label: "Safe Zone Circle", value: "66 dp (61%)")
                specRow(
                    label: "Layer Architecture",
                    value: maskMode.usesLayeredDepth
                        ? "Split Foreground + Background + Sheen"
                        : (maskMode.usesMonochromeTint ? "Monochrome + Dynamic Pill" : "Split Adaptive Parallax")
                )
            }
        }
        .frame(width: MobileWebMetrics.androidInspectorWidth, alignment: .leading)
    }

    private var parallaxDragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let limit = MobileWebMetrics.androidParallaxMaxOffset
                parallaxOffset = CGSize(
                    width: max(-limit, min(limit, value.translation.width)),
                    height: max(-limit, min(limit, value.translation.height))
                )
            }
            .onEnded { _ in
                if reduceMotion {
                    parallaxOffset = .zero
                } else {
                    withAnimation(
                        .spring(
                            response: MobileWebMetrics.androidParallaxSpringResponse,
                            dampingFraction: MobileWebMetrics.androidParallaxSpringDamping
                        )
                    ) {
                        parallaxOffset = .zero
                    }
                }
            }
    }

    private var statusBarNotificationSwatchRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: MobileWebMetrics.tinyPadding) {
                Text(maskMode == .harmonyOSLayered ? "Notification Icon" : "Status Bar · 24 dp")
                    .font(.caption.weight(.medium))
                Text(maskMode == .harmonyOSLayered ? "ic_notification.png" : "ic_stat_notify.png")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: StudioMetrics.spaceXS) {
                notificationSwatchChip(isDark: false)
                notificationSwatchChip(isDark: true)
            }
        }
        .padding(.horizontal, MobileWebMetrics.compactPadding)
        .padding(.vertical, MobileWebMetrics.microPadding)
        .background(
            .quaternary.opacity(MobileWebMetrics.dimSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
        )
    }

    private func notificationSwatchChip(isDark: Bool) -> some View {
        Group {
            if let notifyImage = viewModel.androidNotifyPreviewImage {
                Image(decorative: notifyImage, scale: 1.0)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(isDark ? Color.white : Color.black)
                    .frame(width: MobileWebMetrics.androidPreviewGlyphSize, height: MobileWebMetrics.androidPreviewGlyphSize)
            } else {
                Image(systemName: "bell.fill")
                    .font(.caption2)
                    .foregroundStyle(isDark ? Color.white : Color.black)
            }
        }
        .frame(width: MobileWebMetrics.androidPreviewSlotSize, height: MobileWebMetrics.androidPreviewSlotSize)
        .background(
            isDark ? Color.black.opacity(StudioMetrics.stageSwatchDarkOpacity) : Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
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
