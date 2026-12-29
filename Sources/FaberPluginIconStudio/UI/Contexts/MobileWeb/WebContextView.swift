import FaberIconCore
import FaberCore
import SwiftUI

/// Browser chrome theme for Web / PWA Context previews.
enum WebBrowserTheme: String, CaseIterable, Identifiable, Sendable {
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .light: return "Light Chrome"
        case .dark: return "Dark Chrome"
        }
    }
}

/// Custom Chrome active tab silhouette with rounded top corners and outward bottom fillets
/// that merge seamlessly into the toolbar surface.
struct ChromeActiveTabShape: Shape, Sendable {
    let topRadius: CGFloat
    let bottomFillet: CGFloat

    func path(in rect: CGRect) -> Path {
        let tr = min(topRadius, rect.height * 0.5, rect.width * 0.25)
        let bf = min(bottomFillet, rect.height * 0.5, rect.width * 0.25)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - bf, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: rect.maxY - bf),
            control: CGPoint(x: rect.minX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tr))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + tr),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bf))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX + bf, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        path.closeSubpath()
        return path
    }
}

/// Photorealistic Web / PWA Context Preview: pixel-accurate Safari & Chrome tab bars
/// with true `16×16 px` `favicon16PreviewImage` + `4×` nearest-neighbor pixel loupe,
/// bookmarks bar, bundled-wallpaper `apple-touch-icon` Web Clip, and PWA Maskable `56%` safe-zone card.
struct WebContextView: View {
    @Bindable var viewModel: StudioViewModel

