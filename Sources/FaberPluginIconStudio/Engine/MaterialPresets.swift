import FaberCore
import FaberRust
import CoreGraphics
import Foundation

/// Procedural CoreGraphics generators for full-bleed `1024×1024` opaque starter backgrounds.
/// Zero external file dependencies; deterministic output suitable for reproducible builds.
public enum MaterialPresets {
    /// Generates an opaque `canvasSize × canvasSize` full-bleed RGB `CGImage` (`noneSkipLast`) for a preset.
    public static func generateImage(
        preset: MaterialPresetID,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        try generatePresetImage(preset: preset, canvasSize: canvasSize, includeBuiltInGrain: true)
    }

    /// Generates only passes `0` and `1` (gradient + radial highlight) of a procedural material preset,
    /// omitting built-in pass `2` grain so composable texture overlays never double-stack grain.
    public static func generateBaseImage(
        preset: MaterialPresetID,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        try generatePresetImage(preset: preset, canvasSize: canvasSize, includeBuiltInGrain: false)
    }

    private static func generatePresetImage(
        preset: MaterialPresetID,
        canvasSize: Int,
        includeBuiltInGrain: Bool
    ) throws -> CGImage {
        guard let bytesPerRow = Self.checkedBytesPerRow(canvasSize: canvasSize) else {
            throw LayerNormalizerError.invalidCanvasSize(canvasSize)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        let id: UInt8 = switch preset {
        case .editorialPaper: 1
        case .liquidGlassCeramic: 2
        case .obsidian: 3
        case .emeraldGlow: 4
        case .crispWhite: 5
        case .brushedTitanium: 6
        }
        for pass in 0..<faber_icon_material_steps_v1(id) {
            let paint = faber_icon_material_v1(id, pass, canvasSize)
            if paint.width > 0 {
                if includeBuiltInGrain {
                    try drawGrain(paint, id: id, size: canvasSize, context: context)
                }
            } else {
                let stops = paint.middle > 0 ? [paint.a, paint.b, paint.c] : [paint.a, paint.b]
                let colors = stops.compactMap {
                    CGColor(colorSpace: colorSpace, components: [$0.0, $0.1, $0.2, $0.3])
                }
                guard colors.count == stops.count else { throw LayerNormalizerError.imageCreationFailed }
                try drawGradient(paint, colors: colors, space: colorSpace, context: context)
            }
        }

        guard let image = context.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return image
    }

    /// Shared background renderer composing any `BackgroundSpec` with an optional `BackgroundTextureSpec`
    /// using `.softLight` blending (and subtle `.screen` sheen for brushed titanium).
    public static func renderBackground(
        spec: BackgroundSpec,
        texture: BackgroundTextureSpec?,
        assets: [String: Data],
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        let baseImage: CGImage
        switch spec {
        case .solid(let color):
            baseImage = try generateSolidImage(color: color, canvasSize: canvasSize)
        case .gradient(let gradientSpec):
            baseImage = try generateGradientImage(spec: gradientSpec, canvasSize: canvasSize)
        case .proceduralMaterial(let preset):
            if texture != nil {
                baseImage = try generateBaseImage(preset: preset, canvasSize: canvasSize)
            } else {
                baseImage = try generateImage(preset: preset, canvasSize: canvasSize)
            }
        case .fullBleedImage(let assetPath):
            guard let data = assets[assetPath] else {
                throw IconCompositorError.missingAsset(assetPath)
            }
            let decoded = try LayerNormalizer.cgImage(from: data)
            baseImage = try LayerNormalizer.normalizeFullBleedBackground(cgImage: decoded, canvasSize: canvasSize)
        }

        guard let texture, texture.intensity.isFinite, texture.intensity > 0 else {
            return baseImage
        }
        return try applyTextureOverlay(texture, onto: baseImage, assets: assets, canvasSize: canvasSize)
    }

    /// Applies a composable texture overlay on top of an already-rendered opaque base `CGImage`.
    public static func applyTextureOverlay(
        _ texture: BackgroundTextureSpec,
        onto baseImage: CGImage,
        assets: [String: Data],
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        guard let bytesPerRow = Self.checkedBytesPerRow(canvasSize: canvasSize) else {
            throw LayerNormalizerError.invalidCanvasSize(canvasSize)
        }
        guard texture.intensity.isFinite, texture.intensity > 0 else {
            return baseImage
        }
        let clampedIntensity = min(max(texture.intensity, 0.0), 1.0)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        let bounds = CGRect(x: 0, y: 0, width: CGFloat(canvasSize), height: CGFloat(canvasSize))
        context.draw(baseImage, in: bounds)

        if texture.kind == .customImage {
            guard let assetPath = texture.assetPath,
                  AppleIconBundleCodec.isSafeAssetName(assetPath),
                  let data = assets[assetPath] else {
                throw IconCompositorError.missingAsset(texture.assetPath ?? "")
            }
            let decoded = try LayerNormalizer.cgImage(from: data)
            let normalized = try LayerNormalizer.normalizeFullBleedBackground(cgImage: decoded, canvasSize: canvasSize)
            context.saveGState()
            context.setBlendMode(.softLight)
            context.setAlpha(CGFloat(clampedIntensity))
            context.draw(normalized, in: bounds)
            context.restoreGState()
        } else {
            let paint = faber_icon_texture_overlay_v1(texture.kind.rustKind, canvasSize, clampedIntensity)
            guard paint.width > 0, paint.height > 0 else {
                return baseImage
            }
            let columns = (canvasSize + paint.width - 1) / paint.width
            let rows = (canvasSize + paint.height - 1) / paint.height
            var cells = [UInt8](repeating: 0, count: columns * rows)
            let seed = texture.seed ?? 0
            guard cells.withUnsafeMutableBufferPointer({
                faber_icon_texture_cells_v1(texture.kind.rustKind, canvasSize, seed, $0.baseAddress, $0.count)
            }) else {
                throw LayerNormalizerError.imageCreationFailed
            }

            if let overlayImage = makeTextureOverlayBitmap(cells: cells, columns: columns, rows: rows, paint: paint, space: colorSpace) {
                context.saveGState()
                context.setBlendMode(.softLight)
                context.interpolationQuality = .none
                let destRect = CGRect(
                    x: 0,
                    y: 0,
                    width: CGFloat(columns * paint.width),
                    height: CGFloat(rows * paint.height)
                )
                context.draw(overlayImage, in: destRect)
                context.restoreGState()
            }

            if paint.c.3 > 0 {
                let zero = CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.0])
                let peak = CGColor(colorSpace: colorSpace, components: [paint.c.0, paint.c.1, paint.c.2, paint.c.3])
                if let zero, let peak,
                   let sheen = CGGradient(colorsSpace: colorSpace, colors: [zero, peak, zero] as CFArray, locations: [0.0, 0.5, 1.0]) {
                    context.saveGState()
                    context.setBlendMode(.screen)
                    context.drawLinearGradient(
                        sheen,
                        start: CGPoint(x: 0, y: CGFloat(canvasSize)),
                        end: CGPoint(x: CGFloat(canvasSize), y: 0),
                        options: []
                    )
                    context.restoreGState()
                }
            }
        }

