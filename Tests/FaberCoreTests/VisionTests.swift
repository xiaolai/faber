import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Vision Cutout & Texture Sampler Tests")
struct VisionTests {
    @Test("Transparent PNG fast-path preserves alpha and trims 100% edge-to-edge")
    func transparentFastPathPreservesAlphaAndTrimsEdgeToEdge() throws {
        // 512x512 transparent canvas with an off-center 160x80 crimson pill subject.
        let source = try makeRGBAImage(width: 512, height: 512) { ctx in
            ctx.setFillColor(red: 0.85, green: 0.15, blue: 0.25, alpha: 1.0)
            ctx.fill(CGRect(x: 200, y: 120, width: 160, height: 80))
        }

        #expect(SubjectCutoutEngine.alreadyHasTransparency(source))

        let result = try SubjectCutoutEngine.extractForeground(
            from: source,
            canvasSize: 1024
        )

        #expect(result.method == .preservedTransparency)
        #expect(result.image.width == 1024)
        #expect(result.image.height == 1024)

        let bounds = try opaqueBoundingBox(of: result.image, alphaThreshold: 8)
        #expect(Int(bounds.width) == 1024)
        #expect(max(Int(bounds.width), Int(bounds.height)) == 1024)
        #expect(abs(Int(bounds.height) - 512) <= 2)

        // Corners outside the horizontal band remain transparent.
        let topLeft = try samplePixel(of: result.image, x: 4, y: 4)
        #expect(topLeft.a == 0)

        // Center pixel preserves the opaque crimson foreground.
        let center = try samplePixel(of: result.image, x: 512, y: 512)
        #expect(center.a == 255)
        #expect(center.r > 180)
        #expect(center.g < 80)
    }

