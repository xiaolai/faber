import FaberIconCore
import SwiftUI

/// Multi-layer Windows 11 Fluent 2 vector neighbor icons for the `WindowsContextView` taskbar.
enum FluentVectorIconKind: String, CaseIterable, Identifiable, Sendable {
    case start
    case fileExplorer
    case edge
    case terminal
    case settings

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .start: "Start"
        case .fileExplorer: "File Explorer"
        case .edge: "Microsoft Edge"
        case .terminal: "Terminal"
        case .settings: "Settings"
        }
    }
}

/// Geometry and Fluent 2 color tokens for `FluentVectorIconView`.
enum FluentIconMetrics {
    static let defaultDimension: CGFloat = 24
    static let startCornerRatio: CGFloat = 0.08
    static let startGapRatio: CGFloat = 0.075
    static let startInsetRatio: CGFloat = 0.08
    static let folderPaperCornerRatio: CGFloat = 0.035
    static let folderFrontCornerRatio: CGFloat = 0.10
    static let folderHighlightCornerRatio: CGFloat = 0.015
    static let folderDockCornerRatio: CGFloat = 0.045
    static let terminalBodyCornerRatio: CGFloat = 0.14

    // Start 4-pane Fluent blue gradient
    static let startTopLeft = DesktopContextMetrics.FluentPalette.startTopLeft
    static let startMid = DesktopContextMetrics.FluentPalette.startMid
    static let startBottomRight = DesktopContextMetrics.FluentPalette.startBottomRight

    // File Explorer Fluent amber/gold + dock band
    static let folderBackTop = DesktopContextMetrics.FluentPalette.folderBackTop
    static let folderBackBottom = DesktopContextMetrics.FluentPalette.folderBackBottom
    static let folderPaper = DesktopContextMetrics.FluentPalette.folderPaper
    static let folderFrontTop = DesktopContextMetrics.FluentPalette.folderFrontTop
    static let folderFrontBottom = DesktopContextMetrics.FluentPalette.folderFrontBottom
    static let folderDockBlue = DesktopContextMetrics.FluentPalette.folderDockBlue
    static let folderSpecular = Color.white.opacity(0.45)

    // Edge ocean swirl palette
    static let edgeDeepBlue = DesktopContextMetrics.FluentPalette.edgeDeepBlue
    static let edgeCobalt = DesktopContextMetrics.FluentPalette.edgeCobalt
    static let edgeTeal = DesktopContextMetrics.FluentPalette.edgeTeal
    static let edgeEmerald = DesktopContextMetrics.FluentPalette.edgeEmerald

    // Windows Terminal obsidian + chrome header
    static let terminalBodyTop = DesktopContextMetrics.FluentPalette.terminalBodyTop
    static let terminalBodyBottom = DesktopContextMetrics.FluentPalette.terminalBodyBottom
    static let terminalHeader = DesktopContextMetrics.FluentPalette.terminalHeader
    static let terminalPromptAccent = DesktopContextMetrics.FluentPalette.terminalPromptAccent
    static let terminalUnderscoreAccent = DesktopContextMetrics.FluentPalette.terminalUnderscoreAccent
    static let terminalRim = Color.white.opacity(0.18)

    // Settings brushed metallic Fluent gear
    static let gearMetalTop = DesktopContextMetrics.FluentPalette.gearMetalTop
    static let gearMetalMid = DesktopContextMetrics.FluentPalette.gearMetalMid
    static let gearMetalBottom = DesktopContextMetrics.FluentPalette.gearMetalBottom
    static let gearHubBlue = DesktopContextMetrics.FluentPalette.gearHubBlue
    static let gearInnerRecess = DesktopContextMetrics.FluentPalette.gearInnerRecess
    static let gearTeethCount: Int = 8
}

/// Renders crisp, multi-layer Windows 11 Fluent 2 vector icons via SwiftUI `Canvas`.
struct FluentVectorIconView: View {
    let kind: FluentVectorIconKind
    let size: CGFloat