        guard let image = context.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return image
    }

    private static func makeTextureOverlayBitmap(
        cells: [UInt8],
        columns: Int,
        rows: Int,
        paint: FaberPaint,
        space: CGColorSpace
    ) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        func encodePremultiplied(_ c: (Double, Double, Double, Double)) -> (UInt8, UInt8, UInt8, UInt8) {
            let a = min(max(c.3, 0.0), 1.0)
            let r = UInt8((min(max(c.0 * a, 0.0), 1.0) * 255.0).rounded())
            let g = UInt8((min(max(c.1 * a, 0.0), 1.0) * 255.0).rounded())
            let b = UInt8((min(max(c.2 * a, 0.0), 1.0) * 255.0).rounded())
            let ab = UInt8((a * 255.0).rounded())
            return (r, g, b, ab)
        }
        let colorA = encodePremultiplied(paint.a)
        let colorB = encodePremultiplied(paint.b)
        for (i, cell) in cells.enumerated() where cell != 0 {
            let row = i / columns
            let col = i % columns
            let dstRow = rows - 1 - row
            let offset = (dstRow * columns + col) * 4
            let px = cell == 1 ? colorA : colorB
            pixels[offset] = px.0
            pixels[offset + 1] = px.1
            pixels[offset + 2] = px.2
            pixels[offset + 3] = px.3
        }
        return pixels.withUnsafeMutableBytes { raw -> CGImage? in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: columns,
                      height: rows,
                      bitsPerComponent: 8,
                      bytesPerRow: columns * 4,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else { return nil }
            return ctx.makeImage()
        }
    }

    /// Generates PNG `Data` for a procedural starter material preset.
    public static func generatePNGData(
        preset: MaterialPresetID,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> Data {
        let image = try generateImage(preset: preset, canvasSize: canvasSize)
        return try LayerNormalizer.pngData(from: image)
    }

    /// Generates an opaque full-bleed linear gradient `CGImage` (`noneSkipLast`).
    public static func generateGradientImage(
        spec: GradientSpec,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        guard let bytesPerRow = Self.checkedBytesPerRow(canvasSize: canvasSize) else {
            throw LayerNormalizerError.invalidCanvasSize(canvasSize)
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        let paint = faber_icon_gradient_v1(canvasSize, spec.kind == .radial, spec.angleDegrees)
        let colors = [
            cgColor(spec.startColor, space: colorSpace),
            cgColor(spec.endColor, space: colorSpace),
        ]
        try drawGradient(paint, colors: colors, space: colorSpace, context: context)

        guard let image = context.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return image
    }

    /// Generates an opaque full-bleed solid color `CGImage` (`noneSkipLast`).
    public static func generateSolidImage(
        color: SRGBColor,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        guard let bytesPerRow = Self.checkedBytesPerRow(canvasSize: canvasSize) else {
            throw LayerNormalizerError.invalidCanvasSize(canvasSize)
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        context.setFillColor(cgColor(SRGBColor(red: color.red, green: color.green, blue: color.blue, alpha: 1.0), space: colorSpace))
        context.fill(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))

        guard let image = context.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return image
    }

    private static func drawGradient(
        _ paint: FaberPaint, colors: [CGColor], space: CGColorSpace, context: CGContext
    ) throws {
        let locations: [CGFloat] = paint.middle > 0 ? [0, paint.middle, 1] : [0, 1]
        guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else {
            throw LayerNormalizerError.imageCreationFailed
        }
        let start = CGPoint(x: paint.x, y: paint.y)
        if paint.radius > 0 {
            context.drawRadialGradient(gradient, startCenter: start, startRadius: 0,
                                       endCenter: start, endRadius: paint.radius,
                                       options: paint.extend ? [.drawsAfterEndLocation] : [])
        } else {
            context.drawLinearGradient(gradient, start: start, end: CGPoint(x: paint.u, y: paint.v),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    private static func drawGrain(
        _ paint: FaberPaint, id: UInt8, size: Int, context: CGContext
    ) throws {
        let columns = (size + paint.width - 1) / paint.width
        let rows = (size + paint.height - 1) / paint.height
        var cells = [UInt8](repeating: 0, count: columns * rows)
        guard cells.withUnsafeMutableBufferPointer({
            faber_icon_grain_v1(id, size, $0.baseAddress, $0.count)
        }) else { throw LayerNormalizerError.imageCreationFailed }
        context.saveGState()
        defer { context.restoreGState() }
        for (i, cell) in cells.enumerated() where cell != 0 {
            let color = cell == 1 ? paint.a : paint.b
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: color.3)
            context.fill(CGRect(x: i % columns * paint.width, y: i / columns * paint.height,
                                width: paint.width, height: paint.height))
        }
    }

    private static func checkedBytesPerRow(canvasSize: Int) -> Int? {
        guard faber_icon_layer_v1(1, 1, Int64(canvasSize), false).error == 0 else { return nil }
        return canvasSize * 4
    }

    private static func cgColor(_ color: SRGBColor, space: CGColorSpace) -> CGColor {
        let c = color.clamped
        return CGColor(
            colorSpace: space,
            components: [CGFloat(c.red), CGFloat(c.green), CGFloat(c.blue), CGFloat(c.alpha)]
        ) ?? CGColor(gray: 1.0, alpha: 1.0)
    }
}
