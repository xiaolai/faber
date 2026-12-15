import CoreGraphics
import Foundation

/// Quantitative optical ink measurements extracted from an alpha-bearing `CGImage`.
///
/// Pixel coordinates (`inkBounds`, `opticalCentroid`) use standard top-left bitmap row order
/// (`y = 0` at top edge), matching `CGImage.cropping(to:)`.
public struct OpticalInkMeasurement: Equatable, Sendable {
    public let canvasWidth: Int
    public let canvasHeight: Int
    /// Tight bounding box of pixels with `alpha > trimAlphaThreshold` in top-left pixel coordinates.
    public let inkBounds: CGRect
    /// `true` when no pixels exceed `trimAlphaThreshold`.
    public let isEmpty: Bool
    /// Mean alpha fill ratio `ρ ∈ [0, 1]` inside `inkBounds` (`1.0` = solid square, `~0.78` = circle, `≤0.55` = star/thin glyph).
    public let inkFillRatio: Double
    /// Deterministic continuous shape-factor overshoot multiplier in `1.0...1.08`.
    public let opticalOvershoot: Double
    /// Alpha-weighted visual center of mass in top-left pixel coordinates.
    public let opticalCentroid: CGPoint
    /// Normalized centroid offset from `inkBounds` geometric center: `(dx / inkW, dy / inkH)` in top-left coordinates.
    public let normalizedCentroidOffset: CGVector
    /// Mean alpha coverage across the full `canvasWidth × canvasHeight` bitmap (`0.0...1.0`).
    public let inkCoverageRatio: Double

    public static func empty(width: Int, height: Int) -> OpticalInkMeasurement {
        OpticalInkMeasurement(
            canvasWidth: max(0, width),
            canvasHeight: max(0, height),
            inkBounds: .zero,
            isEmpty: true,
            inkFillRatio: 0.0,
            opticalOvershoot: 1.0,
            opticalCentroid: .zero,
            normalizedCentroidOffset: .zero,
            inkCoverageRatio: 0.0
        )
    }
}

/// Resolved placement of a trimmed or full-canvas glyph inside a square tray/status canvas.
public struct OpticalTrayPlacement: Equatable, Sendable {
    public let measurement: OpticalInkMeasurement
    public let targetSize: Int
    /// Effective major-axis scale factor after applying optical overshoot and max-margin cap (`0.94`).
    public let effectiveScale: Double
    /// Destination rect in CoreGraphics bottom-left coordinates (`0...targetSize`), integer-snapped for `targetSize <= 32`.
    public let drawRect: CGRect
    /// Rendered major-axis ink dimension in pixels/points (`max(drawRect.width, drawRect.height)`).
    public let measuredInkDimension: Double
    /// Overshoot factor actually applied (`1.0` when `opticalWeightCompensation` is disabled).
    public let appliedOvershoot: Double
    /// Centroid damping shift applied in CoreGraphics bottom-left coordinates.
    public let appliedCentroidShift: CGVector

    /// Human-readable optical summary for Inspector diagnostics, e.g. `"14.8 pt / 18 pt · +3% optical"`.
    public func formattedSummary(pointSize: Double = 18.0) -> String {
        guard targetSize > 0, pointSize > 0 else {
            return "0.0 pt / \(Int(pointSize.rounded())) pt"
        }
        let measuredPt = (measuredInkDimension / Double(targetSize)) * pointSize
        let overshootPct = Int(((appliedOvershoot - 1.0) * 100.0).rounded())
        let ptText = String(format: "%.1f pt / %d pt", locale: Locale(identifier: "en_US_POSIX"), measuredPt, Int(pointSize.rounded()))
        if overshootPct > 0 {
            return "\(ptText) · +\(overshootPct)% optical"
        }
        return ptText
    }
}

/// Pure CoreGraphics optical ink analyzer, trimmer, and placement solver.
///
/// Eliminates compounding transparent-padding shrinkage in menu bar / system tray / adaptive /
/// maskable icons by measuring tight ink bounds, compensating for shape-factor visual weight,
/// damping asymmetric centroids, and snapping small sizes (`<= 32px`) to the integer pixel grid.
public enum OpticalInkMetrics {
    /// Default alpha cutoff (`12 / 255 ≈ 4.7%`) for tight ink bounding-box detection.
    public static let defaultTrimAlphaThreshold: UInt8 = 12
    /// Maximum fraction of the tray canvas any trimmed glyph may occupy (`94%`, leaving breathing room).
    public static let maxTargetFillFraction: Double = 0.94
    /// Damping factor applied to geometric-vs-centroid offset (`0.5`).
    public static let centroidDampingFactor: Double = 0.5
    /// Maximum optical centering shift as a fraction of canvas size (`±6%`).
    public static let maxCentroidShiftFraction: Double = 0.06
    /// Pixel-grid snapping threshold (`size <= 32` snaps origin and dimensions to integer pixels).
    public static let pixelSnapSizeThreshold: Int = 32
    /// Smoothstep alpha ramp width in 8-bit alpha levels for crisp small-size template edges.
    public static let defaultAlphaRampWidth: UInt8 = 28

