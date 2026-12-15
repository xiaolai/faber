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

        let minDim = min(width, height)
        // Outer 10% ring stays clear of centered foreground silhouettes.
        let stripDepth = max(2, min(minDim / 10, minDim / 4))
        // Skip extreme outer 1-2px edge when image is large enough to avoid baked border strokes.
        let edgeInset = minDim >= 64 ? 2 : 0
        // Skip corners so baked squircle corner masks cannot pollute the strip statistics.
        let cornerSkip = min(stripDepth, minDim / 5)

        let topSamples = collectStrip(
            pixels: pixels,
            width: width,
            xRange: cornerSkip..<(width - cornerSkip),
            yRange: edgeInset..<stripDepth
        )
        let bottomSamples = collectStrip(
            pixels: pixels,
            width: width,
            xRange: cornerSkip..<(width - cornerSkip),
            yRange: (height - stripDepth)..<(height - edgeInset)
        )
        let leftSamples = collectStrip(
            pixels: pixels,
            width: width,
            xRange: edgeInset..<stripDepth,
            yRange: cornerSkip..<(height - cornerSkip)
        )
        let rightSamples = collectStrip(
            pixels: pixels,
            width: width,
            xRange: (width - stripDepth)..<(width - edgeInset),
            yRange: cornerSkip..<(height - cornerSkip)
        )

        let allSamples = topSamples + bottomSamples + leftSamples + rightSamples
        guard !allSamples.isEmpty else {
            throw BackgroundTextureSamplerError.insufficientPerimeterSamples
        }

        let globalMedian = channelMedian(of: allSamples)
        let cleanTop = filterOutliers(topSamples, reference: globalMedian)
        let cleanBottom = filterOutliers(bottomSamples, reference: globalMedian)
        let cleanLeft = filterOutliers(leftSamples, reference: globalMedian)
        let cleanRight = filterOutliers(rightSamples, reference: globalMedian)

        let topMean = channelMean(of: cleanTop) ?? globalMedian
        let bottomMean = channelMean(of: cleanBottom) ?? globalMedian
        let leftMean = channelMean(of: cleanLeft) ?? globalMedian
        let rightMean = channelMean(of: cleanRight) ?? globalMedian

        let baseColor = (topMean + bottomMean + leftMean + rightMean) * 0.25

        // Distance between opposite strip centroids in normalized [0, 1] coordinates.
        let stripCenterFraction = (Double(edgeInset) + Double(stripDepth)) * 0.5 / Double(minDim)
        let span = max(0.25, 1.0 - 2.0 * stripCenterFraction)
        let horizontalDelta = (rightMean - leftMean) * (1.0 / span)
        let verticalDelta = (bottomMean - topMean) * (1.0 / span)

        // Estimate residual luminance micro-grain across all clean perimeter samples.
        let allClean = cleanTop + cleanBottom + cleanLeft + cleanRight
        let grainSigma = estimateGrainSigma(
            pixels: pixels,
            width: width,
            height: height,
            stripDepth: stripDepth,
            edgeInset: edgeInset,
            cornerSkip: cornerSkip,
            baseColor: baseColor,
            horizontalDelta: horizontalDelta,
            verticalDelta: verticalDelta,
            reference: globalMedian,
            fallbackCount: allClean.count
        )

        return BackgroundTextureProfile(
            baseColor: baseColor,
            horizontalDelta: horizontalDelta,
            verticalDelta: verticalDelta,
            grainSigma: grainSigma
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
        guard canvasSize > 0, canvasSize <= IconProject.maxCanvasSize else {
            throw BackgroundTextureSamplerError.invalidCanvasSize(canvasSize)
        }

        let (bytesPerRow, rowOverflow) = canvasSize.multipliedReportingOverflow(by: 4)
        let (totalBytes, totalOverflow) = canvasSize.multipliedReportingOverflow(by: bytesPerRow)
        guard !rowOverflow, !totalOverflow else {
            throw BackgroundTextureSamplerError.invalidCanvasSize(canvasSize)
        }
        var pixels = [UInt8](repeating: 255, count: totalBytes)

        let clampedStrength = max(0.0, grainStrength)
        // Subtle paper/studio micro-grain; zero when grainStrength == 0.
        let effectiveSigma: Double = clampedStrength > 0.0
            ? min(16.0, max(profile.grainSigma, 1.8) * clampedStrength)
            : 0.0

        let denom = max(1.0, Double(canvasSize - 1))

        for y in 0..<canvasSize {
            let v = Double(y) / denom - 0.5
            let rowBaseR = profile.baseColor.r + profile.verticalDelta.r * v
            let rowBaseG = profile.baseColor.g + profile.verticalDelta.g * v
            let rowBaseB = profile.baseColor.b + profile.verticalDelta.b * v
            let rowOffset = y * bytesPerRow

            for x in 0..<canvasSize {
                let u = Double(x) / denom - 0.5
                var r = rowBaseR + profile.horizontalDelta.r * u
                var g = rowBaseG + profile.horizontalDelta.g * u
                var b = rowBaseB + profile.horizontalDelta.b * u

                if effectiveSigma > 0.0 {
                    // Deterministic zero-mean triangular micro-grain noise per pixel.
                    let noise = deterministicMicroGrain(x: x, y: y) * effectiveSigma
                    r += noise
                    g += noise
                    b += noise
                }

                let offset = rowOffset + x * 4
                pixels[offset] = clampByte(r)
                pixels[offset + 1] = clampByte(g)
                pixels[offset + 2] = clampByte(b)
                pixels[offset + 3] = 255
            }
        }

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

    // MARK: - Private Helpers

    private static func collectStrip(
        pixels: [UInt8],
        width: Int,
        xRange: Range<Int>,
        yRange: Range<Int>
    ) -> [RGBSample] {
        guard !xRange.isEmpty, !yRange.isEmpty else { return [] }
        var samples: [RGBSample] = []
        samples.reserveCapacity(xRange.count * yRange.count)

        for y in yRange {
            let rowStart = y * width
            for x in xRange {
                let offset = (rowStart + x) * 4
                let alpha = pixels[offset + 3]
                // Ignore transparent outer corners / squircle masks.
                if alpha >= 240 {
                    samples.append(RGBSample(
                        r: Double(pixels[offset]),
                        g: Double(pixels[offset + 1]),
                        b: Double(pixels[offset + 2])
                    ))
                }
            }
        }
        return samples
    }

    private static func channelMedian(of samples: [RGBSample]) -> RGBSample {
        let rs = samples.map(\.r).sorted()
        let gs = samples.map(\.g).sorted()
        let bs = samples.map(\.b).sorted()
        let mid = samples.count / 2
        return RGBSample(r: rs[mid], g: gs[mid], b: bs[mid])
    }

    private static func channelMean(of samples: [RGBSample]) -> RGBSample? {
        guard !samples.isEmpty else { return nil }
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        for s in samples {
            sumR += s.r
            sumG += s.g
            sumB += s.b
        }
        let inv = 1.0 / Double(samples.count)
        return RGBSample(r: sumR * inv, g: sumG * inv, b: sumB * inv)
    }

    /// Rejects perimeter outliers (e.g. a stray foreground shadow or squircle border) using MAD gating.
    private static func filterOutliers(_ samples: [RGBSample], reference: RGBSample) -> [RGBSample] {
        guard samples.count >= 4 else { return samples }
        let distances = samples.map { $0.distance(to: reference) }
        let sortedDistances = distances.sorted()
        let medianDist = sortedDistances[sortedDistances.count / 2]
        let threshold = max(24.0, medianDist * 2.5 + 12.0)

        let filtered = zip(samples, distances).compactMap { sample, dist in
            dist <= threshold ? sample : nil
        }
        return filtered.isEmpty ? samples : filtered
    }

    private static func estimateGrainSigma(
        pixels: [UInt8],
        width: Int,
        height: Int,
        stripDepth: Int,
        edgeInset: Int,
        cornerSkip: Int,
        baseColor: RGBSample,
        horizontalDelta: RGBSample,
        verticalDelta: RGBSample,
        reference: RGBSample,
        fallbackCount: Int
    ) -> Double {
        guard fallbackCount > 1 else { return 0.0 }
        let denomX = max(1.0, Double(width - 1))
        let denomY = max(1.0, Double(height - 1))

        var sumSq = 0.0
        var count = 0

        let regions: [(Range<Int>, Range<Int>)] = [
            (cornerSkip..<(width - cornerSkip), edgeInset..<stripDepth),
            (cornerSkip..<(width - cornerSkip), (height - stripDepth)..<(height - edgeInset)),
            (edgeInset..<stripDepth, cornerSkip..<(height - cornerSkip)),
            ((width - stripDepth)..<(width - edgeInset), cornerSkip..<(height - cornerSkip)),
        ]

        for (xRange, yRange) in regions {
            guard !xRange.isEmpty, !yRange.isEmpty else { continue }
            for y in yRange {
                let v = Double(y) / denomY - 0.5
                let rowStart = y * width
                for x in xRange {
                    let offset = (rowStart + x) * 4
                    guard pixels[offset + 3] >= 240 else { continue }

                    let sample = RGBSample(
                        r: Double(pixels[offset]),
                        g: Double(pixels[offset + 1]),
                        b: Double(pixels[offset + 2])
                    )
                    // Skip severe outliers when measuring micro-grain.
                    if sample.distance(to: reference) > 48.0 { continue }

                    let u = Double(x) / denomX - 0.5
                    let predR = baseColor.r + horizontalDelta.r * u + verticalDelta.r * v
                    let predG = baseColor.g + horizontalDelta.g * u + verticalDelta.g * v
                    let predB = baseColor.b + horizontalDelta.b * u + verticalDelta.b * v

                    let actualLuma = 0.2126 * sample.r + 0.7152 * sample.g + 0.0722 * sample.b
                    let predLuma = 0.2126 * predR + 0.7152 * predG + 0.0722 * predB
                    let residual = actualLuma - predLuma

                    sumSq += residual * residual
                    count += 1
                }
            }
        }

        guard count > 1 else { return 0.0 }
        return min(18.0, (sumSq / Double(count)).squareRoot())
    }

    /// Fast deterministic zero-mean triangular noise in `[-1.0, 1.0]` keyed by pixel coordinates.
    @inline(__always)
    private static func deterministicMicroGrain(x: Int, y: Int) -> Double {
        var h1 = UInt64(bitPattern: Int64(x)) &* 0x9E3779B97F4A7C15
        h1 ^= UInt64(bitPattern: Int64(y)) &* 0xBF58476D1CE4E5B9
        h1 = (h1 ^ (h1 >> 30)) &* 0xBF58476D1CE4E5B9
        h1 = (h1 ^ (h1 >> 27)) &* 0x94D049BB133111EB
        h1 ^= (h1 >> 31)

        var h2 = h1 ^ 0xD6E8FEB86659FD93
        h2 = (h2 ^ (h2 >> 30)) &* 0x94D049BB133111EB
        h2 ^= (h2 >> 29)

        let u1 = Double(h1 & 0xFFFF) / 65535.0
        let u2 = Double(h2 & 0xFFFF) / 65535.0
        // Triangular distribution in [-1, 1] with mean 0.
        return u1 - u2
    }

    @inline(__always)
    private static func clampByte(_ value: Double) -> UInt8 {
        if value <= 0.0 { return 0 }
        if value >= 255.0 { return 255 }
        return UInt8(value.rounded())
    }
}
