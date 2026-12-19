import FaberRust
import CoreGraphics
import Foundation

/// Errors thrown by `BackgroundTextureSampler`.
public enum BackgroundTextureSamplerError: Error, Equatable, LocalizedError, Sendable {
    case invalidCanvasSize(Int)
    case invalidSourceImage
    case insufficientPerimeterSamples
    case contextCreationFailed
    case imageCreationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidCanvasSize(let size):
            return "Canvas size must be positive (got \(size))."
        case .invalidSourceImage:
            return "Source image has invalid or zero dimensions."
        case .insufficientPerimeterSamples:
            return "Source image perimeter did not contain enough opaque pixels to sample a background texture."
        case .contextCreationFailed:
            return "Failed to allocate CoreGraphics bitmap context for texture synthesis."
        case .imageCreationFailed:
            return "Failed to materialize synthesized background texture CGImage."
        }
    }
}

/// RGB triple in `0.0...255.0` sRGB channel space.
public struct RGBSample: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public static func + (lhs: RGBSample, rhs: RGBSample) -> RGBSample {
        RGBSample(r: lhs.r + rhs.r, g: lhs.g + rhs.g, b: lhs.b + rhs.b)
    }

    public static func - (lhs: RGBSample, rhs: RGBSample) -> RGBSample {
        RGBSample(r: lhs.r - rhs.r, g: lhs.g - rhs.g, b: lhs.b - rhs.b)
    }

    public static func * (lhs: RGBSample, scalar: Double) -> RGBSample {
        RGBSample(r: lhs.r * scalar, g: lhs.g * scalar, b: lhs.b * scalar)
    }

    public func distance(to other: RGBSample) -> Double {
        let dr = r - other.r
        let dg = g - other.g
        let db = b - other.b
        return (dr * dr + dg * dg + db * db).squareRoot()
    }
}

/// Perimeter color-plane and micro-grain statistics extracted from a reference icon image.
public struct BackgroundTextureProfile: Equatable, Sendable {
    /// Center base color of the fitted perimeter plane (`0...255` sRGB).
    public let baseColor: RGBSample
    /// Horizontal gradient delta across the full width (`right - left`, `0...255` sRGB).
    public let horizontalDelta: RGBSample
    /// Vertical gradient delta across the full height (`bottom - top`, `0...255` sRGB).
    public let verticalDelta: RGBSample
    /// Measured residual luminance standard deviation (`0...255` scale) on clean perimeter strips.
    public let grainSigma: Double

    public init(
        baseColor: RGBSample,
        horizontalDelta: RGBSample,
        verticalDelta: RGBSample,
        grainSigma: Double
    ) {
        self.baseColor = baseColor
        self.horizontalDelta = horizontalDelta
        self.verticalDelta = verticalDelta
        self.grainSigma = grainSigma
    }
}

/// Samples clean perimeter strips from a reference icon image (avoiding the center foreground silhouette
/// and outer squircle corners) and synthesizes a seamless full-bleed opaque RGB background texture.
public enum BackgroundTextureSampler {
    /// Extracts perimeter color gradient and micro-grain statistics from `cgImage`.
    public static func analyzePerimeter(of cgImage: CGImage) throws -> BackgroundTextureProfile {
        let width = cgImage.width
        let height = cgImage.height
        let maxSourcePixels = IconProject.maxCanvasSize * IconProject.maxCanvasSize
        let (pixelCount, pixOverflow) = width.multipliedReportingOverflow(by: height)
        guard width >= 4, height >= 4, !pixOverflow, pixelCount <= maxSourcePixels else {
            throw BackgroundTextureSamplerError.invalidSourceImage
        }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        let drewOK: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                return false
            }

            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drewOK else {
            throw BackgroundTextureSamplerError.contextCreationFailed
        }

        var result = FaberTexture()
        guard faber_icon_texture_v1(pixels, pixels.count, width, height, &result) else {
            throw BackgroundTextureSamplerError.insufficientPerimeterSamples
        }
        return BackgroundTextureProfile(
            baseColor: RGBSample(result.base),
            horizontalDelta: RGBSample(result.dx),
            verticalDelta: RGBSample(result.dy),
            grainSigma: result.sigma
        )
    }

    /// Samples clean perimeter strips from `cgImage` and synthesizes a seamless, full-bleed
    /// `canvasSize × canvasSize` opaque RGB (`noneSkipLast`) texture with zero foreground ghosting
    /// and zero baked squircle borders.
    ///
    /// - Parameters:
    ///   - cgImage: Reference icon image (may contain a centered foreground subject or squircle corners).
    ///   - canvasSize: Target square dimension in pixels (defaults to `1024`).
    ///   - grainStrength: Multiplier for synthesized micro-grain (`0.0` = pure smooth gradient, `1.0` = natural grain).
    public static func sampleFullBleedTexture(
        from cgImage: CGImage,
        canvasSize: Int = IconProject.defaultCanvasSize,
        grainStrength: Double = 1.0
    ) throws -> CGImage {
        guard canvasSize > 0 else {
            throw BackgroundTextureSamplerError.invalidCanvasSize(canvasSize)
        }

        let profile = try analyzePerimeter(of: cgImage)
        return try synthesizeTexture(
            profile: profile,
            canvasSize: canvasSize,
            grainStrength: grainStrength
        )
    }

    /// Synthesizes a seamless full-bleed opaque RGB `CGImage` directly from an analyzed `BackgroundTextureProfile`.
    public static func synthesizeTexture(
        profile: BackgroundTextureProfile,
        canvasSize: Int = IconProject.defaultCanvasSize,
        grainStrength: Double = 1.0
    ) throws -> CGImage {
        guard faber_icon_layer_v1(1, 1, Int64(canvasSize), false).error == 0 else {
            throw BackgroundTextureSamplerError.invalidCanvasSize(canvasSize)
        }

        let (bytesPerRow, rowOverflow) = canvasSize.multipliedReportingOverflow(by: 4)
        let (totalBytes, totalOverflow) = canvasSize.multipliedReportingOverflow(by: bytesPerRow)
        guard !rowOverflow, !totalOverflow else {
            throw BackgroundTextureSamplerError.invalidCanvasSize(canvasSize)
        }
        var pixels = [UInt8](repeating: 255, count: totalBytes)

        let texture = FaberTexture(base: profile.baseColor.channels, dx: profile.horizontalDelta.channels,
                                   dy: profile.verticalDelta.channels, sigma: profile.grainSigma)
        guard pixels.withUnsafeMutableBufferPointer({
            faber_icon_texture_fill_v1($0.baseAddress, $0.count, canvasSize, texture, grainStrength)
        }) else { throw BackgroundTextureSamplerError.imageCreationFailed }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let result: CGImage? = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: canvasSize,
                      height: canvasSize,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                return nil
            }
            return context.makeImage()
        }
        guard let result else {
            throw BackgroundTextureSamplerError.imageCreationFailed
        }

        return result
    }
}

private extension RGBSample {
    var channels: (Double, Double, Double) { (r, g, b) }

    init(_ channels: (Double, Double, Double)) {
        self.init(r: channels.0, g: channels.1, b: channels.2)
    }
}
