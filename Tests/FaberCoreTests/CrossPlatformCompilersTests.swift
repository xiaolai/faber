import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberIconCore

@Suite("Cross-Platform Compilers Tests")
struct CrossPlatformCompilersTests {
    // MARK: - Android Adaptive Icon Compiler

    @Test("AndroidAdaptiveCompiler generates all 5 densities, trimmed safe-zone layers, monochrome silhouette, ic_stat_notify, and valid XML")
    func androidAdaptiveEndToEnd() throws {
        let dir = try makeTempDirectory(prefix: "android")
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try makeTestSource()
        let report = try CrossPlatformExporter.export(target: .android, source: source, outputDirectory: dir)

        #expect(report.target == .android)
        // 5 densities * (5 mipmap PNGs + 1 drawable ic_stat_notify.png) + 2 XML descriptors = 32 files
        #expect(report.generatedFiles.count == 32)
        #expect(report.totalBytes > 0)

        let expectedDensities: [(String, Int, Int, Int)] = [
            ("mdpi", 108, 48, 24),
            ("hdpi", 162, 72, 36),
            ("xhdpi", 216, 96, 48),
            ("xxhdpi", 324, 144, 72),
            ("xxxhdpi", 432, 192, 96),
        ]

        for (bucket, adaptivePx, legacyPx, notifyPx) in expectedDensities {
            let fgURL = dir.appendingPathComponent("res/mipmap-\(bucket)/ic_launcher_foreground.png")
            let bgURL = dir.appendingPathComponent("res/mipmap-\(bucket)/ic_launcher_background.png")
            let monoURL = dir.appendingPathComponent("res/mipmap-\(bucket)/ic_launcher_monochrome.png")
            let legacyURL = dir.appendingPathComponent("res/mipmap-\(bucket)/ic_launcher.png")
            let roundURL = dir.appendingPathComponent("res/mipmap-\(bucket)/ic_launcher_round.png")
            let notifyURL = dir.appendingPathComponent("res/drawable-\(bucket)/ic_stat_notify.png")

            try expectPNGDimensions(at: fgURL, width: adaptivePx, height: adaptivePx)
            try expectPNGDimensions(at: bgURL, width: adaptivePx, height: adaptivePx)
            try expectPNGDimensions(at: monoURL, width: adaptivePx, height: adaptivePx)
            try expectPNGDimensions(at: legacyURL, width: legacyPx, height: legacyPx)
            try expectPNGDimensions(at: roundURL, width: legacyPx, height: legacyPx)
            try expectPNGDimensions(at: notifyURL, width: notifyPx, height: notifyPx)
        }

        // Verify foreground has transparent corner (safe-zone inset), opaque center, and NO double-shrink
        let xxxFg = try decodePNG(at: dir.appendingPathComponent("res/mipmap-xxxhdpi/ic_launcher_foreground.png"))
        let fgCorner = try pixelRGBA(in: xxxFg, x: 2, y: 2)
        let fgCenter = try pixelRGBA(in: xxxFg, x: xxxFg.width / 2, y: xxxFg.height / 2)
        #expect(fgCorner.a == 0)
        #expect(fgCenter.a == 255)
        let fgMetrics = OpticalInkMetrics.measure(xxxFg)
        let fgInkRatio = Double(fgMetrics.inkBounds.width) / Double(xxxFg.width)
        #expect(fgInkRatio >= 0.52 && fgInkRatio <= 0.61)

        // Verify background is full-bleed opaque at corners
        let xxxBg = try decodePNG(at: dir.appendingPathComponent("res/mipmap-xxxhdpi/ic_launcher_background.png"))
        let bgCorner = try pixelRGBA(in: xxxBg, x: 2, y: 2)
        #expect(bgCorner.a == 255)

        // Verify monochrome has transparent corner and black silhouette at center
        let xxxMono = try decodePNG(at: dir.appendingPathComponent("res/mipmap-xxxhdpi/ic_launcher_monochrome.png"))
        let monoCorner = try pixelRGBA(in: xxxMono, x: 2, y: 2)
        let monoCenter = try pixelRGBA(in: xxxMono, x: xxxMono.width / 2, y: xxxMono.height / 2)
        #expect(monoCorner.a == 0)
        #expect(monoCenter.a == 255)
        #expect(monoCenter.r == 0 && monoCenter.g == 0 && monoCenter.b == 0)

        // Verify ic_stat_notify.png is a pure-white (#FFFFFF) alpha-only trimmed monochrome silhouette
        let xxxNotify = try decodePNG(at: dir.appendingPathComponent("res/drawable-xxxhdpi/ic_stat_notify.png"))
        let notifyCorner = try pixelRGBA(in: xxxNotify, x: 1, y: 1)
        let notifyCenter = try pixelRGBA(in: xxxNotify, x: xxxNotify.width / 2, y: xxxNotify.height / 2)
        #expect(notifyCorner.a == 0)
        #expect(notifyCenter.a == 255)
        #expect(notifyCenter.r == 255 && notifyCenter.g == 255 && notifyCenter.b == 255)

        // Verify both XML manifests parse validly and reference all three drawables
        for xmlName in ["ic_launcher.xml", "ic_launcher_round.xml"] {
            let xmlURL = dir.appendingPathComponent("res/mipmap-anydpi-v26/\(xmlName)")
            let xmlData = try Data(contentsOf: xmlURL)
            let xmlString = try #require(String(data: xmlData, encoding: .utf8))
            #expect(xmlString.contains("<adaptive-icon"))
            #expect(xmlString.contains("@mipmap/ic_launcher_background"))
            #expect(xmlString.contains("@mipmap/ic_launcher_foreground"))
            #expect(xmlString.contains("@mipmap/ic_launcher_monochrome"))

            let parser = XMLParser(data: xmlData)
            #expect(parser.parse() == true)
            #expect(parser.parserError == nil)
        }
    }