    init(kind: FluentVectorIconKind, size: CGFloat = FluentIconMetrics.defaultDimension) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            switch kind {
            case .start:
                drawStart(in: &context, size: s)
            case .fileExplorer:
                drawFileExplorer(in: &context, size: s)
            case .edge:
                drawEdge(in: &context, size: s)
            case .terminal:
                drawTerminal(in: &context, size: s)
            case .settings:
                drawSettings(in: &context, size: s)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(kind.displayName)
    }

    // MARK: - Windows 11 Start (4-Pane Luminous Gradient)

    private func drawStart(in context: inout GraphicsContext, size s: CGFloat) {
        let inset = s * FluentIconMetrics.startInsetRatio
        let gap = s * FluentIconMetrics.startGapRatio
        let pane = (s - inset * 2 - gap) / 2
        let radius = s * FluentIconMetrics.startCornerRatio

        var path = Path()
        let origins: [CGPoint] = [
            CGPoint(x: inset, y: inset),
            CGPoint(x: inset + pane + gap, y: inset),
            CGPoint(x: inset, y: inset + pane + gap),
            CGPoint(x: inset + pane + gap, y: inset + pane + gap),
        ]
        for origin in origins {
            path.addRoundedRect(
                in: CGRect(x: origin.x, y: origin.y, width: pane, height: pane),
                cornerSize: CGSize(width: radius, height: radius)
            )
        }

        let gradient = Gradient(colors: [
            FluentIconMetrics.startTopLeft,
            FluentIconMetrics.startMid,
            FluentIconMetrics.startBottomRight,
        ])
        context.fill(
            path,
            with: .linearGradient(
                gradient,
                startPoint: CGPoint(x: inset, y: inset),
                endPoint: CGPoint(x: s - inset, y: s - inset)
            )
        )
    }

    // MARK: - Windows 11 File Explorer (Layered Manila Folder + Paper + Blue Dock)

    private func drawFileExplorer(in context: inout GraphicsContext, size s: CGFloat) {
        // Back folder plate with top-left tab
        var back = Path()
        back.move(to: CGPoint(x: s * 0.10, y: s * 0.24))
        back.addQuadCurve(to: CGPoint(x: s * 0.17, y: s * 0.17), control: CGPoint(x: s * 0.10, y: s * 0.17))
        back.addLine(to: CGPoint(x: s * 0.40, y: s * 0.17))
        back.addLine(to: CGPoint(x: s * 0.49, y: s * 0.25))
        back.addLine(to: CGPoint(x: s * 0.84, y: s * 0.25))
        back.addQuadCurve(to: CGPoint(x: s * 0.90, y: s * 0.31), control: CGPoint(x: s * 0.90, y: s * 0.25))
        back.addLine(to: CGPoint(x: s * 0.90, y: s * 0.80))
        back.addQuadCurve(to: CGPoint(x: s * 0.83, y: s * 0.87), control: CGPoint(x: s * 0.90, y: s * 0.87))
        back.addLine(to: CGPoint(x: s * 0.17, y: s * 0.87))
        back.addQuadCurve(to: CGPoint(x: s * 0.10, y: s * 0.80), control: CGPoint(x: s * 0.10, y: s * 0.87))
        back.closeSubpath()

        context.fill(
            back,
            with: .linearGradient(
                Gradient(colors: [FluentIconMetrics.folderBackTop, FluentIconMetrics.folderBackBottom]),
                startPoint: CGPoint(x: s * 0.5, y: s * 0.17),
                endPoint: CGPoint(x: s * 0.5, y: s * 0.87)
            )
        )

        // Crisp paper slip peeking between back and front flap
        let paperRect = CGRect(x: s * 0.17, y: s * 0.28, width: s * 0.66, height: s * 0.16)
        let paperPath = Path(roundedRect: paperRect, cornerRadius: s * FluentIconMetrics.folderPaperCornerRatio)
        context.fill(paperPath, with: .color(FluentIconMetrics.folderPaper))

        // Front golden-amber flap
        let frontRect = CGRect(x: s * 0.08, y: s * 0.35, width: s * 0.84, height: s * 0.52)
        let frontPath = Path(roundedRect: frontRect, cornerRadius: s * FluentIconMetrics.folderFrontCornerRatio)
        context.fill(
            frontPath,
            with: .linearGradient(
                Gradient(colors: [FluentIconMetrics.folderFrontTop, FluentIconMetrics.folderFrontBottom]),
                startPoint: CGPoint(x: s * 0.5, y: s * 0.35),
                endPoint: CGPoint(x: s * 0.5, y: s * 0.87)
            )
        )

        // Subtle top specular highlight along front flap
        let highlightRect = CGRect(x: s * 0.14, y: s * 0.365, width: s * 0.72, height: s * 0.03)
        context.fill(
            Path(roundedRect: highlightRect, cornerRadius: s * FluentIconMetrics.folderHighlightCornerRatio),
            with: .color(FluentIconMetrics.folderSpecular)
        )

        // Iconic Fluent blue bottom docking clip
        let dockRect = CGRect(x: s * 0.32, y: s * 0.78, width: s * 0.36, height: s * 0.09)
        context.fill(
            Path(roundedRect: dockRect, cornerRadius: s * FluentIconMetrics.folderDockCornerRatio),
            with: .color(FluentIconMetrics.folderDockBlue)
        )
    }

