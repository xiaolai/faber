import FaberIconCore
import SwiftUI

/// Material You & HarmonyOS neighbor vector icons for `AndroidHarmonyContextView`.
enum AndroidVectorIconKind: String, CaseIterable, Identifiable, Sendable {
    case phone
    case messages
    case chrome
    case camera
    case settings
    case gallery

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .phone: "Phone"
        case .messages: "Messages"
        case .chrome: "Chrome"
        case .camera: "Camera"
        case .settings: "Settings"
        case .gallery: "Gallery"
        }
    }
}

/// Geometry and Material You / Pixel palette tokens for `AndroidVectorIconView`.
enum AndroidIconMetrics {
    static let defaultDimension: CGFloat = 56
    static let settingsTeethCount: Int = 8
    static let messagesRearCornerRatio: CGFloat = 0.11
    static let messagesFrontCornerRatio: CGFloat = 0.12
    static let messagesLineCornerRatio: CGFloat = 0.022
    static let cameraBodyCornerRatio: CGFloat = 0.08
    static let cameraHumpCornerRatio: CGFloat = 0.04

    // Default Material You Dynamic Monochrome palette
    static let defaultMonochromeBackground = Color(red: 0.824, green: 0.894, blue: 0.835)
    static let defaultMonochromeForeground = Color(red: 0.125, green: 0.302, blue: 0.212)

    // Phone (emerald gradient)
    static let phoneBgTop = Color(red: 0.220, green: 0.784, blue: 0.431)
    static let phoneBgBottom = Color(red: 0.086, green: 0.620, blue: 0.322)

    // Messages (Material cobalt gradient)
    static let messagesBgTop = Color(red: 0.259, green: 0.522, blue: 0.957)
    static let messagesBgBottom = Color(red: 0.118, green: 0.388, blue: 0.863)
    static let messagesSecondaryBubble = Color(red: 0.776, green: 0.875, blue: 1.000)

    // Chrome (4-color Google ring + cobalt orb)
    static let chromeRed = Color(red: 0.918, green: 0.263, blue: 0.208)
    static let chromeYellow = Color(red: 0.984, green: 0.737, blue: 0.020)
    static let chromeGreen = Color(red: 0.204, green: 0.659, blue: 0.325)
    static let chromeBlue = Color(red: 0.259, green: 0.522, blue: 0.957)

    // Pixel Camera (graphite housing + sapphire optical glass)
    static let cameraBgTop = Color(red: 0.251, green: 0.267, blue: 0.298)
    static let cameraBgBottom = Color(red: 0.133, green: 0.145, blue: 0.169)
    static let cameraBezelSilver = Color(red: 0.788, green: 0.812, blue: 0.847)
    static let cameraGlassOuter = Color(red: 0.082, green: 0.122, blue: 0.227)
    static let cameraGlassInner = Color(red: 0.196, green: 0.420, blue: 0.788)
    static let cameraFlashWarm = Color(red: 0.992, green: 0.816, blue: 0.412)

    // Settings (cool slate-blue plate + crisp Material cog)
    static let settingsBgTop = Color(red: 0.380, green: 0.471, blue: 0.588)
    static let settingsBgBottom = Color(red: 0.259, green: 0.337, blue: 0.443)

    // Gallery / Google Photos (clean ivory plate + 4-petal pinwheel)
    static let galleryPlate = Color(red: 0.980, green: 0.984, blue: 0.988)
    static let galleryCoral = Color(red: 0.918, green: 0.263, blue: 0.208)
    static let galleryMarigold = Color(red: 0.984, green: 0.737, blue: 0.020)
    static let galleryEmerald = Color(red: 0.204, green: 0.659, blue: 0.325)
    static let galleryAzure = Color(red: 0.259, green: 0.522, blue: 0.957)
}

