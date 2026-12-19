import FaberRust
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Errors thrown during foreground/background image normalization and PNG encoding.
public enum LayerNormalizerError: Error, Equatable, LocalizedError, Sendable {
    case invalidCanvasSize(Int)
    case invalidSourceImage
    case emptyForeground
    case contextCreationFailed
    case imageCreationFailed
    case pngEncodingFailed
    case imageDecodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidCanvasSize(let size):
            return "Canvas size must be positive (got \(size))."
        case .invalidSourceImage:
            return "Source image has invalid or zero dimensions."
        case .emptyForeground:
            return "Foreground image contains no pixels above the alpha threshold."
        case .contextCreationFailed:
            return "Failed to allocate CoreGraphics bitmap context."
        case .imageCreationFailed:
            return "Failed to materialize normalized CGImage."
        case .pngEncodingFailed:
            return "Failed to encode CGImage as PNG data."
        case .imageDecodingFailed:
            return "Failed to decode image data."
        }
    }
}

/// Canonical CoreGraphics layer normalizer for Apple `.icon` foreground and background artwork.
public enum LayerNormalizer {
    /// Tightly trims transparent outer margins around a foreground subject (`alpha > alphaThreshold`)
    /// and centers it inside a transparent `canvasSize × canvasSize` square so `max(w, h) == canvasSize`.
    ///
    /// With zero wasted margin, a layer scale of `X` literally equals `X * 100%` of the icon width.
    public static func trimForegroundToSquare(
        cgImage: CGImage,
        alphaThreshold: UInt8 = 8,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        let srcWidth = cgImage.width
        let srcHeight = cgImage.height
        let plan = faber_icon_layer_v1(srcWidth, srcHeight, Int64(canvasSize), false)
        if plan.error == 1 { throw LayerNormalizerError.invalidCanvasSize(canvasSize) }
        if plan.error != 0 { throw LayerNormalizerError.invalidSourceImage }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bytesPerPixel = 4
        let (bytesPerRow, rowOverflow) = srcWidth.multipliedReportingOverflow(by: bytesPerPixel)
        let (totalBytes, totalOverflow) = srcHeight.multipliedReportingOverflow(by: bytesPerRow)
        guard !rowOverflow, !totalOverflow else {
            throw LayerNormalizerError.invalidSourceImage
        }
        var pixels = [UInt8](repeating: 0, count: totalBytes)

        let (cropRect, normalizedSource): (CGRect, CGImage) = try pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let readContext = CGContext(
                      data: baseAddress,
                      width: srcWidth,
                      height: srcHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                throw LayerNormalizerError.contextCreationFailed
            }

            readContext.clear(CGRect(x: 0, y: 0, width: srcWidth, height: srcHeight))
            readContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcWidth, height: srcHeight))

            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let ink = faber_icon_ink_v1(bytes.baseAddress, bytes.count, srcWidth, srcHeight, alphaThreshold)
            guard ink.w > 0 else { throw LayerNormalizerError.emptyForeground }
            let rect = CGRect(x: ink.x, y: ink.y, width: ink.w, height: ink.h)
            guard let img = readContext.makeImage() else {
                throw LayerNormalizerError.imageCreationFailed
            }
            return (rect, img)
        }

        let cropWidth = Int(cropRect.width)
        let cropHeight = Int(cropRect.height)

        guard let cropped = normalizedSource.cropping(to: cropRect) else {
            throw LayerNormalizerError.imageCreationFailed
        }

        let fit = faber_icon_layer_v1(cropWidth, cropHeight, Int64(canvasSize), false)
        guard let outContext = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * bytesPerPixel,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        outContext.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
        outContext.interpolationQuality = .high
        outContext.draw(
            cropped,
            in: CGRect(x: fit.x, y: fit.y, width: fit.w, height: fit.h)
        )

        guard let result = outContext.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return result
    }

    /// Center-crops (aspect-fill) and scales a background image to an opaque `canvasSize × canvasSize`
    /// RGB `CGImage` (`CGImageAlphaInfo.noneSkipLast`, `alpha = 1.0`).
    public static func normalizeFullBleedBackground(
        cgImage: CGImage,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        let srcWidth = cgImage.width
        let srcHeight = cgImage.height
        let plan = faber_icon_layer_v1(srcWidth, srcHeight, Int64(canvasSize), true)
        if plan.error == 1 { throw LayerNormalizerError.invalidCanvasSize(canvasSize) }
        if plan.error != 0 { throw LayerNormalizerError.invalidSourceImage }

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
            throw LayerNormalizerError.contextCreationFailed
        }

        let target = Double(canvasSize)
        // Fill opaque white backdrop first in case source has transparent pixels.
        context.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: target, height: target))

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: plan.x, y: plan.y, width: plan.w, height: plan.h))
        guard let result = context.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return result
    }

    /// Encodes a `CGImage` to lossless PNG `Data` using ImageIO.
    public static func pngData(from cgImage: CGImage) throws -> Data {
        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw LayerNormalizerError.pngEncodingFailed
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw LayerNormalizerError.pngEncodingFailed
        }
        return mutableData as Data
    }

    /// Decodes a `CGImage` from PNG/JPEG/HEIC/TIFF `Data` using ImageIO, or rasterizes
    /// validated SVG `Data` natively at `canvasSize × canvasSize` via `SVGRasterizer`.
    public static func cgImage(
        from data: Data,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        if SafeFileIO.isValidSVGData(data) {
            return try SVGRasterizer.rasterize(data: data, canvasSize: canvasSize)
        }
        throw LayerNormalizerError.imageDecodingFailed
    }

    /// Returns the pixel dimensions of raster image `Data` without full decoding, or `nil` for non-raster formats (e.g. SVG).
    public static func rasterDimensions(from data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = props[kCGImagePropertyPixelHeight] as? NSNumber
        else {
            return nil
        }
        return CGSize(width: width.doubleValue, height: height.doubleValue)
    }
}