    private static var sRGBColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Computes the deterministic continuous shape-factor overshoot multiplier (`1.0...1.08`).
    ///
    /// - Dense solid squares (`ρ ≥ 0.92`) receive `1.00` (0% overshoot).
    /// - Circles / squircles (`ρ ≈ 0.78`) receive `~1.027` (+3–4% overshoot).
    /// - Pointed / thin / organic marks (`ρ ≤ 0.50`) receive `1.08` (+8% overshoot).
    public static func opticalOvershoot(forFillRatio fillRatio: Double) -> Double {
        guard fillRatio.isFinite else { return 1.0 }
        let clampedFill = min(max(fillRatio, 0.0), 1.0)
        let t = min(max((0.92 - clampedFill) / 0.42, 0.0), 1.0)
        return 1.0 + 0.08 * t
    }

    /// Measures tight ink bounds, ink fill ratio, optical overshoot, and alpha-weighted centroid
    /// for any `CGImage`.
    public static func measure(
        _ image: CGImage,
        trimAlphaThreshold: UInt8 = defaultTrimAlphaThreshold
    ) -> OpticalInkMeasurement {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            return .empty(width: width, height: height)
        }

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        let drawn = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: sRGBColorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                return false
            }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.clear(rect)
            context.draw(image, in: rect)
            return true
        }

        guard drawn else {
            return .empty(width: width, height: height)
        }

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        var totalAlphaSum: Double = 0.0
        var weightedXSum: Double = 0.0
        var weightedYSum: Double = 0.0
        var inkAlphaSum: Double = 0.0

        for y in 0..<height {
            let rowStart = y * bytesPerRow
            for x in 0..<width {
                let alphaByte = pixels[rowStart + x * 4 + 3]
                if alphaByte == 0 { continue }
                let a = Double(alphaByte) / 255.0
                totalAlphaSum += a
                if alphaByte > trimAlphaThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                    inkAlphaSum += a
                    weightedXSum += (Double(x) + 0.5) * a
                    weightedYSum += (Double(y) + 0.5) * a
                }
            }
        }

        guard maxX >= minX, maxY >= minY, inkAlphaSum > 0 else {
            return .empty(width: width, height: height)
        }

        let inkWidth = maxX - minX + 1
        let inkHeight = maxY - minY + 1
        let inkBounds = CGRect(x: minX, y: minY, width: inkWidth, height: inkHeight)
        let inkArea = Double(inkWidth * inkHeight)
        let fillRatio = min(max(inkAlphaSum / inkArea, 0.0), 1.0)
        let overshoot = opticalOvershoot(forFillRatio: fillRatio)

        let centroidX = weightedXSum / inkAlphaSum
        let centroidY = weightedYSum / inkAlphaSum
        let inkCenterX = Double(minX) + Double(inkWidth) * 0.5
        let inkCenterY = Double(minY) + Double(inkHeight) * 0.5
        let normDX = (centroidX - inkCenterX) / Double(inkWidth)
        let normDY = (centroidY - inkCenterY) / Double(inkHeight)
        let fullArea = Double(width * height)
        let coverageRatio = min(max(totalAlphaSum / fullArea, 0.0), 1.0)

        return OpticalInkMeasurement(
            canvasWidth: width,
            canvasHeight: height,
            inkBounds: inkBounds,
            isEmpty: false,
            inkFillRatio: fillRatio,
            opticalOvershoot: overshoot,
            opticalCentroid: CGPoint(x: centroidX, y: centroidY),
            normalizedCentroidOffset: CGVector(dx: normDX, dy: normDY),
            inkCoverageRatio: coverageRatio
        )
    }

    /// Crops `image` to its tight `inkBounds` (pixels with `alpha > trimAlphaThreshold`).
    /// Returns `nil` when the image is completely transparent.
    public static func trimmedImage(
        _ image: CGImage,
        trimAlphaThreshold: UInt8 = defaultTrimAlphaThreshold
    ) -> (image: CGImage, measurement: OpticalInkMeasurement)? {
        let measurement = measure(image, trimAlphaThreshold: trimAlphaThreshold)
        guard !measurement.isEmpty else {
            return nil
        }

        // Normalize into a clean premultipliedLast RGBA image before cropping so
        // coordinate orientation and color space are always predictable.
        let width = image.width
        let height = image.height
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(fullRect)
        context.draw(image, in: fullRect)
        guard let normalized = context.makeImage(),
              let cropped = normalized.cropping(to: measurement.inkBounds)
        else {
            return nil
        }
        return (cropped, measurement)
    }

    /// Computes the exact optically compensated, centroid-balanced, pixel-snapped destination rect
    /// inside a `targetSize × targetSize` CoreGraphics canvas (bottom-left origin).
    public static func computePlacement(
        for measurement: OpticalInkMeasurement,
        spec: TrayIconSpec,
        targetSize: Int
    ) -> OpticalTrayPlacement {
        let size = max(1, targetSize)
        let sizeD = Double(size)
        let clampedScale = min(max(spec.scale, TrayIconSpec.validScaleRange.lowerBound), TrayIconSpec.validScaleRange.upperBound)

        guard !measurement.isEmpty else {
            return OpticalTrayPlacement(
                measurement: measurement,
                targetSize: size,
                effectiveScale: clampedScale,
                drawRect: .zero,
                measuredInkDimension: 0.0,
                appliedOvershoot: 1.0,
                appliedCentroidShift: .zero
            )
        }

        let useTrimmed = (spec.opticalFit == .trimmedInk)
        let overshoot = (useTrimmed && spec.opticalWeightCompensation) ? measurement.opticalOvershoot : 1.0
        let effectiveScale = min(maxTargetFillFraction, clampedScale * overshoot)
        let targetMax = sizeD * effectiveScale

        let srcW: Double
        let srcH: Double
        if useTrimmed {
            srcW = max(1.0, Double(measurement.inkBounds.width))
            srcH = max(1.0, Double(measurement.inkBounds.height))
        } else {
            srcW = max(1.0, Double(measurement.canvasWidth))
            srcH = max(1.0, Double(measurement.canvasHeight))
        }

        var drawW: Double
        var drawH: Double
        if srcW >= srcH {
            drawW = targetMax
            drawH = targetMax * (srcH / srcW)
        } else {
            drawH = targetMax
            drawW = targetMax * (srcW / srcH)
        }

        if size <= pixelSnapSizeThreshold {
            if srcW >= srcH {
                drawW = min(sizeD, max(1.0, drawW.rounded()))
                drawH = min(sizeD, max(1.0, (drawW * (srcH / srcW)).rounded()))
            } else {
                drawH = min(sizeD, max(1.0, drawH.rounded()))
                drawW = min(sizeD, max(1.0, (drawH * (srcW / srcH)).rounded()))
            }
        }

        var appliedShiftX = 0.0
        var appliedShiftY = 0.0
        if useTrimmed && spec.opticalCentering {
            let maxShift = sizeD * maxCentroidShiftFraction
            // Top-left centroid dx > 0 (mass right) => shift left (-dx).
            // Top-left centroid dy > 0 (mass below center) => shift UP (+dy in CG bottom-left coords).
            let rawShiftX = -measurement.normalizedCentroidOffset.dx * drawW * centroidDampingFactor
            let rawShiftY = measurement.normalizedCentroidOffset.dy * drawH * centroidDampingFactor
            appliedShiftX = min(max(rawShiftX, -maxShift), maxShift)
            appliedShiftY = min(max(rawShiftY, -maxShift), maxShift)
        }

        var originX = (sizeD - drawW) * 0.5 + appliedShiftX
        var originY = (sizeD - drawH) * 0.5 + appliedShiftY

        if size <= pixelSnapSizeThreshold {
            originX = floor(originX)
            originY = floor(originY)
        }

        // Clamp strictly within canvas bounds so shifted glyphs never clip an edge.
        originX = min(max(originX, 0.0), max(0.0, sizeD - drawW))
        originY = min(max(originY, 0.0), max(0.0, sizeD - drawH))

        let drawRect = CGRect(x: originX, y: originY, width: drawW, height: drawH)
        let measuredInkDimension: Double
        if useTrimmed {
            measuredInkDimension = max(drawW, drawH)
        } else {
            // In legacy canvas-bounds mode, report the actual rendered ink span inside the scaled canvas.
            let scaleX = drawW / max(1.0, Double(measurement.canvasWidth))
            let scaleY = drawH / max(1.0, Double(measurement.canvasHeight))
            measuredInkDimension = max(Double(measurement.inkBounds.width) * scaleX, Double(measurement.inkBounds.height) * scaleY)
        }

        return OpticalTrayPlacement(
            measurement: measurement,
            targetSize: size,
            effectiveScale: effectiveScale,
            drawRect: drawRect,
            measuredInkDimension: measuredInkDimension,
            appliedOvershoot: overshoot,
            appliedCentroidShift: CGVector(dx: appliedShiftX, dy: appliedShiftY)
        )
    }

    /// Applies a crisp smoothstep alpha ramp over `[thresholdByte, min(255, thresholdByte + rampWidth)]`.
    ///
    /// Eliminates muddy semi-transparent fringes below `thresholdByte` while preserving smooth
    /// anti-aliased silhouettes without hard 1px stair-stepping at 16–24px.
    public static func smoothstepAlpha(
        _ alphaByte: UInt8,
        thresholdByte: UInt8,
        rampWidth: UInt8 = defaultAlphaRampWidth
    ) -> UInt8 {
        if alphaByte == 0 {
            return 0
        }
        if thresholdByte == 0 {
            return alphaByte
        }
        if alphaByte < thresholdByte {
            return 0
        }
        let upper = min(255, Int(thresholdByte) + Int(rampWidth))
        if Int(alphaByte) >= upper {
            return 255
        }
        let span = max(1, upper - Int(thresholdByte))
        let t = Double(Int(alphaByte) - Int(thresholdByte)) / Double(span)
        let s = t * t * (3.0 - 2.0 * t)
        return UInt8(min(255.0, max(0.0, (s * 255.0).rounded())))
    }
}
