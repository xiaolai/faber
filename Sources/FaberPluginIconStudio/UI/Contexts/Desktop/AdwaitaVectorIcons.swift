import FaberIconCore
import SwiftUI

/// Dimensional GNOME 47 Adwaita vector neighbor icons with signature bottom 3D bevel extrusion.
enum AdwaitaVectorIconKind: String, CaseIterable, Identifiable, Sendable {
    case files
    case firefox
    case terminal
    case software
    case settings

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .files: "Files"
        case .firefox: "Firefox"
        case .terminal: "Terminal"
        case .software: "Software"
        case .settings: "Settings"
        }
    }
}

/// Geometry and GNOME 47 Adwaita color palette tokens for `AdwaitaVectorIconView`.
enum AdwaitaIconMetrics {
    static let defaultDimension: CGFloat = 48
    static let bevelHeightRatio: CGFloat = 0.08
    static let gearTeethCount: Int = 8
    static let filesDrawerCornerRatio: CGFloat = 0.06
    static let filesHandleCornerRatio: CGFloat = 0.03
    static let softwareBagCornerRatio: CGFloat = 0.12
    static let softwareSquareCornerRatio: CGFloat = 0.03

    // Files (Nautilus royal-blue 2-drawer cabinet)
    static let filesTop = DesktopContextMetrics.AdwaitaPalette.filesTop
    static let filesMid = DesktopContextMetrics.AdwaitaPalette.filesMid
    static let filesBevel = DesktopContextMetrics.AdwaitaPalette.filesBevel
    static let filesDrawerInset = DesktopContextMetrics.AdwaitaPalette.filesDrawerInset
    static let filesHandleSilver = DesktopContextMetrics.AdwaitaPalette.filesHandleSilver

    // Firefox (cobalt/violet globe + fiery sweeping flame crescent)
    static let firefoxGlobeTop = DesktopContextMetrics.AdwaitaPalette.firefoxGlobeTop
    static let firefoxGlobeBottom = DesktopContextMetrics.AdwaitaPalette.firefoxGlobeBottom
    static let firefoxFlameBright = DesktopContextMetrics.AdwaitaPalette.firefoxFlameBright
    static let firefoxFlameOrange = DesktopContextMetrics.AdwaitaPalette.firefoxFlameOrange
    static let firefoxFlameMagenta = DesktopContextMetrics.AdwaitaPalette.firefoxFlameMagenta

    // Terminal (GNOME Console dark obsidian + 3D slate extrusion)
    static let terminalFaceTop = DesktopContextMetrics.AdwaitaPalette.terminalFaceTop
    static let terminalFaceBottom = DesktopContextMetrics.AdwaitaPalette.terminalFaceBottom
    static let terminalBevel = DesktopContextMetrics.AdwaitaPalette.terminalBevel
    static let terminalHeader = DesktopContextMetrics.AdwaitaPalette.terminalHeader
    static let terminalGlyph = DesktopContextMetrics.AdwaitaPalette.terminalGlyph

    // Software (Adwaita shopping bag + geometric app badges)
    static let softwareBagTop = DesktopContextMetrics.AdwaitaPalette.softwareBagTop
    static let softwareBagBottom = DesktopContextMetrics.AdwaitaPalette.softwareBagBottom
    static let softwareBagBevel = DesktopContextMetrics.AdwaitaPalette.softwareBagBevel
    static let softwareHandle = DesktopContextMetrics.AdwaitaPalette.softwareHandle
    static let softwareTileBlue = DesktopContextMetrics.AdwaitaPalette.softwareTileBlue
    static let softwareTileGreen = DesktopContextMetrics.AdwaitaPalette.softwareTileGreen
    static let softwareTileAmber = DesktopContextMetrics.AdwaitaPalette.softwareTileAmber

    // Settings (Adwaita dimensional brushed-slate cog + azure core)
    static let settingsTop = DesktopContextMetrics.AdwaitaPalette.settingsTop
    static let settingsMid = DesktopContextMetrics.AdwaitaPalette.settingsMid
    static let settingsBevel = DesktopContextMetrics.AdwaitaPalette.settingsBevel
    static let settingsRingDark = DesktopContextMetrics.AdwaitaPalette.settingsRingDark
    static let settingsCenterAzure = DesktopContextMetrics.AdwaitaPalette.settingsCenterAzure
}