    // MARK: - Windows Icon Compiler

    @Test("WindowsIconCompiler generates valid 7-frame app.ico, dual-theme tray ICOs, unplated targetsizes, and BadgeLogo scales")
    func windowsIconEndToEnd() throws {
        let dir = try makeTempDirectory(prefix: "windows")
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try makeTestSource()
        let report = try CrossPlatformExporter.export(target: .windows, source: source, outputDirectory: dir)

        #expect(report.target == .windows)
        // app.ico + tray.ico + tray-light.ico + tray-dark.ico + 3 tray PNGs
        // + 3 MSIX tiles + 5 plated + 5 unplated + 5 lightunplated + 5 BadgeLogo = 30 files
        #expect(report.generatedFiles.count == 30)

        // Inspect app.ico binary format (default Windows 11 Fluent 2: freeform transparent foreground!)
        let icoData = try Data(contentsOf: dir.appendingPathComponent("app.ico"))
        let parsedFrames = try parseICO(icoData)
        #expect(parsedFrames.map(\.width) == [16, 24, 32, 48, 64, 128, 256])
        #expect(parsedFrames.map(\.height) == [16, 24, 32, 48, 64, 128, 256])
        let ico256 = try LayerNormalizer.cgImage(from: try #require(parsedFrames.last?.pngData))
        #expect(try pixelRGBA(in: ico256, x: 0, y: 0).a == 0)
        #expect(try pixelRGBA(in: ico256, x: 128, y: 128).a == 255)

        // Inspect tray.ico, tray-light.ico, and tray-dark.ico binary formats (16, 24, 32) + tray-{size}.png
        for icoName in ["tray.ico", "tray-light.ico", "tray-dark.ico"] {
            let trayICOData = try Data(contentsOf: dir.appendingPathComponent(icoName))
            let trayFrames = try parseICO(trayICOData)
            #expect(trayFrames.map(\.width) == [16, 24, 32])
            #expect(trayFrames.map(\.height) == [16, 24, 32])
        }
        let lightTrayBytes = try Data(contentsOf: dir.appendingPathComponent("tray-light.ico"))
        let darkTrayBytes = try Data(contentsOf: dir.appendingPathComponent("tray-dark.ico"))
        #expect(lightTrayBytes != darkTrayBytes)

        for size in [16, 24, 32] {
            try expectPNGDimensions(at: dir.appendingPathComponent("tray-\(size).png"), width: size, height: size)
        }

        // Verify MSIX & plated/unplated targetsize PNG dimensions
        try expectPNGDimensions(at: dir.appendingPathComponent("Square44x44Logo.png"), width: 44, height: 44)
        try expectPNGDimensions(at: dir.appendingPathComponent("Square150x150Logo.png"), width: 150, height: 150)
        try expectPNGDimensions(at: dir.appendingPathComponent("StoreLogo.png"), width: 50, height: 50)
        for size in [16, 24, 32, 48, 256] {
            try expectPNGDimensions(
                at: dir.appendingPathComponent("Square44x44Logo.targetsize-\(size).png"),
                width: size,
                height: size
            )
            let unplatedURL = dir.appendingPathComponent("Square44x44Logo.targetsize-\(size)_altform-unplated.png")
            let lightUnplatedURL = dir.appendingPathComponent("Square44x44Logo.targetsize-\(size)_altform-lightunplated.png")
            try expectPNGDimensions(at: unplatedURL, width: size, height: size)
            try expectPNGDimensions(at: lightUnplatedURL, width: size, height: size)
        }

        // Unplated targetsize must have transparent corner and opaque center
        let unplated48 = try decodePNG(at: dir.appendingPathComponent("Square44x44Logo.targetsize-48_altform-unplated.png"))
        #expect(try pixelRGBA(in: unplated48, x: 0, y: 0).a == 0)
        #expect(try pixelRGBA(in: unplated48, x: 24, y: 24).a == 255)

        // Verify BadgeLogo.scale-{100..400}.png pure-white monochrome silhouettes
        for (scale, px) in [(100, 24), (125, 30), (150, 36), (200, 48), (400, 96)] {
            let badgeURL = dir.appendingPathComponent("BadgeLogo.scale-\(scale).png")
            try expectPNGDimensions(at: badgeURL, width: px, height: px)
        }
        let badge48 = try decodePNG(at: dir.appendingPathComponent("BadgeLogo.scale-200.png"))
        #expect(try pixelRGBA(in: badge48, x: 0, y: 0).a == 0)
        let badgeCenter = try pixelRGBA(in: badge48, x: 24, y: 24)
        #expect(badgeCenter.a == 255 && badgeCenter.r == 255 && badgeCenter.g == 255 && badgeCenter.b == 255)
    }

    // MARK: - Linux Freedesktop Compiler

    @Test("LinuxFreedesktopCompiler generates all 8 hicolor sizes, 16..44px symbolic & attention PNGs, and rejects path traversal appIds")
    func linuxFreedesktopEndToEnd() throws {
        let dir = try makeTempDirectory(prefix: "linux")
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try makeTestSource(appId: "review.faber.app")
        let report = try CrossPlatformExporter.export(target: .linux, source: source, outputDirectory: dir)

        #expect(report.target == .linux)
        // 8 app sizes + 5 symbolic PNGs + 5 attention-symbolic PNGs + 1 scalable symbolic SVG = 19 files
        #expect(report.generatedFiles.count == 19)

        for size in [16, 24, 32, 48, 64, 128, 256, 512] {
            let iconURL = dir.appendingPathComponent("hicolor/\(size)x\(size)/apps/review.faber.app.png")
            try expectPNGDimensions(at: iconURL, width: size, height: size)
        }
        // Default GNOME Adwaita / Freedesktop hicolor icon must be freeform transparent foreground (no forced plate)
        let hicolor256 = try decodePNG(at: dir.appendingPathComponent("hicolor/256x256/apps/review.faber.app.png"))
        #expect(try pixelRGBA(in: hicolor256, x: 0, y: 0).a == 0)
        #expect(try pixelRGBA(in: hicolor256, x: 128, y: 128).a == 255)

        // Verify symbolic & attention-symbolic status PNGs across 16/22/24/32/44px + scalable SVG
        for size in [16, 22, 24, 32, 44] {
            try expectPNGDimensions(
                at: dir.appendingPathComponent("hicolor/\(size)x\(size)/status/review.faber.app-symbolic.png"),
                width: size,
                height: size
            )
            try expectPNGDimensions(
                at: dir.appendingPathComponent("hicolor/\(size)x\(size)/status/review.faber.app-attention-symbolic.png"),
                width: size,
                height: size
            )
        }
        let attention44 = try decodePNG(at: dir.appendingPathComponent("hicolor/44x44/status/review.faber.app-attention-symbolic.png"))
        let dotPixel = try pixelRGBA(in: attention44, x: 36, y: 36)
        #expect(dotPixel.a > 200 && dotPixel.r > 200 && dotPixel.g < 120)

        let symbolicSVGData = try Data(contentsOf: dir.appendingPathComponent("hicolor/scalable/status/review.faber.app-symbolic.svg"))
        let symbolicSVG = try #require(String(data: symbolicSVGData, encoding: .utf8))
        #expect(symbolicSVG.contains("<svg"))
        #expect(symbolicSVG.contains("viewBox=\"0 0 22 22\""))

        // Unsafe appId must throw
        let badSource = try makeTestSource(appId: "../escape")
        #expect(throws: CrossPlatformExporterError.invalidAppIdentifier("../escape")) {
            _ = try LinuxFreedesktopCompiler.compile(source: badSource, outputDirectory: dir)
        }
    }