/// Renders crisp, full-bleed Material You / HarmonyOS vector neighbor icons via SwiftUI `Canvas`.
/// Callers apply the active adaptive icon mask (`Circle`, `Squircle`, `Rounded`, `Teardrop`, etc.) externally.
struct AndroidVectorIconView: View {
    let kind: AndroidVectorIconKind
    let size: CGFloat
    let isMonochrome: Bool
    let monochromeBackground: Color
    let monochromeForeground: Color

    init(
        kind: AndroidVectorIconKind,
        size: CGFloat = AndroidIconMetrics.defaultDimension,
        isMonochrome: Bool = false,
        monochromeBackground: Color = AndroidIconMetrics.defaultMonochromeBackground,
        monochromeForeground: Color = AndroidIconMetrics.defaultMonochromeForeground
    ) {
        self.kind = kind
        self.size = size
        self.isMonochrome = isMonochrome
        self.monochromeBackground = monochromeBackground
        self.monochromeForeground = monochromeForeground
    }

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            switch kind {
            case .phone:
                drawPhone(in: &context, size: s)
            case .messages:
                drawMessages(in: &context, size: s)
            case .chrome:
                drawChrome(in: &context, size: s)
            case .camera:
                drawCamera(in: &context, size: s)
            case .settings:
                drawSettings(in: &context, size: s)
            case .gallery:
                drawGallery(in: &context, size: s)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(kind.displayName)
    }

    // MARK: - Background Plate Helper

    private func fillPlate(
        in context: inout GraphicsContext,
        size s: CGFloat,
        top: Color,
        bottom: Color
    ) {
        let fullRect = CGRect(x: 0, y: 0, width: s, height: s)
        if isMonochrome {
            context.fill(Path(fullRect), with: .color(monochromeBackground))
        } else {
            context.fill(
                Path(fullRect),
                with: .linearGradient(
                    Gradient(colors: [top, bottom]),
                    startPoint: CGPoint(x: s * 0.5, y: 0),
                    endPoint: CGPoint(x: s * 0.5, y: s)
                )
            )
        }
    }

    // MARK: - Phone (Sculptural Material Handset)

    private func drawPhone(in context: inout GraphicsContext, size s: CGFloat) {
        fillPlate(in: &context, size: s, top: AndroidIconMetrics.phoneBgTop, bottom: AndroidIconMetrics.phoneBgBottom)

        var handset = Path()
        handset.move(to: CGPoint(x: s * 0.31, y: s * 0.26))
        handset.addQuadCurve(to: CGPoint(x: s * 0.40, y: s * 0.25), control: CGPoint(x: s * 0.35, y: s * 0.22))
        handset.addLine(to: CGPoint(x: s * 0.45, y: s * 0.36))
        handset.addQuadCurve(to: CGPoint(x: s * 0.42, y: s * 0.44), control: CGPoint(x: s * 0.47, y: s * 0.41))
        handset.addQuadCurve(to: CGPoint(x: s * 0.56, y: s * 0.58), control: CGPoint(x: s * 0.46, y: s * 0.54))
        handset.addQuadCurve(to: CGPoint(x: s * 0.64, y: s * 0.55), control: CGPoint(x: s * 0.59, y: s * 0.53))
        handset.addLine(to: CGPoint(x: s * 0.75, y: s * 0.60))
        handset.addQuadCurve(to: CGPoint(x: s * 0.74, y: s * 0.69), control: CGPoint(x: s * 0.78, y: s * 0.65))
        handset.addQuadCurve(to: CGPoint(x: s * 0.62, y: s * 0.75), control: CGPoint(x: s * 0.70, y: s * 0.76))
        handset.addQuadCurve(to: CGPoint(x: s * 0.25, y: s * 0.38), control: CGPoint(x: s * 0.35, y: s * 0.72))
        handset.addQuadCurve(to: CGPoint(x: s * 0.31, y: s * 0.26), control: CGPoint(x: s * 0.24, y: s * 0.30))
        handset.closeSubpath()

        let ink: Color = isMonochrome ? monochromeForeground : .white
        context.fill(handset, with: .color(ink))
    }