/// Renders dimensional GNOME 47 Adwaita vector icons via SwiftUI `Canvas`.
struct AdwaitaVectorIconView: View {
    let kind: AdwaitaVectorIconKind
    let size: CGFloat

    init(kind: AdwaitaVectorIconKind, size: CGFloat = AdwaitaIconMetrics.defaultDimension) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            switch kind {
            case .files:
                drawFiles(in: &context, size: s)
            case .firefox:
                drawFirefox(in: &context, size: s)
            case .terminal:
                drawTerminal(in: &context, size: s)
            case .software:
                drawSoftware(in: &context, size: s)
            case .settings:
                drawSettings(in: &context, size: s)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(kind.displayName)
    }

    // MARK: - GNOME Files (2-Drawer Royal-Blue Cabinet)

    private func drawFiles(in context: inout GraphicsContext, size s: CGFloat) {
        let radius = s * 0.14
        let bevelY = s * AdwaitaIconMetrics.bevelHeightRatio

        // Bottom 3D bevel extrusion
        let baseRect = CGRect(x: s * 0.14, y: s * 0.12 + bevelY, width: s * 0.72, height: s * 0.74)
        context.fill(
            Path(roundedRect: baseRect, cornerRadius: radius),
            with: .color(AdwaitaIconMetrics.filesBevel)
        )

        // Main cabinet body
        let bodyRect = CGRect(x: s * 0.14, y: s * 0.10, width: s * 0.72, height: s * 0.76)
        context.fill(
            Path(roundedRect: bodyRect, cornerRadius: radius),
            with: .linearGradient(
                Gradient(colors: [AdwaitaIconMetrics.filesTop, AdwaitaIconMetrics.filesMid]),
                startPoint: CGPoint(x: s * 0.5, y: s * 0.10),
                endPoint: CGPoint(x: s * 0.5, y: s * 0.86)
            )
        )

        // Upper & lower recessed drawer fronts + silver drawer handles
        let drawerOffsets: [CGFloat] = [0.18, 0.52]
        for yRatio in drawerOffsets {
            let drawerRect = CGRect(x: s * 0.22, y: s * yRatio, width: s * 0.56, height: s * 0.26)
            context.fill(
                Path(roundedRect: drawerRect, cornerRadius: s * AdwaitaIconMetrics.filesDrawerCornerRatio),
                with: .color(AdwaitaIconMetrics.filesDrawerInset)
            )
            let handleRect = CGRect(x: s * 0.39, y: s * (yRatio + 0.10), width: s * 0.22, height: s * 0.06)
            context.fill(
                Path(roundedRect: handleRect, cornerRadius: s * AdwaitaIconMetrics.filesHandleCornerRatio),
                with: .color(AdwaitaIconMetrics.filesHandleSilver)
            )
        }
    }

    // MARK: - Firefox (Cobalt/Violet Globe + Sweeping Fiery Crescent)

    private func drawFirefox(in context: inout GraphicsContext, size s: CGFloat) {
        let center = CGPoint(x: s * 0.50, y: s * 0.52)
        let globeRadius = s * 0.30
        let globeRect = CGRect(
            x: center.x - globeRadius,
            y: center.y - globeRadius,
            width: globeRadius * 2,
            height: globeRadius * 2
        )

        // Deep violet/cobalt globe
        context.fill(
            Path(ellipseIn: globeRect),
            with: .radialGradient(
                Gradient(colors: [AdwaitaIconMetrics.firefoxGlobeTop, AdwaitaIconMetrics.firefoxGlobeBottom]),
                center: CGPoint(x: s * 0.44, y: s * 0.42),
                startRadius: s * 0.03,
                endRadius: globeRadius * 1.15
            )
        )

        // Sweeping outer flame/fox crescent cradling the globe
        let outerRadius = s * 0.43
        var flame = Path()
        flame.addArc(
            center: CGPoint(x: s * 0.50, y: s * 0.51),
            radius: outerRadius,
            startAngle: .degrees(-50),
            endAngle: .degrees(215),
            clockwise: false
        )
        flame.addQuadCurve(
            to: CGPoint(x: s * 0.38, y: s * 0.22),
            control: CGPoint(x: s * 0.14, y: s * 0.16)
        )
        flame.addQuadCurve(
            to: CGPoint(x: s * 0.44, y: s * 0.70),
            control: CGPoint(x: s * 0.16, y: s * 0.58)
        )
        flame.addQuadCurve(
            to: CGPoint(x: s * 0.77, y: s * 0.20),
            control: CGPoint(x: s * 0.84, y: s * 0.74)
        )
        flame.closeSubpath()

        context.fill(
            flame,
            with: .linearGradient(
                Gradient(colors: [
                    AdwaitaIconMetrics.firefoxFlameBright,
                    AdwaitaIconMetrics.firefoxFlameOrange,
                    AdwaitaIconMetrics.firefoxFlameMagenta,
                ]),
                startPoint: CGPoint(x: s * 0.78, y: s * 0.12),
                endPoint: CGPoint(x: s * 0.24, y: s * 0.88)
            )
        )

        // Subtle sunlit highlight arc on upper-right tail
        var highlight = Path()
        highlight.addArc(
            center: CGPoint(x: s * 0.50, y: s * 0.51),
            radius: outerRadius * 0.88,
            startAngle: .degrees(-35),
            endAngle: .degrees(45),
            clockwise: false
        )
        context.stroke(
            highlight,
            with: .color(AdwaitaIconMetrics.firefoxFlameBright.opacity(0.65)),
            style: StrokeStyle(lineWidth: s * 0.055, lineCap: .round)
        )
    }

