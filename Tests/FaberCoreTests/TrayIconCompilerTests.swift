import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Tray Icon Core & Compiler Tests")
struct TrayIconCompilerTests {
    @Test("Legacy IconProject JSON without trayIcon decodes cleanly with default TrayIconSpec")
    func backwardCompatibleIconProjectDecode() throws {
        let original = IconProject(
            name: "Legacy App",
            bundleIdentifier: "com.example.legacy",
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: [],
            targets: [.apple, .windows]
        )
        let encoded = try JSONEncoder().encode(original)
        var rawDict = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        rawDict.removeValue(forKey: "trayIcon")
        let legacyData = try JSONSerialization.data(withJSONObject: rawDict)

        let decoded = try JSONDecoder().decode(IconProject.self, from: legacyData)
        #expect(decoded.name == "Legacy App")
        #expect(decoded.trayIcon == .default)
        #expect(decoded.trayIcon.source == .autoFromForeground)
        #expect(decoded.trayIcon.renderingMode == .templateMonochrome)
        #expect(decoded.trayIcon.opticalFit == .trimmedInk)
        #expect(decoded.trayIcon.opticalWeightCompensation == true)
        #expect(decoded.trayIcon.opticalCentering == true)
        #expect(decoded.validate().isEmpty)
    }

    @Test("Legacy TrayIconSpec JSON without optical fields decodes with trimmedInk defaults")
    func backwardCompatibleTrayIconSpecDecode() throws {
        let legacyTrayJSON = """
        {
          "source": { "autoFromForeground": {} },
          "scale": 0.84,
          "alphaThreshold": 0.15,
          "renderingMode": "template-monochrome"
        }
        """
        let decoded = try JSONDecoder().decode(TrayIconSpec.self, from: Data(legacyTrayJSON.utf8))
        #expect(decoded.source == .autoFromForeground)
        #expect(decoded.scale == 0.84)
        #expect(decoded.alphaThreshold == 0.15)
        #expect(decoded.renderingMode == .templateMonochrome)
        #expect(decoded.opticalFit == .trimmedInk)
        #expect(decoded.opticalWeightCompensation == true)
        #expect(decoded.opticalCentering == true)
    }

    @Test("TrayIconRenderer.renderAttentionTrayImage and encodeAdaptiveFaviconSVG emit valid assets")
    func renderAttentionTrayAndAdaptiveFaviconSVG() throws {
        let fgData = try makeColoredGlyphPNG(size: 128, r: 0.1, g: 0.2, b: 0.8)
        let project = IconProject(
            name: "Attention Demo",
            foregroundLayers: [ForegroundLayer(name: "Glyph", assetPath: "fg.png", scale: 0.78)]
        )

        let placement = try TrayIconRenderer.measureTrayPlacement(project: project, assets: ["fg.png": fgData], size: 18)
        #expect(placement.measuredInkDimension >= 14.0 && placement.measuredInkDimension <= 16.0)
        #expect(placement.formattedSummary(pointSize: 18).contains("/ 18 pt"))

        let attention36 = try TrayIconRenderer.renderAttentionTrayImage(
            project: project,
            assets: ["fg.png": fgData],
            size: 36,
            tintColor: TrayIconRenderer.blackTint
        )
        #expect(attention36.width == 36)
        #expect(attention36.height == 36)
        // Bottom-right attention dot should have vibrant red ink.
        let dotPixel = try pixelRGBA(in: attention36, x: 30, y: 30)
        #expect(dotPixel.a > 200)
        #expect(dotPixel.r > 200 && dotPixel.g < 120)

        let lightTray = try TrayIconRenderer.renderTrayImage(project: project, assets: ["fg.png": fgData], size: 32, tintColor: TrayIconRenderer.blackTint)
        let darkTray = try TrayIconRenderer.renderTrayImage(project: project, assets: ["fg.png": fgData], size: 32, tintColor: TrayIconRenderer.whiteTint)
        let adaptiveSVGData = try TrayIconRenderer.encodeAdaptiveFaviconSVG(lightImage: lightTray, darkImage: darkTray, viewBoxSize: 32)
        let svgText = try #require(String(data: adaptiveSVGData, encoding: .utf8))
        #expect(svgText.contains("@media (prefers-color-scheme: dark)"))
        #expect(svgText.contains("faber-light"))
        #expect(svgText.contains("faber-dark"))
        #expect(XMLParser(data: adaptiveSVGData).parse() == true)
    }

    @Test("IconProject.validate rejects path traversal in custom trayIcon assetPath")
    func trayCustomAssetPathValidation() {
        let badProject = IconProject(
            name: "Bad Tray",
            trayIcon: TrayIconSpec(source: .customAsset(assetPath: "../secret.png"))
        )
        let issues = badProject.validate()
        #expect(issues.contains { $0.contains("trayIcon.source") })
    }

