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
        let count = max(16, pointCount)
        switch shape {
        case .continuousSquircle:
            return Self.sampleSuperellipse(exponent: superellipseExponent ?? 5.0, halfExtent: 0.5, count: count)
        case .adaptiveCircle:
            return Self.sampleSuperellipse(exponent: 2.0, halfExtent: 0.5 - bleedTrimFraction, count: count)
        case .webMaskableCircle:
            let radius = (safeZone.circularDiameterRatio ?? 0.80) / 2.0
            return Self.sampleSuperellipse(exponent: 2.0, halfExtent: radius, count: count)
        case .adaptiveSquircle:
            return Self.sampleSuperellipse(exponent: superellipseExponent ?? 4.0, halfExtent: 0.5 - bleedTrimFraction, count: count)
        case .adaptiveRoundedSquare:
            return Self.sampleSuperellipse(exponent: superellipseExponent ?? 6.0, halfExtent: 0.5 - bleedTrimFraction, count: count)
        case .adaptiveTeardrop:
            return Self.sampleTeardrop(halfExtent: 0.5 - bleedTrimFraction, count: count)
        case .adaptiveCylinder:
            return Self.sampleSuperellipse(exponent: superellipseExponent ?? 3.2, halfExtent: 0.5 - bleedTrimFraction, count: count)
        case .adaptivePebble:
            return Self.samplePebble(halfExtent: 0.5 - bleedTrimFraction, count: count)
        case .harmonyRoundedSquare:
            return Self.sampleSuperellipse(exponent: superellipseExponent ?? 4.8, halfExtent: 0.5, count: count)
        case .platedSquare, .unplatedTransparent, .freeformHicolor, .webAnySquare:
            return Self.sampleRoundedBox(cornerRadius: cornerRadiusRatio, count: count)
        }
    }

    private static func sampleSuperellipse(exponent n: Double, halfExtent r: Double, count: Int) -> [NormalizedPoint] {
        let exp = 2.0 / max(n, 1.0)
        return (0..<count).map { i in
            let theta = (Double(i) / Double(count)) * (2.0 * .pi)
            let ct = cos(theta)
            let st = sin(theta)
            let x = 0.5 + r * (ct >= 0 ? 1.0 : -1.0) * pow(abs(ct), exp)
            let y = 0.5 + r * (st >= 0 ? 1.0 : -1.0) * pow(abs(st), exp)
            return NormalizedPoint(x: x, y: y)
        }
    }

    private static func sampleTeardrop(halfExtent r: Double, count: Int) -> [NormalizedPoint] {
        // Android teardrop: circular in 3 quadrants, sharp-ish rounded corner in bottom-right quadrant.
        return (0..<count).map { i in
            let theta = (Double(i) / Double(count)) * (2.0 * .pi)
            let ct = cos(theta)
            let st = sin(theta)
            let inBottomRight = (ct > 0 && st > 0)
            let n = inBottomRight ? 10.0 : 2.0
            let exp = 2.0 / n
            let x = 0.5 + r * (ct >= 0 ? 1.0 : -1.0) * pow(abs(ct), exp)
            let y = 0.5 + r * (st >= 0 ? 1.0 : -1.0) * pow(abs(st), exp)
            return NormalizedPoint(x: x, y: y)
        }
    }

    private static func samplePebble(halfExtent r: Double, count: Int) -> [NormalizedPoint] {
        // Organic asymmetric Android pebble contour bounded within [0.5 - r, 0.5 + r].
        return (0..<count).map { i in
            let theta = (Double(i) / Double(count)) * (2.0 * .pi)
            let modulation = 0.94 + 0.06 * cos(3.0 * theta - 0.4)
            let rad = r * modulation
            return NormalizedPoint(x: 0.5 + rad * cos(theta), y: 0.5 + rad * sin(theta))
        }
    }

    private static func sampleRoundedBox(cornerRadius: Double, count: Int) -> [NormalizedPoint] {
        let cr = min(max(cornerRadius, 0.0), 0.5)
        if cr <= 0.0001 {
            // Sample perimeter of unit square [0, 1] x [0, 1]
            let perSide = max(4, count / 4)
            var pts: [NormalizedPoint] = []
            pts.reserveCapacity(perSide * 4)
            for i in 0..<perSide {
                let t = Double(i) / Double(perSide)
                pts.append(NormalizedPoint(x: t, y: 0.0))
            }
            for i in 0..<perSide {
                let t = Double(i) / Double(perSide)
                pts.append(NormalizedPoint(x: 1.0, y: t))
            }
            for i in 0..<perSide {
                let t = Double(i) / Double(perSide)
                pts.append(NormalizedPoint(x: 1.0 - t, y: 1.0))
            }
            for i in 0..<perSide {
                let t = Double(i) / Double(perSide)
                pts.append(NormalizedPoint(x: 0.0, y: 1.0 - t))
            }
            return pts
        }
        let perCorner = max(4, count / 4)
        let centers: [(Double, Double, Double)] = [
            (1.0 - cr, cr, -Double.pi / 2.0),
            (1.0 - cr, 1.0 - cr, 0.0),
            (cr, 1.0 - cr, Double.pi / 2.0),
            (cr, cr, Double.pi),
        ]
        var pts: [NormalizedPoint] = []
        pts.reserveCapacity(perCorner * 4)
        for (cx, cy, startAngle) in centers {
            for j in 0..<perCorner {
                let frac = Double(j) / Double(perCorner)
                let a = startAngle + frac * (Double.pi / 2.0)
                pts.append(NormalizedPoint(x: cx + cr * cos(a), y: cy + cr * sin(a)))
            }
        }
        return pts
    }
}
