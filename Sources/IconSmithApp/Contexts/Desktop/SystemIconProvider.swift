import AppKit
import CoreGraphics
import Foundation

/// Authentic macOS system applications displayed alongside the user's live icon in the macOS Dock preview.
enum SystemAppIcon: String, CaseIterable, Identifiable, Sendable {
    case finder
    case safari
    case terminal
    case notes
    case systemSettings

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .finder: return "Finder"
        case .safari: return "Safari"
        case .terminal: return "Terminal"
        case .notes: return "Notes"
        case .systemSettings: return "System Settings"
        }
    }

    /// Ordered candidate bundle paths on modern macOS (Ventura / Sonoma / Sequoia / Tahoe).
    var candidatePaths: [String] {
        switch self {
        case .finder:
            return ["/System/Library/CoreServices/Finder.app"]
        case .safari:
            return [
                "/Applications/Safari.app",
                "/System/Cryptexes/App/System/Applications/Safari.app",
                "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app",
            ]
        case .terminal:
            return ["/System/Applications/Utilities/Terminal.app"]
        case .notes:
            return ["/System/Applications/Notes.app"]
        case .systemSettings:
            return [
                "/System/Applications/System Settings.app",
                "/System/Applications/System Preferences.app",
            ]
        }
    }

    var fallbackSymbolName: String {
        switch self {
        case .finder: return "face.smiling"
        case .safari: return "safari"
        case .terminal: return "terminal"
        case .notes: return "note.text"
        case .systemSettings: return "gearshape"
        }
    }

    var fallbackGradientColors: (top: (r: CGFloat, g: CGFloat, b: CGFloat), bottom: (r: CGFloat, g: CGFloat, b: CGFloat)) {
        switch self {
        case .finder:
            return ((0.30, 0.72, 0.98), (0.12, 0.45, 0.92))
        case .safari:
            return ((0.22, 0.68, 0.98), (0.08, 0.42, 0.88))
        case .terminal:
            return ((0.20, 0.22, 0.26), (0.09, 0.10, 0.12))
        case .notes:
            return ((0.99, 0.84, 0.24), (0.95, 0.68, 0.10))
        case .systemSettings:
            return ((0.64, 0.67, 0.72), (0.42, 0.45, 0.50))
        }
    }
}

/// Loads and caches actual macOS system application icons via `NSWorkspace.shared.icon(forFile:)`
/// at `256×256` (`CGImage` / `NSImage`) for exact 1:1 Dock scale comparison.
/// Falls back to a calibrated squircle icon only if an app bundle path is absent in a stripped CI container.
@MainActor
final class SystemIconProvider {
    static let shared = SystemIconProvider()

    private var cgImageCache: [SystemAppIcon: CGImage] = [:]
    private var nsImageCache: [SystemAppIcon: NSImage] = [:]
    private var resolvedPathCache: [SystemAppIcon: String] = [:]

    private let pixelSize: Int

    init(pixelSize: Int = DesktopContextMetrics.systemIconRenderPixels) {
        self.pixelSize = max(64, pixelSize)
    }

    /// Returns the first existing macOS application bundle path on disk for the given system app, if present.
    func resolvedPath(for app: SystemAppIcon) -> String? {
        if let cached = resolvedPathCache[app] {
            return cached
        }
        let fm = FileManager.default
        for path in app.candidatePaths where fm.fileExists(atPath: path) {
            resolvedPathCache[app] = path
            return path
        }
        return nil
    }

    /// Returns `true` when the system app icon is backed by a real bundle resolved on this Mac.
    func isSystemBundlePresent(for app: SystemAppIcon) -> Bool {
        resolvedPath(for: app) != nil
    }

    /// Returns a cached `256×256` `CGImage` for the system app (real `NSWorkspace` icon when present on disk,
    /// graceful calibrated fallback only if absent in a stripped CI environment).
    func icon(for app: SystemAppIcon) -> CGImage? {
        if let cached = cgImageCache[app] {
            return cached
        }

        let image: CGImage?
        if let path = resolvedPath(for: app) {
            let workspaceIcon = NSWorkspace.shared.icon(forFile: path)
            image = rasterize(nsImage: workspaceIcon, pixelSize: pixelSize)
                ?? makeFallbackIcon(for: app, pixelSize: pixelSize)
        } else {
            image = makeFallbackIcon(for: app, pixelSize: pixelSize)
        }

        if let image {
            cgImageCache[app] = image
        }
        return image
    }

    /// Returns a cached `NSImage` backed by the same `256×256` rasterized icon.
    func nsImage(for app: SystemAppIcon) -> NSImage? {
        if let cached = nsImageCache[app] {
            return cached
        }
        guard let cgImage = icon(for: app) else { return nil }
        let points = CGFloat(pixelSize) / 2.0
        let nsImg = NSImage(cgImage: cgImage, size: NSSize(width: points, height: points))
        nsImageCache[app] = nsImg
        return nsImg
    }

    /// Preloads all system Dock icons into the in-memory cache.
    func preloadAll() {
        for app in SystemAppIcon.allCases {
            _ = icon(for: app)
        }
    }

    // MARK: - Rasterization & Fallback

    private func rasterize(nsImage: NSImage, pixelSize: Int) -> CGImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))

        let graphicsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphicsContext
        nsImage.draw(
            in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize),
            from: .zero,
            operation: .sourceOver,
            fraction: 1.0
        )
        graphicsContext.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()
    }

    /// Calibrated fallback used only in stripped CI containers where `/System/Applications` bundles do not exist.
    private func makeFallbackIcon(for app: SystemAppIcon, pixelSize: Int) -> CGImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let size = CGFloat(pixelSize)
        let inset = size * StudioMetrics.canvasSquircleInsetRatio
        let box = size * StudioMetrics.canvasSquircleBoxRatio
        let rect = CGRect(x: inset, y: inset, width: box, height: box)
        let radius = box * StudioMetrics.radiusIOSIconRatio
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        let palette = app.fallbackGradientColors
        let topColor = CGColor(
            colorSpace: colorSpace,
            components: [palette.top.r, palette.top.g, palette.top.b, 1.0]
        )
        let bottomColor = CGColor(
            colorSpace: colorSpace,
            components: [palette.bottom.r, palette.bottom.g, palette.bottom.b, 1.0]
        )
        if let topColor, let bottomColor,
           let gradient = CGGradient(colorsSpace: colorSpace, colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        if let symbolImage = NSImage(systemSymbolName: app.fallbackSymbolName, accessibilityDescription: app.displayName) {
            let symbolSize = box * 0.44
            let symbolRect = NSRect(
                x: rect.midX - symbolSize * 0.5,
                y: rect.midY - symbolSize * 0.5,
                width: symbolSize,
                height: symbolSize
            )
            let config = NSImage.SymbolConfiguration(pointSize: symbolSize * 0.72, weight: .medium)
                .applying(.init(paletteColors: [.white]))
            let configured = symbolImage.withSymbolConfiguration(config) ?? symbolImage
            let graphicsContext = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphicsContext
            configured.draw(in: symbolRect, from: .zero, operation: .sourceOver, fraction: 0.94)
            graphicsContext.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
        }

        return ctx.makeImage()
    }
}
