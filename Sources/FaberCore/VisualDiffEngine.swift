import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Visual Diff Errors

public enum VisualDiffError: Error, LocalizedError, Equatable, Sendable {
    case fileNotFound(String)
    case invalidThreshold(Double)
    case imageDecodingFailed(String)
    case contextCreationFailed
    case imageCreationFailed
    case noComparableImages(String, String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "File not found at '\(path)'."
        case .invalidThreshold(let value):
            return "Invalid diff threshold '\(value)': expected a finite value in 0.0...1.0."
        case .imageDecodingFailed(let path):
            return "Failed to decode image at '\(path)'."
        case .contextCreationFailed:
            return "Failed to allocate CoreGraphics bitmap context for visual diff."
        case .imageCreationFailed:
            return "Failed to materialize contact sheet image."
        case .noComparableImages(let runA, let runB):
            return "No comparable PNG screenshots found between '\(runA)' and '\(runB)'."
        }
    }
}

// MARK: - Models

public struct ImageDimensions: Codable, Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public struct StructuralBoundsDelta: Codable, Equatable, Hashable, Sendable {
    public let beforeCount: Int
    public let afterCount: Int
    public let addedIds: [String]
    public let removedIds: [String]
    public let movedCount: Int
    public let maxCenterDeltaPx: Double
    public let maxSizeDeltaPx: Double
    public let metadataSource: String

    public init(
        beforeCount: Int,
        afterCount: Int,
        addedIds: [String],
        removedIds: [String],
        movedCount: Int,
        maxCenterDeltaPx: Double,
        maxSizeDeltaPx: Double,
        metadataSource: String
    ) {
        self.beforeCount = beforeCount
        self.afterCount = afterCount
        self.addedIds = addedIds
        self.removedIds = removedIds
        self.movedCount = movedCount
        self.maxCenterDeltaPx = maxCenterDeltaPx
        self.maxSizeDeltaPx = maxSizeDeltaPx
        self.metadataSource = metadataSource
    }
}

public struct VisualDiffReceipt: Codable, Equatable, Hashable, Sendable {
    public let passed: Bool
    public let pixelDiffRatio: Double
    public let pixelDiffPercent: Double
    public let threshold: Double
    public let dhashDistance: Int
    public let beforeHash: String
    public let afterHash: String
    public let beforeSize: ImageDimensions
    public let afterSize: ImageDimensions
    public let before: String
    public let after: String
    public let contactSheetPath: String?
    public let structuralDelta: StructuralBoundsDelta?

    public init(
        passed: Bool,
        pixelDiffRatio: Double,
        pixelDiffPercent: Double,
        threshold: Double,
        dhashDistance: Int,
        beforeHash: String,
        afterHash: String,
        beforeSize: ImageDimensions,
        afterSize: ImageDimensions,
        before: String,
        after: String,
        contactSheetPath: String? = nil,
        structuralDelta: StructuralBoundsDelta? = nil
    ) {
        self.passed = passed
        self.pixelDiffRatio = pixelDiffRatio
        self.pixelDiffPercent = pixelDiffPercent
        self.threshold = threshold
        self.dhashDistance = dhashDistance
        self.beforeHash = beforeHash
        self.afterHash = afterHash
        self.beforeSize = beforeSize
        self.afterSize = afterSize
        self.before = before
        self.after = after
        self.contactSheetPath = contactSheetPath
        self.structuralDelta = structuralDelta
    }
}

public struct AuditRunDiffItem: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let status: String
    public let diff: VisualDiffReceipt?

    public init(name: String, status: String, diff: VisualDiffReceipt?) {
        self.name = name
        self.status = status
        self.diff = diff
    }
}

