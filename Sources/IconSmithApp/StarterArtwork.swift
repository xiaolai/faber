import AppKit
import CoreGraphics
import Foundation
import IconSmithCore

/// Generates a crisp built-in starter emblem so Icon Smith Studio looks polished on first launch
/// with zero external file dependencies.
enum StarterArtwork {
    static let defaultAssetName = "fg_starter_emblem.png"

    /// Synthesizes a layered geometric prism/anvil emblem on a transparent `1024×1024` canvas,
    /// trimmed edge-to-edge through `LayerNormalizer.trimForegroundToSquare`.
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

        // Outer architectural hexagon emblem (warm obsidian-indigo gradient)
        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let outerRadius = s * 0.44
        let hexPath = CGMutablePath()
        for i in 0..<6 {
            let angle = CGFloat(i) * (.pi / 3.0) + (.pi / 2.0)
            let pt = CGPoint(
                x: center.x + cos(angle) * outerRadius,
                y: center.y + sin(angle) * outerRadius
            )
            if i == 0 {
                hexPath.move(to: pt)
            } else {
                hexPath.addLine(to: pt)
            }
        }
        hexPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(hexPath)
        ctx.clip()
        let bodyColors = [
            CGColor(colorSpace: colorSpace, components: [0.16, 0.24, 0.44, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.09, 0.13, 0.26, 1.0])!,
        ] as CFArray
        if let bodyGrad = CGGradient(colorsSpace: colorSpace, colors: bodyColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                bodyGrad,
                start: CGPoint(x: center.x, y: center.y + outerRadius),
                end: CGPoint(x: center.x, y: center.y - outerRadius),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Upper luminous facet (warm gold-amber glass highlight)
        let topFacet = CGMutablePath()
        let pTop = CGPoint(x: center.x, y: center.y + outerRadius * 0.78)
        let pLeft = CGPoint(x: center.x - outerRadius * 0.68, y: center.y + outerRadius * 0.18)
        let pCenter = CGPoint(x: center.x, y: center.y - outerRadius * 0.06)
        let pRight = CGPoint(x: center.x + outerRadius * 0.68, y: center.y + outerRadius * 0.18)
        topFacet.move(to: pTop)
        topFacet.addLine(to: pRight)
        topFacet.addLine(to: pCenter)
        topFacet.addLine(to: pLeft)
        topFacet.closeSubpath()

        ctx.saveGState()
        ctx.addPath(topFacet)
        ctx.clip()
        let facetColors = [
            CGColor(colorSpace: colorSpace, components: [0.99, 0.85, 0.48, 0.96])!,
            CGColor(colorSpace: colorSpace, components: [0.94, 0.64, 0.26, 0.92])!,
        ] as CFArray
        if let facetGrad = CGGradient(colorsSpace: colorSpace, colors: facetColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                facetGrad,
                start: pTop,
                end: pCenter,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Lower-left teal prism facet
        let leftFacet = CGMutablePath()
        let pBottom = CGPoint(x: center.x, y: center.y - outerRadius * 0.78)
        leftFacet.move(to: pLeft)
        leftFacet.addLine(to: pCenter)
        leftFacet.addLine(to: pBottom)
        leftFacet.addLine(to: CGPoint(x: center.x - outerRadius * 0.68, y: center.y - outerRadius * 0.32))
        leftFacet.closeSubpath()

        ctx.saveGState()
        ctx.addPath(leftFacet)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.22, 0.76, 0.68, 0.92])!)
        ctx.fillPath()
        ctx.restoreGState()

        // Lower-right crisp pearl facet
        let rightFacet = CGMutablePath()
        rightFacet.move(to: pRight)
        rightFacet.addLine(to: CGPoint(x: center.x + outerRadius * 0.68, y: center.y - outerRadius * 0.32))
        rightFacet.addLine(to: pBottom)
        rightFacet.addLine(to: pCenter)
        rightFacet.closeSubpath()

        ctx.saveGState()
        ctx.addPath(rightFacet)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.89, 0.94, 1.0, 0.88])!)
        ctx.fillPath()
        ctx.restoreGState()

        // Subtle inner specular hairline along hexagon edge
        ctx.saveGState()
        ctx.addPath(hexPath)
        ctx.setLineWidth(max(2.0, s * 0.012))
        ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.32])!)
        ctx.strokePath()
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

    /// Wraps a `CGImage` into an `NSImage` for the minimal `NSApplication.shared.applicationIconImage` Dock bridge.
    static func makeNSImage(from cgImage: CGImage, pointSize: CGFloat = StudioMetrics.dockAppIconPoints) -> NSImage {
        NSImage(cgImage: cgImage, size: NSSize(width: pointSize, height: pointSize))
    }
}
