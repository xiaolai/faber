import FaberRust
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
        faber_icon_overshoot_v1(fillRatio)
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

        guard let m = Optional(faber_icon_ink_v1(pixels, pixels.count, width, height, trimAlphaThreshold)),
              m.w != 0 else { return .empty(width: width, height: height) }
        return OpticalInkMeasurement(
            canvasWidth: width, canvasHeight: height,
            inkBounds: CGRect(x: m.x, y: m.y, width: m.w, height: m.h),
            isEmpty: false, inkFillRatio: m.fill, opticalOvershoot: m.overshoot,
            opticalCentroid: CGPoint(x: m.cx, y: m.cy),
            normalizedCentroidOffset: CGVector(dx: m.dx, dy: m.dy),
            inkCoverageRatio: m.coverage
        )
    }

    /// Computes a deterministic safe-zone foreground scale (`0.1...1.5`, rounded to `0.01`)
    /// by measuring the farthest opaque pixel radius from canvas center `(0.5, 0.5)` at `scale = 1.0`,
    /// accounting for `layer.rotationDegrees`.
    public static func suggestedSafeZoneScale(
        layer: ForegroundLayer,
        assetData: Data,
        for target: PlatformTarget,
        sampleSize: Int = 256
    ) -> Double? {
        guard sampleSize > 0, let decoded = try? LayerNormalizer.cgImage(from: assetData) else {
            return nil
        }
        let bytesPerRow = sampleSize * 4
        var pixels = [UInt8](repeating: 0, count: sampleSize * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drawn = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: sampleSize,
                      height: sampleSize,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: sRGBColorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
            ctx.interpolationQuality = .high
            let side = CGFloat(sampleSize)
            let w = CGFloat(max(decoded.width, 1))
            let h = CGFloat(max(decoded.height, 1))
            let fitScale = side / max(w, h)
            let drawW = w * fitScale
            let drawH = h * fitScale
            ctx.saveGState()
            ctx.translateBy(x: side * 0.5, y: side * 0.5)
            ctx.rotate(by: -CGFloat(layer.rotationDegrees) * .pi / 180.0)
            ctx.draw(decoded, in: CGRect(x: -drawW * 0.5, y: -drawH * 0.5, width: drawW, height: drawH))
            ctx.restoreGState()
            return true
        }
        guard drawn else { return nil }

        let center = (Double(sampleSize) - 1.0) * 0.5
        let denom = Double(sampleSize)
        var maxRadius = 0.0
        for y in 0..<sampleSize {
            let dy = (Double(y) - center) / denom
            let rowOffset = y * bytesPerRow
            for x in 0..<sampleSize {
                if pixels[rowOffset + x * 4 + 3] > defaultTrimAlphaThreshold {
                    let dx = (Double(x) - center) / denom
                    let r = (dx * dx + dy * dy).squareRoot()
                    if r > maxRadius { maxRadius = r }
                }
            }
        }
        guard maxRadius > 1e-6 else { return nil }

        let targetRadius: Double = switch target {
        case .android: 33.0 / 108.0
        case .web: 0.40
        case .harmony: 0.36
        case .apple: 0.38
        case .windows, .linux: 0.46
        }
        let raw = (targetRadius * 0.96) / maxRadius
        let clamped = min(max(raw, 0.1), 1.5)
        return (clamped * 100.0).rounded() / 100.0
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
        let frame = faber_icon_place_v1(FaberInkLayout(
            canvas_w: Double(measurement.canvasWidth), canvas_h: Double(measurement.canvasHeight),
            ink_w: measurement.inkBounds.width, ink_h: measurement.inkBounds.height,
            dx: measurement.normalizedCentroidOffset.dx, dy: measurement.normalizedCentroidOffset.dy,
            scale: spec.scale, overshoot: measurement.opticalOvershoot, size: max(0, targetSize),
            empty: measurement.isEmpty, trim: spec.opticalFit == .trimmedInk,
            weight: spec.opticalWeightCompensation, center: spec.opticalCentering))
        return OpticalTrayPlacement(
            measurement: measurement, targetSize: frame.size, effectiveScale: frame.scale,
            drawRect: CGRect(x: frame.x, y: frame.y, width: frame.w, height: frame.h),
            measuredInkDimension: frame.span, appliedOvershoot: frame.overshoot,
            appliedCentroidShift: CGVector(dx: frame.dx, dy: frame.dy)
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
        faber_icon_alpha_v1(alphaByte, thresholdByte, rampWidth)
    }
}