public struct AuditDiffReceipt: Codable, Equatable, Hashable, Sendable {
    public let passed: Bool
    public let pixelDiffRatio: Double
    public let maxPixelDiffRatio: Double
    public let threshold: Double
    public let dhashDistance: Int
    public let before: String
    public let after: String
    public let contactSheetPath: String?
    public let verdictA: String?
    public let verdictB: String?
    public let structuralDelta: StructuralBoundsDelta?
    public let items: [AuditRunDiffItem]

    public init(
        passed: Bool,
        pixelDiffRatio: Double,
        maxPixelDiffRatio: Double,
        threshold: Double,
        dhashDistance: Int,
        before: String,
        after: String,
        contactSheetPath: String? = nil,
        verdictA: String? = nil,
        verdictB: String? = nil,
        structuralDelta: StructuralBoundsDelta? = nil,
        items: [AuditRunDiffItem] = []
    ) {
        self.passed = passed
        self.pixelDiffRatio = pixelDiffRatio
        self.maxPixelDiffRatio = maxPixelDiffRatio
        self.threshold = threshold
        self.dhashDistance = dhashDistance
        self.before = before
        self.after = after
        self.contactSheetPath = contactSheetPath
        self.verdictA = verdictA
        self.verdictB = verdictB
        self.structuralDelta = structuralDelta
        self.items = items
    }
}

// MARK: - VisualDiffEngine

/// CoreGraphics-backed pixel diff, 64-bit dHash perceptual distance, structural bounds delta,
/// and 3-panel side-by-side + heatmap contact-sheet renderer.
public enum VisualDiffEngine {
    public static let defaultThreshold: Double = 0.01
    public static let defaultChannelTolerance: UInt8 = 2