    @Test("Opaque studio-backdrop synthetic image lifts foreground with transparent corners and opaque center")
    func opaqueStudioBackdropCutout() throws {
        // Opaque warm studio paper (246, 240, 228) with a centered deep-indigo circle (radius 110).
        let source = try makeOpaqueRGBImage(width: 512, height: 512) { ctx in
            ctx.setFillColor(red: 246.0 / 255.0, green: 240.0 / 255.0, blue: 228.0 / 255.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 512, height: 512))

            ctx.setFillColor(red: 28.0 / 255.0, green: 52.0 / 255.0, blue: 168.0 / 255.0, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 146, y: 146, width: 220, height: 220))
        }

        #expect(!SubjectCutoutEngine.alreadyHasTransparency(source))

        let result = try SubjectCutoutEngine.extractForeground(
            from: source,
            canvasSize: 512
        )

        #expect(result.method == .visionForegroundInstanceMask || result.method == .borderDistanceFloodFill)
        #expect(result.image.width == 512)
        #expect(result.image.height == 512)

        // All four corners of the circular subject's bounding square must be transparent.
        for (cx, cy) in [(4, 4), (507, 4), (4, 507), (507, 507)] {
            let corner = try samplePixel(of: result.image, x: cx, y: cy)
            #expect(corner.a == 0)
        }

        // Center must be solidly opaque indigo.
        let center = try samplePixel(of: result.image, x: 256, y: 256)
        #expect(center.a == 255)
        #expect(center.b > 130)
        #expect(center.r < 70)

        // Subject must be trimmed edge-to-edge to 100% longer-axis fill.
        let bounds = try opaqueBoundingBox(of: result.image, alphaThreshold: 8)
        #expect(max(Int(bounds.width), Int(bounds.height)) == 512)
    }

    @Test("Deterministic border-distance flood fill separates flat studio subject cleanly")
    func deterministicBorderDistanceFallback() throws {
        let source = try makeOpaqueRGBImage(width: 256, height: 256) { ctx in
            ctx.setFillColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 256))

            // Centered coral diamond/square subject
            ctx.setFillColor(red: 0.90, green: 0.25, blue: 0.20, alpha: 1.0)
            ctx.fill(CGRect(x: 78, y: 98, width: 100, height: 60))
        }

        let result = try SubjectCutoutEngine.extractForeground(
            from: source,
            canvasSize: 256,
            preferVision: false
        )

        #expect(result.method == .borderDistanceFloodFill)
        let topCorner = try samplePixel(of: result.image, x: 2, y: 2)
        #expect(topCorner.a == 0)

        let center = try samplePixel(of: result.image, x: 128, y: 128)
        #expect(center.a == 255)
        #expect(center.r > 200)

        let bounds = try opaqueBoundingBox(of: result.image, alphaThreshold: 8)
        #expect(Int(bounds.width) == 256)
    }

    @Test("Uniform solid image throws noForegroundDetected on border-distance cutout")
    func uniformImageThrowsNoForeground() throws {
        let solid = try makeOpaqueRGBImage(width: 128, height: 128) { ctx in
            ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        }

        #expect(throws: SubjectCutoutError.noForegroundDetected) {
            _ = try SubjectCutoutEngine.extractForegroundByBorderDistance(from: solid)
        }
    }

    @Test("BackgroundTextureSampler synthesizes opaque 1024x1024 cream texture with zero green ghosting")
    func textureSamplerEliminatesGreenCenterGhosting() throws {
        // Warm cream paper backdrop: RGB (248, 240, 224)
        let creamR = 248.0
        let creamG = 240.0
        let creamB = 224.0

        // Synthetic studio icon: warm cream paper with a bright neon-green circle in the center.
        let referenceIcon = try makeOpaqueRGBImage(width: 512, height: 512) { ctx in
            ctx.setFillColor(red: creamR / 255.0, green: creamG / 255.0, blue: creamB / 255.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 512, height: 512))

            // Bright green foreground circle occupying center ~55% of icon
            ctx.setFillColor(red: 12.0 / 255.0, green: 235.0 / 255.0, blue: 45.0 / 255.0, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 116, y: 116, width: 280, height: 280))
        }

        let texture = try BackgroundTextureSampler.sampleFullBleedTexture(
            from: referenceIcon,
            canvasSize: 1024,
            grainStrength: 1.0
        )

        #expect(texture.width == 1024)
        #expect(texture.height == 1024)
        #expect(texture.alphaInfo == .noneSkipLast)

        // Average a 64x64 patch right in the dead center where the bright green circle used to be.
        let centerAvg = try averageRGB(of: texture, rect: CGRect(x: 480, y: 480, width: 64, height: 64))
        let cornerAvg = try averageRGB(of: texture, rect: CGRect(x: 16, y: 16, width: 64, height: 64))

        // Center must match warm cream paper closely (zero green ghosting!).
        #expect(abs(centerAvg.r - creamR) < 6.0)
        #expect(abs(centerAvg.g - creamG) < 6.0)
        #expect(abs(centerAvg.b - creamB) < 6.0)

        // In warm cream, R > G > B — if green leaked in, G would dominate R and B would plummet.
        #expect(centerAvg.r > centerAvg.g)
        #expect(centerAvg.g > centerAvg.b)

        // Center and perimeter must agree seamlessly.
        #expect(centerAvg.distance(to: cornerAvg) < 5.0)
    }

    @Test("BackgroundTextureSampler preserves vertical gradient and ignores transparent squircle corners")
    func textureSamplerPreservesGradientAndIgnoresSquircleCorners() throws {
        // 256x256 icon with transparent outer corners (simulating a baked squircle),
        // a top-to-bottom sky gradient, and a bright red center subject.
        let reference = try makeRGBAImage(width: 256, height: 256) { ctx in
            let squirclePath = CGPath(
                roundedRect: CGRect(x: 0, y: 0, width: 256, height: 256),
                cornerWidth: 56,
                cornerHeight: 56,
                transform: nil
            )
            ctx.saveGState()
            ctx.addPath(squirclePath)
            ctx.clip()

            // Note: CoreGraphics y=0 is bottom, y=256 is top.
            // Draw top (high y) = light sky (210, 232, 250), bottom (low y) = deeper blue (60, 110, 190).
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let colors = [
                CGColor(colorSpace: space, components: [60 / 255, 110 / 255, 190 / 255, 1])!,
                CGColor(colorSpace: space, components: [210 / 255, 232 / 255, 250 / 255, 1])!,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 128, y: 0),
                    end: CGPoint(x: 128, y: 256),
                    options: []
                )
            }

            // Bright red center subject that must be completely excluded from texture synthesis.
            ctx.setFillColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1.0)
            ctx.fillEllipse(in: CGRect(x: 68, y: 68, width: 120, height: 120))
            ctx.restoreGState()
        }

        let texture = try BackgroundTextureSampler.sampleFullBleedTexture(
            from: reference,
            canvasSize: 512,
            grainStrength: 0.0
        )

        #expect(texture.width == 512)
        #expect(texture.height == 512)
        #expect(texture.alphaInfo == .noneSkipLast)

        // Pixel rows in bitmap buffer: row 0 is visual top, row 511 is visual bottom.
        let topStrip = try averageRGB(of: texture, rect: CGRect(x: 200, y: 12, width: 64, height: 24))
        let bottomStrip = try averageRGB(of: texture, rect: CGRect(x: 200, y: 476, width: 64, height: 24))
        let centerPatch = try averageRGB(of: texture, rect: CGRect(x: 224, y: 224, width: 64, height: 64))

        // Top must be brighter than bottom (gradient preserved).
        #expect(topStrip.r > bottomStrip.r + 80.0)
        #expect(topStrip.g > bottomStrip.g + 60.0)

        // Center must be blue-dominant (zero red subject ghosting!).
        #expect(centerPatch.b > centerPatch.r + 40.0)
    }

    @Test("BackgroundTextureSampler rejects invalid canvas sizes")
    func textureSamplerRejectsInvalidCanvasSize() throws {
        let source = try makeOpaqueRGBImage(width: 64, height: 64) { ctx in
            ctx.setFillColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }

        #expect(throws: BackgroundTextureSamplerError.invalidCanvasSize(0)) {
            _ = try BackgroundTextureSampler.sampleFullBleedTexture(from: source, canvasSize: 0)
        }
    }

    // MARK: - Helpers

    private func makeRGBAImage(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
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

    private func makeOpaqueRGBImage(width: Int, height: Int, draw: (CGContext) -> Void) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        draw(ctx)
        return try #require(ctx.makeImage())
    }

    private func decodeRGBA(of image: CGImage) throws -> [UInt8] {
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
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return pixels
    }

    private func samplePixel(of image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let pixels = try decodeRGBA(of: image)
        let idx = (y * image.width + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2], pixels[idx + 3])
    }

    private func averageRGB(of image: CGImage, rect: CGRect) throws -> RGBSample {
        let pixels = try decodeRGBA(of: image)
        let w = image.width
        let minX = max(0, Int(rect.minX))
        let maxX = min(w, Int(rect.maxX))
        let minY = max(0, Int(rect.minY))
        let maxY = min(image.height, Int(rect.maxY))

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var count = 0
        for y in minY..<maxY {
            for x in minX..<maxX {
                let idx = (y * w + x) * 4
                sumR += Double(pixels[idx])
                sumG += Double(pixels[idx + 1])
                sumB += Double(pixels[idx + 2])
                count += 1
            }
        }
        let inv = 1.0 / Double(max(1, count))
        return RGBSample(r: sumR * inv, g: sumG * inv, b: sumB * inv)
    }

    private func opaqueBoundingBox(of image: CGImage, alphaThreshold: UInt8) throws -> CGRect {
        let pixels = try decodeRGBA(of: image)
        let w = image.width
        let h = image.height
        var minX = w
        var minY = h
        var maxX = -1
        var maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                if pixels[(y * w + x) * 4 + 3] > alphaThreshold {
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
