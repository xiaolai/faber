import FaberIconCore
import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// Curated photographic OS wallpapers bundled in `Resources/Wallpapers/*.jpg`,
/// with graceful high-craft editorial fallbacks when assets are absent.
enum OSWallpaperKind: String, CaseIterable, Identifiable, Sendable {
    case macOSLight = "macos-tahoe-light"
    case macOSDark = "macos-tahoe-dark"
    case iOSLight = "ios-editorial-light"
    case iOSDark = "ios-editorial-dark"
    case windowsLight = "windows-bloom-light"
    case windowsDark = "windows-bloom-dark"
    case linuxLight = "linux-adwaita-light"
    case linuxDark = "linux-adwaita-dark"
    case androidLight = "android-material-you-light"
    case androidDark = "android-material-you-dark"

    var id: String { rawValue }

    var resourceName: String { rawValue }

    var isPortrait: Bool {
        switch self {
        case .iOSLight, .iOSDark, .androidLight, .androidDark:
            return true
        case .macOSLight, .macOSDark, .windowsLight, .windowsDark, .linuxLight, .linuxDark:
            return false
        }
    }

    /// Editorial 3-stop fallback palette (top, mid, bottom) used only when bundled JPEG is absent.
    var fallbackStops: (
        top: (r: CGFloat, g: CGFloat, b: CGFloat),
        mid: (r: CGFloat, g: CGFloat, b: CGFloat),
        bottom: (r: CGFloat, g: CGFloat, b: CGFloat),
        glow: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) {
        switch self {
        case .macOSLight:
            return ((0.64, 0.80, 0.96), (0.87, 0.91, 0.95), (0.96, 0.88, 0.80), (0.99, 0.96, 0.88))
        case .macOSDark:
            return ((0.06, 0.09, 0.18), (0.11, 0.18, 0.30), (0.07, 0.10, 0.19), (0.28, 0.56, 0.68))
        case .iOSLight:
            return ((0.76, 0.86, 0.98), (0.88, 0.84, 0.96), (0.97, 0.90, 0.85), (0.98, 0.96, 0.99))
        case .iOSDark:
            return ((0.07, 0.09, 0.19), (0.14, 0.19, 0.36), (0.19, 0.14, 0.18), (0.88, 0.62, 0.30))
        case .windowsLight:
            return ((0.92, 0.96, 1.00), (0.76, 0.88, 0.99), (0.88, 0.93, 0.99), (0.42, 0.69, 0.98))
        case .windowsDark:
            return ((0.04, 0.06, 0.12), (0.07, 0.16, 0.34), (0.04, 0.07, 0.14), (0.12, 0.58, 0.96))
        case .linuxLight:
            return ((0.74, 0.84, 0.96), (0.84, 0.88, 0.96), (0.94, 0.95, 0.98), (0.48, 0.62, 0.92))
        case .linuxDark:
            return ((0.09, 0.12, 0.18), (0.14, 0.19, 0.30), (0.08, 0.10, 0.16), (0.22, 0.56, 0.78))
        case .androidLight:
            return ((0.84, 0.90, 0.85), (0.76, 0.85, 0.79), (0.91, 0.88, 0.82), (0.62, 0.78, 0.68))
        case .androidDark:
            return ((0.06, 0.11, 0.09), (0.11, 0.20, 0.16), (0.07, 0.11, 0.12), (0.22, 0.44, 0.34))
        }
    }
}

/// Resolves and caches curated bundled OS wallpapers (`Resources/Wallpapers/*.jpg`)
/// across both SwiftPM (`Bundle.module`) and packaged `.app` bundles (`Faber_FaberPluginIconStudio.bundle`),
/// and provides asynchronous live macOS desktop wallpaper loading via `NSWorkspace`.
@MainActor
final class WallpaperProvider {
    static let shared = WallpaperProvider()

    private var imageCache: [OSWallpaperKind: CGImage] = [:]
    private var liveDesktopCache: CGImage?
    private var liveDesktopSourceURL: URL?

    init() {}

    /// Returns the URL of the bundled JPEG wallpaper if present in the app or SwiftPM resource bundle.
    func bundledWallpaperURL(for kind: OSWallpaperKind) -> URL? {
        for bundle in candidateResourceBundles() {
            if let url = bundle.url(forResource: kind.resourceName, withExtension: "jpg", subdirectory: "Wallpapers") {
                return url
            }
            if let url = bundle.url(forResource: kind.resourceName, withExtension: "jpg") {
                return url
            }
        }
        return nil
    }