    /// Compares two image files, computes pixel diff ratio + dHash Hamming distance + optional
    /// sidecar structural bounds delta, and optionally renders a side-by-side + heatmap contact sheet PNG.
    public static func diffImages(
        beforeURL: URL,
        afterURL: URL,
        outputContactSheetURL: URL? = nil,
        threshold: Double = defaultThreshold,
        channelTolerance: UInt8 = defaultChannelTolerance
    ) throws -> VisualDiffReceipt {
        guard threshold.isFinite, threshold >= 0.0, threshold <= 1.0 else {
            throw VisualDiffError.invalidThreshold(threshold)
        }
        let fm = FileManager.default
        let resolvedBefore = beforeURL.standardizedFileURL
        let resolvedAfter = afterURL.standardizedFileURL

        guard fm.fileExists(atPath: resolvedBefore.path) else {
            throw VisualDiffError.fileNotFound(resolvedBefore.path)
        }
        guard fm.fileExists(atPath: resolvedAfter.path) else {
            throw VisualDiffError.fileNotFound(resolvedAfter.path)
        }

        let beforeData = try Data(contentsOf: resolvedBefore)
        let afterData = try Data(contentsOf: resolvedAfter)

        let beforeImage: CGImage
        do {
            beforeImage = try LayerNormalizer.cgImage(from: beforeData)
        } catch {
            throw VisualDiffError.imageDecodingFailed(resolvedBefore.path)
        }

        let afterImage: CGImage
        do {
            afterImage = try LayerNormalizer.cgImage(from: afterData)
        } catch {
            throw VisualDiffError.imageDecodingFailed(resolvedAfter.path)
        }

        let canvasWidth = max(beforeImage.width, afterImage.width)
        let canvasHeight = max(beforeImage.height, afterImage.height)
        guard canvasWidth > 0, canvasHeight > 0 else {
            throw VisualDiffError.imageDecodingFailed(resolvedBefore.path)
        }

        let beforeRGBA = try renderRGBA(image: beforeImage, canvasWidth: canvasWidth, canvasHeight: canvasHeight)
        let afterRGBA = try renderRGBA(image: afterImage, canvasWidth: canvasWidth, canvasHeight: canvasHeight)

        let totalPixels = canvasWidth * canvasHeight
        var diffPixels = 0
        var heatmapRGBA = [UInt8](repeating: 0, count: totalPixels * 4)

        for idx in 0..<totalPixels {
            let offset = idx * 4
            let dr = abs(Int(beforeRGBA[offset]) - Int(afterRGBA[offset]))
            let dg = abs(Int(beforeRGBA[offset + 1]) - Int(afterRGBA[offset + 1]))
            let db = abs(Int(beforeRGBA[offset + 2]) - Int(afterRGBA[offset + 2]))
            let da = abs(Int(beforeRGBA[offset + 3]) - Int(afterRGBA[offset + 3]))
            let maxDelta = max(max(dr, dg), max(db, da))

            if maxDelta > Int(channelTolerance) {
                diffPixels += 1
                // Vivid crimson/magenta highlight scaled by delta intensity.
                let intensity = min(1.0, max(0.45, Double(maxDelta) / 255.0))
                heatmapRGBA[offset] = 255
                heatmapRGBA[offset + 1] = UInt8(clamping: Int((1.0 - intensity) * 70.0))
                heatmapRGBA[offset + 2] = UInt8(clamping: Int(85.0 + (1.0 - intensity) * 60.0))
                heatmapRGBA[offset + 3] = 255
            } else {
                // Dimmed grayscale backdrop of after image for spatial context.
                let lum = Int(
                    0.299 * Double(afterRGBA[offset])
                    + 0.587 * Double(afterRGBA[offset + 1])
                    + 0.114 * Double(afterRGBA[offset + 2])
                )
                let dimmed = UInt8(clamping: Int(Double(lum) * 0.28) + 14)
                heatmapRGBA[offset] = dimmed
                heatmapRGBA[offset + 1] = dimmed
                heatmapRGBA[offset + 2] = dimmed
                heatmapRGBA[offset + 3] = 255
            }
        }

        let pixelDiffRatio = totalPixels > 0 ? Double(diffPixels) / Double(totalPixels) : 0.0
        let roundedRatio = (pixelDiffRatio * 1_000_000.0).rounded() / 1_000_000.0
        let roundedPercent = (pixelDiffRatio * 10_000.0).rounded() / 100.0

        let hashBefore = try computeDHash64(image: beforeImage)
        let hashAfter = try computeDHash64(image: afterImage)
        let dhashDist = (hashBefore ^ hashAfter).nonzeroBitCount

        var writtenContactSheetPath: String?
        if let outputContactSheetURL {
            let resolvedOut = outputContactSheetURL.standardizedFileURL
            let heatmapImage = try makeCGImage(fromRGBA: heatmapRGBA, width: canvasWidth, height: canvasHeight)
            let contactSheet = try renderContactSheet(
                before: beforeImage,
                after: afterImage,
                heatmap: heatmapImage
            )
            let pngBytes = try LayerNormalizer.pngData(from: contactSheet)
            try fm.createDirectory(at: resolvedOut.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pngBytes.write(to: resolvedOut, options: .atomic)
            writtenContactSheetPath = resolvedOut.path
        }

        let structuralDelta = computeOptionalStructuralDelta(beforeURL: resolvedBefore, afterURL: resolvedAfter)
        let passed = pixelDiffRatio <= threshold

        return VisualDiffReceipt(
            passed: passed,
            pixelDiffRatio: roundedRatio,
            pixelDiffPercent: roundedPercent,
            threshold: threshold,
            dhashDistance: dhashDist,
            beforeHash: String(format: "%016llx", hashBefore),
            afterHash: String(format: "%016llx", hashAfter),
            beforeSize: ImageDimensions(width: beforeImage.width, height: beforeImage.height),
            afterSize: ImageDimensions(width: afterImage.width, height: afterImage.height),
            before: resolvedBefore.path,
            after: resolvedAfter.path,
            contactSheetPath: writtenContactSheetPath,
            structuralDelta: structuralDelta
        )
    }

    /// Compares two audit run directories (or two direct image files) and emits an aggregate `AuditDiffReceipt`.
    public static func diffAuditRuns(
        runAURL: URL,
        runBURL: URL,
        outputPathURL: URL? = nil,
        threshold: Double = defaultThreshold
    ) throws -> AuditDiffReceipt {
        guard threshold.isFinite, threshold >= 0.0, threshold <= 1.0 else {
            throw VisualDiffError.invalidThreshold(threshold)
        }
        let fm = FileManager.default
        let resolvedA = runAURL.standardizedFileURL
        let resolvedB = runBURL.standardizedFileURL

        var isDirA: ObjCBool = false
        var isDirB: ObjCBool = false
        guard fm.fileExists(atPath: resolvedA.path, isDirectory: &isDirA) else {
            throw VisualDiffError.fileNotFound(resolvedA.path)
        }
        guard fm.fileExists(atPath: resolvedB.path, isDirectory: &isDirB) else {
            throw VisualDiffError.fileNotFound(resolvedB.path)
        }

        // Direct image-to-image comparison mode.
        if !isDirA.boolValue && !isDirB.boolValue {
            let single = try diffImages(
                beforeURL: resolvedA,
                afterURL: resolvedB,
                outputContactSheetURL: outputPathURL,
                threshold: threshold
            )
            return AuditDiffReceipt(
                passed: single.passed,
                pixelDiffRatio: single.pixelDiffRatio,
                maxPixelDiffRatio: single.pixelDiffRatio,
                threshold: threshold,
                dhashDistance: single.dhashDistance,
                before: resolvedA.path,
                after: resolvedB.path,
                contactSheetPath: single.contactSheetPath,
                verdictA: nil,
                verdictB: nil,
                structuralDelta: single.structuralDelta,
                items: [AuditRunDiffItem(name: resolvedA.lastPathComponent, status: "matched", diff: single)]
            )
        }

        let pngsA = collectRelativePNGs(in: resolvedA)
        let pngsB = collectRelativePNGs(in: resolvedB)
        let allNames = Set(pngsA.keys).union(pngsB.keys).sorted()
        guard !allNames.isEmpty else {
            throw VisualDiffError.noComparableImages(resolvedA.path, resolvedB.path)
        }

        let verdictA = readAuditVerdict(in: resolvedA)
        let verdictB = readAuditVerdict(in: resolvedB)

        var items: [AuditRunDiffItem] = []
        var ratioSum = 0.0
        var matchedCount = 0
        var maxRatio = 0.0
        var maxDHash = 0
        var allPassed = true
        var firstContactSheet: String?

        let outIsPNG = outputPathURL?.pathExtension.lowercased() == "png"
        if let outputPathURL, !outIsPNG {
            try fm.createDirectory(at: outputPathURL, withIntermediateDirectories: true)
        }

        for name in allNames {
            switch (pngsA[name], pngsB[name]) {
            case let (urlA?, urlB?):
                let contactOut: URL?
                if let outputPathURL {
                    if outIsPNG {
                        contactOut = firstContactSheet == nil ? outputPathURL : nil
                    } else {
                        let safeName = name.replacingOccurrences(of: "/", with: "_")
                        contactOut = outputPathURL.appendingPathComponent("diff-\(safeName)", isDirectory: false)
                    }
                } else {
                    contactOut = nil
                }

                let diff = try diffImages(
                    beforeURL: urlA,
                    afterURL: urlB,
                    outputContactSheetURL: contactOut,
                    threshold: threshold
                )
                if firstContactSheet == nil {
                    firstContactSheet = diff.contactSheetPath
                }
                ratioSum += diff.pixelDiffRatio
                matchedCount += 1
                maxRatio = max(maxRatio, diff.pixelDiffRatio)
                maxDHash = max(maxDHash, diff.dhashDistance)
                if !diff.passed { allPassed = false }
                items.append(AuditRunDiffItem(name: name, status: "matched", diff: diff))

            case (_?, nil):
                allPassed = false
                items.append(AuditRunDiffItem(name: name, status: "removed", diff: nil))

            case (nil, _?):
                allPassed = false
                items.append(AuditRunDiffItem(name: name, status: "added", diff: nil))

            case (nil, nil):
                break
            }
        }

        let meanRatio = matchedCount > 0 ? ((ratioSum / Double(matchedCount)) * 1_000_000.0).rounded() / 1_000_000.0 : 1.0
        let structuralDelta = computeDirectoryStructuralDelta(runA: resolvedA, runB: resolvedB)

        return AuditDiffReceipt(
            passed: allPassed && matchedCount > 0,
            pixelDiffRatio: meanRatio,
            maxPixelDiffRatio: maxRatio,
            threshold: threshold,
            dhashDistance: maxDHash,
            before: resolvedA.path,
            after: resolvedB.path,
            contactSheetPath: firstContactSheet,
            verdictA: verdictA,
            verdictB: verdictB,
            structuralDelta: structuralDelta,
            items: items
        )
    }

    // MARK: - dHash (64-bit Difference Hash)

    /// Computes a 64-bit horizontal gradient difference hash (dHash) over a 9x8 grayscale resample.
    public static func computeDHash64(image: CGImage) throws -> UInt64 {
        let width = 9
        let height = 8
        var gray = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()

        try gray.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  )
            else {
                throw VisualDiffError.contextCreationFailed
            }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        var hash: UInt64 = 0
        var bitIndex: UInt64 = 0
        for y in 0..<height {
            let rowStart = y * width
            for x in 0..<8 {
                if gray[rowStart + x] > gray[rowStart + x + 1] {
                    hash |= (1 << bitIndex)
                }
                bitIndex += 1
            }
        }
        return hash
    }

