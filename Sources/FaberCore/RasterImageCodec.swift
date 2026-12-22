import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Shared errors thrown during image normalization, SVG rasterization, and PNG encoding/decoding.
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

/// Pure host-level raster/SVG decode & PNG encode helpers shared by `FaberCore`,
/// `FaberDaemonCore`, and first-party plugins (zero dependency on `FaberPluginIconStudio`).
public enum RasterImageCodec {
    public static let defaultCanvasSize = 1024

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
        canvasSize: Int = defaultCanvasSize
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