    // MARK: - Messages (Layered Dual Speech Bubbles)

    private func drawMessages(in context: inout GraphicsContext, size s: CGFloat) {
        fillPlate(in: &context, size: s, top: AndroidIconMetrics.messagesBgTop, bottom: AndroidIconMetrics.messagesBgBottom)

        // Rear subtle speech bubble
        let rearRect = CGRect(x: s * 0.36, y: s * 0.36, width: s * 0.40, height: s * 0.32)
        let rearColor: Color = isMonochrome
            ? monochromeForeground.opacity(0.45)
            : AndroidIconMetrics.messagesSecondaryBubble
        context.fill(Path(roundedRect: rearRect, cornerRadius: s * AndroidIconMetrics.messagesRearCornerRatio), with: .color(rearColor))

        // Front primary bubble with tail
        let frontRect = CGRect(x: s * 0.24, y: s * 0.26, width: s * 0.46, height: s * 0.34)
        var front = Path(roundedRect: frontRect, cornerRadius: s * AndroidIconMetrics.messagesFrontCornerRatio)
        front.move(to: CGPoint(x: s * 0.30, y: s * 0.56))
        front.addLine(to: CGPoint(x: s * 0.24, y: s * 0.68))
        front.addLine(to: CGPoint(x: s * 0.40, y: s * 0.59))
        front.closeSubpath()

        let primaryInk: Color = isMonochrome ? monochromeForeground : .white
        context.fill(front, with: .color(primaryInk))

        // Crisp inner message lines
        let lineColor: Color = isMonochrome ? monochromeBackground : AndroidIconMetrics.messagesBgBottom
        let line1 = CGRect(x: s * 0.33, y: s * 0.37, width: s * 0.28, height: s * 0.045)
        let line2 = CGRect(x: s * 0.33, y: s * 0.46, width: s * 0.20, height: s * 0.045)
        context.fill(Path(roundedRect: line1, cornerRadius: s * AndroidIconMetrics.messagesLineCornerRatio), with: .color(lineColor))
        context.fill(Path(roundedRect: line2, cornerRadius: s * AndroidIconMetrics.messagesLineCornerRatio), with: .color(lineColor))
    }

    // MARK: - Chrome (4-Color Tri-Sector Ring + Cobalt Center Orb)