    // MARK: - CoreGraphics Rendering Helpers

    private static func renderRGBA(image: CGImage, canvasWidth: Int, canvasHeight: Int) throws -> [UInt8] {
        let bytesPerRow = canvasWidth * 4
        var buffer = [UInt8](repeating: 0, count: canvasHeight * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: canvasWidth,
                      height: canvasHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                throw VisualDiffError.contextCreationFailed
            }
            ctx.clear(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
            // Anchor image at top-left in CoreGraphics flipped-Y coordinate space.
            let yOrigin = canvasHeight - image.height
            ctx.draw(image, in: CGRect(x: 0, y: yOrigin, width: image.width, height: image.height))
        }
        return buffer
    }

    private static func makeCGImage(fromRGBA pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bytesPerRow = width * 4
        var copy = pixels
        let result: CGImage? = copy.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                return nil
            }
            return ctx.makeImage()
        }
        guard let image = result else {
            throw VisualDiffError.imageCreationFailed
        }
        return image
    }

    /// Renders a crisp 3-panel side-by-side contact sheet (`[Before] | [After] | [Diff Heatmap]`).
    private static func renderContactSheet(
        before: CGImage,
        after: CGImage,
        heatmap: CGImage
    ) throws -> CGImage {
        let maxPanelWidth = 640
        let sourceW = max(before.width, max(after.width, heatmap.width))
        let sourceH = max(before.height, max(after.height, heatmap.height))
        let scale = sourceW > maxPanelWidth ? Double(maxPanelWidth) / Double(sourceW) : 1.0
        let panelW = max(1, Int((Double(sourceW) * scale).rounded()))
        let panelH = max(1, Int((Double(sourceH) * scale).rounded()))

        let padding = 16
        let gutter = 12
        let accentBarH = 6
        let sheetW = padding * 2 + panelW * 3 + gutter * 2
        let sheetH = padding * 2 + accentBarH + 6 + panelH

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sheetW,
            height: sheetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw VisualDiffError.contextCreationFailed
        }

        // Slate-charcoal background.
        ctx.setFillColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))

        let panels: [(CGImage, (CGFloat, CGFloat, CGFloat))] = [
            (before, (0.28, 0.58, 0.96)),   // Blue accent: Before
            (after, (0.22, 0.78, 0.52)),    // Green accent: After
            (heatmap, (0.98, 0.24, 0.42)),  // Crimson accent: Diff Heatmap
        ]

        ctx.interpolationQuality = .high
        for (idx, (img, accent)) in panels.enumerated() {
            let x = padding + idx * (panelW + gutter)
            let panelRect = CGRect(x: x, y: padding, width: panelW, height: panelH)
            let barRect = CGRect(x: x, y: padding + panelH + 6, width: panelW, height: accentBarH)

            // Subtle panel frame fill.
            ctx.setFillColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1.0)
            ctx.fill(panelRect)

            // Draw image preserving aspect ratio inside panel.
            let drawW = min(Double(panelW), Double(img.width) * scale)
            let drawH = min(Double(panelH), Double(img.height) * scale)
            let drawRect = CGRect(
                x: Double(x) + (Double(panelW) - drawW) / 2.0,
                y: Double(padding) + (Double(panelH) - drawH) / 2.0,
                width: drawW,
                height: drawH
            )
            ctx.draw(img, in: drawRect)

            // Crisp border.
            ctx.setStrokeColor(red: 0.26, green: 0.28, blue: 0.34, alpha: 1.0)
            ctx.setLineWidth(1.0)
            ctx.stroke(panelRect.insetBy(dx: 0.5, dy: 0.5))

            // Top color-coded accent bar.
            ctx.setFillColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 1.0)
            ctx.fill(barRect)
        }

        guard let image = ctx.makeImage() else {
            throw VisualDiffError.imageCreationFailed
        }
        return image
    }

    // MARK: - Optional Structural Bounds Delta

    private struct BoundsNode {
        let id: String
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var centerX: Double { x + width / 2.0 }
        var centerY: Double { y + height / 2.0 }
    }

    private static func computeOptionalStructuralDelta(beforeURL: URL, afterURL: URL) -> StructuralBoundsDelta? {
        guard let metaBefore = findSidecarJSON(for: beforeURL),
              let metaAfter = findSidecarJSON(for: afterURL) else {
            return nil
        }
        return compareBoundsJSON(beforeURL: metaBefore, afterURL: metaAfter, source: "sidecar-json")
    }

    private static func computeDirectoryStructuralDelta(runA: URL, runB: URL) -> StructuralBoundsDelta? {
        let candidates = ["accessibility.json", "bounds.json", "elements.json", "layout.json"]
        let fm = FileManager.default
        for name in candidates {
            let a = runA.appendingPathComponent(name)
            let b = runB.appendingPathComponent(name)
            if fm.fileExists(atPath: a.path), fm.fileExists(atPath: b.path) {
                if let delta = compareBoundsJSON(beforeURL: a, afterURL: b, source: name) {
                    return delta
                }
            }
        }
        return nil
    }

    private static func findSidecarJSON(for imageURL: URL) -> URL? {
        let fm = FileManager.default
        let replaced = imageURL.deletingPathExtension().appendingPathExtension("json")
        if fm.fileExists(atPath: replaced.path) {
            return replaced
        }
        let appended = URL(fileURLWithPath: imageURL.path + ".json")
        if fm.fileExists(atPath: appended.path) {
            return appended
        }
        return nil
    }

    private static func compareBoundsJSON(beforeURL: URL, afterURL: URL, source: String) -> StructuralBoundsDelta? {
        guard let beforeNodes = parseBoundsNodes(from: beforeURL),
              let afterNodes = parseBoundsNodes(from: afterURL) else {
            return nil
        }

        let beforeMap = Dictionary(uniqueKeysWithValues: beforeNodes.map { ($0.id, $0) })
        let afterMap = Dictionary(uniqueKeysWithValues: afterNodes.map { ($0.id, $0) })

        let added = Set(afterMap.keys).subtracting(beforeMap.keys).sorted()
        let removed = Set(beforeMap.keys).subtracting(afterMap.keys).sorted()

        var movedCount = 0
        var maxCenterDelta = 0.0
        var maxSizeDelta = 0.0

        for (id, bNode) in beforeMap {
            guard let aNode = afterMap[id] else { continue }
            let centerDelta = hypot(aNode.centerX - bNode.centerX, aNode.centerY - bNode.centerY)
            let sizeDelta = max(abs(aNode.width - bNode.width), abs(aNode.height - bNode.height))
            maxCenterDelta = max(maxCenterDelta, centerDelta)
            maxSizeDelta = max(maxSizeDelta, sizeDelta)
            if centerDelta > 1.0 || sizeDelta > 1.0 {
                movedCount += 1
            }
        }

        return StructuralBoundsDelta(
            beforeCount: beforeNodes.count,
            afterCount: afterNodes.count,
            addedIds: added,
            removedIds: removed,
            movedCount: movedCount,
            maxCenterDeltaPx: (maxCenterDelta * 100.0).rounded() / 100.0,
            maxSizeDeltaPx: (maxSizeDelta * 100.0).rounded() / 100.0,
            metadataSource: source
        )
    }

    private static func parseBoundsNodes(from url: URL) -> [BoundsNode]? {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        let rawArray: [[String: Any]]?
        if let arr = raw as? [[String: Any]] {
            rawArray = arr
        } else if let dict = raw as? [String: Any] {
            rawArray = (dict["elements"] as? [[String: Any]])
                ?? (dict["nodes"] as? [[String: Any]])
                ?? (dict["bounds"] as? [[String: Any]])
        } else {
            rawArray = nil
        }

        guard let entries = rawArray else { return nil }
        var nodes: [BoundsNode] = []
        for (idx, entry) in entries.enumerated() {
            let id = (entry["id"] as? String)
                ?? (entry["identifier"] as? String)
                ?? (entry["name"] as? String)
                ?? (entry["label"] as? String)
                ?? "node-\(idx)"
            let frameDict = (entry["frame"] as? [String: Any])
                ?? (entry["bounds"] as? [String: Any])
                ?? entry
            guard let x = doubleValue(frameDict["x"]),
                  let y = doubleValue(frameDict["y"]),
                  let w = doubleValue(frameDict["width"] ?? frameDict["w"]),
                  let h = doubleValue(frameDict["height"] ?? frameDict["h"])
            else {
                continue
            }
            nodes.append(BoundsNode(id: id, x: x, y: y, width: w, height: h))
        }
        return nodes
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let num = any as? NSNumber { return num.doubleValue }
        if let str = any as? String { return Double(str) }
        return nil
    }

    // MARK: - Audit Directory Helpers

    private static func collectRelativePNGs(in directory: URL) -> [String: URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return [:]
        }
        var results: [String: URL] = [:]
        let basePath = directory.standardizedFileURL.path
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "png" else { continue }
            let lowerName = fileURL.lastPathComponent.lowercased()
            if lowerName.contains("contact-sheet") || lowerName.hasPrefix("diff-") {
                continue
            }
            let full = fileURL.standardizedFileURL.path
            let rel: String
            if full.hasPrefix(basePath + "/") {
                rel = String(full.dropFirst(basePath.count + 1))
            } else {
                rel = fileURL.lastPathComponent
            }
            results[rel] = fileURL.standardizedFileURL
        }
        return results
    }

    private static func readAuditVerdict(in directory: URL) -> String? {
        let fm = FileManager.default
        for candidate in ["receipt.json", "audit.json", "verdict.json"] {
            let fileURL = directory.appendingPathComponent(candidate)
            guard fm.fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            if let verdict = dict["verdict"] as? String {
                return verdict
            }
            if let overall = dict["overallVerdict"] as? String {
                return overall
            }
        }
        return nil
    }
}