    // MARK: - Microsoft Edge (Multi-Layer Swirl Wave)

    private func drawEdge(in context: inout GraphicsContext, size s: CGFloat) {
        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let outerRadius = s * 0.43

        // Base deep ocean sphere
        let sphereRect = CGRect(
            x: center.x - outerRadius,
            y: center.y - outerRadius,
            width: outerRadius * 2,
            height: outerRadius * 2
        )
        context.fill(
            Path(ellipseIn: sphereRect),
            with: .radialGradient(
                Gradient(colors: [FluentIconMetrics.edgeCobalt, FluentIconMetrics.edgeDeepBlue]),
                center: CGPoint(x: s * 0.36, y: s * 0.72),
                startRadius: s * 0.04,
                endRadius: outerRadius * 1.1
            )
        )

        // Upper-right emerald/teal crest wave
        var crest = Path()
        crest.addArc(
            center: center,
            radius: outerRadius,
            startAngle: .degrees(-155),
            endAngle: .degrees(18),
            clockwise: false
        )
        crest.addQuadCurve(
            to: CGPoint(x: s * 0.44, y: s * 0.50),
            control: CGPoint(x: s * 0.74, y: s * 0.62)
        )
        crest.addQuadCurve(
            to: CGPoint(x: s * 0.11, y: s * 0.32),
            control: CGPoint(x: s * 0.34, y: s * 0.24)
        )
        crest.closeSubpath()

        context.fill(
            crest,
            with: .linearGradient(
                Gradient(colors: [FluentIconMetrics.edgeEmerald, FluentIconMetrics.edgeTeal, FluentIconMetrics.edgeCobalt]),
                startPoint: CGPoint(x: s * 0.20, y: s * 0.12),
                endPoint: CGPoint(x: s * 0.88, y: s * 0.56)
            )
        )

        // Inner negative-space vortex cutout giving the signature Edge "e" curl
        let innerRadius = s * 0.165
        let innerRect = CGRect(
            x: s * 0.49 - innerRadius,
            y: s * 0.53 - innerRadius,
            width: innerRadius * 2,
            height: innerRadius * 2
        )
        context.fill(
            Path(ellipseIn: innerRect),
            with: .color(FluentIconMetrics.edgeDeepBlue.opacity(0.92))
        )

        // Subtle luminous rim highlight on upper wave
        var rim = Path()
        rim.addArc(
            center: center,
            radius: outerRadius * 0.86,
            startAngle: .degrees(-135),
            endAngle: .degrees(-25),
            clockwise: false
        )
        context.stroke(
            rim,
            with: .color(Color.white.opacity(0.32)),
            style: StrokeStyle(lineWidth: s * 0.04, lineCap: .round)
        )
    }

    // MARK: - Windows Terminal (Obsidian Tile + Tab Chrome + >_ Prompt)