    /// Returns a cached `CGImage` for the requested OS wallpaper (bundled JPEG when available,
    /// graceful high-craft editorial gradient fallback otherwise).
    func image(for kind: OSWallpaperKind) -> CGImage? {
        if let cached = imageCache[kind] {
            return cached
        }

        let decoded: CGImage?
        if let url = bundledWallpaperURL(for: kind) {
            decoded = Self.decodeThumbnail(at: url, maxPixelSize: StudioMetrics.wallpaperMaxDesktopPixels)
                ?? Self.makeFallbackWallpaper(for: kind)
        } else {
            decoded = Self.makeFallbackWallpaper(for: kind)
        }

        if let decoded {
            imageCache[kind] = decoded
        }
        return decoded
    }

    /// Loads the user's active macOS desktop wallpaper asynchronously via `NSWorkspace.shared.desktopImageURL(for:)`,
    /// downsampled to `1600px` max dimension on a background task, falling back silently to `macOSDark`.
    func loadLiveDesktopWallpaper() async -> CGImage? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first,
              let url = NSWorkspace.shared.desktopImageURL(for: screen)
        else {
            return image(for: .macOSDark)
        }

        if let cached = liveDesktopCache, liveDesktopSourceURL == url {
            return cached
        }

        let maxPixels = StudioMetrics.wallpaperMaxDesktopPixels
        let decoded: CGImage? = await Task.detached(priority: .utility) {
            Self.decodeThumbnail(at: url, maxPixelSize: maxPixels)
        }.value

        if let decoded {
            liveDesktopSourceURL = url
            liveDesktopCache = decoded
            return decoded
        }

        return image(for: .macOSDark)
    }

    // MARK: - Private Resource & Decoding Helpers

    private func candidateResourceBundles() -> [Bundle] {
        var bundles: [Bundle] = []
        if let pluginBundleURL = Bundle.main.resourceURL?.appendingPathComponent("Faber_FaberPluginIconStudio.bundle"),
           let pluginResourceBundle = Bundle(url: pluginBundleURL) {
            bundles.append(pluginResourceBundle)
        }
        if let appBundleURL = Bundle.main.resourceURL?.appendingPathComponent("Faber_FaberApp.bundle"),
           let appResourceBundle = Bundle(url: appBundleURL) {
            bundles.append(appResourceBundle)
        }
        #if SWIFT_PACKAGE
        bundles.append(Bundle.module)
        #endif
        bundles.append(Bundle.main)
        return bundles
    }

    private nonisolated static func decodeThumbnail(at url: URL, maxPixelSize: Int) -> CGImage? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private nonisolated static func makeFallbackWallpaper(for kind: OSWallpaperKind) -> CGImage? {
        let width = kind.isPortrait ? StudioMetrics.wallpaperFallbackHeight : StudioMetrics.wallpaperFallbackWidth
        let height = kind.isPortrait ? StudioMetrics.wallpaperFallbackWidth : StudioMetrics.wallpaperFallbackHeight
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let palette = kind.fallbackStops
        let colors = [
            CGColor(colorSpace: colorSpace, components: [palette.top.r, palette.top.g, palette.top.b, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [palette.mid.r, palette.mid.g, palette.mid.b, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [palette.bottom.r, palette.bottom.g, palette.bottom.b, 1.0])!,
        ] as CFArray

        let w = CGFloat(width)
        let h = CGFloat(height)
        if let linear = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                linear,
                start: CGPoint(x: 0, y: h),
                end: CGPoint(x: w, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Soft studio sculptural radial glow accent
        let glowColors = [
            CGColor(colorSpace: colorSpace, components: [palette.glow.r, palette.glow.g, palette.glow.b, 0.42])!,
            CGColor(colorSpace: colorSpace, components: [palette.glow.r, palette.glow.g, palette.glow.b, 0.0])!,
        ] as CFArray
        if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
            let center = CGPoint(x: w * 0.55, y: h * 0.58)
            ctx.drawRadialGradient(
                radial,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(w, h) * 0.62,
                options: []
            )
        }

        return ctx.makeImage()
    }
}