    private func drawChrome(in context: inout GraphicsContext, size s: CGFloat) {
        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let fullRect = CGRect(x: 0, y: 0, width: s, height: s)

        if isMonochrome {
            context.fill(Path(fullRect), with: .color(monochromeBackground))

            // Clean Material You monochrome Chrome ring + inner orb + 3 tangent spokes
            let outerRadius = s * 0.32
            let outerRect = CGRect(
                x: center.x - outerRadius,
                y: center.y - outerRadius,
                width: outerRadius * 2,
                height: outerRadius * 2
            )
            context.stroke(
                Path(ellipseIn: outerRect),
                with: .color(monochromeForeground),
                lineWidth: s * 0.08
            )

            let innerRadius = s * 0.13
            let innerRect = CGRect(
                x: center.x - innerRadius,
                y: center.y - innerRadius,
                width: innerRadius * 2,
                height: innerRadius * 2
            )
            context.fill(Path(ellipseIn: innerRect), with: .color(monochromeForeground))
            return
        }

        // Full-color iconic Chrome 3-sector ring (red top, yellow right, green bottom-left)
        context.fill(Path(fullRect), with: .color(AndroidIconMetrics.galleryPlate))

        let ringRadius = s * 0.44
        let sectors: [(Double, Double, Color)] = [
            (-150, -30, AndroidIconMetrics.chromeRed),
            (-30, 90, AndroidIconMetrics.chromeYellow),
            (90, 210, AndroidIconMetrics.chromeGreen),
        ]
        for (startDeg, endDeg, color) in sectors {
            var wedge = Path()
            wedge.move(to: center)
            wedge.addArc(
                center: center,
                radius: ringRadius,
                startAngle: .degrees(startDeg),
                endAngle: .degrees(endDeg),
                clockwise: false
            )
            wedge.closeSubpath()
            context.fill(wedge, with: .color(color))
        }

        // Crisp white halo ring
        let haloRadius = s * 0.215
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - haloRadius,
                    y: center.y - haloRadius,
                    width: haloRadius * 2,
                    height: haloRadius * 2
                )
            ),
            with: .color(.white)
        )

        // Deep cobalt central orb
        let orbRadius = s * 0.165
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - orbRadius,
                    y: center.y - orbRadius,
                    width: orbRadius * 2,
                    height: orbRadius * 2
                )
            ),
            with: .color(AndroidIconMetrics.chromeBlue)
        )
    }

    // MARK: - Pixel Camera (Graphite Body + Concentric Sapphire Lens)

    private func drawCamera(in context: inout GraphicsContext, size s: CGFloat) {
        fillPlate(in: &context, size: s, top: AndroidIconMetrics.cameraBgTop, bottom: AndroidIconMetrics.cameraBgBottom)

        let center = CGPoint(x: s * 0.50, y: s * 0.52)

        if isMonochrome {
            // Minimal Material You monochrome camera glyph
            let bodyRect = CGRect(x: s * 0.22, y: s * 0.34, width: s * 0.56, height: s * 0.38)
            context.fill(Path(roundedRect: bodyRect, cornerRadius: s * AndroidIconMetrics.cameraBodyCornerRatio), with: .color(monochromeForeground))
            let humpRect = CGRect(x: s * 0.37, y: s * 0.27, width: s * 0.26, height: s * 0.10)
            context.fill(Path(roundedRect: humpRect, cornerRadius: s * AndroidIconMetrics.cameraHumpCornerRatio), with: .color(monochromeForeground))

            let lensRadius = s * 0.115
            context.fill(
                Path(
                    ellipseIn: CGRect(
                        x: center.x - lensRadius,
                        y: center.y - lensRadius,
                        width: lensRadius * 2,
                        height: lensRadius * 2
                    )
                ),
                with: .color(monochromeBackground)
            )
            return
        }

        // Silver machined lens barrel
        let barrelRadius = s * 0.31
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - barrelRadius,
                    y: center.y - barrelRadius,
                    width: barrelRadius * 2,
                    height: barrelRadius * 2
                )
            ),
            with: .color(AndroidIconMetrics.cameraBezelSilver)
        )

        // Outer dark sapphire glass
        let outerGlassRadius = s * 0.245
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - outerGlassRadius,
                    y: center.y - outerGlassRadius,
                    width: outerGlassRadius * 2,
                    height: outerGlassRadius * 2
                )
            ),
            with: .color(AndroidIconMetrics.cameraGlassOuter)
        )

        // Inner optical lens element with radial depth
        let innerGlassRadius = s * 0.165
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - innerGlassRadius,
                    y: center.y - innerGlassRadius,
                    width: innerGlassRadius * 2,
                    height: innerGlassRadius * 2
                )
            ),
            with: .radialGradient(
                Gradient(colors: [AndroidIconMetrics.cameraGlassInner, AndroidIconMetrics.cameraGlassOuter]),
                center: CGPoint(x: s * 0.44, y: s * 0.46),
                startRadius: s * 0.02,
                endRadius: innerGlassRadius
            )
        )

        // Crisp optical specular dot + top-right warm flash indicator
        let specRect = CGRect(x: s * 0.40, y: s * 0.42, width: s * 0.075, height: s * 0.075)
        context.fill(Path(ellipseIn: specRect), with: .color(Color.white.opacity(0.65)))

        let flashRect = CGRect(x: s * 0.74, y: s * 0.22, width: s * 0.08, height: s * 0.08)
        context.fill(Path(ellipseIn: flashRect), with: .color(AndroidIconMetrics.cameraFlashWarm))
    }

    // MARK: - Settings (Material You Precision Scalloped Gear)

    private func drawSettings(in context: inout GraphicsContext, size s: CGFloat) {
        fillPlate(in: &context, size: s, top: AndroidIconMetrics.settingsBgTop, bottom: AndroidIconMetrics.settingsBgBottom)

        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let gearPath = materialGearPath(
            center: center,
            outerRadius: s * 0.34,
            rootRadius: s * 0.25,
            teeth: AndroidIconMetrics.settingsTeethCount
        )

        let ink: Color = isMonochrome ? monochromeForeground : .white
        context.fill(gearPath, with: .color(ink))

        let holeRadius = s * 0.125
        let holeColor: Color = isMonochrome ? monochromeBackground : AndroidIconMetrics.settingsBgBottom
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - holeRadius,
                    y: center.y - holeRadius,
                    width: holeRadius * 2,
                    height: holeRadius * 2
                )
            ),
            with: .color(holeColor)
        )
    }

    // MARK: - Gallery (Google Photos 4-Petal Pinwheel)

    private func drawGallery(in context: inout GraphicsContext, size s: CGFloat) {
        let fullRect = CGRect(x: 0, y: 0, width: s, height: s)
        context.fill(
            Path(fullRect),
            with: .color(isMonochrome ? monochromeBackground : AndroidIconMetrics.galleryPlate)
        )

        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let petalRadius = s * 0.16

        let petals: [(CGPoint, Double, Color)] = [
            (CGPoint(x: center.x, y: center.y - petalRadius), 90, isMonochrome ? monochromeForeground : AndroidIconMetrics.galleryCoral),
            (CGPoint(x: center.x + petalRadius, y: center.y), 180, isMonochrome ? monochromeForeground.opacity(0.75) : AndroidIconMetrics.galleryMarigold),
            (CGPoint(x: center.x, y: center.y + petalRadius), 270, isMonochrome ? monochromeForeground : AndroidIconMetrics.galleryEmerald),
            (CGPoint(x: center.x - petalRadius, y: center.y), 0, isMonochrome ? monochromeForeground.opacity(0.75) : AndroidIconMetrics.galleryAzure),
        ]

        for (petalCenter, startDeg, color) in petals {
            var petal = Path()
            petal.move(to: center)
            petal.addArc(
                center: petalCenter,
                radius: petalRadius,
                startAngle: .degrees(startDeg),
                endAngle: .degrees(startDeg + 180),
                clockwise: false
            )
            petal.closeSubpath()
            context.fill(petal, with: .color(color))
        }
    }

    private func materialGearPath(
        center: CGPoint,
        outerRadius: CGFloat,
        rootRadius: CGFloat,
        teeth: Int
    ) -> Path {
        var path = Path()
        let step = (CGFloat.pi * 2) / CGFloat(teeth)
        for index in 0..<teeth {
            let base = CGFloat(index) * step
            let a0 = base - step * 0.23
            let a1 = base - step * 0.13
            let a2 = base + step * 0.13
            let a3 = base + step * 0.23

            let p0 = CGPoint(x: center.x + cos(a0) * rootRadius, y: center.y + sin(a0) * rootRadius)
            let p1 = CGPoint(x: center.x + cos(a1) * outerRadius, y: center.y + sin(a1) * outerRadius)
            let p2 = CGPoint(x: center.x + cos(a2) * outerRadius, y: center.y + sin(a2) * outerRadius)
            let p3 = CGPoint(x: center.x + cos(a3) * rootRadius, y: center.y + sin(a3) * rootRadius)

            if index == 0 {
                path.move(to: p0)
            } else {
                path.addLine(to: p0)
            }
            path.addLine(to: p1)
            path.addLine(to: p2)
            path.addLine(to: p3)
        }
        path.closeSubpath()
        return path
    }
}
