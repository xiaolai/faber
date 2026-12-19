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
                try drawGrain(paint, id: id, size: canvasSize, context: context)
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
