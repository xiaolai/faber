#if FABER_RUST_CORE
import FaberRust
#endif
import CoreGraphics
import CoreText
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
    case invalidIgnoreRegion(String)
    case fullyMaskedImage
    case insufficientCoverage
    case noContactSheetInputs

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
        case .invalidIgnoreRegion(let raw):
            return "Invalid ignore region '\(raw)': expected 'x,y,width,height' with non-negative integers and positive width/height."
        case .fullyMaskedImage:
            return "Cannot compare images without any unmasked pixels or SSIM windows."
        case .insufficientCoverage:
            return "Visual comparison requires at least 10% unmasked pixel coverage."
        case .noContactSheetInputs:
            return "Contact sheet requires at least one PNG input."
        }
    }
}

// MARK: - Ignore Region & Contact Sheet Models

public struct IgnoreRegion: Codable, Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = max(0, x)
        self.y = max(0, y)
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public func contains(px: Int, py: Int) -> Bool {
        x >= 0 && y >= 0 && px >= x && px - x < width && py >= y && py - y < height
    }

    public static func parse(_ raw: String) throws -> IgnoreRegion {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 4,
              let x = Int(parts[0]),
              let y = Int(parts[1]),
              let w = Int(parts[2]),
              let h = Int(parts[3]),
              x >= 0, y >= 0, w > 0, h > 0
        else {
            throw VisualDiffError.invalidIgnoreRegion(raw)
        }
        return IgnoreRegion(x: x, y: y, width: w, height: h)
    }
}

public struct ContactSheetInput: Equatable, Hashable, Sendable {
    public let label: String
    public let platform: String?
    public let imageURL: URL
    public let subtitle: String?
    public let badge: String?

    public init(
        label: String,
        platform: String? = nil,
        imageURL: URL,
        subtitle: String? = nil,
        badge: String? = nil
    ) {
        self.label = label
        self.platform = platform
        self.imageURL = imageURL
        self.subtitle = subtitle
        self.badge = badge
    }
}

public struct ContactSheetCellMeta: Codable, Equatable, Hashable, Sendable {
    public let label: String
    public let platform: String?
    public let sourcePath: String
    public let sourceWidth: Int
    public let sourceHeight: Int
    public let row: Int
    public let column: Int
    public let badge: String?

    public init(
        label: String,
        platform: String?,
        sourcePath: String,
        sourceWidth: Int,
        sourceHeight: Int,
        row: Int,
        column: Int,
        badge: String?
    ) {
        self.label = label
        self.platform = platform
        self.sourcePath = sourcePath
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.row = row
        self.column = column
        self.badge = badge
    }
}

