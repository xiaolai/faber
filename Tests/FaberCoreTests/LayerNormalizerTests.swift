import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("LayerNormalizer Tests")
struct LayerNormalizerTests {
    @Test("trimForegroundToSquare trims outer transparency and fills 100% of longer horizontal axis")
    func trimsHorizontalForegroundExactFill() throws {
        // 500x500 transparent canvas with a 120x60 off-center opaque rect + faint alpha<=8 noise
        let source = try makeCanvas(width: 500, height: 500) { ctx in
            // Faint noise pixel with alpha = 5/255 (must be ignored when threshold = 8)
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 5.0 / 255.0)
            ctx.fill(CGRect(x: 10, y: 10, width: 20, height: 20))

            // Real foreground subject: 120x60 at (210, 140)
            ctx.setFillColor(red: 0.1, green: 0.5, blue: 0.9, alpha: 1.0)
            ctx.fill(CGRect(x: 210, y: 140, width: 120, height: 60))
        }

        let normalized = try LayerNormalizer.trimForegroundToSquare(
            cgImage: source,
            alphaThreshold: 8,
            canvasSize: 1024
        )

        #expect(normalized.width == 1024)
        #expect(normalized.height == 1024)

        let bounds = try opaqueBoundingBox(of: normalized, alphaThreshold: 8)
        let boxWidth = Int(bounds.width)
        let boxHeight = Int(bounds.height)

        #expect(max(boxWidth, boxHeight) == 1024)
        #expect(boxWidth == 1024)
        #expect(abs(boxHeight - 512) <= 2)
        // Vertically centered around y = 256...768
        #expect(abs(bounds.minY - 256.0) <= 2.0)
    }

    @Test("trimForegroundToSquare fills 100% of longer vertical axis for tall subjects")
    func trimsVerticalForegroundExactFill() throws {
        let source = try makeCanvas(width: 400, height: 400) { ctx in
            ctx.setFillColor(red: 0.9, green: 0.2, blue: 0.3, alpha: 1.0)
            ctx.fill(CGRect(x: 40, y: 80, width: 60, height: 180))
        }

        let normalized = try LayerNormalizer.trimForegroundToSquare(
            cgImage: source,
            alphaThreshold: 8,
            canvasSize: 512
        )

        #expect(normalized.width == 512)
        #expect(normalized.height == 512)

        let bounds = try opaqueBoundingBox(of: normalized, alphaThreshold: 8)
        #expect(Int(bounds.height) == 512)
        #expect(abs(Int(bounds.width) - 171) <= 2)
    }

    @Test("trimForegroundToSquare throws on fully transparent image and invalid canvas size")
    func trimRejectsEmptyAndInvalidSize() throws {
        let empty = try makeCanvas(width: 128, height: 128) { _ in }
        #expect(throws: LayerNormalizerError.emptyForeground) {
            _ = try LayerNormalizer.trimForegroundToSquare(cgImage: empty, alphaThreshold: 8, canvasSize: 1024)
        }
        #expect(throws: LayerNormalizerError.invalidCanvasSize(0)) {
            _ = try LayerNormalizer.trimForegroundToSquare(cgImage: empty, alphaThreshold: 8, canvasSize: 0)
        }
    }

    @Test("normalizeFullBleedBackground center-crops non-square source to opaque 1024x1024 RGB")
    func normalizesFullBleedBackgroundOpaque() throws {
        let wideSource = try makeCanvas(width: 1600, height: 900) { ctx in
            ctx.setFillColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 0.6)
            ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        }

        let normalized = try LayerNormalizer.normalizeFullBleedBackground(
            cgImage: wideSource,
            canvasSize: 1024
        )

        #expect(normalized.width == 1024)
        #expect(normalized.height == 1024)
        #expect(normalized.alphaInfo == .noneSkipLast)

        let png = try LayerNormalizer.pngData(from: normalized)
        let dims = LayerNormalizer.rasterDimensions(from: png)
        #expect(dims == CGSize(width: 1024, height: 1024))
    }

    // MARK: - Helpers

    private func makeCanvas(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        draw(ctx)
        return try #require(ctx.makeImage())
    }

    private func opaqueBoundingBox(of image: CGImage, alphaThreshold: UInt8) throws -> CGRect {
        let w = image.width
        let h = image.height
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let a = pixels[(y * w + x) * 4 + 3]
                if a > alphaThreshold {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}