    // MARK: - HarmonyOS NEXT Compiler

    @Test("HarmonyOSCompiler generates 1024x1024 foreground/background PNGs, monochrome notification icons, and valid layered_image.json")
    func harmonyOSEndToEnd() throws {
        let dir = try makeTempDirectory(prefix: "harmony")
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try makeTestSource()
        let report = try CrossPlatformExporter.export(target: .harmony, source: source, outputDirectory: dir)

        #expect(report.target == .harmony)
        #expect(report.generatedFiles == [
            "background.png",
            "foreground.png",
            "ic_notification.png",
            "ic_notification_24.png",
            "ic_notification_48.png",
            "layered_image.json",
        ])

        let fgURL = dir.appendingPathComponent("foreground.png")
        let bgURL = dir.appendingPathComponent("background.png")
        try expectPNGDimensions(at: fgURL, width: 1024, height: 1024)
        try expectPNGDimensions(at: bgURL, width: 1024, height: 1024)
        try expectPNGDimensions(at: dir.appendingPathComponent("ic_notification_24.png"), width: 24, height: 24)
        try expectPNGDimensions(at: dir.appendingPathComponent("ic_notification_48.png"), width: 48, height: 48)
        try expectPNGDimensions(at: dir.appendingPathComponent("ic_notification.png"), width: 72, height: 72)

        let fgImage = try decodePNG(at: fgURL)
        let bgImage = try decodePNG(at: bgURL)
        #expect(try pixelRGBA(in: fgImage, x: 4, y: 4).a == 0)
        #expect(try pixelRGBA(in: bgImage, x: 4, y: 4).a == 255)

        let notify72 = try decodePNG(at: dir.appendingPathComponent("ic_notification.png"))
        #expect(try pixelRGBA(in: notify72, x: 1, y: 1).a == 0)
        let notifyCenter = try pixelRGBA(in: notify72, x: 36, y: 36)
        #expect(notifyCenter.a == 255 && notifyCenter.r == 255 && notifyCenter.g == 255 && notifyCenter.b == 255)

        let jsonData = try Data(contentsOf: dir.appendingPathComponent("layered_image.json"))
        let decoded = try JSONDecoder().decode(HarmonyOSCompiler.LayeredImageManifest.self, from: jsonData)
        #expect(decoded.layeredImage.background == "$media:background")
        #expect(decoded.layeredImage.foreground == "$media:foreground")
    }

    // MARK: - Web / PWA Compiler

    @Test("WebPWACompiler generates crisp favicons, dark-mode adaptive favicon.svg, 192/512 maskable icons, and site.webmanifest")
    func webPWAEndToEnd() throws {
        let dir = try makeTempDirectory(prefix: "web")
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = try makeTestSource(appName: "Faber", themeColorHex: "#111827", backgroundColorHex: "#F5F4EE")
        let report = try CrossPlatformExporter.export(target: .web, source: source, outputDirectory: dir)

        #expect(report.target == .web)
        #expect(report.generatedFiles == [
            "apple-touch-icon.png",
            "favicon-16x16.png",
            "favicon-32x32.png",
            "favicon.ico",
            "favicon.svg",
            "icon-192.png",
            "icon-512.png",
            "icon-maskable-192.png",
            "icon-maskable-512.png",
            "site.webmanifest",
        ])

        // favicon.svg must be valid XML dark-mode adaptive SVG with 512x512 viewBox
        let faviconSVGData = try Data(contentsOf: dir.appendingPathComponent("favicon.svg"))
        let faviconSVG = try #require(String(data: faviconSVGData, encoding: .utf8))
        #expect(faviconSVG.contains("<svg"))
        #expect(faviconSVG.contains("viewBox=\"0 0 512 512\""))
        #expect(faviconSVG.contains("@media (prefers-color-scheme: dark)"))
        #expect(faviconSVG.contains("faber-light"))
        #expect(faviconSVG.contains("faber-dark"))
        #expect(XMLParser(data: faviconSVGData).parse() == true)

        // favicon.ico must have 3 frames: 16, 32, 48
        let faviconData = try Data(contentsOf: dir.appendingPathComponent("favicon.ico"))
        let faviconFrames = try parseICO(faviconData)
        #expect(faviconFrames.map(\.width) == [16, 32, 48])
        #expect(faviconFrames.map(\.height) == [16, 32, 48])

        // Exact PNG dimensions
        try expectPNGDimensions(at: dir.appendingPathComponent("favicon-16x16.png"), width: 16, height: 16)
        try expectPNGDimensions(at: dir.appendingPathComponent("favicon-32x32.png"), width: 32, height: 32)
        // Standard Web favicon defaults to bare transparent subject while apple-touch-icon & maskable stay full-bleed opaque
        let fav32 = try decodePNG(at: dir.appendingPathComponent("favicon-32x32.png"))
        #expect(try pixelRGBA(in: fav32, x: 0, y: 0).a == 0)
        #expect(try pixelRGBA(in: fav32, x: 16, y: 16).a == 255)
        let touch180 = try decodePNG(at: dir.appendingPathComponent("apple-touch-icon.png"))
        #expect(try pixelRGBA(in: touch180, x: 2, y: 2).a == 255)
        try expectPNGDimensions(at: dir.appendingPathComponent("apple-touch-icon.png"), width: 180, height: 180)
        try expectPNGDimensions(at: dir.appendingPathComponent("icon-192.png"), width: 192, height: 192)
        try expectPNGDimensions(at: dir.appendingPathComponent("icon-512.png"), width: 512, height: 512)
        try expectPNGDimensions(at: dir.appendingPathComponent("icon-maskable-192.png"), width: 192, height: 192)
        try expectPNGDimensions(at: dir.appendingPathComponent("icon-maskable-512.png"), width: 512, height: 512)

        // Maskable icon corner must be opaque background (red=240, green=240, blue=240), center must be blue foreground,
        // and trimmed foreground must NOT double-shrink (at x=130, 512*0.254 -> inside the 56% centered square!).
        let maskable = try decodePNG(at: dir.appendingPathComponent("icon-maskable-512.png"))
        let maskCorner = try pixelRGBA(in: maskable, x: 4, y: 4)
        let maskCenter = try pixelRGBA(in: maskable, x: 256, y: 256)
        let maskMidEdge = try pixelRGBA(in: maskable, x: 130, y: 256)
        #expect(maskCorner.a == 255)
        #expect(maskCorner.r > 200 && maskCorner.g > 200 && maskCorner.b > 200)
        #expect(maskCenter.b > 200 && maskCenter.r < 60)
        #expect(maskMidEdge.b > 200 && maskMidEdge.r < 60)

        // site.webmanifest JSON validation
        let manifestData = try Data(contentsOf: dir.appendingPathComponent("site.webmanifest"))
        let manifest = try JSONDecoder().decode(WebPWACompiler.WebManifest.self, from: manifestData)
        #expect(manifest.name == "Faber")
        #expect(manifest.shortName == "Faber")
        #expect(manifest.themeColor == "#111827")
        #expect(manifest.backgroundColor == "#F5F4EE")
        #expect(manifest.display == "standalone")
        #expect(manifest.icons.count == 4)
        #expect(manifest.icons.contains { $0.src == "icon-192.png" && $0.sizes == "192x192" && $0.purpose == "any" })
        #expect(manifest.icons.contains { $0.src == "icon-512.png" && $0.sizes == "512x512" && $0.purpose == "any" })
        #expect(manifest.icons.contains { $0.src == "icon-maskable-192.png" && $0.sizes == "192x192" && $0.purpose == "maskable" })
        #expect(manifest.icons.contains { $0.src == "icon-maskable-512.png" && $0.sizes == "512x512" && $0.purpose == "maskable" })
    }

    // MARK: - Unified Multi-Target Export & ICO Codec Validation

    @Test("CrossPlatformExporter compiles all 5 targets from an IconProject with Assets directory")
    func multiTargetExportFromIconProject() throws {
        let rootDir = try makeTempDirectory(prefix: "project-export")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let assetsDir = rootDir.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        let fgImage = try makeTestForegroundImage(size: 512)
        let fgData = try CrossPlatformImageCodec.encodePNG(fgImage)
        try fgData.write(to: assetsDir.appendingPathComponent("fg_mark.png"))

        let project = IconProject(
            name: "Faber",
            bundleIdentifier: "review.faber.app",
            background: .proceduralMaterial(.obsidian),
            foregroundLayers: [
                ForegroundLayer(name: "Mark", assetPath: "fg_mark.png", scale: 0.78),
            ]
        )

        let source = try IconExportSource(project: project, assetsDirectory: assetsDir, canvasSize: 512)
        let outDir = rootDir.appendingPathComponent("out", isDirectory: true)
        let reports = try CrossPlatformExporter.export(targets: ExportTarget.allCases, source: source, outputDirectory: outDir)

        #expect(reports.count == 5)
        #expect(Set(reports.map(\.target)) == Set(ExportTarget.allCases))
        for report in reports {
            #expect(!report.generatedFiles.isEmpty)
            #expect(report.totalBytes > 0)
            for relPath in report.generatedFiles {
                let fullURL = report.outputDirectory.appendingPathComponent(relPath)
                #expect(FileManager.default.fileExists(atPath: fullURL.path))
            }
        }
    }

    @Test("Per-platform platedBackground override restores opaque corners on Windows & Linux and triggers OpticalCraftAuditor warning")
    func perPlatformPlatedOverrideAndCraftAudit() throws {
        let dir = try makeTempDirectory(prefix: "plated-override")
        defer { try? FileManager.default.removeItem(at: dir) }

        var platedSource = try makeTestSource()
        platedSource.platformBackgroundStyles[.windows] = .platedBackground
        platedSource.platformBackgroundStyles[.linux] = .platedBackground

        let winDir = dir.appendingPathComponent("windows", isDirectory: true)
        _ = try CrossPlatformExporter.export(target: .windows, source: platedSource, outputDirectory: winDir)
        let winICO = try Data(contentsOf: winDir.appendingPathComponent("app.ico"))
        let winFrames = try parseICO(winICO)
        let win256 = try LayerNormalizer.cgImage(from: try #require(winFrames.last?.pngData))
        #expect(try pixelRGBA(in: win256, x: 0, y: 0).a == 255)

        let linuxDir = dir.appendingPathComponent("linux", isDirectory: true)
        _ = try CrossPlatformExporter.export(target: .linux, source: platedSource, outputDirectory: linuxDir)
        let linux256 = try decodePNG(at: linuxDir.appendingPathComponent("hicolor/256x256/apps/\(platedSource.appId).png"))
        // Linux plated icons inset to the GNOME Adwaita 104/128 (81.25%) rounded-squircle box on a transparent canvas.
        #expect(try pixelRGBA(in: linux256, x: 0, y: 0).a == 0)
        #expect(try pixelRGBA(in: linux256, x: 128, y: 128).a == 255)
        let platedBounds = try #require(IconCompositor.opaqueBounds(of: linux256, alphaThreshold: 128))
        let platedRatio = Double(max(platedBounds.width, platedBounds.height)) / Double(linux256.width)
        #expect(platedRatio >= 0.78 && platedRatio <= 0.84)

        // OpticalCraftAuditor: default OS-native freeform passes cleanly; forced plate on Windows/Linux warns.
        let fgData = try CrossPlatformImageCodec.encodePNG(try makeTestForegroundImage(size: 256))
        let defaultProject = IconProject(
            name: "OS Default",
            foregroundLayers: [ForegroundLayer(name: "Mark", assetPath: "fg.png", scale: 0.78)]
        )
        let defaultReport = OpticalCraftAuditor.audit(project: defaultProject, assets: ["fg.png": fgData])
        #expect(!defaultReport.warnings.contains { $0.checkID == .desktopPlateBakedOnFreeformOS })

        var platedProject = defaultProject
        platedProject.platformBackgroundStyles[.windows] = .platedBackground
        let platedReport = OpticalCraftAuditor.audit(project: platedProject, assets: ["fg.png": fgData])
        #expect(platedReport.warnings.contains { $0.checkID == .desktopPlateBakedOnFreeformOS })
    }

    @Test("ICO encoder rejects empty frames and oversized >256px frames")
    func icoEncoderValidationErrors() throws {
        #expect(throws: CrossPlatformExporterError.emptyICOFrames) {
            _ = try CrossPlatformImageCodec.encodeICO(frames: [])
        }

        let oversized = try MaterialPresets.generateSolidImage(color: .obsidianBase, canvasSize: 512)
        #expect(throws: CrossPlatformExporterError.invalidICOFrameSize(width: 512, height: 512)) {
            _ = try CrossPlatformImageCodec.encodeICO(frames: [oversized])
        }
    }

    // MARK: - Test Helpers

    private struct ParsedICOFrame {
        let width: Int
        let height: Int
        let payloadSize: Int
        let pngData: Data
    }

    private func parseICO(_ data: Data) throws -> [ParsedICOFrame] {
        #expect(data.count >= 6)
        // Magic bytes: 00 00 01 00
        #expect(data[0] == 0x00)
        #expect(data[1] == 0x00)
        #expect(data[2] == 0x01)
        #expect(data[3] == 0x00)

        let frameCount = Int(readUInt16LE(data, offset: 4))
        #expect(frameCount > 0)
        #expect(data.count >= 6 + frameCount * 16)

        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        var frames: [ParsedICOFrame] = []

        for index in 0..<frameCount {
            let entryOffset = 6 + index * 16
            let rawW = Int(data[entryOffset])
            let rawH = Int(data[entryOffset + 1])
            let expectedW = rawW == 0 ? 256 : rawW
            let expectedH = rawH == 0 ? 256 : rawH
            let byteCount = Int(readUInt32LE(data, offset: entryOffset + 8))
            let imageOffset = Int(readUInt32LE(data, offset: entryOffset + 12))

            #expect(imageOffset >= 6 + frameCount * 16)
            #expect(imageOffset + byteCount <= data.count)

            let payload = data.subdata(in: imageOffset..<(imageOffset + byteCount))
            #expect(Array(payload.prefix(8)) == pngSignature)

            let dims = try #require(LayerNormalizer.rasterDimensions(from: payload))
            #expect(Int(dims.width) == expectedW)
            #expect(Int(dims.height) == expectedH)

            frames.append(ParsedICOFrame(width: expectedW, height: expectedH, payloadSize: byteCount, pngData: payload))
        }

        return frames
    }

    private func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private func makeTestSource(
        appName: String = "TestApp",
        appId: String = "com.example.testapp",
        themeColorHex: String = "#102030",
        backgroundColorHex: String = "#F0F0F0"
    ) throws -> IconExportSource {
        let bg = try MaterialPresets.generateSolidImage(
            color: SRGBColor(red: 240.0 / 255.0, green: 240.0 / 255.0, blue: 240.0 / 255.0, alpha: 1.0),
            canvasSize: 512
        )
        let fg = try makeTestForegroundImage(size: 512)
        return IconExportSource(
            appName: appName,
            appId: appId,
            foreground: fg,
            background: bg,
            foregroundScale: 0.78,
            themeColorHex: themeColorHex,
            backgroundColorHex: backgroundColorHex
        )
    }

    private func makeTestForegroundImage(size: Int) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }

        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        // Solid royal-blue centered square covering 80% of foreground canvas
        let inset = CGFloat(size) * 0.1
        ctx.setFillColor(red: 0.08, green: 0.35, blue: 0.92, alpha: 1.0)
        ctx.fill(CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2))

        guard let image = ctx.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return image
    }

    @Test("Linux freeform, plated, preview, and symbolic status PNGs keep hollow-framed icons within Freedesktop optical bounds")
    func linuxHollowFramedIconBounds() throws {
        let dir = try makeTempDirectory(prefix: "linux-hollow")
        defer { try? FileManager.default.removeItem(at: dir) }

        let bg = try MaterialPresets.generateSolidImage(
            color: SRGBColor(red: 0.14, green: 0.18, blue: 0.28, alpha: 1.0),
            canvasSize: 512
        )
        let hollowFG = try makeHollowFramedForegroundImage(size: 512)
        let fgData = try CrossPlatformImageCodec.encodePNG(hollowFG)

        let freeformSource = IconExportSource(
            appName: "HollowApp",
            appId: "com.example.hollow",
            foreground: hollowFG,
            background: bg,
            foregroundScale: 1.0
        )

        let freeformDir = dir.appendingPathComponent("freeform", isDirectory: true)
        _ = try CrossPlatformExporter.export(target: .linux, source: freeformSource, outputDirectory: freeformDir)

        for size in [128, 512] {
            let appPNG = try decodePNG(at: freeformDir.appendingPathComponent("hicolor/\(size)x\(size)/apps/com.example.hollow.png"))
            let ink = OpticalInkMetrics.measure(appPNG)
            let ratio = Double(max(ink.inkBounds.width, ink.inkBounds.height)) / Double(size)
            #expect(ratio >= 0.78 && ratio <= 0.84, "Linux freeform \(size)px ratio \(ratio) outside 0.78...0.84")
            // Outer cable frame must stay optically centered, never slammed to origin (0, 0).
            #expect(ink.inkBounds.minX > 0 && ink.inkBounds.minY > 0)
        }

        // Symbolic status PNGs stay within KDE/GNOME bounds (22px <= 78% / 17px, 16px <= 81.25% / 13px).
        let sym22 = try decodePNG(at: freeformDir.appendingPathComponent("hicolor/22x22/status/com.example.hollow-symbolic.png"))
        let sym22Ink = OpticalInkMetrics.measure(sym22)
        #expect(sym22Ink.inkBounds.height <= 17 && (sym22Ink.inkBounds.height / 22.0) <= 0.78)

        let sym16 = try decodePNG(at: freeformDir.appendingPathComponent("hicolor/16x16/status/com.example.hollow-symbolic.png"))
        let sym16Ink = OpticalInkMetrics.measure(sym16)
        #expect(sym16Ink.inkBounds.height <= 13 && (sym16Ink.inkBounds.height / 16.0) <= 0.8125)

        // Plated Linux mode insets the rounded-squircle box to ~81.25% (never edge-to-edge 100%).
        var platedSource = freeformSource
        platedSource.platformBackgroundStyles[.linux] = .platedBackground
        let platedDir = dir.appendingPathComponent("plated", isDirectory: true)
        _ = try CrossPlatformExporter.export(target: .linux, source: platedSource, outputDirectory: platedDir)
        let plated128 = try decodePNG(at: platedDir.appendingPathComponent("hicolor/128x128/apps/com.example.hollow.png"))
        #expect(try pixelRGBA(in: plated128, x: 0, y: 0).a == 0)
        let platedOpaque = try #require(IconCompositor.opaqueBounds(of: plated128, alphaThreshold: 128))
        let platedRatio = Double(max(platedOpaque.width, platedOpaque.height)) / 128.0
        #expect(platedRatio >= 0.78 && platedRatio <= 0.84, "Linux plated 128px ratio \(platedRatio) outside 0.78...0.84")

        // Studio IconPreview matches Linux freeform optical bounds while keeping Windows freeform untouched.
        let project = IconProject(
            name: "HollowApp",
            bundleIdentifier: "com.example.hollow",
            canvasSize: 512,
            background: .solid(SRGBColor(red: 0.14, green: 0.18, blue: 0.28, alpha: 1.0)),
            foregroundLayers: [ForegroundLayer(name: "Frame", assetPath: "fg.png", scale: 1.0)]
        )
        let preview = try IconPreview(
            project: project,
            assets: ["fg.png": fgData],
            appearance: .defaultLight,
            previewSize: 128,
            dockSize: 128,
            faviconSize: 16,
            traySize: 22,
            trayPlacementSize: 18
        )
        let linuxPreview = try #require(preview.platformFreeformDesktopImages[.linux])
        let linuxPreviewInk = OpticalInkMetrics.measure(linuxPreview)
        let linuxPreviewRatio = Double(max(linuxPreviewInk.inkBounds.width, linuxPreviewInk.inkBounds.height)) / 128.0
        #expect(linuxPreviewRatio >= 0.78 && linuxPreviewRatio <= 0.84)
        #expect(linuxPreviewInk.inkBounds.minX > 0 && linuxPreviewInk.inkBounds.minY > 0)

        let windowsPreview = try #require(preview.platformFreeformDesktopImages[.windows])
        let windowsPreviewInk = OpticalInkMetrics.measure(windowsPreview)
        let windowsPreviewRatio = Double(max(windowsPreviewInk.inkBounds.width, windowsPreviewInk.inkBounds.height)) / 128.0
        #expect(windowsPreviewRatio > linuxPreviewRatio)
    }

    private func makeHollowFramedForegroundImage(size: Int) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }

        let side = CGFloat(size)
        ctx.clear(CGRect(x: 0, y: 0, width: side, height: side))

        // Hollow outer cable-ring frame with transparent center sky.
        let strokeWidth = side * 0.035
        let frameRect = CGRect(x: side * 0.08, y: side * 0.08, width: side * 0.84, height: side * 0.84)
        let framePath = IconCompositor.makeAppleSquirclePath(in: frameRect)
        ctx.addPath(framePath)
        ctx.setStrokeColor(red: 0.92, green: 0.95, blue: 0.98, alpha: 1.0)
        ctx.setLineWidth(strokeWidth)
        ctx.strokePath()

        // Asymmetric bottom-right subject simulating aMirror's Bugdroid sitting inside the cable frame.
        ctx.setFillColor(red: 0.24, green: 0.82, blue: 0.48, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: side * 0.42, y: side * 0.12, width: side * 0.40, height: side * 0.34))

        guard let image = ctx.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return image
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func expectPNGDimensions(at url: URL, width: Int, height: Int) throws {
        #expect(FileManager.default.fileExists(atPath: url.path), "Missing expected file at \(url.path)")
        let data = try Data(contentsOf: url)
        let dims = try #require(LayerNormalizer.rasterDimensions(from: data))
        #expect(Int(dims.width) == width)
        #expect(Int(dims.height) == height)
    }

    private func decodePNG(at url: URL) throws -> CGImage {
        let data = try Data(contentsOf: url)
        return try LayerNormalizer.cgImage(from: data)
    }

    private func pixelRGBA(in image: CGImage, x: Int, y: Int) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let idx = (y * image.width + x) * 4
        return (pixels[idx], pixels[idx + 1], pixels[idx + 2], pixels[idx + 3])
    }

    @Test("Per-platform foreground overrides isolate Android, Apple, and Windows exports while keeping tray on base")
    func perPlatformForegroundOverridesIsolateTargetsAndPreserveTray() throws {
        let dir = try makeTempDirectory(prefix: "per-platform")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fgPNG = try LayerNormalizer.pngData(from: try makeTestForegroundImage(size: 256))
        var layer = ForegroundLayer(name: "Mark", assetPath: "fg_mark.png", scale: 0.80)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.55), for: .android)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.65), for: .harmony)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.72), for: .web)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.86), for: .linux)
        layer.setPlatformTransform(LayerTransformOverride(scale: 0.94), for: .windows)
        let project = IconProject(
            name: "MultiScale",
            bundleIdentifier: "com.example.multiscale",
            canvasSize: 256,
            background: .solid(.crispWhiteBase),
            foregroundLayers: [layer]
        )

        let source = try IconExportSource(project: project, assets: ["fg_mark.png": fgPNG], canvasSize: 256)
        let baseExtent = OpticalInkMetrics.measure(source.foreground).inkBounds.width
        let androidSource = source.withForeground(for: .android)
        let harmonySource = source.withForeground(for: .harmony)
        let webSource = source.withForeground(for: .web)
        let linuxSource = source.withForeground(for: .linux)
        let windowsSource = source.withForeground(for: .windows)
        let androidExtent = OpticalInkMetrics.measure(androidSource.foreground).inkBounds.width
        let harmonyExtent = OpticalInkMetrics.measure(harmonySource.foreground).inkBounds.width
        let webExtent = OpticalInkMetrics.measure(webSource.foreground).inkBounds.width
        let linuxExtent = OpticalInkMetrics.measure(linuxSource.foreground).inkBounds.width
        let windowsExtent = OpticalInkMetrics.measure(windowsSource.foreground).inkBounds.width
        #expect(androidExtent < harmonyExtent)
        #expect(harmonyExtent < webExtent)
        #expect(webExtent < baseExtent)
        #expect(baseExtent < linuxExtent)
        #expect(linuxExtent < windowsExtent)

        // Tray artwork stays pinned to base 0.80 even on Android-specialized source.
        #expect(androidSource.trayIcon != nil)
        #expect(androidSource.trayIcon === source.trayIcon)

        let androidDir = dir.appendingPathComponent("android", isDirectory: true)
        let harmonyDir = dir.appendingPathComponent("harmony", isDirectory: true)
        let webDir = dir.appendingPathComponent("web", isDirectory: true)
        let linuxDir = dir.appendingPathComponent("linux", isDirectory: true)
        let windowsDir = dir.appendingPathComponent("windows", isDirectory: true)
        _ = try CrossPlatformExporter.export(target: .android, source: androidSource, outputDirectory: androidDir)
        _ = try CrossPlatformExporter.export(target: .harmony, source: harmonySource, outputDirectory: harmonyDir)
        _ = try CrossPlatformExporter.export(target: .web, source: webSource, outputDirectory: webDir)
        _ = try CrossPlatformExporter.export(target: .linux, source: linuxSource, outputDirectory: linuxDir)
        _ = try CrossPlatformExporter.export(target: .windows, source: windowsSource, outputDirectory: windowsDir)

        let androidFg = try decodePNG(at: androidDir.appendingPathComponent("res/mipmap-xxxhdpi/ic_launcher_foreground.png"))
        let harmonyFg = try decodePNG(at: harmonyDir.appendingPathComponent("foreground.png"))
        let webFav = try decodePNG(at: webDir.appendingPathComponent("favicon-32x32.png"))
        let linuxFg = try decodePNG(at: linuxDir.appendingPathComponent("hicolor/256x256/apps/com.example.multiscale.png"))
        let winFg = try decodePNG(at: windowsDir.appendingPathComponent("Square44x44Logo.targetsize-256_altform-unplated.png"))
        let androidRatio = Double(OpticalInkMetrics.measure(androidFg).inkBounds.width) / Double(androidFg.width)
        let harmonyRatio = Double(OpticalInkMetrics.measure(harmonyFg).inkBounds.width) / Double(harmonyFg.width)
        let webRatio = Double(OpticalInkMetrics.measure(webFav).inkBounds.width) / Double(webFav.width)
        let linuxRatio = Double(OpticalInkMetrics.measure(linuxFg).inkBounds.width) / Double(linuxFg.width)
        let winRatio = Double(OpticalInkMetrics.measure(winFg).inkBounds.width) / Double(winFg.width)
        #expect(androidRatio < harmonyRatio)
        #expect(harmonyRatio < webRatio)
        #expect(webRatio < linuxRatio)
        #expect(linuxRatio < winRatio)
    }
}
