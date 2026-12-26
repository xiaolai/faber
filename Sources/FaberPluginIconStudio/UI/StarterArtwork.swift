import FaberIconCore
import AppKit
import CoreGraphics
import Foundation
import FaberCore

/// Generates a crisp built-in starter emblem so Faber Studio looks polished on first launch
/// with zero external file dependencies.
enum StarterArtwork {
    static let defaultAssetName = "fg_starter_emblem.png"
    static let templateSVGAssetName = "FaberIconTemplate.svg"
    static let templateDefaultScale: Double = IconFixturePolicy.templateScale

    /// Loads Faber's bundled Apple Icon Template vector SVG (`FaberIconTemplate.svg`) so
    /// first-launch Studio immediately showcases Faber's own dogfooded studio icon.
    static func loadIconTemplateSVGData() -> Data? {
        var candidates: [URL] = []
        if let pluginBundleURL = Bundle.main.resourceURL?.appendingPathComponent("Faber_FaberPluginIconStudio.bundle"),
           let pluginBundle = Bundle(url: pluginBundleURL),
           let url = pluginBundle.url(forResource: "FaberIconTemplate", withExtension: "svg") {
            candidates.append(url)
        }
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "FaberIconTemplate", withExtension: "svg") {
            candidates.append(url)
        }
        #endif
        for url in candidates {
            if let data = try? Data(contentsOf: url), SafeFileIO.isValidSVGData(data) {
                return data
            }
        }
        return nil
    }

    /// Synthesizes a minimalist obsidian-graphite geometric "F" studio monogram on a transparent
    /// `1024×1024` canvas, trimmed edge-to-edge through `LayerNormalizer.trimForegroundToSquare`.
    static func generateStarterEmblemPNG(canvasSize: Int = IconProject.defaultCanvasSize) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        let s = CGFloat(canvasSize)
        ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))
        ctx.interpolationQuality = .high

        // Architectural geometric "F" monolith proportions (CoreGraphics +Y is upward).
        let left = s * 0.21
        let right = s * 0.79
        let bottom = s * 0.12
        let top = s * 0.88
        let bar = s * 0.175
        let stemRight = left + bar
        let topBarBottom = top - bar

        let midBarHeight = bar * 0.90
        let midBarTop = bottom + (top - bottom) * 0.56
        let midBarBottom = midBarTop - midBarHeight
        let midBarRight = left + (right - left) * 0.74

        let outerCorner = bar * 0.44
        let capRadius = bar * 0.50
        let midCapRadius = midBarHeight * 0.50
        let fillet = bar * 0.20

        // Single continuous sculpted "F" silhouette path (zero outer stroke).
        let monogram = CGMutablePath()
        // Start on bottom edge of stem, trace clockwise visually (counter-clockwise in CG +Y).
        monogram.move(to: CGPoint(x: left + outerCorner, y: bottom))
        // Bottom edge of stem -> bottom-right rounded corner
        monogram.addLine(to: CGPoint(x: stemRight - capRadius, y: bottom))
        monogram.addQuadCurve(
            to: CGPoint(x: stemRight, y: bottom + capRadius),
            control: CGPoint(x: stemRight, y: bottom)
        )
        // Up stem right side -> lower fillet into mid-bar
        monogram.addLine(to: CGPoint(x: stemRight, y: midBarBottom - fillet))
        monogram.addQuadCurve(
            to: CGPoint(x: stemRight + fillet, y: midBarBottom),
            control: CGPoint(x: stemRight, y: midBarBottom)
        )
        // Mid-bar bottom edge -> pill-rounded right cap
        monogram.addLine(to: CGPoint(x: midBarRight - midCapRadius, y: midBarBottom))
        monogram.addArc(
            center: CGPoint(x: midBarRight - midCapRadius, y: midBarBottom + midCapRadius),
            radius: midCapRadius,
            startAngle: -.pi / 2.0,
            endAngle: .pi / 2.0,
            clockwise: false
        )
        // Mid-bar top edge -> upper fillet back into stem
        monogram.addLine(to: CGPoint(x: stemRight + fillet, y: midBarTop))
        monogram.addQuadCurve(
            to: CGPoint(x: stemRight, y: midBarTop + fillet),
            control: CGPoint(x: stemRight, y: midBarTop)
        )
        // Up stem right side -> inner fillet under top bar
        monogram.addLine(to: CGPoint(x: stemRight, y: topBarBottom - fillet))
        monogram.addQuadCurve(
            to: CGPoint(x: stemRight + fillet, y: topBarBottom),
            control: CGPoint(x: stemRight, y: topBarBottom)
        )
        // Top bar bottom edge -> pill-rounded right cap
        monogram.addLine(to: CGPoint(x: right - capRadius, y: topBarBottom))
        monogram.addArc(
            center: CGPoint(x: right - capRadius, y: topBarBottom + capRadius),
            radius: capRadius,
            startAngle: -.pi / 2.0,
            endAngle: .pi / 2.0,
            clockwise: false
        )
        // Top bar top edge -> generous top-left rounded corner
        monogram.addLine(to: CGPoint(x: left + outerCorner, y: top))
        monogram.addQuadCurve(
            to: CGPoint(x: left, y: top - outerCorner),
            control: CGPoint(x: left, y: top)
        )
        // Left stem outer edge -> bottom-left rounded corner
        monogram.addLine(to: CGPoint(x: left, y: bottom + outerCorner))
        monogram.addQuadCurve(
            to: CGPoint(x: left + outerCorner, y: bottom),
            control: CGPoint(x: left, y: bottom)
        )
        monogram.closeSubpath()

        // Crisp circular negative-space studio counter centered in the upper-left bar junction.
        let counterRadius = bar * 0.21
        let counterCenter = CGPoint(x: left + bar * 0.50, y: top - bar * 0.50)
        monogram.addEllipse(in: CGRect(
            x: counterCenter.x - counterRadius,
            y: counterCenter.y - counterRadius,
            width: counterRadius * 2.0,
            height: counterRadius * 2.0
        ))

        // Refined architectural obsidian-graphite vertical gradient (#252A35 -> #101319).
        ctx.saveGState()
        ctx.addPath(monogram)
        ctx.clip(using: .evenOdd)
        let obsidianColors = [
            CGColor(colorSpace: colorSpace, components: [0.145, 0.165, 0.208, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.063, 0.075, 0.098, 1.0])!,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: obsidianColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: s * 0.5, y: top),
                end: CGPoint(x: s * 0.5, y: bottom),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        guard let rawImage = ctx.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }

        let trimmed = try LayerNormalizer.trimForegroundToSquare(
            cgImage: rawImage,
            alphaThreshold: 8,
            canvasSize: canvasSize
        )
        return try LayerNormalizer.pngData(from: trimmed)
    }

    /// Wraps a `CGImage` into an `NSImage` at the requested point size.
    static func makeNSImage(from cgImage: CGImage, pointSize: CGFloat = StudioMetrics.dockAppIconPoints) -> NSImage {
        NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }
}
