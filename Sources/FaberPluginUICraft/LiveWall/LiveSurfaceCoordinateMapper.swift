#if canImport(AppKit)
import AppKit
#endif
import CoreGraphics
import Foundation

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
