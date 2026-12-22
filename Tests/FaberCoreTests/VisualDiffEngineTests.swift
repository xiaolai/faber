import CoreGraphics
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("VisualDiffEngine Tests (G-05)")
struct VisualDiffEngineTests {
    private func makeSolidPNG(
        width: Int,
        height: Int,
        background: (CGFloat, CGFloat, CGFloat),
        accentRect: (CGRect, (CGFloat, CGFloat, CGFloat))? = nil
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

        if let (rect, color) = accentRect {
            ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1.0)
            ctx.fill(rect)
        }

        guard let img = ctx.makeImage() else {
            throw VisualDiffError.imageCreationFailed
        }
        return try LayerNormalizer.pngData(from: img)
    }

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-diff-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Overlapping masks cannot yield a passing diff without measurable pixels")
    func fullyMaskedImage() throws {
        let dir = try makeTempDir("masked")
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("sample.png")
        let heatmap = dir.appendingPathComponent("heat.png")
        try makeSolidPNG(width: 20, height: 10, background: (1, 0, 0)).write(to: image)
        let masks = [IgnoreRegion(x: 0, y: 0, width: 14, height: 10),
                     IgnoreRegion(x: 12, y: 0, width: 8, height: 10)]
        #expect(throws: VisualDiffError.fullyMaskedImage) {
            try VisualDiffEngine.diffImages(beforeURL: image, afterURL: image, heatmapOutputURL: heatmap,
                                            threshold: 1, ssimThreshold: 0, ignoreRegions: masks)
        }
        #expect(!FileManager.default.fileExists(atPath: heatmap.path))
        let rgba = [UInt8](repeating: 255, count: 20 * 10 * 4)
        #expect(VisualDiffEngine.computeSSIM(beforeRGBA: rgba, afterRGBA: rgba, width: 20, height: 10,
                                             ignoreRegions: masks) == 0)
    }

    @Test("Coverage uses the union of masks and admits exactly ten percent")
    func minimumCoverage() throws {
        let dir = try makeTempDir("coverage")
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("sample.png")
        try makeSolidPNG(width: 20, height: 10, background: (0, 0, 0)).write(to: image)
        let mask = IgnoreRegion(x: 0, y: 0, width: 18, height: 10)
        let receipt = try VisualDiffEngine.diffImages(beforeURL: image, afterURL: image, ignoreRegions: [mask, mask])
        #expect(receipt.passed)
        let sparse = [mask, IgnoreRegion(x: 18, y: 0, width: 1, height: 1)]
        #expect(throws: VisualDiffError.insufficientCoverage) {
            try VisualDiffEngine.diffAuditRuns(runAURL: image, runBURL: image, ignoreRegions: sparse)
        }
        let explicit = try VisualDiffEngine.diffImages(beforeURL: image, afterURL: image,
                                                       ignoreRegions: sparse, allowSparseCoverage: true)
        #expect(explicit.passed)
        #expect(throws: VisualDiffError.fullyMaskedImage) {
            try VisualDiffEngine.diffImages(beforeURL: image, afterURL: image,
                ignoreRegions: [.init(x: 0, y: 0, width: 20, height: 10)], allowSparseCoverage: true)
        }
    }

    @Test("Identical PNGs produce 0.0 pixelDiffRatio, 0 dhashDistance, and passed=true")
    func identicalPNGsZeroDiff() throws {
        let dir = try makeTempDir("identical")
        defer { try? FileManager.default.removeItem(at: dir) }

        let png = try makeSolidPNG(
            width: 128,
            height: 128,
            background: (0.12, 0.22, 0.38),
            accentRect: (CGRect(x: 16, y: 16, width: 48, height: 96), (0.95, 0.85, 0.25))
        )
        let beforeURL = dir.appendingPathComponent("before.png")
        let afterURL = dir.appendingPathComponent("after.png")
        try png.write(to: beforeURL)
        try png.write(to: afterURL)

        let receipt = try VisualDiffEngine.diffImages(beforeURL: beforeURL, afterURL: afterURL)
        #expect(receipt.passed == true)
        #expect(receipt.pixelDiffRatio == 0.0)
        #expect(receipt.pixelDiffPercent == 0.0)
        #expect(receipt.dhashDistance == 0)
        #expect(receipt.beforeHash == receipt.afterHash)
        #expect(receipt.contactSheetPath == nil)
        #expect(receipt.structuralDelta == nil)
    }

    @Test("Modified PNGs produce non-zero pixelDiffRatio, dHash distance, and valid contact sheet PNG")
    func modifiedPNGsDiffAndContactSheet() throws {
        let dir = try makeTempDir("modified")
        defer { try? FileManager.default.removeItem(at: dir) }

        let beforePNG = try makeSolidPNG(
            width: 160,
            height: 120,
            background: (0.10, 0.14, 0.20),
            accentRect: (CGRect(x: 10, y: 10, width: 60, height: 100), (0.95, 0.95, 0.95))
        )
        let afterPNG = try makeSolidPNG(
            width: 160,
            height: 120,
            background: (0.10, 0.14, 0.20),
            accentRect: (CGRect(x: 90, y: 10, width: 60, height: 100), (0.92, 0.25, 0.30))
        )
        let beforeURL = dir.appendingPathComponent("before.png")
        let afterURL = dir.appendingPathComponent("after.png")
        let sheetURL = dir.appendingPathComponent("contact-sheet.png")
        try beforePNG.write(to: beforeURL)
        try afterPNG.write(to: afterURL)

        let receipt = try VisualDiffEngine.diffImages(
            beforeURL: beforeURL,
            afterURL: afterURL,
            outputContactSheetURL: sheetURL,
            threshold: 0.01
        )
        #expect(receipt.passed == false)
        #expect(receipt.pixelDiffRatio > 0.5)
        #expect(receipt.dhashDistance > 0)
        #expect(receipt.contactSheetPath == sheetURL.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: sheetURL.path))

        let sheetData = try Data(contentsOf: sheetURL)
        let sheetImage = try LayerNormalizer.cgImage(from: sheetData)
        // 3 panels of 160px + padding/gutters -> width > 480.
        #expect(sheetImage.width > 480)
        #expect(sheetImage.height > 120)

        // With generous threshold, same diff passes.
        let lenient = try VisualDiffEngine.diffImages(
            beforeURL: beforeURL,
            afterURL: afterURL,
            threshold: 0.95
        )
        #expect(lenient.passed == true)
    }

    @Test("Sidecar JSON structural bounds metadata populates structuralDelta")
    func sidecarStructuralBoundsDelta() throws {
        let dir = try makeTempDir("structural")
        defer { try? FileManager.default.removeItem(at: dir) }

        let png = try makeSolidPNG(width: 64, height: 64, background: (0.2, 0.2, 0.2))
        let beforeURL = dir.appendingPathComponent("screenA.png")
        let afterURL = dir.appendingPathComponent("screenB.png")
        try png.write(to: beforeURL)
        try png.write(to: afterURL)

        let beforeMeta = """
        {
          "elements": [
            { "id": "header", "frame": { "x": 0, "y": 0, "width": 320, "height": 48 } },
            { "id": "legacy-btn", "frame": { "x": 16, "y": 60, "width": 100, "height": 36 } }
          ]
        }
        """
        let afterMeta = """
        {
          "elements": [
            { "id": "header", "frame": { "x": 0, "y": 8, "width": 320, "height": 48 } },
            { "id": "new-cta", "frame": { "x": 16, "y": 72, "width": 120, "height": 40 } }
          ]
        }
        """
        try Data(beforeMeta.utf8).write(to: dir.appendingPathComponent("screenA.json"))
        try Data(afterMeta.utf8).write(to: dir.appendingPathComponent("screenB.json"))

        let receipt = try VisualDiffEngine.diffImages(beforeURL: beforeURL, afterURL: afterURL)
        let delta = try #require(receipt.structuralDelta)
        #expect(delta.beforeCount == 2)
        #expect(delta.afterCount == 2)
        #expect(delta.addedIds == ["new-cta"])
        #expect(delta.removedIds == ["legacy-btn"])
        #expect(delta.movedCount == 1)
        #expect(abs(delta.maxCenterDeltaPx - 8.0) < 0.01)
    }

    @Test("Audit run directory comparison aggregates screenshots and verdicts")
    func auditRunDirectoryDiff() throws {
        let dir = try makeTempDir("audit-runs")
        defer { try? FileManager.default.removeItem(at: dir) }

        let runA = dir.appendingPathComponent("runA", isDirectory: true)
        let runB = dir.appendingPathComponent("runB", isDirectory: true)
        let outDir = dir.appendingPathComponent("diff-out", isDirectory: true)
        try FileManager.default.createDirectory(at: runA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runB, withIntermediateDirectories: true)

        let homePNG = try makeSolidPNG(width: 80, height: 80, background: (0.15, 0.25, 0.45))
        let settingsChangedPNG = try makeSolidPNG(
            width: 80,
            height: 80,
            background: (0.15, 0.25, 0.45),
            accentRect: (CGRect(x: 0, y: 0, width: 40, height: 80), (0.9, 0.2, 0.2))
        )

        try homePNG.write(to: runA.appendingPathComponent("home.png"))
        try homePNG.write(to: runB.appendingPathComponent("home.png"))
        try homePNG.write(to: runA.appendingPathComponent("settings.png"))
        try settingsChangedPNG.write(to: runB.appendingPathComponent("settings.png"))

        try Data("{\"verdict\":\"PASS\"}".utf8).write(to: runA.appendingPathComponent("receipt.json"))
        try Data("{\"verdict\":\"FAIL\"}".utf8).write(to: runB.appendingPathComponent("receipt.json"))

        let auditDiff = try VisualDiffEngine.diffAuditRuns(
            runAURL: runA,
            runBURL: runB,
            outputPathURL: outDir,
            threshold: 0.01
        )
        #expect(auditDiff.passed == false)
        #expect(auditDiff.verdictA == "PASS")
        #expect(auditDiff.verdictB == "FAIL")
        #expect(auditDiff.items.count == 2)
        #expect(auditDiff.maxPixelDiffRatio > 0.45)
        #expect(auditDiff.contactSheetPath != nil)
    }
}

extension VisualDiffEngineTests {
    @Test func duplicateSidecarIDsUseFirstFrame() throws {
        let root = try makeTempDir("duplicate-ids")
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try makeSolidPNG(width: 16, height: 16, background: (1, 1, 1))
        let before = root.appendingPathComponent("a.png")
        let after = root.appendingPathComponent("b.png")
        try png.write(to: before)
        try png.write(to: after)
        let first = #"{"id":"header","x":0,"y":0,"width":10,"height":10}"#
        let other = #"{"id":"header","x":9,"y":0,"width":10,"height":10}"#
        try Data("[\(first),\(other)]".utf8).write(to: root.appendingPathComponent("a.json"))
        try Data("[\(first)]".utf8).write(to: root.appendingPathComponent("b.json"))
        let diff = try VisualDiffEngine.diffImages(beforeURL: before, afterURL: after)
        #expect(diff.structuralDelta?.movedCount == 0)
    }

    @Test func baselineComponentRejectsEmbeddedNul() throws {
        let store = VisualBaselineStore()
        #expect(throws: VisualBaselineError.invalidComponent(field: "name", value: "a\0b")) {
            try store.loadRecord(platform: "ios", name: "a\0b")
        }
    }
}
