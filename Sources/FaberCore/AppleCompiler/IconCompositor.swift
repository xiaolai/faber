import CoreGraphics
import Foundation

/// Errors thrown during CoreGraphics icon compositing.
public enum IconCompositorError: Error, Equatable, LocalizedError, Sendable {
    case invalidCanvasSize(Int)
    case missingAsset(String)
    case contextCreationFailed
    case imageCreationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidCanvasSize(let size):
            return "Canvas size must be positive (got \(size))."
        case .missingAsset(let name):
            return "Foreground or background asset '\(name)' is missing from the provided assets map."
        case .contextCreationFailed:
            return "Failed to allocate CoreGraphics bitmap context."
        case .imageCreationFailed:
            return "Failed to materialize composited CGImage."
        }
    }
}

/// Platform OS mask geometry specifications used by the Full-Bleed → OS Mask Inspector
/// and `IconCompositor.renderFullBleedMaskSnapshot`.
public enum FullBleedMaskPlatform: String, CaseIterable, Identifiable, Sendable, Hashable {
    case appleSquircle
    case androidCircle
    case androidSquircle
    case androidRoundedSquare
    case androidTeardrop
    case harmonyOS
    case windowsUnplated
    case webMaskable

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleSquircle: return "macOS / iOS Squircle"
        case .androidCircle: return "Android Circle"
        case .androidSquircle: return "Android Squircle"
        case .androidRoundedSquare: return "Android Rounded Square"
        case .androidTeardrop: return "Android Teardrop"
        case .harmonyOS: return "HarmonyOS NEXT"
        case .windowsUnplated: return "Windows Unplated"
        case .webMaskable: return "Web Maskable 80%"
        }
    }

    public var shortLabel: String {
        switch self {
        case .appleSquircle: return "Apple"
        case .androidCircle: return "Circle"
        case .androidSquircle: return "Squircle"
        case .androidRoundedSquare: return "Rounded"
        case .androidTeardrop: return "Teardrop"
        case .harmonyOS: return "HarmonyOS"
        case .windowsUnplated: return "Windows"
        case .webMaskable: return "Web 80%"
        }
    }

    public var platformGroup: String {
        switch self {
        case .appleSquircle: return "Apple"
        case .androidCircle, .androidSquircle, .androidRoundedSquare, .androidTeardrop: return "Android"
        case .harmonyOS: return "HarmonyOS"
        case .windowsUnplated: return "Windows"
        case .webMaskable: return "Web"
        }
    }

    public var canvasSpecLabel: String {
        switch self {
        case .appleSquircle: return "1024×1024 px"
        case .androidCircle, .androidSquircle, .androidRoundedSquare, .androidTeardrop: return "108×108 dp"
        case .harmonyOS: return "1024×1024 px"
        case .windowsUnplated: return "256×256 px"
        case .webMaskable: return "512×512 px"
        }
    }

    /// Corner radius ratio relative to canvas side (`r / side`).
    public var cornerRadiusRatio: CGFloat {
        switch self {
        case .appleSquircle, .androidSquircle, .harmonyOS:
            return 0.2237
        case .androidCircle, .androidTeardrop, .webMaskable:
            return 0.50
        case .androidRoundedSquare:
            return 0.20
        case .windowsUnplated:
            return 0.0
        }
    }

    /// Foreground safe-zone diameter/width ratio relative to full-bleed canvas (`0.0...1.0`).
    public var safeZoneRatio: CGFloat {
        switch self {
        case .appleSquircle:
            return 0.80
        case .androidCircle, .androidSquircle, .androidRoundedSquare, .androidTeardrop:
            return 66.0 / 108.0
        case .harmonyOS:
            return 0.72
        case .windowsUnplated:
            return 0.84
        case .webMaskable:
            return 0.80
        }
    }

    /// Secondary optical keyline circle ratio when defined by HIG (Apple `68%`).
    public var opticalCircleRatio: CGFloat? {
        switch self {
        case .appleSquircle: return 0.68
        default: return nil
        }
    }

    public var safeZoneIsCircular: Bool {
        switch self {
        case .androidCircle, .androidSquircle, .androidRoundedSquare, .androidTeardrop, .webMaskable:
            return true
        case .appleSquircle, .harmonyOS, .windowsUnplated:
            return false
        }
    }

    /// Single-side bleed margin percentage outside the safe zone (`(1 - safeZoneRatio) * 50`).
    public var bleedMarginPercent: Double {
        (1.0 - Double(safeZoneRatio)) * 50.0
    }

    /// Geometric fraction of the full-bleed square area trimmed away by the OS mask (`0.0...1.0`).
    public var trimmedBleedAreaRatio: Double {
        switch self {
        case .appleSquircle, .androidSquircle, .harmonyOS:
            return 0.038
        case .androidCircle:
            return 1.0 - (.pi / 4.0)
        case .androidRoundedSquare:
            return 0.034
        case .androidTeardrop:
            return 0.172
        case .windowsUnplated:
            return 0.0
        case .webMaskable:
            return 1.0 - (.pi * 0.4 * 0.4)
        }
    }

    public var bleedRuleSummary: String {
        switch self {
        case .appleSquircle:
            return "Continuous squircle (r=0.2237) · Keep foreground inside 80% safe zone & 68% optical circle"
        case .androidCircle:
            return "Stock Android Adaptive · 108 dp full-bleed canvas with 66 dp (61.1%) circular safe zone"
        case .androidSquircle:
            return "Samsung One UI Adaptive · Continuous superellipse over 108 dp bleed, 66 dp safe zone"
        case .androidRoundedSquare:
            return "OEM Rounded Square (r=0.20) · 108 dp bleed with 66 dp circular safe zone"
        case .androidTeardrop:
            return "Adaptive Teardrop · 3 circular corners + tight bottom-right corner, 66 dp safe zone"
        case .harmonyOS:
            return "HarmonyOS NEXT · Layered continuous squircle (r=0.2237), 72% foreground safe zone"
        case .windowsUnplated:
            return "Windows 11 Unplated · Zero corner clip; preserve 8% perimeter breathing margin"
        case .webMaskable:
            return "W3C PWA Maskable · Launchers may crop to an 80% central circle; bleed background 100%"
        }
    }

    /// Centered safe-zone rect inside `bounds`.
    public func safeZoneRect(in bounds: CGRect) -> CGRect {
        let side = min(bounds.width, bounds.height) * safeZoneRatio
        return CGRect(
            x: bounds.midX - side * 0.5,
            y: bounds.midY - side * 0.5,
            width: side,
            height: side
        )
    }
}