    private func drawTerminal(in context: inout GraphicsContext, size s: CGFloat) {
        let bodyRect = CGRect(x: s * 0.08, y: s * 0.12, width: s * 0.84, height: s * 0.76)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: s * FluentIconMetrics.terminalBodyCornerRatio)

        context.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [FluentIconMetrics.terminalBodyTop, FluentIconMetrics.terminalBodyBottom]),
                startPoint: CGPoint(x: s * 0.5, y: s * 0.12),
                endPoint: CGPoint(x: s * 0.5, y: s * 0.88)
            )
        )

        // Top window tab chrome strip
        let headerRect = CGRect(x: s * 0.08, y: s * 0.12, width: s * 0.84, height: s * 0.19)
        var headerClip = context
        headerClip.clip(to: bodyPath)
        headerClip.fill(Path(headerRect), with: .color(FluentIconMetrics.terminalHeader))

        // Crisp `>` chevron
        var chevron = Path()
        chevron.move(to: CGPoint(x: s * 0.24, y: s * 0.44))
        chevron.addLine(to: CGPoint(x: s * 0.42, y: s * 0.57))
        chevron.addLine(to: CGPoint(x: s * 0.24, y: s * 0.70))
        context.stroke(
            chevron,
            with: .color(FluentIconMetrics.terminalPromptAccent),
            style: StrokeStyle(lineWidth: s * 0.085, lineCap: .round, lineJoin: .round)
        )

        // Luminous `_` cursor bar
        var bar = Path()
        bar.move(to: CGPoint(x: s * 0.51, y: s * 0.69))
        bar.addLine(to: CGPoint(x: s * 0.74, y: s * 0.69))
        context.stroke(
            bar,
            with: .color(FluentIconMetrics.terminalUnderscoreAccent),
            style: StrokeStyle(lineWidth: s * 0.085, lineCap: .round)
        )

        // Subtle glass rim
        context.stroke(
            bodyPath,
            with: .color(FluentIconMetrics.terminalRim),
            lineWidth: max(0.5, s * 0.03)
        )
    }

    // MARK: - Windows 11 Settings (Precision 8-Tooth Brushed Metallic Gear)

    private func drawSettings(in context: inout GraphicsContext, size s: CGFloat) {
        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let gearPath = precisionGearPath(
            center: center,
            outerRadius: s * 0.43,
            rootRadius: s * 0.31,
            teeth: FluentIconMetrics.gearTeethCount
        )

        context.fill(
            gearPath,
            with: .linearGradient(
                Gradient(colors: [
                    FluentIconMetrics.gearMetalTop,
                    FluentIconMetrics.gearMetalMid,
                    FluentIconMetrics.gearMetalBottom,
                ]),
                startPoint: CGPoint(x: s * 0.16, y: s * 0.14),
                endPoint: CGPoint(x: s * 0.84, y: s * 0.86)
            )
        )

        // Recessed inner bearing ring
        let recessRadius = s * 0.20
        let recessRect = CGRect(
            x: center.x - recessRadius,
            y: center.y - recessRadius,
            width: recessRadius * 2,
            height: recessRadius * 2
        )
        context.fill(Path(ellipseIn: recessRect), with: .color(FluentIconMetrics.gearInnerRecess))

        // Luminous Fluent blue center hub
        let hubRadius = s * 0.125
        let hubRect = CGRect(
            x: center.x - hubRadius,
            y: center.y - hubRadius,
            width: hubRadius * 2,
            height: hubRadius * 2
        )
        context.fill(Path(ellipseIn: hubRect), with: .color(FluentIconMetrics.gearHubBlue))
    }

    private func precisionGearPath(
        center: CGPoint,
        outerRadius: CGFloat,
        rootRadius: CGFloat,
        teeth: Int
    ) -> Path {
        var path = Path()
        let step = (CGFloat.pi * 2) / CGFloat(teeth)
        for index in 0..<teeth {
            let base = CGFloat(index) * step
            let a0 = base - step * 0.22
            let a1 = base - step * 0.14
            let a2 = base + step * 0.14
            let a3 = base + step * 0.22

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
