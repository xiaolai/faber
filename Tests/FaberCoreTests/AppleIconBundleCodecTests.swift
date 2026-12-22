import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("AppleIconBundleCodec Tests")
struct AppleIconBundleCodecTests {
    @Test("Decodes verified Xcode 26/27 Mochie.icon/icon.json schema cleanly")
    func decodesReferenceAppleIconJSON() throws {
        let json = """
        {
          "fill": {
            "solid": "srgb:0.96078,0.95686,0.93333,1.00000"
          },
          "groups": [
            {
              "name": "Mochie",
              "layers": [
                {
                  "name": "Liquid Glass 3D (> -)",
                  "image-name": "fg_liquid_glass_3d.png",
                  "glass": true,
                  "position": {
                    "scale": 0.78,
                    "translation-in-points": [0, 0]
                  }
                }
              ],
              "specular": true,
              "shadow": {
                "kind": "neutral",
                "opacity": 0.3
              },
              "translucency": {
                "enabled": false,
                "value": 0.5
              }
            },
            {
              "name": "Background",
              "layers": [
                {
                  "name": "Editorial Paper (#4)",
                  "image-name": "bg_editorial_paper.png",
                  "glass": false
                }
              ],
              "specular": false,
              "shadow": {
                "kind": "none",
                "opacity": 0.0
              },
              "translucency": {
                "enabled": false,
                "value": 0.0
              }
            }
          ],
          "supported-platforms": {
            "circles": ["watchOS"],
            "squares": "shared"
          }
        }
        """

        let manifest = try AppleIconBundleCodec.decodeManifest(from: Data(json.utf8))
        #expect(manifest.fill?.solid == "srgb:0.96078,0.95686,0.93333,1.00000")
        #expect(manifest.groups.count == 2)
        #expect(manifest.groups[0].name == "Mochie")
        #expect(manifest.groups[0].layers[0].imageName == "fg_liquid_glass_3d.png")
        #expect(manifest.groups[0].layers[0].glass == true)
        #expect(manifest.groups[0].layers[0].position?.scale == 0.78)
        #expect(manifest.groups[0].layers[0].position?.translationInPoints == [0, 0])
        #expect(manifest.groups[0].specular == true)
        #expect(manifest.groups[0].shadow.kind == .neutral)
        #expect(manifest.groups[1].name == "Background")
        #expect(manifest.groups[1].layers[0].imageName == "bg_editorial_paper.png")
        #expect(manifest.supportedPlatforms.circles == ["watchOS"])
        #expect(manifest.supportedPlatforms.squares == "shared")

        let reencoded = try AppleIconBundleCodec.encodeManifest(manifest)
        let roundTripped = try AppleIconBundleCodec.decodeManifest(from: reencoded)
        #expect(roundTripped == manifest)
    }

    @Test("Round-trips .icon bundle to disk preserving groups[0] foreground ordering and background last")
    func bundleDiskRoundTripAndOrdering() throws {
        let fgFrontPNG = try makeSquarePNG(size: 256, r: 0.2, g: 0.6, b: 0.9, a: 1.0)
        let fgMiddlePNG = try makeSquarePNG(size: 256, r: 0.9, g: 0.4, b: 0.2, a: 1.0)

        let project = IconProject(
            name: "StudioTest",
            bundleIdentifier: "com.xiaolai.studiotest",
            canvasSize: 256,
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: [
                ForegroundLayer(
                    name: "Front Badge",
                    assetPath: "fg_front.png",
                    scale: 0.82,
                    offsetX: 4,
                    offsetY: -2,
                    glass: true,
                    specular: true
                ),
                ForegroundLayer(
                    name: "Middle Glyph",
                    assetPath: "fg_middle.png",
                    scale: 0.65,
                    glass: false,
                    specular: false
                ),
            ]
        )

        let bundle = try AppleIconBundleCodec.makeBundle(
            from: project,
            assets: [
                "fg_front.png": fgFrontPNG,
                "fg_middle.png": fgMiddlePNG,
            ]
        )

        #expect(bundle.manifest.groups.count == 3)
        #expect(bundle.manifest.groups[0].name == "Front Badge")
        #expect(bundle.manifest.groups[1].name == "Middle Glyph")
        #expect(bundle.manifest.groups[2].name == "Background")
        #expect(bundle.manifest.groups[2].layers[0].imageName == "bg_editorial_paper.png")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-test-\(UUID().uuidString).icon", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try AppleIconBundleCodec.write(bundle, to: tempDir)
        let loaded = try AppleIconBundleCodec.read(from: tempDir)

        #expect(loaded == bundle)
        #expect(loaded.assets["fg_front.png"] == fgFrontPNG)
        #expect(loaded.assets["fg_middle.png"] == fgMiddlePNG)
        #expect(loaded.assets["bg_editorial_paper.png"] != nil)
    }