public struct ContactSheetReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let outputPath: String
    public let width: Int
    public let height: Int
    public let columns: Int
    public let rows: Int
    public let cellCount: Int
    public let title: String?
    public let cells: [ContactSheetCellMeta]

    public init(
        ok: Bool = true,
        outputPath: String,
        width: Int,
        height: Int,
        columns: Int,
        rows: Int,
        cellCount: Int,
        title: String? = nil,
        cells: [ContactSheetCellMeta]
    ) {
        self.ok = ok
        self.outputPath = outputPath
        self.width = width
        self.height = height
        self.columns = columns
        self.rows = rows
        self.cellCount = cellCount
        self.title = title
        self.cells = cells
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
    public let ssim: Double
    public let ssimThreshold: Double?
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
    public let heatmapPath: String?
    public let contactSheetPath: String?
    public let ignoredRegionCount: Int
    public let structuralDelta: StructuralBoundsDelta?

    public init(
        passed: Bool,
        ssim: Double = 1.0,
        ssimThreshold: Double? = nil,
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
        heatmapPath: String? = nil,
        contactSheetPath: String? = nil,
        ignoredRegionCount: Int = 0,
        structuralDelta: StructuralBoundsDelta? = nil
    ) {
        self.passed = passed
        self.ssim = ssim
        self.ssimThreshold = ssimThreshold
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
        self.heatmapPath = heatmapPath
        self.contactSheetPath = contactSheetPath
        self.ignoredRegionCount = ignoredRegionCount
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
    public let minSSIM: Double
    public let meanSSIM: Double
    public let ssimThreshold: Double?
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
        minSSIM: Double = 1.0,
        meanSSIM: Double = 1.0,
        ssimThreshold: Double? = nil,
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
        self.minSSIM = minSSIM
        self.meanSSIM = meanSSIM
        self.ssimThreshold = ssimThreshold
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

/// CoreGraphics-backed perceptual SSIM, pixel diff, 64-bit dHash perceptual distance,
/// structural bounds delta, standalone heatmap, 3-panel diff strip, and multi-platform grid contact-sheet renderer.
public enum VisualDiffEngine {
    public static let defaultThreshold: Double = 0.01
    public static let defaultSSIMThreshold: Double = 0.95
    public static let defaultChannelTolerance: UInt8 = 2

    /// Compares two image files, computes perceptual SSIM + pixel diff ratio + dHash Hamming distance + optional
    /// sidecar structural bounds delta, and optionally renders a standalone heatmap PNG and/or 3-panel contact sheet PNG.
    public static func diffImages(
        beforeURL: URL,
        afterURL: URL,
        outputContactSheetURL: URL? = nil,
        heatmapOutputURL: URL? = nil,
        threshold: Double = defaultThreshold,
        ssimThreshold: Double? = nil,
        channelTolerance: UInt8 = defaultChannelTolerance,
        ignoreRegions: [IgnoreRegion] = [],
        allowSparseCoverage: Bool = false
    ) throws -> VisualDiffReceipt {
        guard threshold.isFinite, threshold >= 0.0, threshold <= 1.0 else {
            throw VisualDiffError.invalidThreshold(threshold)
        }
        if let ssimThreshold {
            guard ssimThreshold.isFinite, ssimThreshold >= 0.0, ssimThreshold <= 1.0 else {
                throw VisualDiffError.invalidThreshold(ssimThreshold)
            }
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
        #if FABER_RUST_CORE
        var heatmapRGBA = [UInt8](repeating: 0, count: totalPixels * 4)
        let metrics = heatmapRGBA.withUnsafeMutableBufferPointer { buffer in
            compareRGBA(beforeRGBA, afterRGBA, canvasWidth, canvasHeight, ignoreRegions,
                        channelTolerance, allowSparseCoverage, buffer.baseAddress)
        }
        guard let metrics else { throw VisualDiffError.contextCreationFailed }
        switch metrics.status {
        case 0: break
        case 1: throw VisualDiffError.fullyMaskedImage
        case 2: throw VisualDiffError.insufficientCoverage
        default: throw VisualDiffError.contextCreationFailed
        }
        let pixelDiffRatio = Double(metrics.changed) / Double(metrics.evaluated)
        let rawSSIM = metrics.ssim
        #else
        var evaluatedPixels = 0
        var diffPixels = 0
        var heatmapRGBA = [UInt8](repeating: 0, count: totalPixels * 4)
        let hasIgnore = !ignoreRegions.isEmpty

        for py in 0..<canvasHeight {
            let rowBase = py * canvasWidth
            for px in 0..<canvasWidth {
                let idx = rowBase + px
                let offset = idx * 4

                if hasIgnore && ignoreRegions.contains(where: { $0.contains(px: px, py: py) }) {
                    // Cool slate-blue tint indicating an ignored dynamic region.
                    heatmapRGBA[offset] = 48
                    heatmapRGBA[offset + 1] = 62
                    heatmapRGBA[offset + 2] = 84
                    heatmapRGBA[offset + 3] = 255
                    continue
                }

                evaluatedPixels += 1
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
                    let red = 0.299 * Double(afterRGBA[offset])
                    let green = 0.587 * Double(afterRGBA[offset + 1])
                    let blue = 0.114 * Double(afterRGBA[offset + 2])
                    let lum = Int(red + green + blue)
                    let dimmed = UInt8(clamping: Int(Double(lum) * 0.28) + 14)
                    heatmapRGBA[offset] = dimmed
                    heatmapRGBA[offset + 1] = dimmed
                    heatmapRGBA[offset + 2] = dimmed
                    heatmapRGBA[offset + 3] = 255
                }
            }
        }

        guard evaluatedPixels > 0 else { throw VisualDiffError.fullyMaskedImage }
        guard allowSparseCoverage || Double(evaluatedPixels) / Double(totalPixels) >= 0.10 else {
            throw VisualDiffError.insufficientCoverage
        }
        let pixelDiffRatio = Double(diffPixels) / Double(evaluatedPixels)
        #endif
        let roundedRatio = (pixelDiffRatio * 1_000_000.0).rounded() / 1_000_000.0
        let roundedPercent = (pixelDiffRatio * 10_000.0).rounded() / 100.0

        #if !FABER_RUST_CORE
        guard let rawSSIM = measuredSSIM(
            beforeRGBA: beforeRGBA,
            afterRGBA: afterRGBA,
            width: canvasWidth,
            height: canvasHeight,
            ignoreRegions: ignoreRegions
        ) else { throw VisualDiffError.fullyMaskedImage }
        #endif
        let roundedSSIM = (rawSSIM * 1_000_000.0).rounded() / 1_000_000.0

        let hashBefore = try computeDHash64(image: beforeImage)
        let hashAfter = try computeDHash64(image: afterImage)
        let dhashDist = (hashBefore ^ hashAfter).nonzeroBitCount

        var cachedHeatmapImage: CGImage?
        var writtenHeatmapPath: String?
        if let heatmapOutputURL {
            let resolvedHeatmap = heatmapOutputURL.standardizedFileURL
            let hm = try makeCGImage(fromRGBA: heatmapRGBA, width: canvasWidth, height: canvasHeight)
            cachedHeatmapImage = hm
            let pngBytes = try LayerNormalizer.pngData(from: hm)
            try fm.createDirectory(at: resolvedHeatmap.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pngBytes.write(to: resolvedHeatmap, options: .atomic)
            writtenHeatmapPath = resolvedHeatmap.path
        }

        var writtenContactSheetPath: String?
        if let outputContactSheetURL {
            let resolvedOut = outputContactSheetURL.standardizedFileURL
            let heatmapImage: CGImage
            if let cachedHeatmapImage {
                heatmapImage = cachedHeatmapImage
            } else {
                heatmapImage = try makeCGImage(fromRGBA: heatmapRGBA, width: canvasWidth, height: canvasHeight)
            }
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
        let pixelPassed = pixelDiffRatio <= threshold
        let ssimPassed = ssimThreshold.map { rawSSIM >= $0 } ?? true
        let passed = pixelPassed && ssimPassed

        return VisualDiffReceipt(
            passed: passed,
            ssim: roundedSSIM,
            ssimThreshold: ssimThreshold,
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
            heatmapPath: writtenHeatmapPath,
            contactSheetPath: writtenContactSheetPath,
            ignoredRegionCount: ignoreRegions.count,
            structuralDelta: structuralDelta
        )
    }

    /// Computes Wang et al. (2004) Structural Similarity Index (SSIM) averaged across R, G, B channels
    /// using sliding 8x8 windows with standard constants C1 = (0.01 * 255)^2, C2 = (0.03 * 255)^2.
    /// Evaluating all three RGB channels catches both luminance/structural shifts and iso-luminant UI color regressions.
    public static func computeSSIM(
        beforeRGBA: [UInt8],
        afterRGBA: [UInt8],
        width: Int,
        height: Int,
        ignoreRegions: [IgnoreRegion] = []
    ) -> Double {
        // Preserve the nonthrowing scalar API. Receipts distinguish absent data
        // from a measured zero, even when thresholds would permit that score.
        measuredSSIM(beforeRGBA: beforeRGBA, afterRGBA: afterRGBA, width: width,
                     height: height, ignoreRegions: ignoreRegions) ?? 0
    }

    #if FABER_RUST_CORE
    private static func measuredSSIM(
        beforeRGBA: [UInt8], afterRGBA: [UInt8], width: Int, height: Int, ignoreRegions: [IgnoreRegion]
    ) -> Double? {
        guard let metrics = compareRGBA(beforeRGBA, afterRGBA, width, height, ignoreRegions, 0, true, nil),
              metrics.status == 0 else { return nil }
        return metrics.ssim
    }

    private static func compareRGBA(
        _ before: [UInt8], _ after: [UInt8], _ width: Int, _ height: Int,
        _ regions: [IgnoreRegion], _ tolerance: UInt8, _ sparse: Bool, _ heatmap: UnsafeMutablePointer<UInt8>?
    ) -> FaberVisualMetrics? {
        guard width > 0, height > 0, width <= min(before.count, after.count) / 4 / height else { return nil }
        var mask = [UInt8]()
        if !regions.isEmpty {
            mask = [UInt8](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width where regions.contains(where: { $0.contains(px: x, py: y) }) {
                    mask[y * width + x] = 1
                }
            }
        }
        return mask.withUnsafeBufferPointer { bytes in
            faber_visual_compare_v1(before, after, width, height, bytes.isEmpty ? nil : bytes.baseAddress,
                                    heatmap, tolerance, sparse ? 1 : 0)
        }
    }
    #else
    private static func measuredSSIM(
        beforeRGBA: [UInt8], afterRGBA: [UInt8], width: Int, height: Int, ignoreRegions: [IgnoreRegion]
    ) -> Double? {
        guard width > 0, height > 0, width <= min(beforeRGBA.count, afterRGBA.count) / 4 / height
        else { return nil }
        let totalPixels = width * height

        let c1 = 6.5025   // (0.01 * 255)^2
        let c2 = 58.5225  // (0.03 * 255)^2

        var ignoredMask = ignoreRegions.isEmpty ? [Bool]() : [Bool](repeating: false, count: totalPixels)
        let hasIgnore = !ignoreRegions.isEmpty
        if hasIgnore {
            for py in 0..<height {
                let rowBase = py * width
                for px in 0..<width {
                    if ignoreRegions.contains(where: { $0.contains(px: px, py: py) }) {
                        ignoredMask[rowBase + px] = true
                    }
                }
            }
        }

        let windowSize = min(8, min(width, height))
        let stride: Int
        if max(width, height) >= 512 {
            stride = 4
        } else if max(width, height) >= 128 {
            stride = 2
        } else {
            stride = 1
        }

        var ssimSum = 0.0
        var windowCount = 0

        var y = 0
        while y <= height - windowSize {
            var x = 0
            while x <= width - windowSize {
                var sumAR = 0.0, sumBR = 0.0, sumAAR = 0.0, sumBBR = 0.0, sumABR = 0.0
                var sumAG = 0.0, sumBG = 0.0, sumAAG = 0.0, sumBBG = 0.0, sumABG = 0.0
                var sumABl = 0.0, sumBBl = 0.0, sumAABl = 0.0, sumBBBl = 0.0, sumABBl = 0.0
                var count = 0

                for wy in 0..<windowSize {
                    let rowBase = (y + wy) * width + x
                    for wx in 0..<windowSize {
                        let idx = rowBase + wx
                        if hasIgnore && ignoredMask[idx] {
                            continue
                        }
                        let off = idx * 4
                        let aR = Double(beforeRGBA[off])
                        let aG = Double(beforeRGBA[off + 1])
                        let aB = Double(beforeRGBA[off + 2])
                        let bR = Double(afterRGBA[off])
                        let bG = Double(afterRGBA[off + 1])
                        let bB = Double(afterRGBA[off + 2])

                        sumAR += aR; sumBR += bR; sumAAR += aR * aR; sumBBR += bR * bR; sumABR += aR * bR
                        sumAG += aG; sumBG += bG; sumAAG += aG * aG; sumBBG += bG * bG; sumABG += aG * bG
                        sumABl += aB; sumBBl += bB; sumAABl += aB * aB; sumBBBl += bB * bB; sumABBl += aB * bB
                        count += 1
                    }
                }

                if count > 0 {
                    let invN = 1.0 / Double(count)

                    func channelSSIM(_ sA: Double, _ sB: Double, _ sAA: Double, _ sBB: Double, _ sAB: Double) -> Double {
                        let muA = sA * invN
                        let muB = sB * invN
                        let varA = max(0.0, sAA * invN - muA * muA)
                        let varB = max(0.0, sBB * invN - muB * muB)
                        let covAB = sAB * invN - muA * muB
                        let num = (2.0 * muA * muB + c1) * (2.0 * covAB + c2)
                        let den = (muA * muA + muB * muB + c1) * (varA + varB + c2)
                        return den > 0.0 ? max(0.0, min(1.0, num / den)) : 1.0
                    }

                    let rSSIM = channelSSIM(sumAR, sumBR, sumAAR, sumBBR, sumABR)
                    let gSSIM = channelSSIM(sumAG, sumBG, sumAAG, sumBBG, sumABG)
                    let bSSIM = channelSSIM(sumABl, sumBBl, sumAABl, sumBBBl, sumABBl)
                    ssimSum += (rSSIM + gSSIM + bSSIM) / 3.0
                    windowCount += 1
                }

                x += stride
            }
            y += stride
        }

        guard windowCount > 0 else { return nil }
        return max(0.0, min(1.0, ssimSum / Double(windowCount)))
    }

    #endif

    /// Compares two audit run directories (or two direct image files) and emits an aggregate `AuditDiffReceipt`.
    public static func diffAuditRuns(
        runAURL: URL,
        runBURL: URL,
        outputPathURL: URL? = nil,
        heatmapOutputURL: URL? = nil,
        threshold: Double = defaultThreshold,
        ssimThreshold: Double? = nil,
        ignoreRegions: [IgnoreRegion] = [],
        allowSparseCoverage: Bool = false
    ) throws -> AuditDiffReceipt {
        guard threshold.isFinite, threshold >= 0.0, threshold <= 1.0 else {
            throw VisualDiffError.invalidThreshold(threshold)
        }
        if let ssimThreshold {
            guard ssimThreshold.isFinite, ssimThreshold >= 0.0, ssimThreshold <= 1.0 else {
                throw VisualDiffError.invalidThreshold(ssimThreshold)
            }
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
                heatmapOutputURL: heatmapOutputURL,
                threshold: threshold,
                ssimThreshold: ssimThreshold,
                ignoreRegions: ignoreRegions,
                allowSparseCoverage: allowSparseCoverage
            )
            return AuditDiffReceipt(
                passed: single.passed,
                minSSIM: single.ssim,
                meanSSIM: single.ssim,
                ssimThreshold: ssimThreshold,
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
        var ssimSum = 0.0
        var minSSIM = 1.0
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
                    threshold: threshold,
                    ssimThreshold: ssimThreshold,
                    ignoreRegions: ignoreRegions,
                    allowSparseCoverage: allowSparseCoverage
                )
                if firstContactSheet == nil {
                    firstContactSheet = diff.contactSheetPath
                }
                ratioSum += diff.pixelDiffRatio
                ssimSum += diff.ssim
                minSSIM = min(minSSIM, diff.ssim)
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
        let meanSSIM = matchedCount > 0 ? ((ssimSum / Double(matchedCount)) * 1_000_000.0).rounded() / 1_000_000.0 : 0.0
        let structuralDelta = computeDirectoryStructuralDelta(runA: resolvedA, runB: resolvedB)

        return AuditDiffReceipt(
            passed: allPassed && matchedCount > 0,
            minSSIM: matchedCount > 0 ? minSSIM : 0.0,
            meanSSIM: meanSSIM,
            ssimThreshold: ssimThreshold,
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

    // MARK: - Multi-Platform Labeled Grid Contact Sheet

    /// Renders a multi-platform labeled N-cell composite grid PNG contact sheet with crisp CoreText labels,
    /// platform color-coded accent bars, dimensions, and optional title banner.
    public static func renderGridContactSheet(
        items: [ContactSheetInput],
        outputURL: URL,
        columns: Int? = nil,
        cellWidth: Int = 480,
        cellHeight: Int = 320,
        title: String? = nil
    ) throws -> ContactSheetReceipt {
        guard !items.isEmpty else {
            throw VisualDiffError.noContactSheetInputs
        }

        let fm = FileManager.default
        let resolvedOut = outputURL.standardizedFileURL

        struct LoadedCell {
            let input: ContactSheetInput
            let image: CGImage
        }

        var loaded: [LoadedCell] = []
        loaded.reserveCapacity(items.count)
        for item in items {
            let resolved = item.imageURL.standardizedFileURL
            guard fm.fileExists(atPath: resolved.path) else {
                throw VisualDiffError.fileNotFound(resolved.path)
            }
            let data = try Data(contentsOf: resolved)
            let cgImage: CGImage
            do {
                cgImage = try LayerNormalizer.cgImage(from: data)
            } catch {
                throw VisualDiffError.imageDecodingFailed(resolved.path)
            }
            loaded.append(LoadedCell(input: item, image: cgImage))
        }

        let safeCellW = max(160, cellWidth)
        let safeCellH = max(120, cellHeight)
        let resolvedCols: Int
        if let columns, columns > 0 {
            resolvedCols = min(columns, loaded.count)
        } else if loaded.count <= 3 {
            resolvedCols = loaded.count
        } else if loaded.count <= 6 {
            resolvedCols = 3
        } else {
            resolvedCols = 4
        }
        let rows = (loaded.count + resolvedCols - 1) / resolvedCols

        let outerPadding = 24
        let gutter = 16
        let accentH = 5
        let headerH = 34
        let titleBannerH = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? 48 : 0
        let cellTotalH = accentH + headerH + safeCellH

        let sheetW = outerPadding * 2 + resolvedCols * safeCellW + max(0, resolvedCols - 1) * gutter
        let sheetH = outerPadding * 2 + titleBannerH + rows * cellTotalH + max(0, rows - 1) * gutter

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

        // Deep charcoal background.
        ctx.setFillColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))
        ctx.interpolationQuality = .high

        // Optional top title banner (in CG coordinates, y=0 is bottom, so top is sheetH).
        if let titleText = title?.trimmingCharacters(in: .whitespacesAndNewlines), !titleText.isEmpty {
            let bannerY = sheetH - outerPadding - titleBannerH + 12
            drawTextLine(
                ctx: ctx,
                text: titleText,
                x: CGFloat(outerPadding),
                y: CGFloat(bannerY),
                fontSize: 20,
                bold: true,
                color: (0.95, 0.96, 0.98)
            )
            let countLabel = "\(loaded.count) platform\(loaded.count == 1 ? "" : "s") • \(resolvedCols)×\(rows) grid"
            drawTextLine(
                ctx: ctx,
                text: countLabel,
                x: CGFloat(sheetW - outerPadding - 210),
                y: CGFloat(bannerY + 3),
                fontSize: 13,
                bold: false,
                color: (0.62, 0.66, 0.74)
            )
        }

        var cellMetas: [ContactSheetCellMeta] = []
        cellMetas.reserveCapacity(loaded.count)

        for (index, cell) in loaded.enumerated() {
            let row = index / resolvedCols
            let col = index % resolvedCols

            let cellX = outerPadding + col * (safeCellW + gutter)
            // Top-down row layout converted to CoreGraphics bottom-up Y.
            let cellTopFromTop = outerPadding + titleBannerH + row * (cellTotalH + gutter)
            let cellBottomY = sheetH - cellTopFromTop - cellTotalH

            let cardRect = CGRect(x: cellX, y: cellBottomY, width: safeCellW, height: cellTotalH)
            let imageAreaRect = CGRect(x: cellX, y: cellBottomY, width: safeCellW, height: safeCellH)
            let headerRect = CGRect(x: cellX, y: cellBottomY + safeCellH, width: safeCellW, height: headerH)
            let accentRect = CGRect(x: cellX, y: cellBottomY + safeCellH + headerH, width: safeCellW, height: accentH)

            // Card & image backdrop.
            ctx.setFillColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1.0)
            ctx.fill(cardRect)
            ctx.setFillColor(red: 0.10, green: 0.11, blue: 0.14, alpha: 1.0)
            ctx.fill(imageAreaRect)

            // Header strip fill.
            ctx.setFillColor(red: 0.15, green: 0.16, blue: 0.20, alpha: 1.0)
            ctx.fill(headerRect)

            // Platform color accent bar.
            let accent = platformAccentColor(cell.input.platform ?? cell.input.label)
            ctx.setFillColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 1.0)
            ctx.fill(accentRect)

            // Draw aspect-fit screenshot inside imageAreaRect with 8px inner padding.
            let pad: Double = 8.0
            let availW = max(1.0, Double(safeCellW) - pad * 2.0)
            let availH = max(1.0, Double(safeCellH) - pad * 2.0)
            let imgW = Double(cell.image.width)
            let imgH = Double(cell.image.height)
            let fitScale = min(availW / max(1.0, imgW), availH / max(1.0, imgH))
            let drawW = imgW * fitScale
            let drawH = imgH * fitScale
            let drawRect = CGRect(
                x: Double(cellX) + (Double(safeCellW) - drawW) / 2.0,
                y: Double(cellBottomY) + (Double(safeCellH) - drawH) / 2.0,
                width: drawW,
                height: drawH
            )
            ctx.draw(cell.image, in: drawRect)

            // Crisp cell label + dimensions in header strip.
            let dims = "\(cell.image.width)×\(cell.image.height)"
            let headerText = cell.input.subtitle.map { "\(cell.input.label)  •  \($0)" }
                ?? "\(cell.input.label)  •  \(dims)"
            drawTextLine(
                ctx: ctx,
                text: headerText,
                x: CGFloat(cellX + 12),
                y: CGFloat(cellBottomY + safeCellH + 11),
                fontSize: 13,
                bold: true,
                color: (0.94, 0.96, 0.99)
            )

            // Optional status badge on right of header.
            if let badge = cell.input.badge, !badge.isEmpty {
                let badgeUpper = badge.uppercased()
                let badgeColor: (CGFloat, CGFloat, CGFloat) = badgeUpper.contains("FAIL")
                    ? (0.95, 0.30, 0.38)
                    : (0.24, 0.80, 0.54)
                drawTextLine(
                    ctx: ctx,
                    text: badge,
                    x: CGFloat(cellX + safeCellW - max(58, badge.count * 8 + 14)),
                    y: CGFloat(cellBottomY + safeCellH + 11),
                    fontSize: 12,
                    bold: true,
                    color: badgeColor
                )
            }

            // Crisp card border.
            ctx.setStrokeColor(red: 0.25, green: 0.27, blue: 0.33, alpha: 1.0)
            ctx.setLineWidth(1.0)
            ctx.stroke(cardRect.insetBy(dx: 0.5, dy: 0.5))

            cellMetas.append(ContactSheetCellMeta(
                label: cell.input.label,
                platform: cell.input.platform,
                sourcePath: cell.input.imageURL.standardizedFileURL.path,
                sourceWidth: cell.image.width,
                sourceHeight: cell.image.height,
                row: row,
                column: col,
                badge: cell.input.badge
            ))
        }

        guard let sheetImage = ctx.makeImage() else {
            throw VisualDiffError.imageCreationFailed
        }
        let pngBytes = try LayerNormalizer.pngData(from: sheetImage)
        try fm.createDirectory(at: resolvedOut.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pngBytes.write(to: resolvedOut, options: .atomic)

        return ContactSheetReceipt(
            ok: true,
            outputPath: resolvedOut.path,
            width: sheetW,
            height: sheetH,
            columns: resolvedCols,
            rows: rows,
            cellCount: cellMetas.count,
            title: title,
            cells: cellMetas
        )
    }

    private static func platformAccentColor(_ raw: String) -> (CGFloat, CGFloat, CGFloat) {
        let lower = raw.lowercased()
        if lower.contains("macos") || lower.contains("mac") { return (0.35, 0.65, 0.98) }
        if lower.contains("ios") || lower.contains("iphone") || lower.contains("ipad") { return (0.58, 0.48, 0.98) }
        if lower.contains("android") { return (0.24, 0.82, 0.52) }
        if lower.contains("web") || lower.contains("chrome") || lower.contains("safari") { return (0.98, 0.66, 0.24) }
        if lower.contains("windows") || lower.contains("win") { return (0.18, 0.72, 0.96) }
        if lower.contains("linux") { return (0.94, 0.44, 0.28) }
        if lower.contains("harmony") { return (0.96, 0.34, 0.56) }
        return (0.45, 0.68, 0.92)
    }

    private static func drawTextLine(
        ctx: CGContext,
        text: String,
        x: CGFloat,
        y: CGFloat,
        fontSize: CGFloat,
        bold: Bool,
        color: (CGFloat, CGFloat, CGFloat)
    ) {
        let fontName: CFString = (bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString
        let font = CTFontCreateWithName(fontName, fontSize, nil)
        let cgColor = CGColor(
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            components: [color.0, color.1, color.2, 1.0]
        )
        var attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
        ]
        if let cgColor {
            attrs[NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String)] = cgColor
        }
        let attrString = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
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

    package static func renderRGBA(image: CGImage, canvasWidth: Int, canvasHeight: Int) throws -> [UInt8] {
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
