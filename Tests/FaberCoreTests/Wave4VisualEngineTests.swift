import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Wave 4 Visual Engine Tests (SSIM, Baselines, Grid Contact Sheet)")
struct Wave4VisualEngineTests {
    private func makeTestPNG(
        width: Int,
        height: Int,
        background: (CGFloat, CGFloat, CGFloat),
        rects: [(CGRect, (CGFloat, CGFloat, CGFloat))] = []
    ) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw VisualDiffError.contextCreationFailed
        }
        ctx.setFillColor(red: background.0, green: background.1, blue: background.2, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (rect, color) in rects {
            ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1.0)
            ctx.fill(rect)
        }
        guard let image = ctx.makeImage() else {
            throw VisualDiffError.imageCreationFailed
        }
        return try LayerNormalizer.pngData(from: image)
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave4-core-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("SSIM is 1.0 for identical PNGs and drops sharply for regressed PNGs with heatmap output")
    func ssimScoresAndHeatmapOutput() throws {
        let dir = try makeTempDir("ssim")
        defer { try? FileManager.default.removeItem(at: dir) }

        let basePNG = try makeTestPNG(
            width: 160,
            height: 120,
            background: (0.12, 0.16, 0.24),
            rects: [
                (CGRect(x: 12, y: 12, width: 56, height: 96), (0.92, 0.94, 0.98)),
                (CGRect(x: 84, y: 20, width: 64, height: 32), (0.25, 0.65, 0.96)),
            ]
        )
        let regressedPNG = try makeTestPNG(
            width: 160,
            height: 120,
            background: (0.88, 0.86, 0.82),
            rects: [
                (CGRect(x: 90, y: 12, width: 56, height: 96), (0.90, 0.22, 0.28)),
            ]
        )

        let beforeURL = dir.appendingPathComponent("before.png")
        let sameURL = dir.appendingPathComponent("same.png")
        let afterURL = dir.appendingPathComponent("after.png")
        let heatmapURL = dir.appendingPathComponent("heatmap.png")
        try basePNG.write(to: beforeURL)
        try basePNG.write(to: sameURL)
        try regressedPNG.write(to: afterURL)

        let identical = try VisualDiffEngine.diffImages(
            beforeURL: beforeURL,
            afterURL: sameURL,
            threshold: 0.01,
            ssimThreshold: 0.99
        )
        #expect(identical.passed == true)
        #expect(identical.ssim == 1.0)
        #expect(identical.ssimThreshold == 0.99)
        #expect(identical.pixelDiffRatio == 0.0)

        let regressed = try VisualDiffEngine.diffImages(
            beforeURL: beforeURL,
            afterURL: afterURL,
            heatmapOutputURL: heatmapURL,
            threshold: 0.05,
            ssimThreshold: 0.95
        )
        #expect(regressed.passed == false)
        #expect(regressed.ssim < 0.60)
        #expect(regressed.ssim >= 0.0)
        #expect(regressed.heatmapPath == heatmapURL.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: heatmapURL.path))

        let hmImage = try LayerNormalizer.cgImage(from: try Data(contentsOf: heatmapURL))
        #expect(hmImage.width == 160)
        #expect(hmImage.height == 120)
    }

    @Test("Ignore regions mask dynamic status areas from both SSIM and pixel diff")
    func ignoreRegionsMaskDynamicChanges() throws {
        let dir = try makeTempDir("ignore")
        defer { try? FileManager.default.removeItem(at: dir) }

        // CoreGraphics origin is bottom-left; top bar y=[100..120) in CG maps to top-down y=[0..20) in RGBA buffer.
        let pngA = try makeTestPNG(
            width: 120,
            height: 120,
            background: (0.14, 0.18, 0.26),
            rects: [
                (CGRect(x: 0, y: 100, width: 120, height: 20), (0.95, 0.20, 0.20)),
                (CGRect(x: 20, y: 20, width: 80, height: 60), (0.30, 0.72, 0.56)),
            ]
        )
        let pngB = try makeTestPNG(
            width: 120,
            height: 120,
            background: (0.14, 0.18, 0.26),
            rects: [
                (CGRect(x: 0, y: 100, width: 120, height: 20), (0.20, 0.85, 0.95)),
                (CGRect(x: 20, y: 20, width: 80, height: 60), (0.30, 0.72, 0.56)),
            ]
        )
        let urlA = dir.appendingPathComponent("a.png")
        let urlB = dir.appendingPathComponent("b.png")
        try pngA.write(to: urlA)
        try pngB.write(to: urlB)

        let unmasked = try VisualDiffEngine.diffImages(
            beforeURL: urlA,
            afterURL: urlB,
            threshold: 0.01,
            ssimThreshold: 0.98
        )
        #expect(unmasked.passed == false)
        #expect(unmasked.pixelDiffRatio > 0.10)

        let topBarIgnore = try IgnoreRegion.parse("0,0,120,24")
        let masked = try VisualDiffEngine.diffImages(
            beforeURL: urlA,
            afterURL: urlB,
            threshold: 0.01,
            ssimThreshold: 0.99,
            ignoreRegions: [topBarIgnore]
        )
        #expect(masked.passed == true)
        #expect(masked.pixelDiffRatio == 0.0)
        #expect(masked.ssim == 1.0)
        #expect(masked.ignoredRegionCount == 1)
    }

    @Test("VisualBaselineStore saves, lists, checks with SSIM, and rejects path traversal")
    func canonicalBaselineStoreLifecycle() throws {
        let dir = try makeTempDir("baselines")
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeDir = dir.appendingPathComponent("store", isDirectory: true)
        let store = VisualBaselineStore(rootURL: storeDir)

        let macPNG = try makeTestPNG(
            width: 128,
            height: 96,
            background: (0.12, 0.16, 0.22),
            rects: [(CGRect(x: 16, y: 16, width: 96, height: 64), (0.30, 0.62, 0.95))]
        )
        let iosPNG = try makeTestPNG(
            width: 96,
            height: 160,
            background: (0.96, 0.97, 0.99),
            rects: [(CGRect(x: 12, y: 24, width: 72, height: 48), (0.48, 0.36, 0.94))]
        )
        let regressedMacPNG = try makeTestPNG(
            width: 128,
            height: 96,
            background: (0.92, 0.25, 0.30),
            rects: [(CGRect(x: 16, y: 16, width: 96, height: 64), (0.98, 0.90, 0.20))]
        )

        let macFile = dir.appendingPathComponent("mac-home.png")
        let iosFile = dir.appendingPathComponent("ios-home.png")
        let badMacFile = dir.appendingPathComponent("mac-regressed.png")
        try macPNG.write(to: macFile)
        try iosPNG.write(to: iosFile)
        try regressedMacPNG.write(to: badMacFile)

        let savedMac = try store.save(imageURL: macFile, platform: "macos", name: "home", theme: "dark", posture: "desktop")
        #expect(savedMac.ok == true)
        #expect(savedMac.action == "saved")
        #expect(savedMac.baseline.id == "macos/home/dark/desktop")
        #expect(savedMac.baseline.width == 128)
        #expect(savedMac.baseline.height == 96)
        #expect(savedMac.baseline.sha256.count == 64)

        _ = try store.save(imageURL: iosFile, platform: "ios", name: "home", theme: "light", posture: "phone")

        let allList = try store.list()
        #expect(allList.count == 2)
        #expect(allList.baselines.map(\.platform) == ["ios", "macos"])

        let iosOnly = try store.list(platform: "ios")
        #expect(iosOnly.count == 1)
        #expect(iosOnly.baselines.first?.id == "ios/home/light/phone")

        let passCheck = try store.check(
            imageURL: macFile,
            platform: "macos",
            name: "home",
            theme: "dark",
            posture: "desktop",
            minSSIM: 0.98
        )
        #expect(passCheck.passed == true)
        #expect(passCheck.diff.ssim == 1.0)

        let heatmapURL = dir.appendingPathComponent("baseline-fail-heatmap.png")
        let failCheck = try store.check(
            imageURL: badMacFile,
            platform: "macos",
            name: "home",
            theme: "dark",
            posture: "desktop",
            threshold: 0.02,
            minSSIM: 0.95,
            heatmapOutputURL: heatmapURL
        )
        #expect(failCheck.passed == false)
        #expect(failCheck.diff.ssim < 0.70)
        #expect(FileManager.default.fileExists(atPath: heatmapURL.path))

        #expect(throws: VisualBaselineError.self) {
            _ = try store.save(imageURL: macFile, platform: "../escape", name: "home")
        }
    }

    @Test("Multi-platform labeled grid contact sheet renders crisp composite PNG with metadata")
    func multiPlatformGridContactSheet() throws {
        let dir = try makeTempDir("grid")
        defer { try? FileManager.default.removeItem(at: dir) }

        let platforms: [(String, (CGFloat, CGFloat, CGFloat), Int, Int)] = [
            ("macOS", (0.14, 0.24, 0.42), 320, 200),
            ("iOS", (0.28, 0.20, 0.48), 180, 320),
            ("Android", (0.12, 0.36, 0.26), 180, 320),
            ("Web", (0.44, 0.28, 0.14), 320, 200),
        ]

        var inputs: [ContactSheetInput] = []
        for (name, bg, w, h) in platforms {
            let png = try makeTestPNG(
                width: w,
                height: h,
                background: bg,
                rects: [(CGRect(x: 16, y: 16, width: w - 32, height: h - 32), (0.94, 0.95, 0.97))]
            )
            let url = dir.appendingPathComponent("\(name.lowercased()).png")
            try png.write(to: url)
            inputs.append(ContactSheetInput(label: name, platform: name.lowercased(), imageURL: url, badge: "PASS"))
        }

        let outURL = dir.appendingPathComponent("multi-platform-grid.png")
        let receipt = try VisualDiffEngine.renderGridContactSheet(
            items: inputs,
            outputURL: outURL,
            columns: 2,
            cellWidth: 360,
            cellHeight: 240,
            title: "Faber Wave 4 Matrix"
        )
        #expect(receipt.ok == true)
        #expect(receipt.columns == 2)
        #expect(receipt.rows == 2)
        #expect(receipt.cellCount == 4)
        #expect(receipt.title == "Faber Wave 4 Matrix")
        #expect(FileManager.default.fileExists(atPath: outURL.path))

        let sheetCG = try LayerNormalizer.cgImage(from: try Data(contentsOf: outURL))
        #expect(sheetCG.width == receipt.width)
        #expect(sheetCG.height == receipt.height)
        #expect(sheetCG.width > 720)
        #expect(sheetCG.height > 540)
    }
}
