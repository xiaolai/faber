import FaberRust
import Foundation

/// A normalized 2D point in unit icon canvas space (`[0, 1] × [0, 1]`).
public struct NormalizedPoint: Codable, Hashable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Normalized optical safe-zone rectangle (and optional inscribed circle diameter) inside a `[0, 1]` icon canvas.
public struct SafeZoneRect: Codable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let circularDiameterRatio: Double?

    public init(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        circularDiameterRatio: Double? = nil
    ) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.circularDiameterRatio = circularDiameterRatio
    }

    /// Creates a centered square safe zone with the given side ratio in `(0, 1]`.
    public static func centered(ratio: Double, circularDiameterRatio: Double? = nil) -> SafeZoneRect {
        let clamped = min(max(ratio, 0.0), 1.0)
        let inset = (1.0 - clamped) / 2.0
        return SafeZoneRect(
            x: inset,
            y: inset,
            width: clamped,
            height: clamped,
            circularDiameterRatio: circularDiameterRatio
        )
    }

    /// Uniform inset fraction from the outer canvas edge.
    public var insetFraction: Double {
        (1.0 - width) / 2.0
    }
}

/// Canonical OS icon mask shape families across all 7 platforms.
public enum MaskShapeKind: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case continuousSquircle = "continuous-squircle"
    case adaptiveCircle = "adaptive-circle"
    case adaptiveSquircle = "adaptive-squircle"
    case adaptiveRoundedSquare = "adaptive-rounded-square"
    case adaptiveTeardrop = "adaptive-teardrop"
    case adaptiveCylinder = "adaptive-cylinder"
    case adaptivePebble = "adaptive-pebble"
    case platedSquare = "plated-square"
    case unplatedTransparent = "unplated-transparent"
    case freeformHicolor = "freeform-hicolor"
    case harmonyRoundedSquare = "harmony-rounded-square"
    case webMaskableCircle = "web-maskable-circle"
    case webAnySquare = "web-any-square"

    public var id: String { rawValue }
}

/// Exact geometric specification for an OS-applied icon mask.
public struct MaskGeometrySpec: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let platform: PlatformID
    public let shape: MaskShapeKind
    public let displayName: String
    /// Corner radius as a fraction of icon side length (e.g. `0.2237` for Apple continuous squircle).
    public let cornerRadiusRatio: Double
    /// Superellipse exponent when applicable (e.g. `5.0` for Apple continuous squircle).
    public let superellipseExponent: Double?
    /// Optical safe zone inside the `[0, 1]` canvas.
    public let safeZone: SafeZoneRect
    /// Fraction of outer edge trimmed/masked by the OS (e.g. `18/108` on Android adaptive icons).
    public let bleedTrimFraction: Double
    /// Whether the OS requires a full-bleed square canvas without pre-baked mask transparency.
    public let requiresFullBleedCanvas: Bool
    /// Whether the OS forbids baked drop shadows on foreground/background assets.
    public let forbidsBakedShadows: Bool
    /// Human-readable HIG / spec rationale.
    public let notes: String

    public init(
        id: String,
        platform: PlatformID,
        shape: MaskShapeKind,
        displayName: String,
        cornerRadiusRatio: Double,
        superellipseExponent: Double? = nil,
        safeZone: SafeZoneRect,
        bleedTrimFraction: Double,
        requiresFullBleedCanvas: Bool,
        forbidsBakedShadows: Bool,
        notes: String
    ) {
        self.id = id
        self.platform = platform
        self.shape = shape
        self.displayName = displayName
        self.cornerRadiusRatio = cornerRadiusRatio
        self.superellipseExponent = superellipseExponent
        self.safeZone = safeZone
        self.bleedTrimFraction = bleedTrimFraction
        self.requiresFullBleedCanvas = requiresFullBleedCanvas
        self.forbidsBakedShadows = forbidsBakedShadows
        self.notes = notes
    }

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
