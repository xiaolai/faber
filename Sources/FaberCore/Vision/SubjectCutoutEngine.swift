import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Vision

/// Method used by `SubjectCutoutEngine` to separate a foreground subject from its backdrop.
public enum SubjectCutoutMethod: String, Codable, Equatable, Sendable {
    /// Source image already contained meaningful transparency; existing alpha was preserved and trimmed.
    case preservedTransparency
    /// Subject was lifted on-device via Apple Vision `VNGenerateForegroundInstanceMaskRequest`.
    case visionForegroundInstanceMask
    /// Subject was lifted via deterministic border-seeded chroma/distance flood fill.
    case borderDistanceFloodFill
}

/// Output of `SubjectCutoutEngine.extractForeground(from:...)`.
public struct SubjectCutoutResult: Sendable {
    /// Trimmed square `canvasSize × canvasSize` RGBA foreground image with `100%` longer-axis fill.
    public let image: CGImage
    /// Cutout strategy that produced `image`.
    public let method: SubjectCutoutMethod

    public init(image: CGImage, method: SubjectCutoutMethod) {
        self.image = image
        self.method = method
    }
}

/// Errors thrown by `SubjectCutoutEngine`.
public enum SubjectCutoutError: Error, Equatable, LocalizedError, Sendable {
    case invalidCanvasSize(Int)
    case invalidSourceImage
    case contextCreationFailed
    case noForegroundDetected
    case imageCreationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidCanvasSize(let size):
            return "Canvas size must be positive (got \(size))."
        case .invalidSourceImage:
            return "Source image has invalid or zero dimensions."
        case .contextCreationFailed:
            return "Failed to allocate CoreGraphics bitmap context for subject cutout."
        case .noForegroundDetected:
            return "No foreground subject could be separated from the image background."
        case .imageCreationFailed:
            return "Failed to materialize cutout CGImage."
        }
    }
}

/// On-device foreground cutout engine combining Apple Vision (`VNGenerateForegroundInstanceMaskRequest`),
/// a transparent-PNG fast path, and a deterministic border-distance flood-fill fallback.
public enum SubjectCutoutEngine {
    /// Returns `true` when `cgImage` already carries meaningful transparency (e.g., an isolated PNG asset)
    /// so we can preserve its native anti-aliased alpha without re-segmenting it.
    public static func alreadyHasTransparency(
        _ cgImage: CGImage,
        transparentPixelThreshold: UInt8 = 240,
        minimumTransparentFraction: Double = 0.005
    ) -> Bool {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return false }

        guard let rgba = renderRGBA(cgImage: cgImage) else { return false }
        let totalPixels = width * height
        let minTransparentPixels = max(1, Int((Double(totalPixels) * minimumTransparentFraction).rounded(.up)))