    @Test("Rejects path traversal in asset names on validate, write, and read")
    func rejectsPathTraversal() throws {
        let badNames = [
            "../evil.png",
            "../../etc/passwd",
            "nested/fg.png",
            "win\\path.png",
            ".hidden.png",
            "",
            "   ",
        ]

        for badName in badNames {
            #expect(!AppleIconBundleCodec.isSafeAssetName(badName))

            let manifest = AppleIconManifest(groups: [
                AppleIconGroup(name: "Bad", layers: [
                    AppleIconLayer(name: "BadLayer", imageName: badName, glass: false)
                ])
            ])
            #expect(throws: AppleIconBundleError.unsafeAssetName(badName)) {
                try AppleIconBundleCodec.validate(manifest: manifest)
            }
        }

        // Also verify read(from:) refuses traversal before touching filesystem
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-traversal-\(UUID().uuidString).icon", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let maliciousJSON = """
        {
          "groups": [
            {
              "name": "Evil",
              "layers": [
                { "name": "Escape", "image-name": "../outside.png", "glass": false }
              ],
              "specular": false,
              "shadow": { "kind": "none", "opacity": 0.0 },
              "translucency": { "enabled": false, "value": 0.0 }
            }
          ],
          "supported-platforms": { "circles": ["watchOS"], "squares": "shared" }
        }
        """
        try Data(maliciousJSON.utf8).write(to: tempDir.appendingPathComponent("icon.json"))

        #expect(throws: AppleIconBundleError.unsafeAssetName("../outside.png")) {
            _ = try AppleIconBundleCodec.read(from: tempDir)
        }
    }

    @Test("Rejects empty groups, empty layers, non-square raster assets, and non-positive sizes")
    func rejectsInvalidManifestAndDimensions() throws {
        let emptyGroups = AppleIconManifest(groups: [])
        #expect(throws: AppleIconBundleError.emptyGroups) {
            try AppleIconBundleCodec.validate(manifest: emptyGroups)
        }

        let emptyLayers = AppleIconManifest(groups: [
            AppleIconGroup(name: "Empty", layers: [])
        ])
        #expect(throws: AppleIconBundleError.emptyLayers(groupName: "Empty")) {
            try AppleIconBundleCodec.validate(manifest: emptyLayers)
        }

        let rectPNG = try makeRectPNG(width: 256, height: 128)
        let manifest = AppleIconManifest(groups: [
            AppleIconGroup(name: "Rect", layers: [
                AppleIconLayer(name: "RectLayer", imageName: "rect.png", glass: false)
            ])
        ])
        #expect(throws: AppleIconBundleError.nonSquareAsset(assetName: "rect.png", width: 256, height: 128)) {
            try AppleIconBundleCodec.validate(manifest: manifest, assets: ["rect.png": rectPNG])
        }

        #expect(throws: AppleIconBundleError.invalidSize(assetName: "rect.png", width: 0, height: 0)) {
            try AppleIconBundleCodec.validate(
                manifest: manifest,
                explicitDimensions: ["rect.png": CGSize(width: 0, height: 0)]
            )
        }
    }

    @Test("Supports SVG vector assets inside .icon bundles")
    func supportsSVGVectorAssets() throws {
        let svgData = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
          <circle cx="512" cy="512" r="320" fill="#10B981"/>
        </svg>
        """.utf8)

        let project = IconProject(
            name: "VectorIcon",
            canvasSize: 128,
            background: .solid(.obsidianBase),
            foregroundLayers: [
                ForegroundLayer(name: "Vector Mark", assetPath: "mark.svg", scale: 0.8)
            ]
        )
        let bundle = try AppleIconBundleCodec.makeBundle(from: project, assets: ["mark.svg": svgData])
        #expect(bundle.manifest.groups[0].layers[0].imageName == "mark.svg")
        #expect(bundle.assets["mark.svg"] == svgData)
    }

    @Test("Apple .icon bundle bakes textured gradient Light and Dark plates while keeping Clear/Tinted hidden")
    func texturedGradientBundleBakesLightAndDarkPlates() throws {
        let fgPNG = try makeSquarePNG(size: 128, r: 1.0, g: 1.0, b: 1.0, a: 1.0)
        let sapphire = GradientSpec(
            startColor: SRGBColor(red: 0.176, green: 0.549, blue: 1.000),
            endColor: SRGBColor(red: 0.039, green: 0.239, blue: 0.569),
            angleDegrees: 45.0,
            kind: .linear
        )
        let texture = BackgroundTextureSpec(kind: .brushedTitanium, intensity: 0.55)
        var project = IconProject(
            name: "TexturedBundle",
            canvasSize: 128,
            background: .gradient(sapphire),
            foregroundLayers: [
                ForegroundLayer(name: "Mark", assetPath: "fg_mark.png", scale: 0.72)
            ]
        )
        project.backgroundTexture = texture

        let bundle = try AppleIconBundleCodec.makeBundle(from: project, assets: ["fg_mark.png": fgPNG])
        let lightBGGroup = try #require(bundle.manifest.groups.last)
        #expect(lightBGGroup.name == "Background")
        let lightBGName = try #require(lightBGGroup.layers.first?.imageName)
        let lightBGData = try #require(bundle.assets[lightBGName])
        let lightBGImage = try LayerNormalizer.cgImage(from: lightBGData)
        let expectedLight = try MaterialPresets.renderBackground(
            spec: .gradient(sapphire),
            texture: texture,
            assets: [:],
            canvasSize: 128
        )
        #expect(lightBGImage.width == 128 && lightBGImage.height == 128)
        #expect(lightBGData == (try LayerNormalizer.pngData(from: expectedLight)))

        let lightHidden = Dictionary(uniqueKeysWithValues: (lightBGGroup.hiddenSpecializations ?? []).compactMap { spec in
            spec.appearance.map { ($0, spec.value) }
        })
        #expect(lightHidden["dark"] == true)
        #expect(lightHidden["tinted"] == true)
        #expect(lightHidden["clear"] == nil)

        // Dark textured specialization group emitted before Background so groups.last remains Light Background.
        let darkBGGroup = try #require(bundle.manifest.groups.first { $0.name == "Background (Dark)" })
        #expect(darkBGGroup.hidden == nil)
        let darkSpecs = darkBGGroup.hiddenSpecializations ?? []
        #expect(darkSpecs.contains(AppleIconBoolSpecialization(appearance: nil, value: true)))
        #expect(darkSpecs.contains(AppleIconBoolSpecialization(appearance: "dark", value: false)))
        let darkBGName = try #require(darkBGGroup.layers.first?.imageName)
        #expect(darkBGName == "__faber_bg_dark.png")
        #expect(bundle.assets[darkBGName] != nil)

        // Re-importing the baked .icon bundle preserves foreground stack without turning Background (Dark) into a foreground layer.
        let reconstructed = AppleIconBundleCodec.reconstructProject(from: bundle, name: "Reimported", canvasSize: 128)
        #expect(reconstructed.foregroundLayers.count == 1)
        #expect(reconstructed.background == .fullBleedImage(assetPath: lightBGName))
        #expect(reconstructed.appearanceBackgrounds[.dark] == .fullBleedImage(assetPath: darkBGName))

        // Caller-supplied preset asset is preserved when texture intensity is 0 and not overwritten when intensity > 0.
        let customPresetBytes = try makeSquarePNG(size: 128, r: 0.9, g: 0.1, b: 0.1, a: 1.0)
        var legacyPresetProj = IconProject(
            name: "PreservePreset",
            canvasSize: 128,
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: [ForegroundLayer(name: "Mark", assetPath: "fg_mark.png", scale: 0.72)]
        )
        legacyPresetProj.backgroundTexture = BackgroundTextureSpec(kind: .paperGrain, intensity: 0.0)
        let zeroBundle = try AppleIconBundleCodec.makeBundle(
            from: legacyPresetProj,
            assets: ["fg_mark.png": fgPNG, "bg_editorial_paper.png": customPresetBytes]
        )
        #expect(zeroBundle.assets["bg_editorial_paper.png"] == customPresetBytes)

        legacyPresetProj.backgroundTexture = BackgroundTextureSpec(kind: .paperGrain, intensity: 0.5)
        let activeBundle = try AppleIconBundleCodec.makeBundle(
            from: legacyPresetProj,
            assets: ["fg_mark.png": fgPNG, "bg_editorial_paper.png": customPresetBytes]
        )
        #expect(activeBundle.assets["bg_editorial_paper.png"] == customPresetBytes)
        #expect(activeBundle.manifest.groups.last?.layers.first?.imageName != "bg_editorial_paper.png")

        // Missing dark-only customImage texture asset fails loudly in IconExportSource.
        var badDark = IconProject(name: "MissingDarkTex", canvasSize: 64)
        badDark.appearanceBackgroundTextures = [
            .dark: BackgroundTextureSpec(kind: .customImage, intensity: 0.5, assetPath: "missing_dark.png")
        ]
        #expect(throws: CrossPlatformExporterError.missingAsset("missing_dark.png")) {
            _ = try IconExportSource(project: badDark, assets: [:], canvasSize: 64)
        }
    }

    @Test("Apple .icon bundle honors per-platform .apple scale and offset override")
    func bundleHonorsApplePlatformTransformOverride() throws {
        let fgPNG = try makeSquarePNG(size: 128, r: 0.2, g: 0.5, b: 0.9, a: 1.0)
        var layer = ForegroundLayer(name: "Mark", assetPath: "fg_mark.png", scale: 0.70, offsetX: 0, offsetY: 0)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.85, offsetY: -6), for: .apple)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.55), for: .android)
        let project = IconProject(
            name: "AppleScaleOverride",
            canvasSize: 128,
            background: .solid(.crispWhiteBase),
            foregroundLayers: [layer]
        )
        let bundle = try AppleIconBundleCodec.makeBundle(from: project, assets: ["fg_mark.png": fgPNG])
        let pos = try #require(bundle.manifest.groups.first?.layers.first?.position)
        #expect(pos.scale == 0.85)
        #expect(pos.translationInPoints == [0, -6])
    }

    // MARK: - Helpers

    private func makeSquarePNG(size: Int, r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) throws -> Data {
        try makeRectPNG(width: size, height: size, r: r, g: g, b: b, a: a)
    }

    private func makeRectPNG(width: Int, height: Int, r: CGFloat = 0.5, g: CGFloat = 0.5, b: CGFloat = 0.5, a: CGFloat = 1.0) throws -> Data {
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
        ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(ctx.makeImage())
        return try LayerNormalizer.pngData(from: image)
    }
}
