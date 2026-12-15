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

        let size = CGFloat(canvasSize)
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)

        switch preset {
        case .editorialPaper:
            drawEditorialPaper(in: context, bounds: bounds, colorSpace: colorSpace)
        case .liquidGlassCeramic:
            drawLiquidGlassCeramic(in: context, bounds: bounds, colorSpace: colorSpace)
        case .obsidian:
            drawObsidian(in: context, bounds: bounds, colorSpace: colorSpace)
        case .emeraldGlow:
            drawEmeraldGlow(in: context, bounds: bounds, colorSpace: colorSpace)
        case .crispWhite:
            drawCrispWhite(in: context, bounds: bounds, colorSpace: colorSpace)
        case .brushedTitanium:
            drawBrushedTitanium(in: context, bounds: bounds, colorSpace: colorSpace)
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

        let size = CGFloat(canvasSize)
        let center = CGPoint(x: size * 0.5, y: size * 0.5)
        let colors = [
            cgColor(spec.startColor, space: colorSpace),
            cgColor(spec.endColor, space: colorSpace),
        ] as CFArray

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
            switch spec.kind {
            case .linear:
                let radians = CGFloat(spec.angleDegrees) * .pi / 180.0
                let dx = sin(radians) * size * 0.5
                let dy = cos(radians) * size * 0.5
                let start = CGPoint(x: center.x - dx, y: center.y + dy)
                let end = CGPoint(x: center.x + dx, y: center.y - dy)
                context.drawLinearGradient(
                    gradient,
                    start: start,
                    end: end,
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            case .radial:
                context.drawRadialGradient(
                    gradient,
                    startCenter: center,
                    startRadius: 0,
                    endCenter: center,
                    endRadius: size * 0.72,
                    options: [.drawsAfterEndLocation]
                )
            }
        }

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

    // MARK: - Preset Renderers

    private static func drawEditorialPaper(in ctx: CGContext, bounds: CGRect, colorSpace: CGColorSpace) {
        // Warm archival off-white gradient
        let colors = [
            CGColor(colorSpace: colorSpace, components: [0.972, 0.968, 0.949, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.945, 0.937, 0.906, 1.0])!,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: bounds.height),
                end: CGPoint(x: bounds.width, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Subtle warm center-top lift
        let glowColors = [
            CGColor(colorSpace: colorSpace, components: [1.0, 0.996, 0.984, 0.45])!,
            CGColor(colorSpace: colorSpace, components: [0.918, 0.902, 0.859, 0.18])!,
        ] as CFArray
        if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
            let center = CGPoint(x: bounds.midX, y: bounds.height * 0.62)
            ctx.drawRadialGradient(
                radial,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: bounds.width * 0.78,
                options: [.drawsAfterEndLocation]
            )
        }

        // Deterministic fine paper grain
        drawDeterministicGrain(in: ctx, bounds: bounds, seed: 0x5EED_1024, amplitude: 0.022, step: max(2, Int(bounds.width / 256)))
    }

    private static func drawLiquidGlassCeramic(in ctx: CGContext, bounds: CGRect, colorSpace: CGColorSpace) {
        let baseColors = [
            CGColor(colorSpace: colorSpace, components: [0.968, 0.976, 0.992, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.894, 0.914, 0.949, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.847, 0.875, 0.922, 1.0])!,
        ] as CFArray
        if let linear = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(
                linear,
                start: CGPoint(x: 0, y: bounds.height),
                end: CGPoint(x: bounds.width, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Pearlescent top-left specular bloom
        let sheenColors = [
            CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.72])!,
            CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.0])!,
        ] as CFArray
        if let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
            let center = CGPoint(x: bounds.width * 0.28, y: bounds.height * 0.78)
            ctx.drawRadialGradient(
                sheen,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: bounds.width * 0.65,
                options: []
            )
        }
    }

    private static func drawObsidian(in ctx: CGContext, bounds: CGRect, colorSpace: CGColorSpace) {
        let baseColors = [
            CGColor(colorSpace: colorSpace, components: [0.114, 0.125, 0.157, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.055, 0.063, 0.082, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.031, 0.035, 0.047, 1.0])!,
        ] as CFArray
        if let linear = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                linear,
                start: CGPoint(x: bounds.midX, y: bounds.height),
                end: CGPoint(x: bounds.midX, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Subtle slate satin highlight at top
        let highlight = [
            CGColor(colorSpace: colorSpace, components: [0.34, 0.39, 0.50, 0.24])!,
            CGColor(colorSpace: colorSpace, components: [0.03, 0.035, 0.047, 0.0])!,
        ] as CFArray
        if let radial = CGGradient(colorsSpace: colorSpace, colors: highlight, locations: [0.0, 1.0]) {
            let center = CGPoint(x: bounds.midX, y: bounds.height * 0.86)
            ctx.drawRadialGradient(
                radial,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: bounds.width * 0.62,
                options: []
            )
        }
    }

    private static func drawEmeraldGlow(in ctx: CGContext, bounds: CGRect, colorSpace: CGColorSpace) {
        let baseColors = [
            CGColor(colorSpace: colorSpace, components: [0.024, 0.306, 0.231, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.008, 0.173, 0.133, 1.0])!,
        ] as CFArray
        if let linear = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                linear,
                start: CGPoint(x: bounds.midX, y: bounds.height),
                end: CGPoint(x: bounds.midX, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Luminous emerald aura
        let glowColors = [
            CGColor(colorSpace: colorSpace, components: [0.204, 0.827, 0.600, 0.58])!,
            CGColor(colorSpace: colorSpace, components: [0.063, 0.725, 0.506, 0.22])!,
            CGColor(colorSpace: colorSpace, components: [0.008, 0.173, 0.133, 0.0])!,
        ] as CFArray
        if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.42, 1.0]) {
            let center = CGPoint(x: bounds.midX, y: bounds.height * 0.66)
            ctx.drawRadialGradient(
                radial,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: bounds.width * 0.68,
                options: []
            )
        }
    }

    private static func drawCrispWhite(in ctx: CGContext, bounds: CGRect, colorSpace: CGColorSpace) {
        let colors = [
            CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.969, 0.973, 0.980, 1.0])!,
        ] as CFArray
        if let linear = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                linear,
                start: CGPoint(x: bounds.midX, y: bounds.height),
                end: CGPoint(x: bounds.midX, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }

    private static func drawBrushedTitanium(in ctx: CGContext, bounds: CGRect, colorSpace: CGColorSpace) {
        let baseColors = [
            CGColor(colorSpace: colorSpace, components: [0.835, 0.851, 0.875, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.710, 0.729, 0.761, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.588, 0.612, 0.647, 1.0])!,
        ] as CFArray
        if let linear = CGGradient(colorsSpace: colorSpace, colors: baseColors, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                linear,
                start: CGPoint(x: 0, y: bounds.height),
                end: CGPoint(x: bounds.width, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Subtle satin metallic highlight band
        let sheenColors = [
            CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.32])!,
            CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.0])!,
        ] as CFArray
        if let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0]) {
            let center = CGPoint(x: bounds.width * 0.36, y: bounds.height * 0.74)
            ctx.drawRadialGradient(
                sheen,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: bounds.width * 0.68,
                options: []
            )
        }

        // Deterministic horizontal brushed-metal micro-streaks
        var state: UInt64 = 0x717A_4100_2026
        let height = Int(bounds.height)
        let rowStep = max(1, Int(bounds.height / 256))
        ctx.saveGState()
        for y in Swift.stride(from: 0, to: height, by: rowStep) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let bucket = (state >> 56) & 0xFF
            if bucket < 72 {
                ctx.setFillColor(red: 0.28, green: 0.30, blue: 0.34, alpha: 0.038)
                ctx.fill(CGRect(x: 0, y: y, width: Int(bounds.width), height: rowStep))
            } else if bucket > 184 {
                ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.045)
                ctx.fill(CGRect(x: 0, y: y, width: Int(bounds.width), height: rowStep))
            }
        }
        ctx.restoreGState()
    }

    private static func drawDeterministicGrain(
        in ctx: CGContext,
        bounds: CGRect,
        seed: UInt64,
        amplitude: CGFloat,
        step: Int
    ) {
        var state = seed
        let stride = max(1, step)
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        ctx.saveGState()
        for y in Swift.stride(from: 0, to: height, by: stride) {
            for x in Swift.stride(from: 0, to: width, by: stride) {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let bucket = (state >> 56) & 0xFF
                if bucket < 40 {
                    ctx.setFillColor(red: 0.42, green: 0.39, blue: 0.34, alpha: amplitude)
                    ctx.fill(CGRect(x: x, y: y, width: stride, height: stride))
                } else if bucket > 215 {
                    ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: amplitude * 0.85)
                    ctx.fill(CGRect(x: x, y: y, width: stride, height: stride))
                }
            }
        }
        ctx.restoreGState()
    }

    private static func checkedBytesPerRow(canvasSize: Int) -> Int? {
        guard canvasSize > 0, canvasSize <= IconProject.maxCanvasSize else { return nil }
        let (rowBytes, rowOverflow) = canvasSize.multipliedReportingOverflow(by: 4)
        guard !rowOverflow else { return nil }
        let (_, totalOverflow) = rowBytes.multipliedReportingOverflow(by: canvasSize)
        guard !totalOverflow else { return nil }
        return rowBytes
    }

    private static func cgColor(_ color: SRGBColor, space: CGColorSpace) -> CGColor {
        let c = color.clamped
        return CGColor(
            colorSpace: space,
            components: [CGFloat(c.red), CGFloat(c.green), CGFloat(c.blue), CGFloat(c.alpha)]
        ) ?? CGColor(gray: 1.0, alpha: 1.0)
    }
}
