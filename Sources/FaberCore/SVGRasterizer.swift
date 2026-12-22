import CoreGraphics
import FaberRust
import Foundation

/// Native XML input and CoreGraphics output for the portable SVG planner.
public enum SVGRasterizer {
    public static func rasterize(
        data: Data,
        canvasSize: Int = RasterImageCodec.defaultCanvasSize
    ) throws -> CGImage {
        guard faber_icon_layer_v1(1, 1, Int64(canvasSize), false).error == 0 else {
            throw LayerNormalizerError.invalidCanvasSize(canvasSize)
        }
        guard SafeFileIO.isValidSVGData(data),
              let doc = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]),
              let root = doc.rootElement() else {
            throw LayerNormalizerError.imageDecodingFailed
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: canvasSize, height: canvasSize,
            bitsPerComponent: 8, bytesPerRow: canvasSize * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw LayerNormalizerError.contextCreationFailed
        }

        context.clear(CGRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.interpolationQuality = .high

        let bytes = records(root)
        let renderer = Renderer(context, colorSpace)
        let ok = withExtendedLifetime(renderer) {
            faber_icon_svg_v1(bytes, bytes.count, canvasSize, Unmanaged.passUnretained(renderer).toOpaque()) {
                handle, op, data, count in
                guard let handle else { return }
                let renderer = Unmanaged<Renderer>.fromOpaque(handle).takeUnretainedValue()
                renderer.draw(op, UnsafeBufferPointer(start: data, count: count))
            }
        }
        guard ok else { throw LayerNormalizerError.imageDecodingFailed }
        guard let image = context.makeImage() else { throw LayerNormalizerError.imageCreationFailed }
        return image
    }

    /// Preorder XML records. XML disallows NUL inside names or values.
    private static func records(_ root: XMLElement) -> [UInt8] {
        var result: [UInt8] = []
        func field(_ value: String) {
            result.append(contentsOf: value.utf8)
            result.append(0)
        }
        var stack = [root]
        while let element = stack.popLast() {
            let children = (element.children ?? []).compactMap { $0 as? XMLElement }
            let attributes = element.attributes ?? []
            field(element.localName ?? element.name ?? "")
            field(String(attributes.count))
            field(String(children.count))
            for attribute in attributes {
                field(attribute.name ?? "")
                field(attribute.stringValue ?? "")
            }
            stack.append(contentsOf: children.reversed())
        }
        return result
    }

    private final class Renderer {
        typealias Arguments = UnsafeBufferPointer<Double>

        let context: CGContext
        let space: CGColorSpace
        var path = CGMutablePath()
        var rule: CGPathFillRule = .winding
        var stroke = false
        var width: CGFloat = 1
        var cap: CGLineCap = .butt
        var join: CGLineJoin = .miter
        var miter: CGFloat = 4
        var phase: CGFloat = 0
        var dash: [CGFloat] = []
        var colors: [CGColor] = []
        var stops: [CGFloat] = []

        init(_ context: CGContext, _ space: CGColorSpace) {
            self.context = context
            self.space = space
        }

        func draw(_ op: UInt8, _ a: Arguments) {
            func point(_ i: Int) -> CGPoint { CGPoint(x: a[i], y: a[i+1]) }
            func rect() -> CGRect { CGRect(x: a[0], y: a[1], width: a[2], height: a[3]) }
            func color(_ i: Int) -> CGColor? {
                CGColor(colorSpace: space, components: [a[i], a[i+1], a[i+2], a[i+3]])
            }
            switch op {
            case 1: context.saveGState()
            case 2: context.restoreGState()
            case 3: context.concatenate(CGAffineTransform(a: a[0], b: a[1], c: a[2], d: a[3], tx: a[4], ty: a[5]))
            case 4: path = CGMutablePath()
            case 5: path.move(to: point(0))
            case 6: path.addLine(to: point(0))
            case 7: path.addCurve(to: point(4), control1: point(0), control2: point(2))
            case 8: path.addQuadCurve(to: point(2), control: point(0))
            case 9: path.closeSubpath()
            case 10:
                if a[4] == 0 && a[5] == 0 { path.addRect(rect()) }
                else { path.addRoundedRect(in: rect(), cornerWidth: a[4], cornerHeight: a[5]) }
            case 11: path.addEllipse(in: rect())
            case 12:
                context.addPath(path)
                context.clip()
            case 13:
                context.setAlpha(a[0])
                context.beginTransparencyLayer(auxiliaryInfo: nil)
            case 14: context.endTransparencyLayer()
            case 15:
                stroke = a[0] != 0
                rule = a[1] != 0 ? .evenOdd : .winding
                width = a[2]
                cap = [CGLineCap.butt, .round, .square][Int(a[3])]
                join = [CGLineJoin.miter, .round, .bevel][Int(a[4])]
                miter = a[5]
                phase = a[6]
                dash = a.dropFirst(7).map { CGFloat($0) }
                colors.removeAll(keepingCapacity: true)
                stops.removeAll(keepingCapacity: true)
            case 16:
                if let ink = color(0) { drawSolid(ink) }
            case 17:
                if let ink = color(1) {
                    stops.append(a[0])
                    colors.append(ink)
                }
            case 18: drawGradient(a)
            default: break
            }
        }

        private func drawSolid(_ color: CGColor) {
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(path)
            if stroke {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.setLineCap(cap)
                context.setLineJoin(join)
                context.setMiterLimit(miter)
                if !dash.isEmpty { context.setLineDash(phase: phase, lengths: dash) }
                context.strokePath()
            } else {
                context.setFillColor(color)
                context.fillPath(using: rule)
            }
        }

        private func drawGradient(_ a: Arguments) {
            guard !colors.isEmpty,
                  let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops) else { return }
            let shape: CGPath = stroke
                ? path.copy(strokingWithWidth: width, lineCap: cap, lineJoin: join, miterLimit: miter)
                : path
            let bounds = shape.boundingBoxOfPath
            guard !bounds.isNull else { return }
            let userSpace = a[1] != 0
            func point(_ i: Int) -> CGPoint {
                if userSpace { return CGPoint(x: a[i], y: a[i+1]) }
                return CGPoint(x: bounds.minX + a[i] * bounds.width, y: bounds.minY + a[i+1] * bounds.height)
            }
            context.saveGState()
            defer { context.restoreGState() }
            context.addPath(shape)
            context.clip(using: stroke ? .winding : rule)
            context.setAlpha(a[2])
            let start = point(3)
            let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            if a[0] == 0 {
                context.drawLinearGradient(gradient, start: start, end: point(5), options: options)
            } else {
                let radius = userSpace ? a[5] : a[5] * max(bounds.width, bounds.height)
                context.drawRadialGradient(gradient, startCenter: start, startRadius: 0,
                                           endCenter: start, endRadius: max(0.001, radius), options: options)
            }
        }
    }
}