    private var browserStyle: WebBrowserStyle { viewModel.webBrowserStyle }
    private var browserTheme: WebBrowserTheme { viewModel.webBrowserTheme }
    private var isDarkChrome: Bool { browserTheme == .dark }
    private var chromeBg: Color { isDarkChrome ? MobileWebMetrics.browserDarkChrome : MobileWebMetrics.browserLightChrome }
    private var activeTabBg: Color { isDarkChrome ? MobileWebMetrics.browserDarkActiveTab : MobileWebMetrics.browserLightActiveTab }
    private var urlFieldBg: Color { isDarkChrome ? MobileWebMetrics.browserDarkUrlField : MobileWebMetrics.browserLightUrlField }
    private var safariInactiveTabBg: Color { isDarkChrome ? MobileWebMetrics.browserDarkSafariTab : MobileWebMetrics.browserLightSafariTab }
    private var primaryChromeText: Color { isDarkChrome ? MobileWebMetrics.browserDarkText : MobileWebMetrics.browserLightText }
    private var secondaryChromeText: Color { isDarkChrome ? MobileWebMetrics.browserDarkSecondary : MobileWebMetrics.browserLightSecondary }

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: StudioMetrics.spaceLG) {
                browserHeaderWithLoupe
                bottomCompanionCards
            }
            .frame(maxWidth: MobileWebMetrics.browserMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(StudioMetrics.spaceXL)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Browser Chrome (Safari or Chrome) + True 16×16 4× Loupe

    private var browserHeaderWithLoupe: some View {
        HStack(alignment: .top, spacing: StudioMetrics.spaceLG) {
            Group {
                switch browserStyle {
                case .safari:
                    safariWindowFrame
                case .chrome:
                    chromeWindowFrame
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: MobileWebMetrics.browserCornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MobileWebMetrics.browserCornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: MobileWebMetrics.subtleStroke)
            )
            .shadow(
                color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                radius: StudioMetrics.spaceSM,
                y: StudioMetrics.spaceXS
            )

            faviconPixelLoupeCard
        }
    }

    private var trafficLights: some View {
        HStack(spacing: MobileWebMetrics.browserWindowDotSpacing) {
            Circle()
                .fill(MobileWebMetrics.browserTrafficRed)
                .frame(width: MobileWebMetrics.browserWindowDotSize, height: MobileWebMetrics.browserWindowDotSize)
            Circle()
                .fill(MobileWebMetrics.browserTrafficYellow)
                .frame(width: MobileWebMetrics.browserWindowDotSize, height: MobileWebMetrics.browserWindowDotSize)
            Circle()
                .fill(MobileWebMetrics.browserTrafficGreen)
                .frame(width: MobileWebMetrics.browserWindowDotSize, height: MobileWebMetrics.browserWindowDotSize)
        }
    }

    // MARK: - Safari Mode (macOS 26 Unified Toolbar + Tab Bar + Bookmarks)

    private var safariWindowFrame: some View {
        VStack(spacing: MobileWebMetrics.zeroSpacing) {
            // 1. Unified Safari Toolbar
            HStack(spacing: StudioMetrics.spaceMD) {
                trafficLights

                HStack(spacing: StudioMetrics.spaceSM) {
                    Image(systemName: "sidebar.leading")
                    Image(systemName: "chevron.left")
                    Image(systemName: "chevron.right")
                }
                .font(.caption)
                .foregroundStyle(secondaryChromeText)

                Spacer(minLength: StudioMetrics.spaceXS)

                // Centered Safari URL Capsule
                HStack(spacing: MobileWebMetrics.microPadding) {
                    Spacer(minLength: MobileWebMetrics.zeroSpacing)
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(secondaryChromeText)
                    Text(suggestedHostString)
                        .font(.system(size: MobileWebMetrics.browserUrlFontSize, weight: .medium))
                        .foregroundStyle(primaryChromeText)
                        .lineLimit(1)
                    Spacer(minLength: MobileWebMetrics.zeroSpacing)
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2)
                        .foregroundStyle(secondaryChromeText)
                }
                .padding(.horizontal, MobileWebMetrics.compactPadding)
                .frame(maxWidth: MobileWebMetrics.browserSafariUrlWidth)
                .frame(height: MobileWebMetrics.browserUrlBarHeight)
                .background(urlFieldBg, in: Capsule())

                Spacer(minLength: StudioMetrics.spaceXS)

                HStack(spacing: StudioMetrics.spaceSM) {
                    Image(systemName: "square.and.arrow.up")
                    Image(systemName: "plus")
                    Image(systemName: "square.on.square")
                }
                .font(.caption)
                .foregroundStyle(secondaryChromeText)
            }
            .padding(.horizontal, StudioMetrics.spaceMD)
            .frame(height: MobileWebMetrics.browserSafariToolbarHeight)
            .background(activeTabBg)

            // 2. Safari Tab Bar
            HStack(spacing: StudioMetrics.spaceXS) {
                safariInactiveTab(title: "GitHub — xiaolai", systemImage: "chevron.left.forwardslash.chevron.right")
                safariActiveUserTab
                safariInactiveTab(title: "Developer Docs", systemImage: "book.closed")
            }
            .padding(.horizontal, StudioMetrics.spaceSM)
            .padding(.vertical, StudioMetrics.spaceXS)
            .background(chromeBg)

            // 3. Bookmarks Bar
            bookmarksBar
                .background(activeTabBg)
        }
    }

    private var safariActiveUserTab: some View {
        HStack(spacing: MobileWebMetrics.microPadding) {
            Spacer(minLength: MobileWebMetrics.zeroSpacing)
            faviconImage(size: MobileWebMetrics.browserFaviconSize, pixelated: false, showBadge: true)
            Text("\(viewModel.project.name) — Studio")
                .font(.system(size: MobileWebMetrics.browserTabFontSize, weight: .medium))
                .foregroundStyle(primaryChromeText)
                .lineLimit(1)
            Spacer(minLength: MobileWebMetrics.zeroSpacing)
        }
        .padding(.horizontal, StudioMetrics.spaceSM)
        .frame(maxWidth: .infinity)
        .frame(height: MobileWebMetrics.browserSafariTabBarHeight)
        .background(
            activeTabBg,
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
                .strokeBorder(
                    Color(nsColor: .separatorColor).opacity(MobileWebMetrics.subtleSurfaceOpacity),
                    lineWidth: MobileWebMetrics.hairlineStroke
                )
        )
    }

    private func safariInactiveTab(title: String, systemImage: String) -> some View {
        HStack(spacing: MobileWebMetrics.microPadding) {
            Spacer(minLength: MobileWebMetrics.zeroSpacing)
            Image(systemName: systemImage)
                .font(.caption2)
                .foregroundStyle(secondaryChromeText)
            Text(title)
                .font(.system(size: MobileWebMetrics.browserTabFontSize))
                .foregroundStyle(secondaryChromeText)
                .lineLimit(1)
            Spacer(minLength: MobileWebMetrics.zeroSpacing)
        }
        .padding(.horizontal, StudioMetrics.spaceSM)
        .frame(maxWidth: .infinity)
        .frame(height: MobileWebMetrics.browserSafariTabBarHeight)
        .background(
            safariInactiveTabBg,
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
        )
    }

    // MARK: - Chrome Mode (Filleted Active Tab + Omnibox + Bookmarks)

    private var chromeWindowFrame: some View {
        VStack(spacing: MobileWebMetrics.zeroSpacing) {
            // 1. Chrome Tab Strip
            HStack(spacing: StudioMetrics.spaceXS) {
                trafficLights
                    .padding(.trailing, StudioMetrics.spaceSM)

                chromeInactiveTab(title: "GitHub — xiaolai", systemImage: "chevron.left.forwardslash.chevron.right")

                chromeActiveUserTab

                chromeTabDivider

                chromeInactiveTab(title: "Developer Docs", systemImage: "book.closed")

                Image(systemName: "plus")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(secondaryChromeText)
                    .padding(.leading, StudioMetrics.spaceXS)

                Spacer(minLength: MobileWebMetrics.zeroSpacing)
            }
            .padding(.top, StudioMetrics.spaceSM)
            .padding(.horizontal, StudioMetrics.spaceMD)
            .background(chromeBg)

            // 2. Chrome Omnibox Toolbar
            HStack(spacing: StudioMetrics.spaceSM) {
                HStack(spacing: StudioMetrics.spaceSM) {
                    Image(systemName: "chevron.left")
                    Image(systemName: "chevron.right")
                    Image(systemName: "arrow.clockwise")
                }
                .font(.caption2)
                .foregroundStyle(secondaryChromeText)

                HStack(spacing: MobileWebMetrics.microPadding) {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(secondaryChromeText)
                    Text(suggestedURLString)
                        .font(.system(size: MobileWebMetrics.browserUrlFontSize))
                        .foregroundStyle(primaryChromeText)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "star")
                        .font(.caption2)
                        .foregroundStyle(secondaryChromeText)
                }
                .padding(.horizontal, MobileWebMetrics.compactPadding)
                .frame(height: MobileWebMetrics.browserUrlBarHeight)
                .background(urlFieldBg, in: Capsule())

                Image(systemName: "person.crop.circle")
                    .font(.caption)
                    .foregroundStyle(secondaryChromeText)
            }
            .padding(.horizontal, StudioMetrics.spaceMD)
            .padding(.vertical, StudioMetrics.spaceSM)
            .background(activeTabBg)

            // 3. Bookmarks Bar
            bookmarksBar
                .background(activeTabBg)
        }
    }

    private var chromeActiveUserTab: some View {
        HStack(spacing: MobileWebMetrics.microPadding) {
            faviconImage(size: MobileWebMetrics.browserFaviconSize, pixelated: false, showBadge: true)

            Text("\(viewModel.project.name) — Studio")
                .font(.system(size: MobileWebMetrics.browserTabFontSize, weight: .medium))
                .foregroundStyle(primaryChromeText)
                .lineLimit(1)

            Spacer(minLength: StudioMetrics.spaceXS)

            Image(systemName: "xmark")
                .font(.system(size: MobileWebMetrics.iosCalendarDayFontSize, weight: .semibold))
                .foregroundStyle(secondaryChromeText)
        }
        .padding(.horizontal, MobileWebMetrics.compactPadding)
        .frame(maxWidth: MobileWebMetrics.browserTabMaxWidth)
        .frame(height: MobileWebMetrics.browserTabHeight)
        .background(
            activeTabBg,
            in: ChromeActiveTabShape(
                topRadius: MobileWebMetrics.browserTabCornerRadius,
                bottomFillet: MobileWebMetrics.browserChromeFilletRadius
            )
        )
    }

    private func chromeInactiveTab(title: String, systemImage: String) -> some View {
        HStack(spacing: MobileWebMetrics.microPadding) {
            Image(systemName: systemImage)
                .font(.caption2)
                .foregroundStyle(secondaryChromeText)
                .frame(width: MobileWebMetrics.browserFaviconSize, height: MobileWebMetrics.browserFaviconSize)

            Text(title)
                .font(.system(size: MobileWebMetrics.browserTabFontSize))
                .foregroundStyle(secondaryChromeText)
                .lineLimit(1)

            Spacer(minLength: MobileWebMetrics.zeroSpacing)
        }
        .padding(.horizontal, StudioMetrics.spaceSM)
        .frame(maxWidth: MobileWebMetrics.browserInactiveTabWidth)
        .frame(height: MobileWebMetrics.browserTabHeight)
    }

    private var chromeTabDivider: some View {
        Rectangle()
            .fill(secondaryChromeText.opacity(MobileWebMetrics.subtleSurfaceOpacity))
            .frame(width: MobileWebMetrics.subtleStroke, height: MobileWebMetrics.browserTabDividerHeight)
    }

    private var bookmarksBar: some View {
        HStack(spacing: StudioMetrics.spaceSM) {
            bookmarkPill(title: "GitHub", systemImage: "chevron.left.forwardslash.chevron.right", isUserApp: false)
            bookmarkPill(title: viewModel.project.name, systemImage: nil, isUserApp: true)
            bookmarkPill(title: "Design Tokens", systemImage: "swatchpalette", isUserApp: false)
            bookmarkPill(title: "Docs", systemImage: "doc.text", isUserApp: false)
            Spacer(minLength: MobileWebMetrics.zeroSpacing)
        }
        .padding(.horizontal, StudioMetrics.spaceMD)
        .padding(.vertical, StudioMetrics.spaceSM)
    }

    private func bookmarkPill(title: String, systemImage: String?, isUserApp: Bool) -> some View {
        HStack(spacing: MobileWebMetrics.microPadding) {
            if isUserApp {
                faviconImage(size: MobileWebMetrics.browserFaviconSize, pixelated: false)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2)
                    .foregroundStyle(secondaryChromeText)
                    .frame(width: MobileWebMetrics.browserFaviconSize, height: MobileWebMetrics.browserFaviconSize)
            }

            Text(title)
                .font(.system(size: MobileWebMetrics.browserTabFontSize, weight: isUserApp ? .medium : .regular))
                .foregroundStyle(isUserApp ? primaryChromeText : secondaryChromeText)
                .lineLimit(1)
        }
        .padding(.horizontal, StudioMetrics.spaceSM)
        .padding(.vertical, StudioMetrics.spaceXS)
        .background(
            isUserApp ? urlFieldBg : Color.clear,
            in: RoundedRectangle(cornerRadius: MobileWebMetrics.browserBookmarkPillRadius, style: .continuous)
        )
    }

    // MARK: - True 16×16 px 4× Pixel-Legibility Loupe

    private var faviconPixelLoupeCard: some View {
        VStack(spacing: StudioMetrics.spaceSM) {
            faviconImage(size: MobileWebMetrics.browserLoupeSize, pixelated: true, showBadge: true)
                .padding(StudioMetrics.spaceSM)
                .background(
                    activeTabBg,
                    in: RoundedRectangle(cornerRadius: MobileWebMetrics.browserLoupeCornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: MobileWebMetrics.browserLoupeCornerRadius, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: MobileWebMetrics.subtleStroke)
                )

            VStack(spacing: MobileWebMetrics.tinyPadding) {
                Text("4× Pixel Loupe")
                    .font(.caption.weight(.semibold))
                Text("16×16 px · true grid")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: MobileWebMetrics.browserLoupeCardWidth)
        .padding(StudioMetrics.spaceMD)
        .background(
            .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: MobileWebMetrics.browserCornerRadius, style: .continuous)
        )
    }

    // MARK: - Bottom Companion Cards (iOS Safari Web Clip 180×180 + PWA Maskable 56% Safe-Zone Card)

    private var bottomCompanionCards: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: StudioMetrics.spaceLG) {
                safariWebClipCard
                pwaManifestCard
            }

            VStack(spacing: StudioMetrics.spaceLG) {
                safariWebClipCard
                pwaManifestCard
            }
        }
    }

    private var safariWebClipCard: some View {
        HStack(spacing: StudioMetrics.spaceLG) {
            ZStack {
                if let wallpaper = WallpaperProvider.shared.image(for: isDarkChrome ? .iOSDark : .iOSLight) {
                    Image(decorative: wallpaper, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(
                            width: MobileWebMetrics.webClipWallpaperSize,
                            height: MobileWebMetrics.webClipWallpaperSize
                        )
                        .clipped()
                } else {
                    chromeBg
                }

                VStack(spacing: MobileWebMetrics.microPadding) {
                    ZStack(alignment: .topTrailing) {
                        webClipIcon(size: MobileWebMetrics.webClipIconSize)
                            .shadow(
                                color: Color.black.opacity(MobileWebMetrics.shadowOpacity),
                                radius: MobileWebMetrics.iconDropShadowRadius,
                                y: MobileWebMetrics.iconDropShadowOffsetY
                            )

                        if let badgeText = viewModel.previewBadgeMode.badgeText {
                            pwaBadgePill(text: badgeText)
                                .offset(x: badgeText.count > 1 ? 8 : 5, y: MobileWebMetrics.pwaGridBadgeOffsetY)
                        }
                    }
                    Text(viewModel.project.name)
                        .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                        .foregroundStyle(isDarkChrome ? Color.white : MobileWebMetrics.browserLightText)
                        .shadow(
                            color: isDarkChrome
                                ? Color.black.opacity(MobileWebMetrics.iosLabelDarkShadowOpacity)
                                : Color.white.opacity(MobileWebMetrics.iosLabelLightShadowOpacity),
                            radius: MobileWebMetrics.iosLabelShadowRadius,
                            y: MobileWebMetrics.iosLabelShadowOffsetY
                        )
                        .lineLimit(1)
                }
            }
            .frame(width: MobileWebMetrics.webClipWallpaperSize, height: MobileWebMetrics.webClipWallpaperSize)
            .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous))

            VStack(alignment: .leading, spacing: StudioMetrics.spaceSM) {
                Text("iOS Safari Web Clip")
                    .font(.headline)
                Text("Pinned to Home Screen via apple-touch-icon.png at 180×180 px.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("180×180 px · Continuous Squircle")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: MobileWebMetrics.zeroSpacing)
        }
        .padding(MobileWebMetrics.cardPadding)
        .frame(minHeight: MobileWebMetrics.webClipCardHeight)
        .background(
            .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pwaManifestCard: some View {
        VStack(alignment: .leading, spacing: StudioMetrics.spaceMD) {
            HStack(spacing: StudioMetrics.spaceMD) {
                pwaMaskablePreview(size: MobileWebMetrics.webMaskablePreviewSize)

                VStack(alignment: .leading, spacing: MobileWebMetrics.tinyPadding) {
                    Text(viewModel.project.name)
                        .font(.headline)
                    Text(suggestedURLString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("PWA Maskable · 56% Safe Zone")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                }

                Spacer(minLength: MobileWebMetrics.zeroSpacing)
            }

            HStack(spacing: StudioMetrics.spaceSM) {
                manifestBadge("icon-192.png")
                manifestBadge("maskable-512")
                manifestBadge("favicon.svg")
            }
        }
        .padding(MobileWebMetrics.cardPadding)
        .frame(minHeight: MobileWebMetrics.webClipCardHeight)
        .background(
            .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: StudioMetrics.radiusLG, style: .continuous)
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pwaMaskablePreview(size: CGFloat) -> some View {
        let safeDiameter = size * MobileWebMetrics.webMaskableSafeZoneRatio
        return ZStack(alignment: .topTrailing) {
            ZStack {
                if let cgImage = viewModel.fullBleedPreviewImage(for: .web) {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: MobileWebMetrics.pwaManifestIconRadius, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: MobileWebMetrics.pwaManifestIconRadius, style: .continuous)
                        .fill(.quaternary)
                        .frame(width: size, height: size)
                }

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
            .frame(width: size, height: size)

            if let badgeText = viewModel.previewBadgeMode.badgeText {
                pwaBadgePill(text: badgeText)
                    .offset(x: badgeText.count > 1 ? 7 : 4, y: MobileWebMetrics.pwaBadgeOffsetY)
            }
        }
    }

    private func pwaBadgePill(text: String) -> some View {
        let hPad: CGFloat = text.count > 1 ? MobileWebMetrics.pwaBadgeHorizontalPadding : 0
        return Text(text)
            .font(.system(size: MobileWebMetrics.pwaBadgeFontSize, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, hPad)
            .frame(minWidth: MobileWebMetrics.pwaBadgeMinSize, minHeight: MobileWebMetrics.pwaBadgeMinSize)
            .background(Color.red, in: Capsule())
            .shadow(color: Color.black.opacity(0.24), radius: 2, y: 1)
    }

    private func manifestBadge(_ label: String) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, StudioMetrics.spaceSM)
            .padding(.vertical, StudioMetrics.spaceXS)
            .background(
                .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
            )
    }

    // MARK: - Image Helpers (True 16×16 px Favicon Bitmap)

    @ViewBuilder
    private func faviconImage(size: CGFloat, pixelated: Bool, showBadge: Bool = false) -> some View {
        let dotSize = max(5, size * 0.30)
        let usePlate = viewModel.usesBackgroundPlate(for: .web)
        ZStack(alignment: .topTrailing) {
            if let cgImage = viewModel.favicon16PreviewImage ?? viewModel.fullBleedPreviewImage {
                if usePlate {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(pixelated ? .none : .high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: MobileWebMetrics.browserFaviconRadius, style: .continuous))
                } else {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(pixelated ? .none : .high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size, height: size)
                }
            } else {
                RoundedRectangle(cornerRadius: MobileWebMetrics.browserFaviconRadius, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: size, height: size)
            }

            if showBadge && viewModel.previewBadgeMode.isEnabled {
                Circle()
                    .fill(Color.red)
                    .frame(width: dotSize, height: dotSize)
                    .overlay(
                        Circle()
                            .strokeBorder(activeTabBg, lineWidth: max(1, size * 0.06))
                    )
                    .offset(x: dotSize * 0.28, y: -dotSize * 0.28)
            }
        }
    }

    @ViewBuilder
    private func webClipIcon(size: CGFloat) -> some View {
        let cornerRadius = size * StudioMetrics.radiusIOSIconRatio
        if let cgImage = viewModel.fullBleedPreviewImage(for: .web) {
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

    private var suggestedHostString: String {
        let slug = viewModel.project.name
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .filter { $0.isLetter || $0.isNumber }
        return "\(slug.isEmpty ? "faber" : slug).app"
    }

    private var suggestedURLString: String {
        "https://\(suggestedHostString)"
    }
}
