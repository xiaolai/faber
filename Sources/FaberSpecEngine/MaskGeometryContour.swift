import FaberRust
import FaberSpecRegistry
import Foundation

extension MaskGeometrySpec {
    /// Samples a deterministic closed contour of normalized points in `[0, 1] × [0, 1]` representing this mask.
    public func sampleNormalizedContour(pointCount: Int = 128) -> [NormalizedPoint] {
        let tag: UInt8 = switch shape {
        case .continuousSquircle: 0
        case .adaptiveCircle: 1
        case .adaptiveSquircle: 2
        case .adaptiveRoundedSquare: 3
        case .adaptiveTeardrop: 4
        case .adaptiveCylinder: 5
        case .harmonyRoundedSquare: 6
        case .adaptivePebble: 7
        case .webMaskableCircle: 8
        case .platedSquare, .unplatedTransparent, .freeformHicolor, .webAnySquare: 9
        }
        let input = FaberMaskInput(shape: tag, exponent: superellipseExponent ?? .nan,
                                   bleed: bleedTrimFraction, diameter: safeZone.circularDiameterRatio ?? .nan,
                                   corner: cornerRadiusRatio)
        let count = faber_contour_count_v1(tag, Int64(pointCount))
        var points = Array(repeating: FaberMaskPoint(), count: count)
        guard faber_contour_v1(input, &points, count) else { return [] }
        return points.map { NormalizedPoint(x: $0.x, y: $0.y) }
    }
}