    @Test("TrayIconRenderer renders crisp monochrome template and full-color tray images")
    func renderMonochromeAndFullColorTrayImages() throws {
        let fgData = try makeColoredGlyphPNG(size: 256, r: 0.10, g: 0.45, b: 0.95)
        let layer = ForegroundLayer(name: "Glyph", assetPath: "fg_glyph.png", scale: 0.85)
        var project = IconProject(
            name: "Tray Demo",
            foregroundLayers: [layer],
            trayIcon: TrayIconSpec(
                source: .autoFromForeground,
                scale: 0.84,
                alphaThreshold: 0.15,
                renderingMode: .templateMonochrome
            )
        )

        // Monochrome black tint (Light Menu Bar)
        let monoBlack = try TrayIconRenderer.renderTrayImage(
            project: project,
            assets: ["fg_glyph.png": fgData],
            size: 36,
            tintColor: TrayIconRenderer.blackTint
        )
        #expect(monoBlack.width == 36)
        #expect(monoBlack.height == 36)
        let corner = try pixelRGBA(in: monoBlack, x: 1, y: 1)
        let centerBlack = try pixelRGBA(in: monoBlack, x: 18, y: 18)
        #expect(corner.a == 0)
        #expect(centerBlack.a == 255)
        #expect(centerBlack.r == 0 && centerBlack.g == 0 && centerBlack.b == 0)

        // Monochrome white tint (Dark Menu Bar)
        let monoWhite = try TrayIconRenderer.renderTrayImage(
            project: project,
            assets: ["fg_glyph.png": fgData],
            size: 36,
            tintColor: TrayIconRenderer.whiteTint
        )
        let centerWhite = try pixelRGBA(in: monoWhite, x: 18, y: 18)
        #expect(centerWhite.a == 255)
        #expect(centerWhite.r == 255 && centerWhite.g == 255 && centerWhite.b == 255)

        // Full color mode preserves original blue tint
        project.trayIcon.renderingMode = .fullColor
        let fullColor = try TrayIconRenderer.renderTrayImage(
            project: project,
            assets: ["fg_glyph.png": fgData],
            size: 36,
            tintColor: TrayIconRenderer.blackTint
        )
        let centerColor = try pixelRGBA(in: fullColor, x: 18, y: 18)
        #expect(centerColor.a == 255)
        #expect(centerColor.b > 200 && centerColor.r < 60)
    }

    @Test("TrayIconRenderer encodes valid 18x18pt single-page PDF and standalone SVGs")
    func encodeTemplatePDFAndSVGs() throws {
        let fgData = try makeColoredGlyphPNG(size: 128, r: 0.2, g: 0.6, b: 0.3)
        let project = IconProject(
            name: "PDF SVG Test",
            foregroundLayers: [ForegroundLayer(name: "Glyph", assetPath: "fg.png", scale: 0.85)]
        )
        let tray54 = try TrayIconRenderer.renderTrayImage(project: project, assets: ["fg.png": fgData], size: 54)

        let pdfData = try TrayIconRenderer.encodeTemplatePDF(image: tray54, pointSize: 18.0)
        #expect(pdfData.starts(with: Data("%PDF-".utf8)))
        let provider = try #require(CGDataProvider(data: pdfData as CFData))
        let pdfDoc = try #require(CGPDFDocument(provider))
        #expect(pdfDoc.numberOfPages == 1)
        let page = try #require(pdfDoc.page(at: 1))
        let mediaBox = page.getBoxRect(.mediaBox)
        #expect(abs(mediaBox.width - 18.0) < 0.01)
        #expect(abs(mediaBox.height - 18.0) < 0.01)

        let svg22Data = try TrayIconRenderer.encodeSymbolicSVG(image: tray54, viewBoxSize: 22)
        let svg22 = try #require(String(data: svg22Data, encoding: .utf8))
        #expect(svg22.contains("viewBox=\"0 0 22 22\""))
        #expect(svg22.contains("data:image/png;base64,"))
        let xmlParser = XMLParser(data: svg22Data)
        #expect(xmlParser.parse() == true)
    }

    @Test("AppleIconCompiler.exportMenuBarTemplateSet emits @1x/@2x/@3x PNGs, 18pt PDF, and template Contents.json")
    func exportMenuBarTemplateSetEndToEnd() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-menubar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fgData = try makeColoredGlyphPNG(size: 256, r: 0.9, g: 0.2, b: 0.2)
        let project = IconProject(
            name: "MenuBar Demo",
            foregroundLayers: [ForegroundLayer(name: "Mark", assetPath: "fg_mark.png", scale: 0.82)]
        )
        let imagesetURL = tempDir.appendingPathComponent("MenuBarIcon.imageset", isDirectory: true)
        let result = try AppleIconCompiler.exportMenuBarTemplateSet(
            project: project,
            assets: ["fg_mark.png": fgData],
            to: imagesetURL
        )

        #expect(result.generatedFiles.count == 4)
        #expect(FileManager.default.fileExists(atPath: result.contentsJSONURL.path))
        #expect(FileManager.default.fileExists(atPath: result.pdfURL.path))