        var transparentCount = 0
        for idx in 0..<totalPixels {
            if rgba[idx * 4 + 3] < transparentPixelThreshold {
                transparentCount += 1
                if transparentCount >= minTransparentPixels {
                    return true
                }
            }
        }
        return false
    }

    /// Extracts the primary foreground subject from `cgImage` and normalizes it through
    /// `LayerNormalizer.trimForegroundToSquare` so the subject fills `100%` of its longer axis.
    ///
    /// Pipeline order:
    /// 1. `alreadyHasTransparency` fast-path -> preserves existing alpha and trims tightly.
    /// 2. Apple Vision `VNGenerateForegroundInstanceMaskRequest` (on-device Neural Engine, soft alpha edges).
    /// 3. Deterministic border-distance flood-fill fallback (`extractForegroundByBorderDistance`) for flat
    ///    studio illustrations or synthetic images where Vision detects no salient instances.
    public static func extractForeground(
        from cgImage: CGImage,
        canvasSize: Int = IconProject.defaultCanvasSize,
        alphaThreshold: UInt8 = 8,
        preferVision: Bool = true,
        borderColorTolerance: Double = 36.0,
        edgeSoftness: Double = 14.0
    ) throws -> SubjectCutoutResult {
        guard canvasSize > 0 else {
            throw SubjectCutoutError.invalidCanvasSize(canvasSize)
        }
        guard cgImage.width > 0, cgImage.height > 0 else {
            throw SubjectCutoutError.invalidSourceImage
        }

        // Fast-path: preserve existing alpha on already-transparent PNGs and trim edge-to-edge.
        if alreadyHasTransparency(cgImage) {
            let trimmed = try LayerNormalizer.trimForegroundToSquare(
                cgImage: cgImage,
                alphaThreshold: alphaThreshold,
                canvasSize: canvasSize
            )
            return SubjectCutoutResult(image: trimmed, method: .preservedTransparency)
        }

        // Primary on-device Apple Vision segmentation path.
        if preferVision, let visionCutout = tryVisionCutout(cgImage: cgImage) {
            if alreadyHasTransparency(visionCutout),
               let trimmed = try? LayerNormalizer.trimForegroundToSquare(
                   cgImage: visionCutout,
                   alphaThreshold: alphaThreshold,
                   canvasSize: canvasSize
               )
            {
                return SubjectCutoutResult(image: trimmed, method: .visionForegroundInstanceMask)
            }
        }

        // Deterministic studio-backdrop flood-fill fallback.
        let fallbackCutout = try extractForegroundByBorderDistance(
            from: cgImage,
            colorTolerance: borderColorTolerance,
            edgeSoftness: edgeSoftness
        )
        let trimmed = try LayerNormalizer.trimForegroundToSquare(
            cgImage: fallbackCutout,
            alphaThreshold: alphaThreshold,
            canvasSize: canvasSize
        )
        return SubjectCutoutResult(image: trimmed, method: .borderDistanceFloodFill)
    }

    /// Deterministic border-seeded chroma/distance flood-fill cutout for opaque studio or flat-backdrop images.
    ///
    /// Samples the image perimeter to estimate the backdrop color, flood-fills connected background pixels
    /// inward from all four borders, and applies a smooth anti-aliased alpha transition along boundary pixels.
    public static func extractForegroundByBorderDistance(
        from cgImage: CGImage,
        colorTolerance: Double = 36.0,
        edgeSoftness: Double = 14.0
    ) throws -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            throw SubjectCutoutError.invalidSourceImage
        }

        guard var pixels = renderRGBA(cgImage: cgImage) else {
            throw SubjectCutoutError.contextCreationFailed
        }

        let totalPixels = width * height
        let tolerance = max(1.0, colorTolerance)
        let softness = max(0.0, edgeSoftness)
        let maxSeedDistance = tolerance + softness

        // Collect all perimeter pixels to compute a robust median studio backdrop color.
        var borderR: [UInt8] = []
        var borderG: [UInt8] = []
        var borderB: [UInt8] = []
        let perimeterEstimate = max(4, 2 * (width + height))
        borderR.reserveCapacity(perimeterEstimate)
        borderG.reserveCapacity(perimeterEstimate)
        borderB.reserveCapacity(perimeterEstimate)

        for x in 0..<width {
            let topIdx = x * 4
            borderR.append(pixels[topIdx])
            borderG.append(pixels[topIdx + 1])
            borderB.append(pixels[topIdx + 2])

            if height > 1 {
                let bottomIdx = ((height - 1) * width + x) * 4
                borderR.append(pixels[bottomIdx])
                borderG.append(pixels[bottomIdx + 1])
                borderB.append(pixels[bottomIdx + 2])
            }
        }
        if height > 2 {
            for y in 1..<(height - 1) {
                let leftIdx = (y * width) * 4
                borderR.append(pixels[leftIdx])
                borderG.append(pixels[leftIdx + 1])
                borderB.append(pixels[leftIdx + 2])

                if width > 1 {
                    let rightIdx = (y * width + (width - 1)) * 4
                    borderR.append(pixels[rightIdx])
                    borderG.append(pixels[rightIdx + 1])
                    borderB.append(pixels[rightIdx + 2])
                }
            }
        }

        let bgR = Double(median(of: borderR))
        let bgG = Double(median(of: borderG))
        let bgB = Double(median(of: borderB))

        // 4-connected BFS starting from perimeter pixels matching the studio backdrop.
        var isBackground = [Bool](repeating: false, count: totalPixels)
        var queue = [Int]()
        queue.reserveCapacity(totalPixels / 2)

        @inline(__always)
        func distanceToBackdrop(_ pixelIndex: Int) -> Double {
            let offset = pixelIndex * 4
            let dr = Double(pixels[offset]) - bgR
            let dg = Double(pixels[offset + 1]) - bgG
            let db = Double(pixels[offset + 2]) - bgB
            return (dr * dr + dg * dg + db * db).squareRoot()
        }

        @inline(__always)
        func neighborDistance(_ a: Int, _ b: Int) -> Double {
            let oa = a * 4
            let ob = b * 4
            let dr = Double(pixels[oa]) - Double(pixels[ob])
            let dg = Double(pixels[oa + 1]) - Double(pixels[ob + 1])
            let db = Double(pixels[oa + 2]) - Double(pixels[ob + 2])
            return (dr * dr + dg * dg + db * db).squareRoot()
        }

        @inline(__always)
        func enqueueIfBackdropSeed(_ idx: Int) {
            if !isBackground[idx], distanceToBackdrop(idx) <= maxSeedDistance {
                isBackground[idx] = true
                queue.append(idx)
            }
        }

        for x in 0..<width {
            enqueueIfBackdropSeed(x)
            if height > 1 {
                enqueueIfBackdropSeed((height - 1) * width + x)
            }
        }
        if height > 2 {
            for y in 1..<(height - 1) {
                enqueueIfBackdropSeed(y * width)
                if width > 1 {
                    enqueueIfBackdropSeed(y * width + (width - 1))
                }
            }
        }

        let stepTolerance = max(10.0, softness)
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1

            let x = current % width
            let y = current / width

            if x > 0 {
                let next = current - 1
                if !isBackground[next] {
                    let dist = distanceToBackdrop(next)
                    if dist <= tolerance || (dist <= maxSeedDistance && neighborDistance(current, next) <= stepTolerance) {
                        isBackground[next] = true
                        queue.append(next)
                    }
                }
            }
            if x + 1 < width {
                let next = current + 1
                if !isBackground[next] {
                    let dist = distanceToBackdrop(next)
                    if dist <= tolerance || (dist <= maxSeedDistance && neighborDistance(current, next) <= stepTolerance) {
                        isBackground[next] = true
                        queue.append(next)
                    }
                }
            }
            if y > 0 {
                let next = current - width
                if !isBackground[next] {
                    let dist = distanceToBackdrop(next)
                    if dist <= tolerance || (dist <= maxSeedDistance && neighborDistance(current, next) <= stepTolerance) {
                        isBackground[next] = true
                        queue.append(next)
                    }
                }
            }
            if y + 1 < height {
                let next = current + width
                if !isBackground[next] {
                    let dist = distanceToBackdrop(next)
                    if dist <= tolerance || (dist <= maxSeedDistance && neighborDistance(current, next) <= stepTolerance) {
                        isBackground[next] = true
                        queue.append(next)
                    }
                }
            }
        }

        // Apply alpha mask with soft edge feathering on boundary foreground pixels blending into backdrop.
        var foregroundPixelCount = 0
        let featherCeiling = tolerance + softness * 2.0

        for y in 0..<height {
            let rowStart = y * width
            for x in 0..<width {
                let idx = rowStart + x
                let offset = idx * 4

                if isBackground[idx] {
                    pixels[offset] = 0
                    pixels[offset + 1] = 0
                    pixels[offset + 2] = 0
                    pixels[offset + 3] = 0
                    continue
                }

                var alphaFactor = 1.0
                if softness > 0.0 {
                    var touchesBackground = false
                    if x > 0 && isBackground[idx - 1] { touchesBackground = true }
                    else if x + 1 < width && isBackground[idx + 1] { touchesBackground = true }
                    else if y > 0 && isBackground[idx - width] { touchesBackground = true }
                    else if y + 1 < height && isBackground[idx + width] { touchesBackground = true }

                    if touchesBackground {
                        let dist = distanceToBackdrop(idx)
                        if dist < featherCeiling {
                            alphaFactor = min(1.0, max(0.0, (dist - tolerance) / max(1.0, softness * 2.0)))
                        }
                    }
                }

                if alphaFactor < 1.0 {
                    let origA = Double(pixels[offset + 3])
                    let newA = UInt8((origA * alphaFactor).rounded().clamped(to: 0.0...255.0))
                    pixels[offset] = UInt8((Double(pixels[offset]) * alphaFactor).rounded().clamped(to: 0.0...255.0))
                    pixels[offset + 1] = UInt8((Double(pixels[offset + 1]) * alphaFactor).rounded().clamped(to: 0.0...255.0))
                    pixels[offset + 2] = UInt8((Double(pixels[offset + 2]) * alphaFactor).rounded().clamped(to: 0.0...255.0))
                    pixels[offset + 3] = newA
                }

                if pixels[offset + 3] > 8 {
                    foregroundPixelCount += 1
                }
            }
        }

        guard foregroundPixelCount > 0 else {
            throw SubjectCutoutError.noForegroundDetected
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let result: CGImage? = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let outContext = CGContext(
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
            return outContext.makeImage()
        }
        guard let result else {
            throw SubjectCutoutError.imageCreationFailed
        }

        return result
    }

    // MARK: - Private Helpers

    private static func tryVisionCutout(cgImage: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            return nil
        }

        guard let maskBuffer = try? observation.generateScaledMaskForImage(
            forInstances: observation.allInstances,
            from: handler
        ) else {
            return nil
        }

        let sourceCI = CIImage(cgImage: cgImage)
        var maskCI = CIImage(cvPixelBuffer: maskBuffer)
        if maskCI.extent.size != sourceCI.extent.size,
           maskCI.extent.width > 0,
           maskCI.extent.height > 0
        {
            let scaleX = sourceCI.extent.width / maskCI.extent.width
            let scaleY = sourceCI.extent.height / maskCI.extent.height
            maskCI = maskCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }

        let blend = CIFilter.blendWithMask()
        blend.inputImage = sourceCI
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = maskCI

        guard let outputCI = blend.outputImage else {
            return nil
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ciContext = CIContext(options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
        ])
        return ciContext.createCGImage(outputCI, from: sourceCI.extent)
    }

    private static func renderRGBA(cgImage: CGImage) -> [UInt8]? {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        let ok: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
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
        return ok ? pixels : nil
    }

    private static func median(of values: [UInt8]) -> UInt8 {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