    // MARK: - GNOME Terminal (Dimensional Charcoal Console + >_ Prompt)

    private func drawTerminal(in context: inout GraphicsContext, size s: CGFloat) {
        let radius = s * 0.14
        let bevelY = s * AdwaitaIconMetrics.bevelHeightRatio

        let bevelRect = CGRect(x: s * 0.09, y: s * 0.15 + bevelY, width: s * 0.82, height: s * 0.70)
        context.fill(
            Path(roundedRect: bevelRect, cornerRadius: radius),
            with: .color(AdwaitaIconMetrics.terminalBevel)
        )

        let bodyRect = CGRect(x: s * 0.09, y: s * 0.13, width: s * 0.82, height: s * 0.70)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: radius)
        context.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [AdwaitaIconMetrics.terminalFaceTop, AdwaitaIconMetrics.terminalFaceBottom]),
                startPoint: CGPoint(x: s * 0.5, y: s * 0.13),
                endPoint: CGPoint(x: s * 0.5, y: s * 0.83)
            )
        )

        var clipped = context
        clipped.clip(to: bodyPath)
        clipped.fill(
            Path(CGRect(x: s * 0.09, y: s * 0.13, width: s * 0.82, height: s * 0.16)),
            with: .color(AdwaitaIconMetrics.terminalHeader)
        )

        var chevron = Path()
        chevron.move(to: CGPoint(x: s * 0.24, y: s * 0.43))
        chevron.addLine(to: CGPoint(x: s * 0.40, y: s * 0.55))
        chevron.addLine(to: CGPoint(x: s * 0.24, y: s * 0.67))
        context.stroke(
            chevron,
            with: .color(AdwaitaIconMetrics.terminalGlyph),
            style: StrokeStyle(lineWidth: s * 0.075, lineCap: .round, lineJoin: .round)
        )

        var cursor = Path()
        cursor.move(to: CGPoint(x: s * 0.48, y: s * 0.67))
        cursor.addLine(to: CGPoint(x: s * 0.70, y: s * 0.67))
        context.stroke(
            cursor,
            with: .color(AdwaitaIconMetrics.terminalGlyph.opacity(0.85)),
            style: StrokeStyle(lineWidth: s * 0.075, lineCap: .round)
        )
    }

    // MARK: - GNOME Software (Adwaita Bag + 3 Geometric App Emblems)

    private func drawSoftware(in context: inout GraphicsContext, size s: CGFloat) {
        // Arched top carry handle
        var handle = Path()
        handle.addArc(
            center: CGPoint(x: s * 0.5, y: s * 0.30),
            radius: s * 0.16,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        context.stroke(
            handle,
            with: .color(AdwaitaIconMetrics.softwareHandle),
            style: StrokeStyle(lineWidth: s * 0.075, lineCap: .round)
        )

        // Bottom 3D bevel extrusion
        let bevelY = s * AdwaitaIconMetrics.bevelHeightRatio
        let bevelRect = CGRect(x: s * 0.14, y: s * 0.30 + bevelY, width: s * 0.72, height: s * 0.54)
        context.fill(
            Path(roundedRect: bevelRect, cornerRadius: s * AdwaitaIconMetrics.softwareBagCornerRatio),
            with: .color(AdwaitaIconMetrics.softwareBagBevel)
        )

        // Main shopping bag face
        let bagRect = CGRect(x: s * 0.14, y: s * 0.28, width: s * 0.72, height: s * 0.56)
        context.fill(
            Path(roundedRect: bagRect, cornerRadius: s * AdwaitaIconMetrics.softwareBagCornerRatio),
            with: .linearGradient(
                Gradient(colors: [AdwaitaIconMetrics.softwareBagTop, AdwaitaIconMetrics.softwareBagBottom]),
                startPoint: CGPoint(x: s * 0.5, y: s * 0.28),
                endPoint: CGPoint(x: s * 0.5, y: s * 0.84)
            )
        )

        // 3 Adwaita geometric app tiles: blue circle, green triangle, amber square
        let circleRect = CGRect(x: s * 0.24, y: s * 0.44, width: s * 0.18, height: s * 0.18)
        context.fill(Path(ellipseIn: circleRect), with: .color(AdwaitaIconMetrics.softwareTileBlue))

        var tri = Path()
        tri.move(to: CGPoint(x: s * 0.52, y: s * 0.43))
        tri.addLine(to: CGPoint(x: s * 0.63, y: s * 0.62))
        tri.addLine(to: CGPoint(x: s * 0.41, y: s * 0.62))
        tri.closeSubpath()
        context.fill(tri, with: .color(AdwaitaIconMetrics.softwareTileGreen))

        let squareRect = CGRect(x: s * 0.61, y: s * 0.56, width: s * 0.16, height: s * 0.16)
        context.fill(
            Path(roundedRect: squareRect, cornerRadius: s * AdwaitaIconMetrics.softwareSquareCornerRatio),
            with: .color(AdwaitaIconMetrics.softwareTileAmber)
        )
    }

    // MARK: - GNOME Settings (Dimensional 3D Beveled Precision Cog)

    private func drawSettings(in context: inout GraphicsContext, size s: CGFloat) {
        let bevelY = s * (AdwaitaIconMetrics.bevelHeightRatio * 0.75)
        let center = CGPoint(x: s * 0.5, y: s * 0.48)
        let bevelCenter = CGPoint(x: s * 0.5, y: s * 0.48 + bevelY)

        // 3D lower extrusion
        let bevelCog = cogPath(
            center: bevelCenter,
            outerRadius: s * 0.42,
            rootRadius: s * 0.30,
            teeth: AdwaitaIconMetrics.gearTeethCount
        )
        context.fill(bevelCog, with: .color(AdwaitaIconMetrics.settingsBevel))

        // Top metallic cog face
        let cog = cogPath(
            center: center,
            outerRadius: s * 0.42,
            rootRadius: s * 0.30,
            teeth: AdwaitaIconMetrics.gearTeethCount
        )
        context.fill(
            cog,
            with: .linearGradient(
                Gradient(colors: [AdwaitaIconMetrics.settingsTop, AdwaitaIconMetrics.settingsMid]),
                startPoint: CGPoint(x: s * 0.2, y: s * 0.12),
                endPoint: CGPoint(x: s * 0.8, y: s * 0.84)
            )
        )

        // Dark recessed collar + Adwaita azure hub
        let collarRadius = s * 0.21
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - collarRadius,
                    y: center.y - collarRadius,
                    width: collarRadius * 2,
                    height: collarRadius * 2
                )
            ),
            with: .color(AdwaitaIconMetrics.settingsRingDark)
        )

        let hubRadius = s * 0.12
        context.fill(
            Path(
                ellipseIn: CGRect(
                    x: center.x - hubRadius,
                    y: center.y - hubRadius,
                    width: hubRadius * 2,
                    height: hubRadius * 2
                )
            ),
            with: .color(AdwaitaIconMetrics.settingsCenterAzure)
        )
    }

    private func cogPath(
        center: CGPoint,
        outerRadius: CGFloat,
        rootRadius: CGFloat,
        teeth: Int
    ) -> Path {
        var path = Path()
        let step = (CGFloat.pi * 2) / CGFloat(teeth)
        for index in 0..<teeth {
            let base = CGFloat(index) * step
            let a0 = base - step * 0.24
            let a1 = base - step * 0.15
            let a2 = base + step * 0.15
            let a3 = base + step * 0.24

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
