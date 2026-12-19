import FaberRust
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
        return faber_icon_transparent_v1(rgba, rgba.count, transparentPixelThreshold, minimumTransparentFraction)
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
        let source = faber_icon_cutout_source_v1(alreadyHasTransparency(cgImage), preferVision, false)
        if source == 1 {
            let trimmed = try LayerNormalizer.trimForegroundToSquare(
                cgImage: cgImage,
                alphaThreshold: alphaThreshold,
                canvasSize: canvasSize
            )
            return SubjectCutoutResult(image: trimmed, method: .preservedTransparency)
        }

        // Primary on-device Apple Vision segmentation path.
        if source == 2, let visionCutout = tryVisionCutout(cgImage: cgImage) {
            if faber_icon_cutout_source_v1(false, preferVision, alreadyHasTransparency(visionCutout)) == 3,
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
        guard faber_icon_layer_v1(width, height, 1, false).error == 0 else {
            throw SubjectCutoutError.invalidSourceImage
        }

        guard var pixels = renderRGBA(cgImage: cgImage) else {
            throw SubjectCutoutError.contextCreationFailed
        }

        guard pixels.withUnsafeMutableBufferPointer({
            faber_icon_flood_v1($0.baseAddress, $0.count, width, height, colorTolerance, edgeSoftness)
        }) else { throw SubjectCutoutError.noForegroundDetected }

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
}