/// Immutable snapshot pairing a pure unmasked `1024×1024` full-bleed canvas with its live
/// OS-masked composite and safe-zone geometry (never mutating source layers or double-clipping).
public struct FullBleedMaskSnapshot: Sendable {
    public let fullBleedCanvasImage: CGImage
    public let maskedCompositeImage: CGImage
    public let platform: FullBleedMaskPlatform
    public let canvasSize: Int
    public let safeZoneRect: CGRect
    public let trimmedBleedAreaRatio: Double

    public init(
        fullBleedCanvasImage: CGImage,
        maskedCompositeImage: CGImage,
        platform: FullBleedMaskPlatform,
        canvasSize: Int,
        safeZoneRect: CGRect,
        trimmedBleedAreaRatio: Double
    ) {
        self.fullBleedCanvasImage = fullBleedCanvasImage
        self.maskedCompositeImage = maskedCompositeImage
        self.platform = platform
        self.canvasSize = canvasSize
        self.safeZoneRect = safeZoneRect
        self.trimmedBleedAreaRatio = trimmedBleedAreaRatio
    }
}

/// Pure CoreGraphics compositor rendering any `IconProject` into:
/// - Full-bleed opaque `1024×1024` RGB `CGImage` (for macOS 26+ `.icon` / iOS / watchOS).
/// - Calibrated macOS Dock/legacy `1024×1024` transparent RGBA `CGImage` with Apple continuous
///   squircle at `(100, 100, 824, 824)` and fringe-free HIG Dock drop shadow.
public enum IconCompositor {
    /// Canonical macOS canvas dimension (`1024×1024`).
    public static let canonicalCanvasSize: Int = IconProject.defaultCanvasSize
    /// Canonical macOS HIG Dock squircle inset (`100` pt on a `1024` canvas).
    public static let macOSSquircleInset: CGFloat = 100.0
    /// Canonical macOS HIG Dock squircle bounding box size (`824` pt on a `1024` canvas).
    public static let macOSSquircleSize: CGFloat = 824.0
    /// Default tint accent color for `.tinted` appearance previews.
    public static let defaultTintColor = SRGBColor(red: 0.24, green: 0.48, blue: 0.92, alpha: 1.0)

