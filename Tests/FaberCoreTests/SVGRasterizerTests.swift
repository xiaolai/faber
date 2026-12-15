import CoreGraphics
import Foundation
import Testing
@testable import FaberCore

@Suite("SVGRasterizer & SVG Pipeline")
struct SVGRasterizerTests {
    private static let sampleSVG = """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
      <defs>
        <linearGradient id="g" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="#1F293B"/>
          <stop offset="100%" stop-color="#0D121C"/>
        </linearGradient>
      </defs>
      <line x1="200" y1="512" x2="824" y2="512" stroke="#243247" stroke-width="10"/>
      <circle cx="512" cy="512" r="300" fill="none" stroke="url(#g)" stroke-width="24"/>
      <circle cx="512" cy="512" r="60" fill="#1860D8"/>
    </svg>
    """

    @Test("SVGRasterizer renders vector SVG to exact canvasSize with non-empty alpha")
    func rasterizesValidSVG() throws {
        let data = Data(Self.sampleSVG.utf8)
        let image = try SVGRasterizer.rasterize(data: data, canvasSize: 512)
        #expect(image.width == 512)
        #expect(image.height == 512)

        // Verify center pixel is solid cobalt (#1860D8) and corner pixel is transparent.
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: 512 * 512 * 4)
        let ctx = CGContext(
            data: &pixels,
            width: 512,
            height: 512,
            bitsPerComponent: 8,
            bytesPerRow: 512 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 512, height: 512))

        // Corner (0, 0) must be transparent.
        #expect(pixels[3] == 0)

        // Center (256, 256) must be opaque blue-dominant.
        let centerIdx = (256 * 512 + 256) * 4
        #expect(pixels[centerIdx + 3] == 255)
        #expect(pixels[centerIdx + 2] > 180)
        #expect(pixels[centerIdx] < 60)
    }

    @Test("LayerNormalizer.cgImage transparently decodes SVG payloads")
    func layerNormalizerDecodesSVG() throws {
        let data = Data(Self.sampleSVG.utf8)
        let image = try LayerNormalizer.cgImage(from: data, canvasSize: 256)
        #expect(image.width == 256)
        #expect(image.height == 256)
    }

    @Test("IconCompositor composites SVG foreground layer without error")
    func compositorSupportsSVGForeground() throws {
        let data = Data(Self.sampleSVG.utf8)
        let project = IconProject(
            name: "FaberSVGTest",
            bundleIdentifier: "com.lixiaolai.faber.test",
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: [
                ForegroundLayer(
                    name: "Template",
                    assetPath: "FaberIconTemplate.svg",
                    scale: 0.84
                )
            ]
        )
        let dockImage = try IconCompositor.renderMacOSDockComposite(
            project: project,
            assets: ["FaberIconTemplate.svg": data],
            appearance: .defaultLight,
            canvasSize: 512
        )
        #expect(dockImage.width == 512)
        #expect(dockImage.height == 512)
    }

    @Test("SVGRasterizer rejects malformed XML")
    func rejectsMalformedSVG() {
        let bad = Data("<not-svg>broken".utf8)
        #expect(throws: LayerNormalizerError.imageDecodingFailed) {
            _ = try SVGRasterizer.rasterize(data: bad, canvasSize: 256)
        }
    }
}
