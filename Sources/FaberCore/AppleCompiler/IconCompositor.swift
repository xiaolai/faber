import FaberRust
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

    fileprivate var maskID: UInt8 {
        switch self {
        case .appleSquircle: 1
        case .androidCircle: 2
        case .androidSquircle: 3
        case .androidRoundedSquare: 4
        case .androidTeardrop: 5
        case .harmonyOS: 6
        case .windowsUnplated: 7
        case .webMaskable: 8
        }
    }

    fileprivate var plan: FaberMaskPlan { faber_icon_platform_v1(maskID, 1, 1) }
    package var overflowCheck: OpticalCraftCheckID? {
        switch faber_icon_overflow_kind_v1(maskID) {
        case 1: .androidSafeZoneClipping
        case 2: .pwaMaskableSafeZoneClipping
        default: nil
        }
    }

    public var cornerRadiusRatio: CGFloat { plan.corner }
    public var safeZoneRatio: CGFloat { plan.safe }
    public var opticalCircleRatio: CGFloat? { plan.optical > 0 ? plan.optical : nil }
    public var safeZoneIsCircular: Bool { plan.circular }
    public var bleedMarginPercent: Double { plan.margin }
    public var trimmedBleedAreaRatio: Double { plan.trimmed }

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
        let side = faber_icon_platform_v1(maskID, bounds.width, bounds.height).side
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
    public static let macOSSquircleInset: CGFloat = faber_icon_dock_v1(canonicalCanvasSize, false).inset
    /// Canonical macOS HIG Dock squircle bounding box size (`824` pt on a `1024` canvas).
    public static let macOSSquircleSize: CGFloat = faber_icon_dock_v1(canonicalCanvasSize, false).size
    /// Default tint accent color for `.tinted` appearance previews.
    public static let defaultTintColor = SRGBColor(red: 0.24, green: 0.48, blue: 0.92, alpha: 1.0)

    /// Renders a full-bleed opaque `canvasSize × canvasSize` RGB `CGImage` (`noneSkipLast`).
    public static func renderFullBleed(
        project: IconProject,
        assets: [String: Data] = [:],
        appearance: IconAppearance = .defaultLight,
        canvasSize: Int? = nil,
        tintColor: SRGBColor = defaultTintColor,
        foregroundOnly: Bool = false,
        platform: PlatformTarget = .apple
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
            bitmapInfo: (foregroundOnly ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw IconCompositorError.contextCreationFailed
        }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size))
        context.interpolationQuality = .high

        let explicitAppearanceBG = project.appearanceBackgrounds[appearance]
        let effectiveTexture = project.effectiveBackgroundTexture(for: appearance)
        let source = faber_icon_bg_source_v1(foregroundOnly, explicitAppearanceBG != nil)
        if source == 0 {
            context.clear(bounds)
        } else {
            let effectiveBackground = source == 2 ? (explicitAppearanceBG ?? project.background) : project.background
            let bgImage = try MaterialPresets.renderBackground(
                spec: effectiveBackground,
                texture: effectiveTexture,
                assets: assets,
                canvasSize: size
            )
            context.draw(bgImage, in: bounds)

            // 2. Apply appearance-specific treatment if no explicit override was provided.
            let id: UInt8 = switch appearance {
            case .defaultLight: 0
            case .dark: 1
            case .clear: 2
            case .tinted: 3
            }
            let treatment = faber_icon_treatment_v1(id, explicitAppearanceBG != nil)
            if treatment != 0 {
                Self.applyBackgroundAppearanceTreatment(
                    treatment: treatment,
                    tintColor: tintColor,
                    in: context,
                    bounds: bounds,
                    colorSpace: colorSpace
                )
            }
        }

        // 3. Composite foreground layers back-to-front (index 0 is frontmost).
        for layer in project.foregroundLayers.reversed() {
            if !faber_icon_visible_v1(layer.appearances != nil, layer.appearances?.contains(appearance) == true) {
                continue
            }
            guard let rawData = assets[layer.assetPath] else {
                throw IconCompositorError.missingAsset(layer.assetPath)
            }
            let fgImage = try LayerNormalizer.cgImage(from: rawData)
            drawForegroundLayer(
                fgImage,
                layer: layer.resolved(for: platform),
                appearance: appearance,
                tintColor: tintColor,
                canvasSize: size,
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
        tintColor: SRGBColor = defaultTintColor,
        platform: PlatformTarget = .apple
    ) throws -> CGImage {
        try renderFullBleed(
            project: project,
            assets: assets,
            appearance: appearance,
            canvasSize: canvasSize,
            tintColor: tintColor,
            platform: platform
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
        switch faber_icon_mask_path_v1(platform.maskID) {
        case 1:
            return makeAppleSquirclePath(in: rect)
        case 2:
            return CGPath(ellipseIn: rect, transform: nil)
        case 3:
            let radius = side * platform.cornerRadiusRatio
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case 4:
            let largeRadius = side * platform.plan.corner
            let tightRadius = side * platform.plan.tight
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
        case 5:
            let circleRect = platform.safeZoneRect(in: rect)
            return CGPath(ellipseIn: circleRect, transform: nil)
        default:
            return CGPath(rect: rect, transform: nil)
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

        let dock = faber_icon_dock_v1(canvasSize, false)
        let inset = dock.inset
        let boxSize = dock.size
        let squircleRect = CGRect(x: inset, y: inset, width: boxSize, height: boxSize)
        let squirclePath = makeAppleSquirclePath(in: squircleRect)

        // Fringe-free HIG Dock drop shadow derived directly from the clipped layer's true alpha channel.
        context.saveGState()
        let shadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.22])
            ?? CGColor(gray: 0.0, alpha: 0.22)
        context.setShadow(
            offset: CGSize(width: 0.0, height: dock.offset),
            blur: dock.blur,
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

            if alphaThreshold == 0 { return CGRect(x: 0, y: 0, width: width, height: height) }
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let ink = faber_icon_ink_v1(bytes.baseAddress, bytes.count, width, height, alphaThreshold - 1)
            guard ink.w > 0 else { return nil }
            return CGRect(x: ink.x, y: ink.y, width: ink.w, height: ink.h)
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
        let dock = faber_icon_dock_v1(canvasSize, true)
        let inset = dock.inset
        let boxSize = dock.size
        let targetRect = CGRect(x: inset, y: inset, width: boxSize, height: boxSize)

        let bounds = opaqueBounds(of: image, alphaThreshold: 128)
        if let bounds,
           faber_icon_dock_fit_v1(canvasSize, image.width, image.height, FaberInkBounds(bounds),
                                  hasTransparentSquircleCorners(image, insetRect: targetRect)) {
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
                offset: CGSize(width: 0.0, height: dock.offset),
                blur: dock.blur,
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
                offset: CGSize(width: 0.0, height: dock.offset),
                blur: dock.blur,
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
            return faber_icon_corners_v1(bytes.baseAddress, bytes.count, width, height, FaberInkBounds(insetRect))
        }
    }

    /// Generates an exact Apple continuous-corner squircle `CGPath` inside `rect`
    /// using 3-segment smooth cubic Béziers per corner (`r = 0.2237 * min(w, h)`),
    /// matching `CALayerCornerCurve.continuous` / SwiftUI `.continuous` to sub-pixel accuracy.
    public static func makeAppleSquirclePath(in rect: CGRect, segments: Int = 128) -> CGPath {
        _ = segments
        let path = CGMutablePath()
        guard rect.width > 0, rect.height > 0 else { return path }

        let curve = faber_icon_squircle_v1(min(rect.width, rect.height))
        let (p, c1, c2) = (curve.p, curve.c1, curve.c2)
        let (p1x, p1y, c3x, c3y) = (curve.p1x, curve.p1y, curve.c3x, curve.c3y)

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

    package static func applyDarkBackgroundTreatment(to image: CGImage, canvasSize: Int) throws -> CGImage {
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
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw IconCompositorError.contextCreationFailed
        }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(canvasSize), height: CGFloat(canvasSize))
        context.draw(image, in: bounds)
        applyBackgroundAppearanceTreatment(
            treatment: 1,
            tintColor: defaultTintColor,
            in: context,
            bounds: bounds,
            colorSpace: colorSpace
        )
        guard let result = context.makeImage() else {
            throw IconCompositorError.imageCreationFailed
        }
        return result
    }

    private static func applyBackgroundAppearanceTreatment(
        treatment: UInt8,
        tintColor: SRGBColor,
        in context: CGContext,
        bounds: CGRect,
        colorSpace: CGColorSpace
    ) {
        let wash = faber_icon_wash_v1(treatment, tintColor.red, tintColor.green, tintColor.blue)
        guard let first = CGColor(colorSpace: colorSpace, components: [wash.a.0, wash.a.1, wash.a.2, wash.a.3]),
              let last = CGColor(colorSpace: colorSpace, components: [wash.b.0, wash.b.1, wash.b.2, wash.b.3])
        else { return }
        context.saveGState()
        defer { context.restoreGState() }
        if treatment == 3 {
            context.setBlendMode(.saturation)
            context.setFillColor(first)
            context.fill(bounds)
            context.setBlendMode(.normal)
            context.setFillColor(last)
            context.fill(bounds)
        } else if let gradient = CGGradient(colorsSpace: colorSpace, colors: [first, last] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: bounds.minX + bounds.width * wash.x, y: bounds.maxY),
                end: CGPoint(x: bounds.minX + bounds.width * wash.u, y: bounds.minY),
                options: []
            )
        }
    }

    private static func drawForegroundLayer(
        _ image: CGImage,
        layer: ForegroundLayer,
        appearance: IconAppearance,
        tintColor: SRGBColor,
        canvasSize: Int,
        in context: CGContext,
        colorSpace: CGColorSpace
    ) {
        guard let draw = IconDraw(layer, canvas: canvasSize, width: image.width, height: image.height) else { return }
        context.saveGState()

        let kind: UInt8 = switch layer.contactShadow.kind {
        case .none: 0
        case .neutral: 1
        case .chromatic: 2
        }
        let effects = faber_icon_effects_v1(kind, layer.contactShadow.opacity,
                                            tintColor.red, tintColor.green, tintColor.blue,
                                            appearance == .tinted)
        if effects.alpha > 0 {
            let color = CGColor(colorSpace: colorSpace,
                                components: [effects.red, effects.green, effects.blue, effects.alpha])
            context.setShadow(offset: CGSize(width: 0, height: draw.shadowOffset),
                              blur: draw.shadowBlur, color: color)
        }

        draw.apply(to: context)
        let drawRect = draw.rect

        if effects.tint > 0 {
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
                        effects.tint,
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

private extension FaberInkBounds {
    init(_ rect: CGRect) {
        self.init(x: Int(rect.minX), y: Int(rect.minY), w: Int(rect.width), h: Int(rect.height))
    }
}