    /// Renders a full-bleed opaque `canvasSize × canvasSize` RGB `CGImage` (`noneSkipLast`).
    public static func renderFullBleed(
        project: IconProject,
        assets: [String: Data] = [:],
        appearance: IconAppearance = .defaultLight,
        canvasSize: Int? = nil,
        tintColor: SRGBColor = defaultTintColor
    ) throws -> CGImage {
        let size = canvasSize ?? project.canvasSize
        guard size > 0 else {
            throw IconCompositorError.invalidCanvasSize(size)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw IconCompositorError.contextCreationFailed
        }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size))
        context.interpolationQuality = .high

        // 1. Render full-bleed background (honoring appearance override when present).
        let explicitAppearanceBG = project.appearanceBackgrounds[appearance]
        let effectiveBackground = explicitAppearanceBG ?? project.background
        let bgImage = try renderBackgroundImage(
            spec: effectiveBackground,
            assets: assets,
            canvasSize: size
        )
        context.draw(bgImage, in: bounds)

        // 2. Apply appearance-specific treatment if no explicit override was provided.
        if explicitAppearanceBG == nil {
            applyBackgroundAppearanceTreatment(
                appearance: appearance,
                tintColor: tintColor,
                in: context,
                bounds: bounds,
                colorSpace: colorSpace
            )
        }

        // 3. Composite foreground layers back-to-front (index 0 is frontmost).
        let scaleRatio = CGFloat(size) / CGFloat(canonicalCanvasSize)
        for layer in project.foregroundLayers.reversed() {
            if let allowed = layer.appearances, !allowed.contains(appearance) {
                continue
            }
            guard let rawData = assets[layer.assetPath] else {
                throw IconCompositorError.missingAsset(layer.assetPath)
            }
            let fgImage = try LayerNormalizer.cgImage(from: rawData)
            drawForegroundLayer(
                fgImage,
                layer: layer,
                appearance: appearance,
                tintColor: tintColor,
                canvasSize: CGFloat(size),
                scaleRatio: scaleRatio,
                in: context,
                colorSpace: colorSpace
            )
        }

        guard let result = context.makeImage() else {
            throw IconCompositorError.imageCreationFailed
        }
        return result
    }

    /// Renders the canonical unmasked `1024×1024` (or custom `canvasSize`) full-bleed opaque RGB
    /// canvas without any OS corner clipping or Dock padding (Decision `#215`).
    public static func renderFullBleedCanvas(
        project: IconProject,
        assets: [String: Data] = [:],
        appearance: IconAppearance = .defaultLight,
        canvasSize: Int = IconCompositor.canonicalCanvasSize,
        tintColor: SRGBColor = defaultTintColor
    ) throws -> CGImage {
        try renderFullBleed(
            project: project,
            assets: assets,
            appearance: appearance,
            canvasSize: canvasSize,
            tintColor: tintColor
        )
    }

    /// Generates the exact OS mask `CGPath` for `platform` inside `rect`.
    /// Set `flippedForUI: true` when rendering inside SwiftUI's top-left origin coordinate space.
    public static func makePlatformMaskPath(
        for platform: FullBleedMaskPlatform,
        in rect: CGRect,
        flippedForUI: Bool = false
    ) -> CGPath {
        guard rect.width > 0, rect.height > 0 else { return CGMutablePath() }
        let side = min(rect.width, rect.height)
        switch platform {
        case .appleSquircle, .androidSquircle, .harmonyOS:
            return makeAppleSquirclePath(in: rect)
        case .androidCircle:
            return CGPath(ellipseIn: rect, transform: nil)
        case .androidRoundedSquare:
            let radius = side * platform.cornerRadiusRatio
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case .androidTeardrop:
            let largeRadius = side * 0.50
            let tightRadius = side * 0.12
            let minX = rect.minX
            let maxX = rect.maxX
            let minY = rect.minY
            let maxY = rect.maxY
            let midX = rect.midX
            let midY = rect.midY
            // Bottom-right corner is (maxX, maxY) in SwiftUI (flippedForUI == true)
            // and (maxX, minY) in CoreGraphics (flippedForUI == false).
            let rMaxXMinY = flippedForUI ? largeRadius : tightRadius
            let rMaxXMaxY = flippedForUI ? tightRadius : largeRadius
            let path = CGMutablePath()
            path.move(to: CGPoint(x: midX, y: minY))
            path.addArc(tangent1End: CGPoint(x: maxX, y: minY), tangent2End: CGPoint(x: maxX, y: midY), radius: rMaxXMinY)
            path.addArc(tangent1End: CGPoint(x: maxX, y: maxY), tangent2End: CGPoint(x: midX, y: maxY), radius: rMaxXMaxY)
            path.addArc(tangent1End: CGPoint(x: minX, y: maxY), tangent2End: CGPoint(x: minX, y: midY), radius: largeRadius)
            path.addArc(tangent1End: CGPoint(x: minX, y: minY), tangent2End: CGPoint(x: midX, y: minY), radius: largeRadius)
            path.closeSubpath()
            return path
        case .windowsUnplated:
            return CGPath(rect: rect, transform: nil)
        case .webMaskable:
            let inset = side * (1.0 - platform.safeZoneRatio) * 0.5
            let circleRect = CGRect(
                x: rect.midX - (side * 0.5 - inset),
                y: rect.midY - (side * 0.5 - inset),
                width: side - inset * 2.0,
                height: side - inset * 2.0
            )
            return CGPath(ellipseIn: circleRect, transform: nil)
        }
    }

    /// Applies `platform`'s live OS mask to an unmasked full-bleed `CGImage`, producing a
    /// transparent RGBA bitmap without mutating the source or introducing double-clipping.
    public static func applyPlatformMask(
        to fullBleedImage: CGImage,
        platform: FullBleedMaskPlatform,
        canvasSize: Int = IconCompositor.canonicalCanvasSize
    ) throws -> CGImage {
        guard canvasSize > 0 else {
            throw IconCompositorError.invalidCanvasSize(canvasSize)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw IconCompositorError.contextCreationFailed
        }

        let size = CGFloat(canvasSize)
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        context.clear(bounds)
        context.interpolationQuality = .high

        let maskPath = makePlatformMaskPath(for: platform, in: bounds, flippedForUI: false)
        context.saveGState()
        context.addPath(maskPath)
        context.clip()
        context.draw(fullBleedImage, in: bounds)
        context.restoreGState()

        guard let result = context.makeImage() else {
            throw IconCompositorError.imageCreationFailed
        }
        return result
    }

    /// Renders a complete `FullBleedMaskSnapshot` pairing the pure unmasked `1024×1024` full-bleed
    /// canvas with its live `platform`-masked composite and safe-zone geometry.
    public static func renderFullBleedMaskSnapshot(
        project: IconProject,
        assets: [String: Data] = [:],
        appearance: IconAppearance = .defaultLight,
        platform: FullBleedMaskPlatform = .appleSquircle,
        canvasSize: Int = IconCompositor.canonicalCanvasSize,
        tintColor: SRGBColor = defaultTintColor
    ) throws -> FullBleedMaskSnapshot {
        let fullBleed = try renderFullBleedCanvas(
            project: project,
            assets: assets,
            appearance: appearance,
            canvasSize: canvasSize,
            tintColor: tintColor
        )
        let masked = try applyPlatformMask(
            to: fullBleed,
            platform: platform,
            canvasSize: canvasSize
        )
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(canvasSize), height: CGFloat(canvasSize))
        return FullBleedMaskSnapshot(
            fullBleedCanvasImage: fullBleed,
            maskedCompositeImage: masked,
            platform: platform,
            canvasSize: canvasSize,
            safeZoneRect: platform.safeZoneRect(in: bounds),
            trimmedBleedAreaRatio: platform.trimmedBleedAreaRatio
        )
    }

    /// Renders a calibrated macOS Dock/legacy `canvasSize × canvasSize` transparent RGBA `CGImage`
    /// with Apple's continuous squircle at `(100, 100, 824, 824)` (scaled proportionally)
    /// and a fringe-free HIG Dock drop shadow.
    ///
    /// Suitable for legacy `.icns` export and live `NSApp.applicationIconImage` Dock preview.
    public static func renderMacOSDockComposite(
        project: IconProject,
        assets: [String: Data] = [:],
        appearance: IconAppearance = .defaultLight,
        canvasSize: Int = IconCompositor.canonicalCanvasSize,
        tintColor: SRGBColor = defaultTintColor
    ) throws -> CGImage {
        guard canvasSize > 0 else {
            throw IconCompositorError.invalidCanvasSize(canvasSize)
        }

        let fullBleed = try renderFullBleed(
            project: project,
            assets: assets,
            appearance: appearance,
            canvasSize: canvasSize,
            tintColor: tintColor
        )

        return try applyMacOSDockSquircleFrame(
            to: fullBleed,
            appearance: appearance,
            canvasSize: canvasSize
        )
    }

    /// Wraps any full-bleed `CGImage` inside Apple's calibrated `(100, 100, 824, 824)` continuous
    /// squircle frame with a fringe-free HIG Dock drop shadow cast via transparency layer.
    public static func applyMacOSDockSquircleFrame(
        to fullBleedImage: CGImage,
        appearance: IconAppearance = .defaultLight,
        canvasSize: Int = IconCompositor.canonicalCanvasSize
    ) throws -> CGImage {
        _ = appearance
        guard canvasSize > 0 else {
            throw IconCompositorError.invalidCanvasSize(canvasSize)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw IconCompositorError.contextCreationFailed
        }

        let size = CGFloat(canvasSize)
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        context.clear(bounds)
        context.interpolationQuality = .high

        let scaleFactor = size / CGFloat(canonicalCanvasSize)
        let inset = macOSSquircleInset * scaleFactor
        let boxSize = macOSSquircleSize * scaleFactor
        let squircleRect = CGRect(x: inset, y: inset, width: boxSize, height: boxSize)
        let squirclePath = makeAppleSquirclePath(in: squircleRect)

        // Fringe-free HIG Dock drop shadow derived directly from the clipped layer's true alpha channel.
        context.saveGState()
        let shadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.22])
            ?? CGColor(gray: 0.0, alpha: 0.22)
        context.setShadow(
            offset: CGSize(width: 0.0, height: -10.0 * scaleFactor),
            blur: 18.0 * scaleFactor,
            color: shadowColor
        )
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.addPath(squirclePath)
        context.clip()
        context.draw(fullBleedImage, in: squircleRect)
        context.endTransparencyLayer()
        context.restoreGState()

        guard let result = context.makeImage() else {
            throw IconCompositorError.imageCreationFailed
        }
        return result
    }

    /// Computes the tight pixel bounding box of pixels with `alpha >= alphaThreshold`
    /// in top-left image coordinates (matching `CGImage.cropping(to:)`).
    public static func opaqueBounds(
        of image: CGImage,
        alphaThreshold: UInt8 = 128
    ) -> CGRect? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { rawBuffer -> CGRect? in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                return nil
            }

            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

            var minX = width
            var minY = height
            var maxX = -1
            var maxY = -1

            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for y in 0..<height {
                let rowOffset = y * width * 4
                for x in 0..<width {
                    let alpha = bytes[rowOffset + x * 4 + 3]
                    if alpha >= alphaThreshold {
                        if x < minX { minX = x }
                        if x > maxX { maxX = x }
                        if y < minY { minY = y }
                        if y > maxY { maxY = y }
                    }
                }
            }

            guard maxX >= minX, maxY >= minY else { return nil }
            return CGRect(
                x: minX,
                y: minY,
                width: maxX - minX + 1,
                height: maxY - minY + 1
            )
        }
    }

    /// Guarantees that any icon image (whether CoreGraphics-composited or raw edge-to-edge `ictool` output)
    /// is normalized onto a transparent `canvasSize × canvasSize` macOS Dock canvas with its opaque squircle
    /// body positioned at exact `(100, 100, 824, 824)` (scaled proportionally) plus subtle HIG Dock drop shadow.
    ///
    /// Prevents oversized icons when passing `ictool` output to `NSApplication.shared.applicationIconImage`.
    public static func fitForMacDockTile(
        _ image: CGImage,
        canvasSize: Int = IconCompositor.canonicalCanvasSize
    ) throws -> CGImage {
        guard canvasSize > 0, canvasSize <= IconProject.maxCanvasSize else {
            throw IconCompositorError.invalidCanvasSize(canvasSize)
        }

        let size = CGFloat(canvasSize)
        let scaleFactor = size / CGFloat(canonicalCanvasSize)
        let inset = (macOSSquircleInset * scaleFactor).rounded()
        let boxSize = (macOSSquircleSize * scaleFactor).rounded()
        let targetRect = CGRect(x: inset, y: inset, width: boxSize, height: boxSize)

        let bounds = opaqueBounds(of: image, alphaThreshold: 128)
        if image.width == canvasSize,
           image.height == canvasSize,
           let bounds,
           abs(bounds.minX - inset) <= 2,
           abs(bounds.minY - inset) <= 2,
           abs(bounds.width - boxSize) <= 4,
           abs(bounds.height - boxSize) <= 4,
           hasTransparentSquircleCorners(image, insetRect: targetRect) {
            return image
        }

        let cropped: CGImage
        if let bounds, let subImage = image.cropping(to: bounds) {
            cropped = subImage
        } else {
            cropped = image
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw IconCompositorError.contextCreationFailed
        }

        context.clear(CGRect(x: 0, y: 0, width: size, height: size))
        context.interpolationQuality = .high

        let croppedRect = CGRect(
            origin: .zero,
            size: CGSize(width: cropped.width, height: cropped.height)
        )
        let alreadySquircleMasked = hasTransparentSquircleCorners(cropped, insetRect: croppedRect)

        if alreadySquircleMasked {
            // Input is already masked to Apple's native continuous squircle (e.g. raw `ictool` output).
            // Never re-clip or place a black backing behind it; cast shadow directly from its alpha channel.
            context.saveGState()
            let shadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.20])
                ?? CGColor(gray: 0.0, alpha: 0.20)
            context.setShadow(
                offset: CGSize(width: 0.0, height: -10.0 * scaleFactor),
                blur: 18.0 * scaleFactor,
                color: shadowColor
            )
            context.draw(cropped, in: targetRect)
            context.restoreGState()
        } else {
            // Unmasked square input (e.g. `renderFullBleed`): clip inside a transparency layer so the
            // Dock drop shadow is derived cleanly from the clipped alpha mask with zero black fringe.
            let squirclePath = makeAppleSquirclePath(in: targetRect)
            context.saveGState()
            let shadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.22])
                ?? CGColor(gray: 0.0, alpha: 0.22)
            context.setShadow(
                offset: CGSize(width: 0.0, height: -10.0 * scaleFactor),
                blur: 18.0 * scaleFactor,
                color: shadowColor
            )
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.addPath(squirclePath)
            context.clip()
            context.draw(cropped, in: targetRect)
            context.endTransparencyLayer()
            context.restoreGState()
        }

        guard let fitted = context.makeImage() else {
            throw IconCompositorError.imageCreationFailed
        }
        return fitted
    }

    private static func hasTransparentSquircleCorners(_ image: CGImage, insetRect: CGRect) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        return pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let pad = max(2, Int((insetRect.width * 0.015).rounded()))
            let samplePoints: [(Int, Int)] = [
                (Int(insetRect.minX) + pad, Int(insetRect.minY) + pad),
                (Int(insetRect.maxX) - 1 - pad, Int(insetRect.minY) + pad),
                (Int(insetRect.minX) + pad, Int(insetRect.maxY) - 1 - pad),
                (Int(insetRect.maxX) - 1 - pad, Int(insetRect.maxY) - 1 - pad),
            ]
            for (x, y) in samplePoints where x >= 0 && x < width && y >= 0 && y < height {
                let alpha = bytes[(y * width + x) * 4 + 3]
                if alpha >= 128 {
                    return false
                }
            }
            return true
        }
    }

    /// Generates an exact Apple continuous-corner squircle `CGPath` inside `rect`
    /// using 3-segment smooth cubic Béziers per corner (`r = 0.2237 * min(w, h)`),
    /// matching `CALayerCornerCurve.continuous` / SwiftUI `.continuous` to sub-pixel accuracy.
    public static func makeAppleSquirclePath(in rect: CGRect, segments: Int = 128) -> CGPath {
        _ = segments
        let path = CGMutablePath()
        guard rect.width > 0, rect.height > 0 else { return path }

        let minSide = min(rect.width, rect.height)
        let pFactor: CGFloat = 1.52866483
        let r = min(minSide * 0.2237, (minSide * 0.5) / pFactor)

        let p = pFactor * r
        let c1 = 1.08849323 * r
        let c2 = 0.86840689 * r
        let p1x = 0.66993427 * r
        let p1y = 0.06549600 * r
        let c3x = 0.37282392 * r
        let c3y = 0.16354185 * r

        let minX = rect.minX
        let maxX = rect.maxX
        let minY = rect.minY
        let maxY = rect.maxY

        // Start on bottom edge near bottom-right corner, trace counter-clockwise.
        path.move(to: CGPoint(x: maxX - p, y: minY))

        // Bottom-right corner: (maxX - p, minY) -> (maxX, minY + p)
        path.addCurve(
            to: CGPoint(x: maxX - p1x, y: minY + p1y),
            control1: CGPoint(x: maxX - c1, y: minY),
            control2: CGPoint(x: maxX - c2, y: minY)
        )
        path.addCurve(
            to: CGPoint(x: maxX - p1y, y: minY + p1x),
            control1: CGPoint(x: maxX - c3x, y: minY + c3y),
            control2: CGPoint(x: maxX - c3y, y: minY + c3x)
        )
        path.addCurve(
            to: CGPoint(x: maxX, y: minY + p),
            control1: CGPoint(x: maxX, y: minY + c2),
            control2: CGPoint(x: maxX, y: minY + c1)
        )

        // Right edge -> Top-right corner: (maxX, maxY - p) -> (maxX - p, maxY)
        path.addLine(to: CGPoint(x: maxX, y: maxY - p))
        path.addCurve(
            to: CGPoint(x: maxX - p1y, y: maxY - p1x),
            control1: CGPoint(x: maxX, y: maxY - c1),
            control2: CGPoint(x: maxX, y: maxY - c2)
        )
        path.addCurve(
            to: CGPoint(x: maxX - p1x, y: maxY - p1y),
            control1: CGPoint(x: maxX - c3y, y: maxY - c3x),
            control2: CGPoint(x: maxX - c3x, y: maxY - c3y)
        )
        path.addCurve(
            to: CGPoint(x: maxX - p, y: maxY),
            control1: CGPoint(x: maxX - c2, y: maxY),
            control2: CGPoint(x: maxX - c1, y: maxY)
        )

        // Top edge -> Top-left corner: (minX + p, maxY) -> (minX, maxY - p)
        path.addLine(to: CGPoint(x: minX + p, y: maxY))
        path.addCurve(
            to: CGPoint(x: minX + p1x, y: maxY - p1y),
            control1: CGPoint(x: minX + c1, y: maxY),
            control2: CGPoint(x: minX + c2, y: maxY)
        )
        path.addCurve(
            to: CGPoint(x: minX + p1y, y: maxY - p1x),
            control1: CGPoint(x: minX + c3x, y: maxY - c3y),
            control2: CGPoint(x: minX + c3y, y: maxY - c3x)
        )
        path.addCurve(
            to: CGPoint(x: minX, y: maxY - p),
            control1: CGPoint(x: minX, y: maxY - c2),
            control2: CGPoint(x: minX, y: maxY - c1)
        )

        // Left edge -> Bottom-left corner: (minX, minY + p) -> (minX + p, minY)
        path.addLine(to: CGPoint(x: minX, y: minY + p))
        path.addCurve(
            to: CGPoint(x: minX + p1y, y: minY + p1x),
            control1: CGPoint(x: minX, y: minY + c1),
            control2: CGPoint(x: minX, y: minY + c2)
        )
        path.addCurve(
            to: CGPoint(x: minX + p1x, y: minY + p1y),
            control1: CGPoint(x: minX + c3y, y: minY + c3x),
            control2: CGPoint(x: minX + c3x, y: minY + c3y)
        )
        path.addCurve(
            to: CGPoint(x: minX + p, y: minY),
            control1: CGPoint(x: minX + c2, y: minY),
            control2: CGPoint(x: minX + c1, y: minY)
        )

        path.closeSubpath()
        return path
    }

    /// Resizes a `CGImage` to a square `targetSize × targetSize` image using high-quality interpolation.
    public static func resize(
        _ image: CGImage,
        to targetSize: Int,
        opaque: Bool = false
    ) throws -> CGImage {
        guard targetSize > 0 else {
            throw IconCompositorError.invalidCanvasSize(targetSize)
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let alphaInfo: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        guard let context = CGContext(
            data: nil,
            width: targetSize,
            height: targetSize,
            bitsPerComponent: 8,
            bytesPerRow: targetSize * 4,
            space: colorSpace,
            bitmapInfo: alphaInfo.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw IconCompositorError.contextCreationFailed
        }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(targetSize), height: CGFloat(targetSize))
        if !opaque {
            context.clear(bounds)
        }
        context.interpolationQuality = .high
        context.draw(image, in: bounds)

        guard let resized = context.makeImage() else {
            throw IconCompositorError.imageCreationFailed
        }
        return resized
    }

    // MARK: - Internal Helpers

    private static func renderBackgroundImage(
        spec: BackgroundSpec,
        assets: [String: Data],
        canvasSize: Int
    ) throws -> CGImage {
        switch spec {
        case .solid(let color):
            return try MaterialPresets.generateSolidImage(color: color, canvasSize: canvasSize)
        case .gradient(let gradientSpec):
            return try MaterialPresets.generateGradientImage(spec: gradientSpec, canvasSize: canvasSize)
        case .proceduralMaterial(let preset):
            return try MaterialPresets.generateImage(preset: preset, canvasSize: canvasSize)
        case .fullBleedImage(let assetPath):
            guard let data = assets[assetPath] else {
                throw IconCompositorError.missingAsset(assetPath)
            }
            let decoded = try LayerNormalizer.cgImage(from: data)
            return try LayerNormalizer.normalizeFullBleedBackground(cgImage: decoded, canvasSize: canvasSize)
        }
    }

    private static func applyBackgroundAppearanceTreatment(
        appearance: IconAppearance,
        tintColor: SRGBColor,
        in context: CGContext,
        bounds: CGRect,
        colorSpace: CGColorSpace
    ) {
        switch appearance {
        case .defaultLight:
            return
        case .dark:
            // Deep obsidian satin wash for dark-mode icons lacking an explicit dark override.
            context.saveGState()
            let colors = [
                CGColor(colorSpace: colorSpace, components: [0.09, 0.10, 0.13, 0.72])!,
                CGColor(colorSpace: colorSpace, components: [0.04, 0.045, 0.06, 0.82])!,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: bounds.midX, y: bounds.maxY),
                    end: CGPoint(x: bounds.midX, y: bounds.minY),
                    options: []
                )
            }
            context.restoreGState()
        case .clear:
            // Cool frosted glass lift for Liquid Glass Clear appearance.
            context.saveGState()
            let colors = [
                CGColor(colorSpace: colorSpace, components: [0.92, 0.95, 0.99, 0.56])!,
                CGColor(colorSpace: colorSpace, components: [0.76, 0.82, 0.90, 0.42])!,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: bounds.minX, y: bounds.maxY),
                    end: CGPoint(x: bounds.maxX, y: bounds.minY),
                    options: []
                )
            }
            context.restoreGState()
        case .tinted:
            // Subtle desaturated dark slate base blended with accent tint.
            context.saveGState()
            context.setBlendMode(.saturation)
            context.setFillColor(CGColor(colorSpace: colorSpace, components: [0.5, 0.5, 0.5, 1.0])!)
            context.fill(bounds)
            context.setBlendMode(.normal)
            context.setFillColor(
                CGColor(
                    colorSpace: colorSpace,
                    components: [
                        CGFloat(tintColor.red) * 0.35,
                        CGFloat(tintColor.green) * 0.35,
                        CGFloat(tintColor.blue) * 0.35,
                        0.68,
                    ]
                )!
            )
            context.fill(bounds)
            context.restoreGState()
        }
    }

    private static func drawForegroundLayer(
        _ image: CGImage,
        layer: ForegroundLayer,
        appearance: IconAppearance,
        tintColor: SRGBColor,
        canvasSize: CGFloat,
        scaleRatio: CGFloat,
        in context: CGContext,
        colorSpace: CGColorSpace
    ) {
        let clampedOpacity = CGFloat(min(max(layer.opacity, 0.0), 1.0))
        guard clampedOpacity > 0.0, layer.scale > 0.0 else {
            return
        }

        context.saveGState()
        context.setAlpha(clampedOpacity)

        // Contact shadow cast onto underlying layers.
        if layer.contactShadow.kind != .none && layer.contactShadow.opacity > 0.0 {
            let shadowAlpha = CGFloat(min(max(layer.contactShadow.opacity, 0.0), 1.0))
            let shadowColor: CGColor
            switch layer.contactShadow.kind {
            case .none:
                shadowColor = CGColor(gray: 0.0, alpha: 0.0)
            case .neutral:
                shadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, shadowAlpha])!
            case .chromatic:
                shadowColor = CGColor(
                    colorSpace: colorSpace,
                    components: [
                        CGFloat(tintColor.red) * 0.4,
                        CGFloat(tintColor.green) * 0.4,
                        CGFloat(tintColor.blue) * 0.4,
                        shadowAlpha,
                    ]
                )!
            }
            context.setShadow(
                offset: CGSize(width: 0.0, height: -8.0 * scaleRatio),
                blur: 18.0 * scaleRatio,
                color: shadowColor
            )
        }

        // Transform about canvas center; UI +Y is downward, CoreGraphics +Y is upward.
        let centerX = canvasSize * 0.5 + CGFloat(layer.offsetX) * scaleRatio
        let centerY = canvasSize * 0.5 - CGFloat(layer.offsetY) * scaleRatio
        context.translateBy(x: centerX, y: centerY)

        if layer.rotationDegrees != 0.0 {
            let radians = -CGFloat(layer.rotationDegrees) * .pi / 180.0
            context.rotate(by: radians)
        }

        let drawDimension = canvasSize * CGFloat(layer.scale)
        let aspect = CGFloat(image.width) / max(1.0, CGFloat(image.height))
        let drawWidth: CGFloat
        let drawHeight: CGFloat
        if aspect >= 1.0 {
            drawWidth = drawDimension
            drawHeight = drawDimension / aspect
        } else {
            drawHeight = drawDimension
            drawWidth = drawDimension * aspect
        }

        let drawRect = CGRect(
            x: -drawWidth * 0.5,
            y: -drawHeight * 0.5,
            width: drawWidth,
            height: drawHeight
        )

        if appearance == .tinted {
            // Render tinted silhouette accent while preserving alpha & contact shadow.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.draw(image, in: drawRect)
            context.setBlendMode(.sourceAtop)
            context.setFillColor(
                CGColor(
                    colorSpace: colorSpace,
                    components: [
                        CGFloat(tintColor.red),
                        CGFloat(tintColor.green),
                        CGFloat(tintColor.blue),
                        0.75,
                    ]
                )!
            )
            context.fill(drawRect)
            context.endTransparencyLayer()
        } else {
            context.draw(image, in: drawRect)
        }

        context.restoreGState()
    }
}