        let expectedPNGs: [(String, Int)] = [
            ("MenuBarIconTemplate.png", 18),
            ("MenuBarIconTemplate@2x.png", 36),
            ("MenuBarIconTemplate@3x.png", 54),
        ]
        for (filename, expectedPx) in expectedPNGs {
            let pngBytes = try Data(contentsOf: imagesetURL.appendingPathComponent(filename))
            let img = try LayerNormalizer.cgImage(from: pngBytes)
            #expect(img.width == expectedPx)
            #expect(img.height == expectedPx)
        }

        let pdfBytes = try Data(contentsOf: result.pdfURL)
        #expect(pdfBytes.starts(with: Data("%PDF-".utf8)))

        let contentsString = try String(contentsOf: result.contentsJSONURL, encoding: .utf8)
        #expect(contentsString.contains("\"template-rendering-intent\" : \"template\""))
        #expect(contentsString.contains("\"MenuBarIconTemplate@3x.png\""))
    }

    @Test("AppleIconCompiler.exportAppIconSet includes iOS 29pt Settings (58/87px) and 20pt Notification (40/60px)")
    func exportAppIconSetIncludesSettingsAndNotificationSizes() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-ios-slots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let project = IconProject(name: "iOS Slots", background: .proceduralMaterial(.emeraldGlow))
        let result = try AppleIconCompiler.exportAppIconSet(
            project: project,
            platforms: [.iOS],
            to: tempDir
        )

        let expectedSlots: [(String, Int)] = [
            ("icon_ios_20x20@2x.png", 40),
            ("icon_ios_20x20@3x.png", 60),
            ("icon_ios_29x29@2x.png", 58),
            ("icon_ios_29x29@3x.png", 87),
        ]
        for (filename, expectedPx) in expectedSlots {
            let url = tempDir.appendingPathComponent(filename)
            #expect(FileManager.default.fileExists(atPath: url.path))
            let img = try LayerNormalizer.cgImage(from: Data(contentsOf: url))
            #expect(img.width == expectedPx)
            #expect(img.height == expectedPx)
        }
        let contents = try String(contentsOf: result.contentsJSONURL, encoding: .utf8)
        #expect(contents.contains("29x29"))
        #expect(contents.contains("20x20"))
    }

    @Test("TrayTemplateStyle.detailCutout punches out high-contrast interior features (e.g. eyes on a filled dome) while .silhouette stays solid")
    func detailCutoutPreservesInteriorFeatures() throws {
        // Draw a light sage-green circle (body) with a dark charcoal horizontal bar (eye) in the center.
        let size = 128
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try #require(
            CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            )
        )
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        // Sage-green filled body
        ctx.setFillColor(red: 0.56, green: 0.69, blue: 0.57, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: 16, y: 16, width: 96, height: 96))
        // Dark interior feature (eye) right in the center
        ctx.setFillColor(red: 0.10, green: 0.12, blue: 0.11, alpha: 1.0)
        ctx.fill(CGRect(x: 48, y: 56, width: 32, height: 16))
        let domeWithEyes = try #require(ctx.makeImage())

        // Default `.detailCutout` punches out the dark center feature so alpha drops to 0 there,
        // while keeping the surrounding dome body opaque!
        let detailSpec = TrayIconSpec(renderingMode: .templateMonochrome, templateStyle: .detailCutout)
        let cutout36 = try TrayIconRenderer.renderTrayImage(from: domeWithEyes, spec: detailSpec, size: 36, tintColor: TrayIconRenderer.blackTint)
        let centerCutout = try pixelRGBA(in: cutout36, x: 18, y: 18)
        let bodyPixel = try pixelRGBA(in: cutout36, x: 18, y: 8)
        #expect(centerCutout.a < 32, "Expected interior high-contrast eye feature to be punched out in .detailCutout mode")
        #expect(bodyPixel.a == 255, "Expected dome body to remain opaque in .detailCutout mode")

        // `.silhouette` keeps the center completely solid
        let silhouetteSpec = TrayIconSpec(renderingMode: .templateMonochrome, templateStyle: .silhouette)
        let solid36 = try TrayIconRenderer.renderTrayImage(from: domeWithEyes, spec: silhouetteSpec, size: 36, tintColor: TrayIconRenderer.blackTint)
        #expect(try pixelRGBA(in: solid36, x: 18, y: 18).a == 255)

        // `.contour` produces transparent interior body with opaque outer edge
        let contourSpec = TrayIconSpec(renderingMode: .templateMonochrome, templateStyle: .contour)
        let contour36 = try TrayIconRenderer.renderTrayImage(from: domeWithEyes, spec: contourSpec, size: 36, tintColor: TrayIconRenderer.blackTint)
        #expect(contour36.width == 36 && contour36.height == 36)
    }

    // MARK: - Helpers

    private func makeColoredGlyphPNG(size: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = try #require(
            CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            )
        )
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        let inset = CGFloat(size) * 0.2
        ctx.fillEllipse(in: CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2))
        let img = try #require(ctx.makeImage())
        return try LayerNormalizer.pngData(from: img)
    }

    private func pixelRGBA(in image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let w = image.width
        let h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(
            CGContext(
                data: &pixels,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        )
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let idx = (y * w + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2], pixels[idx + 3])
    }
}
