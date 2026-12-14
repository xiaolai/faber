import IconSmithCore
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

/// Realistic Web / PWA Context Preview: Light & Dark Browser Tab Strip (`16×16 px` favicon + `4×` pixel loupe),
/// Bookmarks Bar, iOS Safari Home Screen Web Clip (`180×180`), and `site.webmanifest` PWA card.
struct WebContextView: View {
    @Bindable var viewModel: StudioViewModel
    @State var browserTheme: WebBrowserTheme = .light

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: StudioMetrics.spaceLG) {
                controlsBar

                VStack(spacing: StudioMetrics.spaceLG) {
                    browserHeaderWithLoupe
                    bottomCompanionCards
                }
                .frame(maxWidth: MobileWebMetrics.browserMaxWidth)
            }
            .frame(maxWidth: .infinity)
            .padding(StudioMetrics.spaceXL)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Controls Bar

    private var controlsBar: some View {
        HStack(spacing: MobileWebMetrics.controlBarSpacing) {
            Picker("Browser Theme", selection: $browserTheme) {
                ForEach(WebBrowserTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Text("favicon.ico · favicon.svg · apple-touch-icon.png")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Realistic Browser Chrome (Tab Strip + URL Bar + Bookmarks Bar) + 4× Loupe

    private var isDarkChrome: Bool { browserTheme == .dark }
    private var chromeBg: Color { isDarkChrome ? MobileWebMetrics.browserDarkChrome : MobileWebMetrics.browserLightChrome }
    private var activeTabBg: Color { isDarkChrome ? MobileWebMetrics.browserDarkActiveTab : MobileWebMetrics.browserLightActiveTab }
    private var urlFieldBg: Color { isDarkChrome ? MobileWebMetrics.browserDarkUrlField : MobileWebMetrics.browserLightUrlField }
    private var primaryChromeText: Color { isDarkChrome ? MobileWebMetrics.browserDarkText : MobileWebMetrics.browserLightText }
    private var secondaryChromeText: Color { isDarkChrome ? MobileWebMetrics.browserDarkSecondary : MobileWebMetrics.browserLightSecondary }

    private var browserHeaderWithLoupe: some View {
        HStack(alignment: .top, spacing: StudioMetrics.spaceLG) {
            browserWindowFrame
            faviconPixelLoupeCard
        }
    }

    private var browserWindowFrame: some View {
        VStack(spacing: 0) {
            // 1. Browser Tab Strip
            HStack(spacing: StudioMetrics.spaceXS) {
                inactiveTab(title: "GitHub — xiaolai", systemImage: "chevron.left.forwardslash.chevron.right")
                activeUserTab
                inactiveTab(title: "Developer Docs", systemImage: "book.closed")

                Image(systemName: "plus")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(secondaryChromeText)
                    .padding(.leading, StudioMetrics.spaceXS)

                Spacer(minLength: 0)
            }
            .padding(.top, StudioMetrics.spaceSM)
            .padding(.horizontal, StudioMetrics.spaceMD)
            .background(chromeBg)

            // 2. Address / URL Bar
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
                }
                .padding(.horizontal, MobileWebMetrics.compactPadding)
                .frame(height: MobileWebMetrics.browserUrlBarHeight)
                .background(urlFieldBg, in: Capsule())
            }
            .padding(.horizontal, StudioMetrics.spaceMD)
            .padding(.vertical, StudioMetrics.spaceSM)
            .background(activeTabBg)

            // 3. Bookmarks Bar
            HStack(spacing: StudioMetrics.spaceSM) {
                bookmarkPill(title: "GitHub", systemImage: "chevron.left.forwardslash.chevron.right", isUserApp: false)
                bookmarkPill(title: viewModel.project.name, systemImage: nil, isUserApp: true)
                bookmarkPill(title: "Design Tokens", systemImage: "swatchpalette", isUserApp: false)
                bookmarkPill(title: "Docs", systemImage: "doc.text", isUserApp: false)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, StudioMetrics.spaceMD)
            .padding(.bottom, StudioMetrics.spaceSM)
            .background(activeTabBg)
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
    }

    private var activeUserTab: some View {
        HStack(spacing: MobileWebMetrics.microPadding) {
            faviconImage(size: MobileWebMetrics.browserFaviconSize, pixelated: false)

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
            in: UnevenRoundedRectangle(
                cornerRadii: RectangleCornerRadii(
                    topLeading: MobileWebMetrics.browserTabCornerRadius,
                    bottomLeading: 0,
                    bottomTrailing: 0,
                    topTrailing: MobileWebMetrics.browserTabCornerRadius
                ),
                style: .continuous
            )
        )
    }

    private func inactiveTab(title: String, systemImage: String) -> some View {
        HStack(spacing: MobileWebMetrics.microPadding) {
            Image(systemName: systemImage)
                .font(.caption2)
                .foregroundStyle(secondaryChromeText)
                .frame(width: MobileWebMetrics.browserFaviconSize, height: MobileWebMetrics.browserFaviconSize)

            Text(title)
                .font(.system(size: MobileWebMetrics.browserTabFontSize))
                .foregroundStyle(secondaryChromeText)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, StudioMetrics.spaceSM)
        .frame(maxWidth: MobileWebMetrics.browserInactiveTabWidth)
        .frame(height: MobileWebMetrics.browserTabHeight)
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

    // MARK: - 4× Pixel-Legibility Loupe (16×16 px -> 64×64 pt)

    private var faviconPixelLoupeCard: some View {
        VStack(spacing: StudioMetrics.spaceSM) {
            faviconImage(size: MobileWebMetrics.browserLoupeSize, pixelated: true)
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
                Text("4× Loupe")
                    .font(.caption.weight(.semibold))
                Text("16×16 px tab")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(StudioMetrics.spaceMD)
        .background(
            .quaternary.opacity(MobileWebMetrics.subtleSurfaceOpacity),
            in: RoundedRectangle(cornerRadius: MobileWebMetrics.browserCornerRadius, style: .continuous)
        )
    }

    // MARK: - Bottom Companion Cards (iOS Safari Web Clip 180×180 + site.webmanifest PWA Card)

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
                LinearGradient(
                    colors: isDarkChrome
                        ? [MobileWebMetrics.iosDarkWallpaperTop, MobileWebMetrics.iosDarkWallpaperMid]
                        : [MobileWebMetrics.iosLightWallpaperTop, MobileWebMetrics.iosLightWallpaperMid],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(spacing: MobileWebMetrics.microPadding) {
                    webClipIcon(size: MobileWebMetrics.webClipIconSize)
                    Text(viewModel.project.name)
                        .font(.system(size: MobileWebMetrics.iosAppLabelFontSize, weight: .medium))
                        .foregroundStyle(isDarkChrome ? Color.white : MobileWebMetrics.browserLightText)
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

            Spacer(minLength: 0)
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
                pwaIcon(size: MobileWebMetrics.pwaManifestIconSize)

                VStack(alignment: .leading, spacing: MobileWebMetrics.tinyPadding) {
                    Text(viewModel.project.name)
                        .font(.headline)
                    Text(suggestedURLString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("site.webmanifest · standalone")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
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

    // MARK: - Image Helpers

    @ViewBuilder
    private func faviconImage(size: CGFloat, pixelated: Bool) -> some View {
        if let cgImage = viewModel.fullBleedPreviewImage {
            Image(decorative: cgImage, scale: 1.0)
                .resizable()
                .interpolation(pixelated ? .none : .high)
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: MobileWebMetrics.browserFaviconRadius, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: MobileWebMetrics.browserFaviconRadius, style: .continuous)
                .fill(.quaternary)
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func webClipIcon(size: CGFloat) -> some View {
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
    private func pwaIcon(size: CGFloat) -> some View {
        if let cgImage = viewModel.fullBleedPreviewImage {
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
    }

    private var suggestedURLString: String {
        let slug = viewModel.project.name
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .filter { $0.isLetter || $0.isNumber }
        return "https://\(slug.isEmpty ? "iconsmith" : slug).app"
    }
}
