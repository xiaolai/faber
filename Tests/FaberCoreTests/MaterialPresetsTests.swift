import CoreGraphics
import Foundation
import Testing
@testable import FaberCore

@Suite("MaterialPresets & IconProject Tests")
struct MaterialPresetsTests {
    @Test("All 6 starter material presets generate opaque 1024x1024 RGB backgrounds deterministically")
    func allStarterPresetsGenerateOpaque1024() throws {
        #expect(MaterialPresetID.allCases.count == 6)

        for preset in MaterialPresetID.allCases {
            let image = try MaterialPresets.generateImage(preset: preset, canvasSize: 1024)
            #expect(image.width == 1024)
            #expect(image.height == 1024)
            #expect(image.alphaInfo == .noneSkipLast)

            let png = try MaterialPresets.generatePNGData(preset: preset, canvasSize: 256)
            #expect(!png.isEmpty)
            #expect(LayerNormalizer.rasterDimensions(from: png) == CGSize(width: 256, height: 256))
        }

        // Determinism check for grained editorial paper
        let run1 = try MaterialPresets.generatePNGData(preset: .editorialPaper, canvasSize: 256)
        let run2 = try MaterialPresets.generatePNGData(preset: .editorialPaper, canvasSize: 256)
        #expect(run1 == run2)
    }

    @Test("Starter presets have distinct tonal signatures (obsidian dark, crispWhite bright, emeraldGlow green)")
    func starterPresetsHaveDistinctTones() throws {
        let obsidianRGB = try centerPixelRGB(of: MaterialPresets.generateImage(preset: .obsidian, canvasSize: 128))
        let crispWhiteRGB = try centerPixelRGB(of: MaterialPresets.generateImage(preset: .crispWhite, canvasSize: 128))
        let emeraldRGB = try centerPixelRGB(of: MaterialPresets.generateImage(preset: .emeraldGlow, canvasSize: 128))

        #expect(obsidianRGB.r < 0.25 && obsidianRGB.g < 0.25 && obsidianRGB.b < 0.25)
        #expect(crispWhiteRGB.r > 0.95 && crispWhiteRGB.g > 0.95 && crispWhiteRGB.b > 0.95)
        #expect(emeraldRGB.g > emeraldRGB.r && emeraldRGB.g > emeraldRGB.b)
    }

    @Test("SRGBColor formats and parses Apple icon.json srgb strings accurately")
    func srgbColorRoundTrip() throws {
        let formatted = SRGBColor.editorialPaperBase.appleSRGBString
        #expect(formatted == "srgb:0.96078,0.95686,0.93333,1.00000")

        let parsed = try #require(SRGBColor(appleSRGBString: formatted))
        #expect(abs(parsed.red - 0.96078) < 0.0001)
        #expect(abs(parsed.green - 0.95686) < 0.0001)
        #expect(abs(parsed.blue - 0.93333) < 0.0001)
        #expect(parsed.alpha == 1.0)
        #expect(SRGBColor(appleSRGBString: "invalid") == nil)
    }

    @Test("IconProject validates scale bounds, opacity, canvasSize, and asset path safety")
    func iconProjectValidation() {
        let badProject = IconProject(
            name: "  ",
            canvasSize: -10,
            background: .fullBleedImage(assetPath: "../bad.png"),
            foregroundLayers: [
                ForegroundLayer(name: "Bad", assetPath: "a/b.png", scale: 2.5, opacity: 1.5)
            ],
            targets: []
        )
        let issues = badProject.validate()
        #expect(issues.count >= 6)
    }

    @Test("GradientSpec renders linear and radial gradients and decodes legacy JSON without kind")
    func gradientLinearRadialAndLegacyDecode() throws {
        let start = SRGBColor(red: 0.95, green: 0.20, blue: 0.20)
        let end = SRGBColor(red: 0.10, green: 0.25, blue: 0.95)

        let linearImage = try MaterialPresets.generateGradientImage(
            spec: GradientSpec(startColor: start, endColor: end, angleDegrees: 0.0, kind: .linear),
            canvasSize: 128
        )
        let topRGB = try pixelRGB(x: 64, y: 4, of: linearImage)
        let bottomRGB = try pixelRGB(x: 64, y: 123, of: linearImage)
        #expect(topRGB.r > topRGB.b)
        #expect(bottomRGB.b > bottomRGB.r)

        let radialImage = try MaterialPresets.generateGradientImage(
            spec: GradientSpec(startColor: start, endColor: end, angleDegrees: 0.0, kind: .radial),
            canvasSize: 128
        )
        let centerRGB = try pixelRGB(x: 64, y: 64, of: radialImage)
        let cornerRGB = try pixelRGB(x: 2, y: 2, of: radialImage)
        #expect(centerRGB.r > centerRGB.b)
        #expect(cornerRGB.b > cornerRGB.r)

        // Legacy JSON missing `kind` defaults cleanly to `.linear`.
        let legacyJSON = #"{"startColor":{"red":1,"green":0,"blue":0,"alpha":1},"endColor":{"red":0,"green":0,"blue":1,"alpha":1},"angleDegrees":45}"#
        let decoded = try JSONDecoder().decode(GradientSpec.self, from: Data(legacyJSON.utf8))
        #expect(decoded.kind == .linear)
        #expect(decoded.angleDegrees == 45.0)
    }

    private func centerPixelRGB(of image: CGImage) throws -> (r: Double, g: Double, b: Double) {
        try pixelRGB(x: image.width / 2, y: image.height / 2, of: image)
    }

    private func pixelRGB(x: Int, y: Int, of image: CGImage) throws -> (r: Double, g: Double, b: Double) {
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
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let offset = (y * w + x) * 4
        return (
            Double(pixels[offset]) / 255.0,
            Double(pixels[offset + 1]) / 255.0,
            Double(pixels[offset + 2]) / 255.0
        )
    }
}
