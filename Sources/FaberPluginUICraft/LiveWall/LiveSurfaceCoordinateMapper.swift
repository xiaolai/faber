#if canImport(AppKit)
import AppKit
#endif
import CoreGraphics
import FaberRuntime
import Foundation

/// Result of mapping a pointer click inside a card to native captured PNG pixel coordinates.
struct LiveMappedTap: Equatable, Sendable {
    let pixelX: Int
    let pixelY: Int
    let normalizedImagePoint: LiveNormalizedPoint
    let normalizedContainerPoint: LiveNormalizedPoint
}

/// Deterministic coordinate mapping from SwiftUI card container space -> aspect-fit image rect -> native PNG pixels.
enum LiveSurfaceCoordinateMapper {
    /// Computes the exact aspect-fit rectangle of `imageSize` inside `containerSize`.
    static func aspectFitRect(containerSize: CGSize, imageSize: CGSize) -> CGRect {
        guard containerSize.width > 0,
              containerSize.height > 0,
              imageSize.width > 0,
              imageSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let fittedWidth = imageSize.width * scale
        let fittedHeight = imageSize.height * scale
        let originX = (containerSize.width - fittedWidth) / 2.0
        let originY = (containerSize.height - fittedHeight) / 2.0
        return CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight)
    }

    /// Maps `point` inside `containerSize` into native pixel coordinates of `imagePixelSize`.
    /// Returns `nil` when `point` lands in letterbox margins outside the aspect-fit image rect.
    static func mapTap(
        point: CGPoint,
        containerSize: CGSize,
        imagePixelSize: CGSize,
        displayAspectSize: CGSize? = nil
    ) -> LiveMappedTap? {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0 else { return nil }
        let aspectSize = (displayAspectSize.map { $0.width > 0 && $0.height > 0 } == true)
            ? displayAspectSize!
            : imagePixelSize
        let fitted = aspectFitRect(containerSize: containerSize, imageSize: aspectSize)
        guard fitted.width > 0, fitted.height > 0, fitted.contains(point) else {
            return nil
        }

        let normX = min(max(Double((point.x - fitted.minX) / fitted.width), 0), 1)
        let normY = min(max(Double((point.y - fitted.minY) / fitted.height), 0), 1)

        let maxPixelX = max(Int(imagePixelSize.width.rounded()) - 1, 0)
        let maxPixelY = max(Int(imagePixelSize.height.rounded()) - 1, 0)
        let pixelX = min(max(Int((normX * Double(imagePixelSize.width)).rounded()), 0), maxPixelX)
        let pixelY = min(max(Int((normY * Double(imagePixelSize.height)).rounded()), 0), maxPixelY)

        let containerNormX = min(max(Double(point.x / containerSize.width), 0), 1)
        let containerNormY = min(max(Double(point.y / containerSize.height), 0), 1)

        return LiveMappedTap(
            pixelX: pixelX,
            pixelY: pixelY,
            normalizedImagePoint: LiveNormalizedPoint(x: normX, y: normY),
            normalizedContainerPoint: LiveNormalizedPoint(x: containerNormX, y: containerNormY)
        )
    }

    #if canImport(AppKit)
    /// Extracts exact native pixel dimensions from an `NSImage` (unaffected by PNG DPI metadata).
    static func nativePixelSize(of image: NSImage) -> CGSize? {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first,
           rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           cgImage.width > 0, cgImage.height > 0 {
            return CGSize(width: cgImage.width, height: cgImage.height)
        }
        if image.size.width > 0, image.size.height > 0 {
            return image.size
        }
        return nil
    }
    #endif
}
