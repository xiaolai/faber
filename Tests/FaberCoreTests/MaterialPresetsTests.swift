import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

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

    @Test("Legacy v1 faber.json decodes with nil backgroundTexture and re-encodes without new keys")
    func legacyProjectDecodesAndOmitsNewTextureKeys() throws {
        #expect(IconProject.currentSchemaVersion == 1)
        let legacyProjectJSON = """
        {
          "schemaVersion": 1,
          "name": "LegacyApp",
          "canvasSize": 256,
          "background": { "proceduralMaterial": { "_0": "editorial-paper" } },
          "foregroundLayers": [],
          "appearanceBackgrounds": [],
          "targets": ["apple"]
        }
        """
        let decoded = try JSONDecoder().decode(IconProject.self, from: Data(legacyProjectJSON.utf8))
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.backgroundTexture == nil)
        #expect(decoded.appearanceBackgroundTextures == nil)

        let reencoded = try JSONEncoder().encode(decoded)
        let dict = try #require(try JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        #expect(dict["backgroundTexture"] == nil)
        #expect(dict["appearanceBackgroundTextures"] == nil)
    }

    @Test("renderBackground at intensity 0.0 is byte-for-byte identical to base gradient")
    func textureIntensityZeroIsExactIdentity() throws {
        let gradient = GradientSpec(
            startColor: SRGBColor(red: 0.176, green: 0.549, blue: 1.000),
            endColor: SRGBColor(red: 0.039, green: 0.239, blue: 0.569),
            angleDegrees: 45.0,
            kind: .linear
        )
        let base = try MaterialPresets.generateGradientImage(spec: gradient, canvasSize: 256)
        let withZero = try MaterialPresets.renderBackground(
            spec: .gradient(gradient),
            texture: BackgroundTextureSpec(kind: .paperGrain, intensity: 0.0),
            assets: [:],
            canvasSize: 256
        )
        #expect(try rgbaBytes(of: base) == rgbaBytes(of: withZero))
    }

    @Test("Paper grain and brushed titanium modify light sapphire and dark obsidian gradients while preserving hue")
    func textureModifiesLightAndDarkGradientsWithoutWashout() throws {
        let sapphire = GradientSpec(
            startColor: SRGBColor(red: 0.176, green: 0.549, blue: 1.000),
            endColor: SRGBColor(red: 0.039, green: 0.239, blue: 0.569),
            angleDegrees: 45.0,
            kind: .linear
        )
        let obsidian = GradientSpec(
            startColor: SRGBColor(red: 0.165, green: 0.184, blue: 0.239),
            endColor: SRGBColor(red: 0.035, green: 0.043, blue: 0.063),
            angleDegrees: 0.0,
            kind: .linear
        )

        for (label, spec, isLightBlue) in [("sapphire", sapphire, true), ("obsidian", obsidian, false)] {
            let base = try MaterialPresets.generateGradientImage(spec: spec, canvasSize: 256)
            let baseBytes = try rgbaBytes(of: base)

            for kind in [BackgroundTextureKind.paperGrain, .brushedTitanium] {
                let textured = try MaterialPresets.renderBackground(
                    spec: .gradient(spec),
                    texture: BackgroundTextureSpec(kind: kind, intensity: 0.5),
                    assets: [:],
                    canvasSize: 256
                )
                let texBytes = try rgbaBytes(of: textured)
                let diff = meanAbsRGBDiff(baseBytes, texBytes)
                #expect(diff > 0.15, "Expected visible grain variance for \(label) + \(kind.rawValue), got \(diff)")

                let topLeft = try pixelRGB(x: 8, y: 8, of: textured)
                let bottomRight = try pixelRGB(x: 247, y: 247, of: textured)
                if isLightBlue {
                    #expect(topLeft.b > topLeft.r + 0.25, "Sapphire top-left should remain dominant blue")
                    #expect(bottomRight.b > bottomRight.r + 0.15, "Sapphire bottom-right should remain dominant blue")
                } else {
                    #expect(topLeft.r < 0.35 && topLeft.g < 0.35 && topLeft.b < 0.40, "Obsidian must not wash out to gray/white")
                    #expect(bottomRight.r < 0.20 && bottomRight.g < 0.20 && bottomRight.b < 0.25, "Obsidian shadow must stay dark")
                }
            }
        }
    }

    @Test("renderBackground produces deterministic SHA-256 pixel digest across repeated renders")
    func textureRenderIsDeterministic() throws {
        let gradient = GradientSpec(
            startColor: SRGBColor(red: 0.176, green: 0.549, blue: 1.000),
            endColor: SRGBColor(red: 0.039, green: 0.239, blue: 0.569),
            angleDegrees: 45.0,
            kind: .linear
        )
        let texture = BackgroundTextureSpec(kind: .brushedTitanium, intensity: 0.55)
        let first = try MaterialPresets.renderBackground(spec: .gradient(gradient), texture: texture, assets: [:], canvasSize: 256)
        let second = try MaterialPresets.renderBackground(spec: .gradient(gradient), texture: texture, assets: [:], canvasSize: 256)
        let digest1 = sha256Hex(try rgbaBytes(of: first))
        let digest2 = sha256Hex(try rgbaBytes(of: second))
        #expect(digest1 == digest2)
    }

    @Test("IconProject validation fails closed for invalid texture intensity and unsafe or missing custom image")
    func textureValidationFailsClosed() {
        for badIntensity in [-0.1, 1.2, Double.nan] {
            var project = IconProject(name: "BadTex")
            project.backgroundTexture = BackgroundTextureSpec(kind: .paperGrain, intensity: badIntensity)
            #expect(project.validate().contains { $0.contains("backgroundTexture.intensity") })
        }

        var missingAsset = IconProject(name: "MissingOverlay")
        missingAsset.backgroundTexture = BackgroundTextureSpec(kind: .customImage, intensity: 0.5, assetPath: nil)
        #expect(missingAsset.validate().contains { $0.contains("assetPath") })

        var unsafeAsset = IconProject(name: "UnsafeOverlay")
        unsafeAsset.appearanceBackgroundTextures = [
            .dark: BackgroundTextureSpec(kind: .customImage, intensity: 0.5, assetPath: "../evil.png")
        ]
        #expect(unsafeAsset.validate().contains { $0.contains("appearanceBackgroundTextures.dark") })
    }

    @Test("Double-grain prevention skips built-in pass 2 grain when backgroundTexture is active")
    func doubleGrainPreventionSkipsBuiltInPassTwo() throws {
        let overlay = BackgroundTextureSpec(kind: .paperGrain, intensity: 0.5)
        let composed = try MaterialPresets.renderBackground(
            spec: .proceduralMaterial(.editorialPaper),
            texture: overlay,
            assets: [:],
            canvasSize: 256
        )
        let baseOnly = try MaterialPresets.generateBaseImage(preset: .editorialPaper, canvasSize: 256)
        let manual = try MaterialPresets.applyTextureOverlay(overlay, onto: baseOnly, assets: [:], canvasSize: 256)
        #expect(try rgbaBytes(of: composed) == rgbaBytes(of: manual))

        let withBuiltInGrain = try MaterialPresets.generateImage(preset: .editorialPaper, canvasSize: 256)
        let doubleStacked = try MaterialPresets.applyTextureOverlay(overlay, onto: withBuiltInGrain, assets: [:], canvasSize: 256)
        #expect(try rgbaBytes(of: composed) != rgbaBytes(of: doubleStacked))

        let decomposedPaper = BackgroundSpec.proceduralMaterial(.editorialPaper).decomposedBaseAndTexture()
        #expect(decomposedPaper.texture?.kind == .paperGrain)
        if case .gradient = decomposedPaper.base {} else {
            Issue.record("Expected editorialPaper to decompose to a gradient base")
        }
        let decomposedTitanium = BackgroundSpec.proceduralMaterial(.brushedTitanium).decomposedBaseAndTexture()
        #expect(decomposedTitanium.texture?.kind == .brushedTitanium)
    }

    @Test("IconSession save and liveDocument preserve customImage texture overlay assets")
    func iconSessionPreservesCustomImageTextureAssets() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-tex-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let overlayImg = try MaterialPresets.generateSolidImage(
            color: SRGBColor(red: 0.65, green: 0.65, blue: 0.65),
            canvasSize: 64
        )
        let overlayPNG = try LayerNormalizer.pngData(from: overlayImg)
        var project = IconProject(name: "OverlaySession", canvasSize: 64)
        project.backgroundTexture = BackgroundTextureSpec(kind: .customImage, intensity: 0.4, assetPath: "tex_light.png")
        project.appearanceBackgroundTextures = [
            .dark: BackgroundTextureSpec(kind: .customImage, intensity: 0.6, assetPath: "tex_dark.png")
        ]

        let assets: [String: Data] = [
            "tex_light.png": overlayPNG,
            "tex_dark.png": overlayPNG,
        ]
        try IconSession.save(project: project, assets: assets, hidden: [], recovery: false, exporting: false, to: dir)
        let loaded = try #require(try IconSession.liveDocument(from: dir))
        #expect(loaded.project.backgroundTexture == project.backgroundTexture)
        #expect(loaded.project.appearanceBackgroundTextures == project.appearanceBackgroundTextures)
        #expect(loaded.assets["tex_light.png"] == overlayPNG)
        #expect(loaded.assets["tex_dark.png"] == overlayPNG)
    }

    private func centerPixelRGB(of image: CGImage) throws -> (r: Double, g: Double, b: Double) {
        try pixelRGB(x: image.width / 2, y: image.height / 2, of: image)
    }

    private func rgbaBytes(of image: CGImage) throws -> [UInt8] {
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
        return pixels
    }

    private func meanAbsRGBDiff(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 0 }
        var total = 0.0
        var count = 0.0
        for i in stride(from: 0, to: lhs.count, by: 4) {
            total += abs(Double(lhs[i]) - Double(rhs[i]))
            total += abs(Double(lhs[i + 1]) - Double(rhs[i + 1]))
            total += abs(Double(lhs[i + 2]) - Double(rhs[i + 2]))
            count += 3.0
        }
        return total / count
    }

    private func sha256Hex(_ bytes: [UInt8]) -> String {
        SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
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
