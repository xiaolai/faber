import CoreGraphics
import Foundation
import Testing
@testable import FaberCore

@Suite("AppleCompiler & IconCompositor Tests")
struct AppleCompilerTests {
    // MARK: - Helpers

    /// Creates a solid colored square mark centered inside a transparent canvas for testing foreground compositing.
    private func makeTestForegroundPNG(
        canvasSize: Int = 512,
        r: CGFloat = 0.85,
        g: CGFloat = 0.20,
        b: CGFloat = 0.18
    ) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        ctx.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        let inset = CGFloat(canvasSize) * 0.15
        ctx.fillEllipse(in: CGRect(x: inset, y: inset, width: CGFloat(canvasSize) - inset * 2, height: CGFloat(canvasSize) - inset * 2))
        let image = ctx.makeImage()!
        return try LayerNormalizer.pngData(from: image)
    }

    /// Reads an RGBA pixel `(r, g, b, a)` at `(x, y)` in top-left image coordinates.
    private func readPixel(_ image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let offset = y * bytesPerRow + x * 4
        return (pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3])
    }

    private func makeSampleProject() throws -> (IconProject, [String: Data]) {
        let fgData = try makeTestForegroundPNG(canvasSize: 512, r: 0.86, g: 0.22, b: 0.18)
        let layer = ForegroundLayer(
            name: "Mark",
            assetPath: "fg_mark.png",
            scale: 0.72,
            offsetX: 0.0,
            offsetY: 0.0,
            rotationDegrees: 0.0,
            opacity: 1.0,
            glass: true,
            specular: true,
            contactShadow: .defaultContact
        )
        let project = IconProject(
            name: "FaberTest",
            bundleIdentifier: "com.lixiaolai.faber.test",
            canvasSize: 1024,
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: [layer]
        )
        return (project, ["fg_mark.png": fgData])
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - IconCompositor Tests

    @Test("Full-bleed 1024x1024 is opaque edge-to-edge while macOS Dock 824x824 squircle has transparent corners and opaque center")
    func fullBleedVsMacOSDockSquircleComposite() throws {
        let (project, assets) = try makeSampleProject()

        let fullBleed = try IconCompositor.renderFullBleed(project: project, assets: assets)
        #expect(fullBleed.width == 1024)
        #expect(fullBleed.height == 1024)
        #expect(fullBleed.alphaInfo == .noneSkipLast)

        let fbCorner = readPixel(fullBleed, x: 4, y: 4)
        let fbCenter = readPixel(fullBleed, x: 512, y: 512)
        #expect(fbCorner.a == 255)
        #expect(fbCenter.a == 255)
        // Reddish foreground mark dominates center pixel over warm paper background.
        #expect(fbCenter.r > fbCenter.b + 80)

        let dockImage = try IconCompositor.renderMacOSDockComposite(project: project, assets: assets)
        #expect(dockImage.width == 1024)
        #expect(dockImage.height == 1024)
        #expect(dockImage.alphaInfo == .premultipliedLast)

        // All four outer corners MUST be strictly transparent (alpha == 0).
        let corners = [(0, 0), (1023, 0), (0, 1023), (1023, 1023), (12, 12), (1011, 12)]
        for (x, y) in corners {
            let p = readPixel(dockImage, x: x, y: y)
            #expect(p.a == 0, "Expected corner (\(x), \(y)) to have alpha 0, got \(p.a)")
        }

        // Center of the 824x824 squircle MUST be fully opaque.
        let dockCenter = readPixel(dockImage, x: 512, y: 512)
        #expect(dockCenter.a == 255)
        #expect(dockCenter.r > dockCenter.b + 80)
    }

    @Test("Compositor supports all 4 IconAppearance modes plus layer scale, offset, rotation, opacity, and contactShadow")
    func appearanceAndLayerTransforms() throws {
        let fgData = try makeTestForegroundPNG(canvasSize: 256, r: 0.15, g: 0.65, b: 0.35)
        let transformedLayer = ForegroundLayer(
            name: "ShiftedMark",
            assetPath: "fg_shifted.png",
            scale: 0.55,
            offsetX: 60.0,
            offsetY: -40.0,
            rotationDegrees: 25.0,
            opacity: 0.85,
            glass: true,
            specular: true,
            contactShadow: ShadowSpec(kind: .chromatic, opacity: 0.35)
        )
        let project = IconProject(
            name: "TransformTest",
            canvasSize: 512,
            background: .solid(.crispWhiteBase),
            foregroundLayers: [transformedLayer]
        )
        let assets = ["fg_shifted.png": fgData]

        let light = try IconCompositor.renderFullBleed(project: project, assets: assets, appearance: .defaultLight)
        let dark = try IconCompositor.renderFullBleed(project: project, assets: assets, appearance: .dark)
        let clear = try IconCompositor.renderFullBleed(project: project, assets: assets, appearance: .clear)
        let tinted = try IconCompositor.renderFullBleed(project: project, assets: assets, appearance: .tinted)

        #expect(light.width == 512 && light.height == 512)
        #expect(dark.width == 512 && dark.height == 512)
        #expect(clear.width == 512 && clear.height == 512)
        #expect(tinted.width == 512 && tinted.height == 512)

        // Corner background should be bright in defaultLight and significantly darker in dark mode.
        let lightCorner = readPixel(light, x: 10, y: 10)
        let darkCorner = readPixel(dark, x: 10, y: 10)
        let lightLuma = Int(lightCorner.r) + Int(lightCorner.g) + Int(lightCorner.b)
        let darkLuma = Int(darkCorner.r) + Int(darkCorner.g) + Int(darkCorner.b)
        #expect(lightLuma > darkLuma + 200)
    }

    // MARK: - End-to-End AppleIconCompiler Tests

    @Test("End-to-end compileIconBundle + compileAssetsCar produces non-empty Assets.car")
    func compileIconBundleAndAssetsCar() throws {
        let tmpDir = try makeTempDirectory(prefix: "faber-actool")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let (project, assets) = try makeSampleProject()
        let bundleURL = tmpDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        let bundle = try AppleIconCompiler.compileIconBundle(project: project, assets: assets, to: bundleURL)

        #expect(bundle.manifest.groups.count == 2)
        #expect(FileManager.default.fileExists(atPath: bundleURL.appendingPathComponent("icon.json").path))

        let carOutDir = tmpDir.appendingPathComponent("compiled", isDirectory: true)
        #if FABER_APP_STORE
        #expect(throws: AppleIconCompilerError.self) {
            _ = try AppleIconCompiler.compileAssetsCar(
                iconBundleURL: bundleURL,
                outputDir: carOutDir,
                appIconName: "AppIcon",
                minimumDeploymentTarget: "26.0"
            )
        }
        #else
        let result = try AppleIconCompiler.compileAssetsCar(
            iconBundleURL: bundleURL,
            outputDir: carOutDir,
            appIconName: "AppIcon",
            minimumDeploymentTarget: "26.0"
        )

        #expect(FileManager.default.fileExists(atPath: result.assetsCarURL.path))
        #expect(result.fileSize > 0)
        #expect(FileManager.default.fileExists(atPath: result.partialInfoPlistURL.path))
        #endif
    }

    @Test("renderWithIctool renders valid PNG via ictool (when installed) and gracefully falls back when absent")
    func renderWithIctoolAndFallback() throws {
        let tmpDir = try makeTempDirectory(prefix: "faber-ictool")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let (project, assets) = try makeSampleProject()
        let bundleURL = tmpDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        try AppleIconCompiler.compileIconBundle(project: project, assets: assets, to: bundleURL)

        // 1. Default auto-discovery path (uses real ictool if Icon Composer.app is installed).
        let autoPNG = tmpDir.appendingPathComponent("preview_auto.png", isDirectory: false)
        let autoResult = try AppleIconCompiler.renderWithIctool(
            iconBundleURL: bundleURL,
            appearance: .defaultLight,
            outputPNG: autoPNG,
            width: 256,
            height: 256,
            scale: 1
        )
        #expect(FileManager.default.fileExists(atPath: autoResult.outputPNGURL.path))
        #expect(autoResult.fileSize > 0)
        #expect(autoResult.rendition == "Default")
        if AppleIconCompiler.findIctool() != nil {
            #expect(autoResult.usedIctool == true)
        }

        // 2. Explicit nonexistent ictoolPath exercises graceful CoreGraphics fallback.
        let fallbackPNG = tmpDir.appendingPathComponent("preview_fallback.png", isDirectory: false)
        let fallbackResult = try AppleIconCompiler.renderWithIctool(
            iconBundleURL: bundleURL,
            appearance: .dark,
            outputPNG: fallbackPNG,
            width: 256,
            height: 256,
            scale: 1,
            ictoolPath: "/nonexistent/path/to/ictool"
        )
        #expect(fallbackResult.usedIctool == false)
        #expect(fallbackResult.rendition == "Dark")
        #expect(fallbackResult.fileSize > 0)

        let decoded = try LayerNormalizer.cgImage(from: Data(contentsOf: fallbackPNG))
        #expect(decoded.width == 256)
        #expect(decoded.height == 256)
        #expect(readPixel(decoded, x: 0, y: 0).a == 0)
        #expect(readPixel(decoded, x: 128, y: 128).a == 255)
    }

    @Test("exportLegacyMacICNS emits valid .icns file with 'icns' magic header")
    func exportLegacyMacICNS() throws {
        let tmpDir = try makeTempDirectory(prefix: "faber-icns")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let (project, assets) = try makeSampleProject()
        let icnsURL = tmpDir.appendingPathComponent("AppIcon.icns", isDirectory: false)
        let emittedURL = try AppleIconCompiler.exportLegacyMacICNS(
            project: project,
            assets: assets,
            to: icnsURL
        )

        #expect(emittedURL == icnsURL)
        let data = try Data(contentsOf: icnsURL)
        #expect(data.count > 1024)
        #expect(Data(data.prefix(4)) == Data("icns".utf8))
    }

    @Test("exportAppIconSet emits valid Contents.json and PNGs for macOS, iOS, iPadOS, and watchOS")
    func exportAppIconSet() throws {
        let tmpDir = try makeTempDirectory(prefix: "faber-appiconset")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let (project, assets) = try makeSampleProject()
        let appIconSetURL = tmpDir.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
        let result = try AppleIconCompiler.exportAppIconSet(
            project: project,
            assets: assets,
            platforms: AppleIconPlatform.allCases,
            to: appIconSetURL
        )

        #expect(FileManager.default.fileExists(atPath: result.contentsJSONURL.path))
        #expect(!result.generatedFiles.isEmpty)

        // Verify Contents.json structure and every referenced file exists as a valid PNG.
        let rawJSON = try Data(contentsOf: result.contentsJSONURL)
        let parsed = try JSONSerialization.jsonObject(with: rawJSON) as? [String: Any]
        let info = parsed?["info"] as? [String: Any]
        let images = parsed?["images"] as? [[String: Any]] ?? []

        #expect(info?["author"] as? String == "faber")
        #expect(info?["version"] as? Int == 1)
        #expect(images.count >= 20)

        for entry in images {
            let filename = try #require(entry["filename"] as? String)
            let fileURL = appIconSetURL.appendingPathComponent(filename, isDirectory: false)
            #expect(FileManager.default.fileExists(atPath: fileURL.path), "Missing PNG \(filename)")
            let dims = LayerNormalizer.rasterDimensions(from: try Data(contentsOf: fileURL))
            #expect(dims != nil)
            #expect(dims!.width > 0 && dims!.width == dims!.height)
        }

        // Verify macOS 1024 slot has transparent corners while iOS 1024 slot is full-bleed opaque.
        let mac1024 = try LayerNormalizer.cgImage(
            from: Data(contentsOf: appIconSetURL.appendingPathComponent("icon_mac_512x512@2x.png"))
        )
        #expect(mac1024.width == 1024 && mac1024.height == 1024)
        #expect(readPixel(mac1024, x: 0, y: 0).a == 0)
        #expect(readPixel(mac1024, x: 512, y: 512).a == 255)

        let ios1024 = try LayerNormalizer.cgImage(
            from: Data(contentsOf: appIconSetURL.appendingPathComponent("icon_ios_1024x1024.png"))
        )
        #expect(ios1024.width == 1024 && ios1024.height == 1024)
        #expect(readPixel(ios1024, x: 0, y: 0).a == 255)

        // Empty platforms list must throw.
        #expect(throws: AppleIconCompilerError.emptyPlatforms) {
            try AppleIconCompiler.exportAppIconSet(
                project: project,
                assets: assets,
                platforms: [],
                to: tmpDir.appendingPathComponent("Empty.appiconset", isDirectory: true)
            )
        }
    }

    @Test("fitForMacDockTile guarantees exact (100..923) opaque bounds for both CoreGraphics and ictool outputs")
    func fitForMacDockTileBoundsInvariant() throws {
        let tmpDir = try makeTempDirectory(prefix: "faber-dockfit")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let (project, assets) = try makeSampleProject()

        // 1. CoreGraphics renderMacOSDockComposite output.
        let cgDock = try IconCompositor.renderMacOSDockComposite(
            project: project,
            assets: assets,
            appearance: .defaultLight,
            canvasSize: 1024
        )
        let cgFitted = try IconCompositor.fitForMacDockTile(cgDock, canvasSize: 1024)
        let cgBounds = try #require(IconCompositor.opaqueBounds(of: cgFitted, alphaThreshold: 128))
        #expect(abs(cgBounds.minX - 100) <= 1)
        #expect(abs(cgBounds.minY - 100) <= 1)
        #expect(abs(cgBounds.maxX - 924) <= 1)
        #expect(abs(cgBounds.maxY - 924) <= 1)
        #expect(readPixel(cgFitted, x: 2, y: 2).a == 0)

        // 2. Edge-to-edge 1024x1024 image (simulating raw ictool edge-to-edge squircle).
        let fullBleed = try IconCompositor.renderFullBleed(
            project: project,
            assets: assets,
            appearance: .defaultLight,
            canvasSize: 1024
        )
        let edgeFitted = try IconCompositor.fitForMacDockTile(fullBleed, canvasSize: 1024)
        let edgeBounds = try #require(IconCompositor.opaqueBounds(of: edgeFitted, alphaThreshold: 128))
        #expect(abs(edgeBounds.minX - 100) <= 1)
        #expect(abs(edgeBounds.minY - 100) <= 1)
        #expect(abs(edgeBounds.maxX - 924) <= 1)
        #expect(abs(edgeBounds.maxY - 924) <= 1)
        #expect(readPixel(edgeFitted, x: 2, y: 2).a == 0)
        // Corner inside the 824x824 inset rect but outside the Apple squircle MUST be transparent (not sharp square).
        #expect(readPixel(edgeFitted, x: 104, y: 104).a < 128)

        // 3. Real Apple ictool output (when installed).
        let bundleURL = tmpDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        try AppleIconCompiler.compileIconBundle(project: project, assets: assets, to: bundleURL)
        let ictoolPNG = tmpDir.appendingPathComponent("ictool_1024.png", isDirectory: false)
        let ictoolResult = try AppleIconCompiler.renderWithIctool(
            iconBundleURL: bundleURL,
            appearance: .defaultLight,
            outputPNG: ictoolPNG,
            width: 1024,
            height: 1024,
            scale: 1
        )
        let rawIctool = try LayerNormalizer.cgImage(from: Data(contentsOf: ictoolResult.outputPNGURL))
        let ictoolFitted = try IconCompositor.fitForMacDockTile(rawIctool, canvasSize: 1024)
        let ictoolBounds = try #require(IconCompositor.opaqueBounds(of: ictoolFitted, alphaThreshold: 128))
        #expect(abs(ictoolBounds.minX - 100) <= 1)
        #expect(abs(ictoolBounds.minY - 100) <= 1)
        #expect(abs(ictoolBounds.maxX - 924) <= 1)
        #expect(abs(ictoolBounds.maxY - 924) <= 1)
        #expect(readPixel(ictoolFitted, x: 2, y: 2).a == 0)
    }

    @Test("applyMacOSDockSquircleFrame and fitForMacDockTile have zero black fringe or fake white rim on light icons")
    func zeroBlackFringeAndNoFakeRimOnLightIcons() throws {
        let tmpDir = try makeTempDirectory(prefix: "faber-nofringe")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Pure warm-cream Editorial Paper background (no dark foreground) so any black fringe or fake white stroke stands out immediately.
        let lightProject = IconProject(
            name: "FaberLightCheck",
            bundleIdentifier: "com.example.faber.lightcheck",
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: []
        )

        let fullBleed = try IconCompositor.renderFullBleed(
            project: lightProject,
            assets: [:],
            appearance: .defaultLight,
            canvasSize: 1024
        )

        // 1. CoreGraphics applyMacOSDockSquircleFrame
        let dockFramed = try IconCompositor.applyMacOSDockSquircleFrame(
            to: fullBleed,
            appearance: .defaultLight,
            canvasSize: 1024
        )
        let framedDarkFringeCount = countDarkFringePixels(in: dockFramed, minAlpha: 128, minExpectedLuma: 140)
        #expect(framedDarkFringeCount == 0, "applyMacOSDockSquircleFrame must have zero dark/black fringe pixels (found \(framedDarkFringeCount))")

        // Verify no fake bright-white sheen or 2.5px white rim stroke is baked into the top edge of Editorial Paper.
        let topEdgePixel = readPixel(dockFramed, x: 512, y: 103)
        let centerPixel = readPixel(dockFramed, x: 512, y: 512)
        #expect(abs(Int(topEdgePixel.b) - Int(centerPixel.b)) <= 12, "Top edge must not have a fake white sheen/rim baked in")

        // 2. fitForMacDockTile on unmasked fullBleed square
        let unmaskedFitted = try IconCompositor.fitForMacDockTile(fullBleed, canvasSize: 1024)
        let unmaskedDarkFringeCount = countDarkFringePixels(in: unmaskedFitted, minAlpha: 128, minExpectedLuma: 140)
        #expect(unmaskedDarkFringeCount == 0, "fitForMacDockTile(fullBleed) must have zero dark/black fringe pixels (found \(unmaskedDarkFringeCount))")

        // 3. fitForMacDockTile on real pre-squircled Apple ictool output (previously exposed solid #000000 corner crescents!)
        let bundleURL = tmpDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        try AppleIconCompiler.compileIconBundle(project: lightProject, assets: [:], to: bundleURL)
        let ictoolPNG = tmpDir.appendingPathComponent("ictool_light_1024.png", isDirectory: false)
        let ictoolResult = try AppleIconCompiler.renderWithIctool(
            iconBundleURL: bundleURL,
            appearance: .defaultLight,
            outputPNG: ictoolPNG,
            width: 1024,
            height: 1024,
            scale: 1
        )
        let rawIctool = try LayerNormalizer.cgImage(from: Data(contentsOf: ictoolResult.outputPNGURL))
        let ictoolFitted = try IconCompositor.fitForMacDockTile(rawIctool, canvasSize: 1024)
        let ictoolDarkFringeCount = countDarkFringePixels(in: ictoolFitted, minAlpha: 128, minExpectedLuma: 140)
        #expect(ictoolDarkFringeCount == 0, "fitForMacDockTile(rawIctool) must have zero black corner-crescent fringe pixels (found \(ictoolDarkFringeCount))")
    }

    private func countDarkFringePixels(in image: CGImage, minAlpha: UInt8, minExpectedLuma: Double) -> Int {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return -1
        }
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var darkCount = 0
        for y in 0..<height {
            let row = y * width * 4
            for x in 0..<width {
                let idx = row + x * 4
                let a = pixels[idx + 3]
                guard a >= minAlpha else { continue }
                let scale = 255.0 / Double(a)
                let r = min(255.0, Double(pixels[idx]) * scale)
                let g = min(255.0, Double(pixels[idx + 1]) * scale)
                let b = min(255.0, Double(pixels[idx + 2]) * scale)
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                if luma < minExpectedLuma {
                    darkCount += 1
                }
            }
        }
        return darkCount
    }

    @Test("Pure-CoreGraphics ICNS encoder emits valid 'icns' header and all 10 PNG chunks without iconutil")
    func pureCGICNSEncoderProducesValidContainer() throws {
        let (project, assets) = try makeSampleProject()

        let master = try IconCompositor.renderMacOSDockComposite(
            project: project,
            assets: assets,
            appearance: .defaultLight,
            canvasSize: IconCompositor.canonicalCanvasSize
        )
        let data = try AppleIconCompiler.encodePureCGICNS(master: master)

        #expect(data.count > 8)
        #expect(data.prefix(4) == Data("icns".utf8))
        let declaredLength = data.subdata(in: 4..<8).withUnsafeBytes {
            UInt32(bigEndian: $0.load(as: UInt32.self))
        }
        #expect(Int(declaredLength) == data.count)

        var offset = 8
        var foundTypes: [String] = []
        let pngMagic = Data([0x89, 0x50, 0x4E, 0x47])
        while offset + 8 <= data.count {
            let osType = String(decoding: data.subdata(in: offset..<(offset + 4)), as: UTF8.self)
            let chunkLen = Int(data.subdata(in: (offset + 4)..<(offset + 8)).withUnsafeBytes {
                UInt32(bigEndian: $0.load(as: UInt32.self))
            })
            #expect(chunkLen > 8)
            #expect(offset + chunkLen <= data.count)
            let payloadPrefix = data.subdata(in: (offset + 8)..<(offset + 12))
            #expect(payloadPrefix == pngMagic, "Chunk \(osType) must contain a valid PNG payload")
            foundTypes.append(osType)
            offset += chunkLen
        }
        #expect(offset == data.count)
        #expect(foundTypes == ["icp4", "icp5", "ic11", "ic12", "ic07", "ic13", "ic08", "ic14", "ic09", "ic10"])
    }

    @Test("Static App Sandbox audit: zero unguarded Process() calls under #if FABER_APP_STORE")
    func appStoreSandboxAuditHasZeroUnguardedProcessSpawns() throws {
        // Locate repository Sources/ relative to this test file.
        let thisFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = thisFileURL
            .deletingLastPathComponent() // FaberCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let sourcesDir = repoRoot.appendingPathComponent("Sources", isDirectory: true)

        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: sourcesDir, includingPropertiesForKeys: nil) else {
            Issue.record("Unable to enumerate Sources/ at \(sourcesDir.path)")
            return
        }

        enum ConditionalBranch {
            case appStoreOnly      // #if FABER_APP_STORE (active in App Store)
            case nonAppStoreOnly   // #if !FABER_APP_STORE (excluded in App Store)
            case other             // unrelated #if
        }

        var violations: [String] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let lines = content.components(separatedBy: .newlines)
            var stack: [ConditionalBranch] = []

            for (idx, rawLine) in lines.enumerated() {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#if ") {
                    let expr = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    if expr.contains("!FABER_APP_STORE") {
                        stack.append(.nonAppStoreOnly)
                    } else if expr.contains("FABER_APP_STORE") {
                        stack.append(.appStoreOnly)
                    } else {
                        stack.append(.other)
                    }
                    continue
                } else if line.hasPrefix("#elseif ") {
                    if !stack.isEmpty {
                        let expr = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
                        if expr.contains("!FABER_APP_STORE") {
                            stack[stack.count - 1] = .nonAppStoreOnly
                        } else if expr.contains("FABER_APP_STORE") {
                            stack[stack.count - 1] = .appStoreOnly
                        } else {
                            stack[stack.count - 1] = .other
                        }
                    }
                    continue
                } else if line == "#else" || line.hasPrefix("#else ") {
                    if let last = stack.last {
                        switch last {
                        case .appStoreOnly:
                            stack[stack.count - 1] = .nonAppStoreOnly
                        case .nonAppStoreOnly:
                            stack[stack.count - 1] = .appStoreOnly
                        case .other:
                            break
                        }
                    }
                    continue
                } else if line == "#endif" || line.hasPrefix("#endif ") {
                    if !stack.isEmpty {
                        stack.removeLast()
                    }
                    continue
                }

                // Skip comments
                if line.hasPrefix("//") || line.hasPrefix("///") {
                    continue
                }

                if line.contains("Process()") {
                    let excludedInAppStore = stack.contains(.nonAppStoreOnly)
                    if !excludedInAppStore {
                        let relPath = fileURL.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
                        violations.append("\(relPath):\(idx + 1): \(line)")
                    }
                }
            }
        }

        #expect(
            violations.isEmpty,
            "Found unguarded Process() calls compiled under FABER_APP_STORE:\n\(violations.joined(separator: "\n"))"
        )
    }
}
