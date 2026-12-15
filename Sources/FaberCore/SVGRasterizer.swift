import CoreGraphics
import Foundation

/// Pure `Foundation` + `CoreGraphics` SVG rasterizer for `FaberCore`.
///
/// Uses `XMLDocument` with `.nodeLoadExternalEntitiesNever` (zero XXE risk, zero external
/// binaries) to rasterize vector SVG icon artwork directly into crisp RGBA `CGImage` bitmaps
/// at any requested `canvasSize` (`1024×1024` by default).
public enum SVGRasterizer {
    private struct PaintStyle {
        var fill: Paint = .solid(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        var stroke: Paint = .none
        var fillOpacity: CGFloat = 1.0
        var strokeOpacity: CGFloat = 1.0
        var opacity: CGFloat = 1.0
        var strokeWidth: CGFloat = 1.0
        var lineCap: CGLineCap = .butt
        var lineJoin: CGLineJoin = .miter
        var miterLimit: CGFloat = 4.0
        var fillRule: CGPathFillRule = .winding
        var dashArray: [CGFloat] = []
        var dashPhase: CGFloat = 0.0
    }

    private enum Paint {
        case none
        case solid(CGColor)
        case gradientRef(String)
    }

    private struct GradientStop {
        let offset: CGFloat
        let color: CGColor
    }

    private enum GradientDef {
        case linear(x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat, userSpace: Bool, stops: [GradientStop])
        case radial(cx: CGFloat, cy: CGFloat, r: CGFloat, userSpace: Bool, stops: [GradientStop])
    }

    /// Rasterizes validated SVG `Data` into a premultiplied sRGB `canvasSize × canvasSize` `CGImage`.
    public static func rasterize(
        data: Data,
        canvasSize: Int = IconProject.defaultCanvasSize
    ) throws -> CGImage {
        guard canvasSize > 0, canvasSize <= IconProject.maxCanvasSize else {
            throw LayerNormalizerError.invalidCanvasSize(canvasSize)
        }
        guard SafeFileIO.isValidSVGData(data) else {
            throw LayerNormalizerError.imageDecodingFailed
        }

        let doc: XMLDocument
        do {
            doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        } catch {
            throw LayerNormalizerError.imageDecodingFailed
        }
        guard let root = doc.rootElement() else {
            throw LayerNormalizerError.imageDecodingFailed
        }

        let viewBox = parseViewBox(from: root)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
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

        let target = CGFloat(canvasSize)
        context.clear(CGRect(x: 0, y: 0, width: target, height: target))
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.interpolationQuality = .high

        // Collect <defs> gradients and clipPaths before rendering.
        var gradients: [String: GradientDef] = [:]
        var clipPaths: [String: CGPath] = [:]
        collectDefs(in: root, gradients: &gradients, clipPaths: &clipPaths, colorSpace: colorSpace)

        // Map SVG top-down viewBox into CoreGraphics bottom-up canvas, aspect-fit centered.
        let scale = min(target / viewBox.width, target / viewBox.height)
        let scaledW = viewBox.width * scale
        let scaledH = viewBox.height * scale
        let offsetX = (target - scaledW) * 0.5
        let offsetY = (target - scaledH) * 0.5

        context.saveGState()
        // Flip Y so SVG +Y points downward.
        context.translateBy(x: 0, y: target)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: offsetX, y: offsetY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -viewBox.minX, y: -viewBox.minY)

        let baseStyle = mergedStyle(parent: PaintStyle(), element: root, colorSpace: colorSpace)
        renderChildren(
            of: root,
            style: baseStyle,
            gradients: gradients,
            clipPaths: clipPaths,
            in: context,
            colorSpace: colorSpace
        )

        context.restoreGState()

        guard let image = context.makeImage() else {
            throw LayerNormalizerError.imageCreationFailed
        }
        return image
    }

    // MARK: - ViewBox & Defs

    private static func parseViewBox(from root: XMLElement) -> CGRect {
        if let vb = root.attribute(forName: "viewBox")?.stringValue {
            let nums = parseNumberList(vb)
            if nums.count == 4, nums[2] > 0, nums[3] > 0 {
                return CGRect(x: nums[0], y: nums[1], width: nums[2], height: nums[3])
            }
        }
        let w = parseLength(root.attribute(forName: "width")?.stringValue) ?? 1024
        let h = parseLength(root.attribute(forName: "height")?.stringValue) ?? 1024
        return CGRect(x: 0, y: 0, width: max(1, w), height: max(1, h))
    }

    private static func collectDefs(
        in element: XMLElement,
        gradients: inout [String: GradientDef],
        clipPaths: inout [String: CGPath],
        colorSpace: CGColorSpace
    ) {
        for case let child as XMLElement in (element.children ?? []) {
            let tag = (child.localName ?? child.name ?? "").lowercased()
            switch tag {
            case "defs", "g", "svg":
                collectDefs(in: child, gradients: &gradients, clipPaths: &clipPaths, colorSpace: colorSpace)
            case "lineargradient":
                if let id = child.attribute(forName: "id")?.stringValue, !id.isEmpty {
                    let units = child.attribute(forName: "gradientUnits")?.stringValue ?? "objectBoundingBox"
                    let userSpace = (units == "userSpaceOnUse")
                    let x1 = parseCoord(child.attribute(forName: "x1")?.stringValue, defaultVal: 0, userSpace: userSpace)
                    let y1 = parseCoord(child.attribute(forName: "y1")?.stringValue, defaultVal: 0, userSpace: userSpace)
                    let x2 = parseCoord(child.attribute(forName: "x2")?.stringValue, defaultVal: userSpace ? 1024 : 1, userSpace: userSpace)
                    let y2 = parseCoord(child.attribute(forName: "y2")?.stringValue, defaultVal: 0, userSpace: userSpace)
                    let stops = parseStops(from: child, colorSpace: colorSpace)
                    if !stops.isEmpty {
                        gradients[id] = .linear(x1: x1, y1: y1, x2: x2, y2: y2, userSpace: userSpace, stops: stops)
                    }
                }
            case "radialgradient":
                if let id = child.attribute(forName: "id")?.stringValue, !id.isEmpty {
                    let units = child.attribute(forName: "gradientUnits")?.stringValue ?? "objectBoundingBox"
                    let userSpace = (units == "userSpaceOnUse")
                    let cx = parseCoord(child.attribute(forName: "cx")?.stringValue, defaultVal: userSpace ? 512 : 0.5, userSpace: userSpace)
                    let cy = parseCoord(child.attribute(forName: "cy")?.stringValue, defaultVal: userSpace ? 512 : 0.5, userSpace: userSpace)
                    let r = parseCoord(child.attribute(forName: "r")?.stringValue, defaultVal: userSpace ? 512 : 0.5, userSpace: userSpace)
                    let stops = parseStops(from: child, colorSpace: colorSpace)
                    if !stops.isEmpty {
                        gradients[id] = .radial(cx: cx, cy: cy, r: r, userSpace: userSpace, stops: stops)
                    }
                }
            case "clippath":
                if let id = child.attribute(forName: "id")?.stringValue, !id.isEmpty {
                    let combined = CGMutablePath()
                    for case let clipChild as XMLElement in (child.children ?? []) {
                        if let subPath = shapePath(for: clipChild) {
                            let tx = parseTransform(clipChild.attribute(forName: "transform")?.stringValue)
                            combined.addPath(subPath, transform: tx)
                        }
                    }
                    if !combined.isEmpty {
                        clipPaths[id] = combined
                    }
                }
            default:
                break
            }
        }
    }

    private static func parseStops(from gradientEl: XMLElement, colorSpace: CGColorSpace) -> [GradientStop] {
        var result: [GradientStop] = []
        for case let stopEl as XMLElement in (gradientEl.children ?? []) {
            let tag = (stopEl.localName ?? stopEl.name ?? "").lowercased()
            guard tag == "stop" else { continue }
            let styleMap = parseInlineStyle(stopEl.attribute(forName: "style")?.stringValue)
            let offsetRaw = stopEl.attribute(forName: "offset")?.stringValue ?? "0"
            let offset = parseCoord(offsetRaw, defaultVal: 0, userSpace: false)
            let colorStr = styleMap["stop-color"] ?? stopEl.attribute(forName: "stop-color")?.stringValue ?? "#000000"
            let opacityStr = styleMap["stop-opacity"] ?? stopEl.attribute(forName: "stop-opacity")?.stringValue
            let stopAlpha = opacityStr.flatMap(Double.init).map { CGFloat(max(0, min(1, $0))) } ?? 1.0
            if let baseColor = parseColor(colorStr, colorSpace: colorSpace) {
                let finalColor = baseColor.copy(alpha: baseColor.alpha * stopAlpha) ?? baseColor
                result.append(GradientStop(offset: max(0, min(1, offset)), color: finalColor))
            }
        }
        return result.sorted { $0.offset < $1.offset }
    }

    // MARK: - Tree Rendering

    private static func renderChildren(
        of element: XMLElement,
        style: PaintStyle,
        gradients: [String: GradientDef],
        clipPaths: [String: CGPath],
        in context: CGContext,
        colorSpace: CGColorSpace
    ) {
        for case let child as XMLElement in (element.children ?? []) {
            renderElement(
                child,
                parentStyle: style,
                gradients: gradients,
                clipPaths: clipPaths,
                in: context,
                colorSpace: colorSpace
            )
        }
    }

    private static func renderElement(
        _ element: XMLElement,
        parentStyle: PaintStyle,
        gradients: [String: GradientDef],
        clipPaths: [String: CGPath],
        in context: CGContext,
        colorSpace: CGColorSpace
    ) {
        let tag = (element.localName ?? element.name ?? "").lowercased()
        if tag == "defs" || tag == "title" || tag == "desc" || tag == "metadata" || tag == "clippath" {
            return
        }
        if element.attribute(forName: "display")?.stringValue?.lowercased() == "none" {
            return
        }

        let style = mergedStyle(parent: parentStyle, element: element, colorSpace: colorSpace)
        let elementOpacity = parseElementOpacity(element)

        context.saveGState()
        let transform = parseTransform(element.attribute(forName: "transform")?.stringValue)
        if !transform.isIdentity {
            context.concatenate(transform)
        }

        if let clipAttr = element.attribute(forName: "clip-path")?.stringValue,
           let clipID = parseURLReference(clipAttr),
           let clipPath = clipPaths[clipID] {
            context.addPath(clipPath)
            context.clip()
        }

        let useLayer = elementOpacity < 0.999
        if useLayer {
            context.setAlpha(elementOpacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        if tag == "g" || tag == "svg" {
            renderChildren(
                of: element,
                style: style,
                gradients: gradients,
                clipPaths: clipPaths,
                in: context,
                colorSpace: colorSpace
            )
        } else if let path = shapePath(for: element) {
            drawPath(path, style: style, gradients: gradients, in: context, colorSpace: colorSpace)
        }

        if useLayer {
            context.endTransparencyLayer()
        }
        context.restoreGState()
    }

    private static func drawPath(
        _ path: CGPath,
        style: PaintStyle,
        gradients: [String: GradientDef],
        in context: CGContext,
        colorSpace: CGColorSpace
    ) {
        // Fill
        switch style.fill {
        case .none:
            break
        case .solid(let color):
            let alpha = color.alpha * style.fillOpacity
            if alpha > 0.001, let c = color.copy(alpha: alpha) {
                context.saveGState()
                context.addPath(path)
                context.setFillColor(c)
                context.fillPath(using: style.fillRule)
                context.restoreGState()
            }
        case .gradientRef(let id):
            if let gradDef = gradients[id] {
                context.saveGState()
                context.addPath(path)
                context.clip(using: style.fillRule)
                if style.fillOpacity < 0.999 {
                    context.setAlpha(style.fillOpacity)
                }
                drawGradient(gradDef, bounds: path.boundingBoxOfPath, in: context, colorSpace: colorSpace)
                context.restoreGState()
            }
        }

        // Stroke
        if style.strokeWidth > 0 {
            switch style.stroke {
            case .none:
                break
            case .solid(let color):
                let alpha = color.alpha * style.strokeOpacity
                if alpha > 0.001, let c = color.copy(alpha: alpha) {
                    context.saveGState()
                    context.addPath(path)
                    context.setStrokeColor(c)
                    context.setLineWidth(style.strokeWidth)
                    context.setLineCap(style.lineCap)
                    context.setLineJoin(style.lineJoin)
                    context.setMiterLimit(style.miterLimit)
                    if !style.dashArray.isEmpty {
                        context.setLineDash(phase: style.dashPhase, lengths: style.dashArray)
                    }
                    context.strokePath()
                    context.restoreGState()
                }
            case .gradientRef(let id):
                if let gradDef = gradients[id] {
                    let stroked = path.copy(
                        strokingWithWidth: style.strokeWidth,
                        lineCap: style.lineCap,
                        lineJoin: style.lineJoin,
                        miterLimit: style.miterLimit
                    )
                    context.saveGState()
                    context.addPath(stroked)
                    context.clip()
                    if style.strokeOpacity < 0.999 {
                        context.setAlpha(style.strokeOpacity)
                    }
                    drawGradient(gradDef, bounds: stroked.boundingBoxOfPath, in: context, colorSpace: colorSpace)
                    context.restoreGState()
                }
            }
        }
    }

    private static func drawGradient(
        _ def: GradientDef,
        bounds: CGRect,
        in context: CGContext,
        colorSpace: CGColorSpace
    ) {
        switch def {
        case .linear(let x1, let y1, let x2, let y2, let userSpace, let stops):
            let colors = stops.map(\.color) as CFArray
            let locations = stops.map(\.offset)
            guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }
            let start = userSpace
                ? CGPoint(x: x1, y: y1)
                : CGPoint(x: bounds.minX + x1 * bounds.width, y: bounds.minY + y1 * bounds.height)
            let end = userSpace
                ? CGPoint(x: x2, y: y2)
                : CGPoint(x: bounds.minX + x2 * bounds.width, y: bounds.minY + y2 * bounds.height)
            context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

        case .radial(let cx, let cy, let r, let userSpace, let stops):
            let colors = stops.map(\.color) as CFArray
            let locations = stops.map(\.offset)
            guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }
            let center = userSpace
                ? CGPoint(x: cx, y: cy)
                : CGPoint(x: bounds.minX + cx * bounds.width, y: bounds.minY + cy * bounds.height)
            let radius = userSpace ? r : r * max(bounds.width, bounds.height)
            context.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: max(0.001, radius),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
    }

    // MARK: - Shape Geometry

    private static func shapePath(for element: XMLElement) -> CGPath? {
        let tag = (element.localName ?? element.name ?? "").lowercased()
        switch tag {
        case "path":
            guard let d = element.attribute(forName: "d")?.stringValue else { return nil }
            return parseSVGPath(d)

        case "rect":
            let x = parseLength(element.attribute(forName: "x")?.stringValue) ?? 0
            let y = parseLength(element.attribute(forName: "y")?.stringValue) ?? 0
            let w = parseLength(element.attribute(forName: "width")?.stringValue) ?? 0
            let h = parseLength(element.attribute(forName: "height")?.stringValue) ?? 0
            guard w > 0, h > 0 else { return nil }
            let rxRaw = parseLength(element.attribute(forName: "rx")?.stringValue)
            let ryRaw = parseLength(element.attribute(forName: "ry")?.stringValue)
            let rx = min(w * 0.5, rxRaw ?? ryRaw ?? 0)
            let ry = min(h * 0.5, ryRaw ?? rxRaw ?? 0)
            let rect = CGRect(x: x, y: y, width: w, height: h)
            if rx > 0 || ry > 0 {
                return CGPath(roundedRect: rect, cornerWidth: rx, cornerHeight: ry, transform: nil)
            }
            return CGPath(rect: rect, transform: nil)

        case "circle":
            let cx = parseLength(element.attribute(forName: "cx")?.stringValue) ?? 0
            let cy = parseLength(element.attribute(forName: "cy")?.stringValue) ?? 0
            let r = parseLength(element.attribute(forName: "r")?.stringValue) ?? 0
            guard r > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2), transform: nil)

        case "ellipse":
            let cx = parseLength(element.attribute(forName: "cx")?.stringValue) ?? 0
            let cy = parseLength(element.attribute(forName: "cy")?.stringValue) ?? 0
            let rx = parseLength(element.attribute(forName: "rx")?.stringValue) ?? 0
            let ry = parseLength(element.attribute(forName: "ry")?.stringValue) ?? 0
            guard rx > 0, ry > 0 else { return nil }
            return CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2), transform: nil)

        case "line":
            let x1 = parseLength(element.attribute(forName: "x1")?.stringValue) ?? 0
            let y1 = parseLength(element.attribute(forName: "y1")?.stringValue) ?? 0
            let x2 = parseLength(element.attribute(forName: "x2")?.stringValue) ?? 0
            let y2 = parseLength(element.attribute(forName: "y2")?.stringValue) ?? 0
            let p = CGMutablePath()
            p.move(to: CGPoint(x: x1, y: y1))
            p.addLine(to: CGPoint(x: x2, y: y2))
            return p

        case "polyline", "polygon":
            guard let ptsStr = element.attribute(forName: "points")?.stringValue else { return nil }
            let nums = parseNumberList(ptsStr)
            guard nums.count >= 4 else { return nil }
            let p = CGMutablePath()
            p.move(to: CGPoint(x: nums[0], y: nums[1]))
            var i = 2
            while i + 1 < nums.count {
                p.addLine(to: CGPoint(x: nums[i], y: nums[i + 1]))
                i += 2
            }
            if tag == "polygon" {
                p.closeSubpath()
            }
            return p

        default:
            return nil
        }
    }

    // MARK: - Style & Color Parsing

    private static func mergedStyle(parent: PaintStyle, element: XMLElement, colorSpace: CGColorSpace) -> PaintStyle {
        var style = parent
        let inline = parseInlineStyle(element.attribute(forName: "style")?.stringValue)
        func attr(_ name: String) -> String? {
            inline[name] ?? element.attribute(forName: name)?.stringValue
        }

        if let fillStr = attr("fill") {
            style.fill = parsePaint(fillStr, colorSpace: colorSpace)
        }
        if let strokeStr = attr("stroke") {
            style.stroke = parsePaint(strokeStr, colorSpace: colorSpace)
        }
        if let v = attr("fill-opacity").flatMap(Double.init) {
            style.fillOpacity = CGFloat(max(0, min(1, v)))
        }
        if let v = attr("stroke-opacity").flatMap(Double.init) {
            style.strokeOpacity = CGFloat(max(0, min(1, v)))
        }
        if let v = parseLength(attr("stroke-width")) {
            style.strokeWidth = max(0, v)
        }
        if let cap = attr("stroke-linecap")?.lowercased() {
            switch cap {
            case "round": style.lineCap = .round
            case "square": style.lineCap = .square
            default: style.lineCap = .butt
            }
        }
        if let join = attr("stroke-linejoin")?.lowercased() {
            switch join {
            case "round": style.lineJoin = .round
            case "bevel": style.lineJoin = .bevel
            default: style.lineJoin = .miter
            }
        }
        if let ml = attr("stroke-miterlimit").flatMap(Double.init), ml > 0 {
            style.miterLimit = CGFloat(ml)
        }
        if let rule = attr("fill-rule")?.lowercased() {
            style.fillRule = (rule == "evenodd") ? .evenOdd : .winding
        }
        if let dash = attr("stroke-dasharray") {
            let trimmed = dash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            style.dashArray = (trimmed == "none") ? [] : parseNumberList(trimmed).filter { $0 >= 0 }
        }
        if let phase = parseLength(attr("stroke-dashoffset")) {
            style.dashPhase = phase
        }
        return style
    }

    private static func parseElementOpacity(_ element: XMLElement) -> CGFloat {
        let inline = parseInlineStyle(element.attribute(forName: "style")?.stringValue)
        let raw = inline["opacity"] ?? element.attribute(forName: "opacity")?.stringValue
        if let v = raw.flatMap(Double.init) {
            return CGFloat(max(0, min(1, v)))
        }
        return 1.0
    }

    private static func parseInlineStyle(_ raw: String?) -> [String: String] {
        guard let raw, !raw.isEmpty else { return [:] }
        var map: [String: String] = [:]
        for decl in raw.split(separator: ";") {
            let parts = decl.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !val.isEmpty {
                map[key] = val
            }
        }
        return map
    }

    private static func parsePaint(_ raw: String, colorSpace: CGColorSpace) -> Paint {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "none" || trimmed.lowercased() == "transparent" {
            return .none
        }
        if let id = parseURLReference(trimmed) {
            return .gradientRef(id)
        }
        if let color = parseColor(trimmed, colorSpace: colorSpace) {
            return .solid(color)
        }
        return .none
    }

    private static func parseURLReference(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.lowercased().hasPrefix("url("), s.hasSuffix(")") else { return nil }
        let inner = String(s.dropFirst(4).dropLast(1))
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        guard inner.hasPrefix("#") else { return nil }
        return String(inner.dropFirst())
    }

    private static func parseColor(_ raw: String, colorSpace: CGColorSpace) -> CGColor? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == "none" || s == "transparent" {
            return CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0])
        }
        if s == "black" { return CGColor(colorSpace: colorSpace, components: [0, 0, 0, 1]) }
        if s == "white" { return CGColor(colorSpace: colorSpace, components: [1, 1, 1, 1]) }

        if s.hasPrefix("#") {
            let hex = String(s.dropFirst())
            var val: UInt64 = 0
            guard Scanner(string: hex).scanHexInt64(&val) else { return nil }
            switch hex.count {
            case 3:
                let r = CGFloat((val >> 8) & 0xF) / 15.0
                let g = CGFloat((val >> 4) & 0xF) / 15.0
                let b = CGFloat(val & 0xF) / 15.0
                return CGColor(colorSpace: colorSpace, components: [r, g, b, 1])
            case 6:
                let r = CGFloat((val >> 16) & 0xFF) / 255.0
                let g = CGFloat((val >> 8) & 0xFF) / 255.0
                let b = CGFloat(val & 0xFF) / 255.0
                return CGColor(colorSpace: colorSpace, components: [r, g, b, 1])
            case 8:
                let r = CGFloat((val >> 24) & 0xFF) / 255.0
                let g = CGFloat((val >> 16) & 0xFF) / 255.0
                let b = CGFloat((val >> 8) & 0xFF) / 255.0
                let a = CGFloat(val & 0xFF) / 255.0
                return CGColor(colorSpace: colorSpace, components: [r, g, b, a])
            default:
                return nil
            }
        }

        if s.hasPrefix("rgb(") || s.hasPrefix("rgba(") {
            guard let openIdx = s.firstIndex(of: "("), let closeIdx = s.lastIndex(of: ")") else { return nil }
            let body = String(s[s.index(after: openIdx)..<closeIdx])
            let nums = parseNumberList(body)
            guard nums.count >= 3 else { return nil }
            let r = nums[0] > 1.0 ? nums[0] / 255.0 : nums[0]
            let g = nums[1] > 1.0 ? nums[1] / 255.0 : nums[1]
            let b = nums[2] > 1.0 ? nums[2] / 255.0 : nums[2]
            let a = nums.count >= 4 ? max(0, min(1, nums[3])) : 1.0
            return CGColor(colorSpace: colorSpace, components: [r, g, b, a])
        }

        return nil
    }

    // MARK: - Transform & Numeric Parsing

    private static func parseTransform(_ raw: String?) -> CGAffineTransform {
        guard let raw, !raw.isEmpty else { return .identity }
        var result = CGAffineTransform.identity
        let pattern = #"([a-zA-Z]+)\s*\(([^)]*)\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return .identity }
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            let op = ns.substring(with: match.range(at: 1)).lowercased()
            let args = parseNumberList(ns.substring(with: match.range(at: 2)))
            var t = CGAffineTransform.identity
            switch op {
            case "translate":
                let tx = args.first ?? 0
                let ty = args.count > 1 ? args[1] : 0
                t = CGAffineTransform(translationX: tx, y: ty)
            case "scale":
                let sx = args.first ?? 1
                let sy = args.count > 1 ? args[1] : sx
                t = CGAffineTransform(scaleX: sx, y: sy)
            case "rotate":
                let deg = args.first ?? 0
                let rad = deg * .pi / 180.0
                if args.count >= 3 {
                    let cx = args[1], cy = args[2]
                    t = CGAffineTransform(translationX: cx, y: cy)
                        .rotated(by: rad)
                        .translatedBy(x: -cx, y: -cy)
                } else {
                    t = CGAffineTransform(rotationAngle: rad)
                }
            case "matrix" where args.count >= 6:
                t = CGAffineTransform(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
            default:
                continue
            }
            result = t.concatenating(result)
        }
        return result
    }

    private static func parseCoord(_ raw: String?, defaultVal: CGFloat, userSpace: Bool) -> CGFloat {
        guard let raw else { return defaultVal }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("%"), let v = Double(s.dropLast()) {
            return userSpace ? CGFloat(v / 100.0) * 1024.0 : CGFloat(v / 100.0)
        }
        return parseLength(s) ?? defaultVal
    }

    private static func parseLength(_ raw: String?) -> CGFloat? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "px", with: "")
            .replacingOccurrences(of: "pt", with: "")
        guard let v = Double(cleaned), v.isFinite else { return nil }
        return CGFloat(v)
    }

    private static func parseNumberList(_ raw: String) -> [CGFloat] {
        var nums: [CGFloat] = []
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "-" || c == "+" || c == "." || c.isNumber {
                var token = String(c)
                i += 1
                var hasDot = (c == ".")
                var hasExp = false
                while i < chars.count {
                    let ch = chars[i]
                    if ch.isNumber {
                        token.append(ch)
                        i += 1
                    } else if ch == "." && !hasDot && !hasExp {
                        hasDot = true
                        token.append(ch)
                        i += 1
                    } else if (ch == "e" || ch == "E") && !hasExp {
                        hasExp = true
                        token.append(ch)
                        i += 1
                        if i < chars.count && (chars[i] == "+" || chars[i] == "-") {
                            token.append(chars[i])
                            i += 1
                        }
                    } else {
                        break
                    }
                }
                if let val = Double(token), val.isFinite {
                    nums.append(CGFloat(val))
                }
            } else {
                i += 1
            }
        }
        return nums
    }

    // MARK: - Full SVG Path Grammar Parser

    private static func parseSVGPath(_ d: String) -> CGPath {
        let path = CGMutablePath()
        let chars = Array(d)
        var i = 0
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastCubicControl: CGPoint?
        var lastQuadControl: CGPoint?
        var command: Character = " "

        func skipSeparators() {
            while i < chars.count && (chars[i].isWhitespace || chars[i] == ",") {
                i += 1
            }
        }

        func hasNextNumber() -> Bool {
            skipSeparators()
            guard i < chars.count else { return false }
            let c = chars[i]
            return c.isNumber || c == "+" || c == "-" || c == "."
        }

        func nextNumber() -> CGFloat? {
            skipSeparators()
            guard i < chars.count else { return nil }
            let c = chars[i]
            guard c.isNumber || c == "+" || c == "-" || c == "." else { return nil }
            var token = String(c)
            i += 1
            var hasDot = (c == ".")
            var hasExp = false
            while i < chars.count {
                let ch = chars[i]
                if ch.isNumber {
                    token.append(ch)
                    i += 1
                } else if ch == "." && !hasDot && !hasExp {
                    hasDot = true
                    token.append(ch)
                    i += 1
                } else if (ch == "e" || ch == "E") && !hasExp {
                    hasExp = true
                    token.append(ch)
                    i += 1
                    if i < chars.count && (chars[i] == "+" || chars[i] == "-") {
                        token.append(chars[i])
                        i += 1
                    }
                } else {
                    break
                }
            }
            guard let val = Double(token), val.isFinite else { return nil }
            return CGFloat(val)
        }

        func nextFlag() -> Bool? {
            skipSeparators()
            guard i < chars.count else { return nil }
            if chars[i] == "0" { i += 1; return false }
            if chars[i] == "1" { i += 1; return true }
            return nil
        }

        while i < chars.count {
            skipSeparators()
            guard i < chars.count else { break }
            if chars[i].isLetter {
                command = chars[i]
                i += 1
            }

            let isRel = command.isLowercase
            switch command.uppercased() {
            case "M":
                guard let x = nextNumber(), let y = nextNumber() else { break }
                let pt = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: pt)
                current = pt
                subpathStart = pt
                lastCubicControl = nil
                lastQuadControl = nil
                // Subsequent pairs after M/m are treated as implicit L/l.
                command = isRel ? "l" : "L"

            case "L":
                while hasNextNumber() {
                    guard let x = nextNumber(), let y = nextNumber() else { break }
                    let pt = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addLine(to: pt)
                    current = pt
                }
                lastCubicControl = nil
                lastQuadControl = nil

            case "H":
                while hasNextNumber() {
                    guard let x = nextNumber() else { break }
                    let pt = CGPoint(x: isRel ? current.x + x : x, y: current.y)
                    path.addLine(to: pt)
                    current = pt
                }
                lastCubicControl = nil
                lastQuadControl = nil

            case "V":
                while hasNextNumber() {
                    guard let y = nextNumber() else { break }
                    let pt = CGPoint(x: current.x, y: isRel ? current.y + y : y)
                    path.addLine(to: pt)
                    current = pt
                }
                lastCubicControl = nil
                lastQuadControl = nil

            case "C":
                while hasNextNumber() {
                    guard let x1 = nextNumber(), let y1 = nextNumber(),
                          let x2 = nextNumber(), let y2 = nextNumber(),
                          let x = nextNumber(), let y = nextNumber() else { break }
                    let c1 = isRel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                    let c2 = isRel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                    let pt = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addCurve(to: pt, control1: c1, control2: c2)
                    lastCubicControl = c2
                    lastQuadControl = nil
                    current = pt
                }

            case "S":
                while hasNextNumber() {
                    guard let x2 = nextNumber(), let y2 = nextNumber(),
                          let x = nextNumber(), let y = nextNumber() else { break }
                    let c1: CGPoint
                    if let prev = lastCubicControl {
                        c1 = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                    } else {
                        c1 = current
                    }
                    let c2 = isRel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                    let pt = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addCurve(to: pt, control1: c1, control2: c2)
                    lastCubicControl = c2
                    lastQuadControl = nil
                    current = pt
                }

            case "Q":
                while hasNextNumber() {
                    guard let x1 = nextNumber(), let y1 = nextNumber(),
                          let x = nextNumber(), let y = nextNumber() else { break }
                    let c = isRel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                    let pt = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addQuadCurve(to: pt, control: c)
                    lastQuadControl = c
                    lastCubicControl = nil
                    current = pt
                }

            case "T":
                while hasNextNumber() {
                    guard let x = nextNumber(), let y = nextNumber() else { break }
                    let c: CGPoint
                    if let prev = lastQuadControl {
                        c = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                    } else {
                        c = current
                    }
                    let pt = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    path.addQuadCurve(to: pt, control: c)
                    lastQuadControl = c
                    lastCubicControl = nil
                    current = pt
                }

            case "A":
                while hasNextNumber() {
                    guard let rx = nextNumber(), let ry = nextNumber(),
                          let rot = nextNumber(),
                          let largeArc = nextFlag(), let sweep = nextFlag(),
                          let x = nextNumber(), let y = nextNumber() else { break }
                    let pt = isRel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                    addSVGArc(to: path, from: current, to: pt, rx: rx, ry: ry, rotationDegrees: rot, largeArc: largeArc, sweep: sweep)
                    current = pt
                    lastCubicControl = nil
                    lastQuadControl = nil
                }

            case "Z":
                path.closeSubpath()
                current = subpathStart
                lastCubicControl = nil
                lastQuadControl = nil

            default:
                i += 1
            }
        }
        return path
    }

    private static func addSVGArc(
        to path: CGMutablePath,
        from p0: CGPoint,
        to p1: CGPoint,
        rx rawRx: CGFloat,
        ry rawRy: CGFloat,
        rotationDegrees: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        var rx = abs(rawRx)
        var ry = abs(rawRy)
        guard rx > 1e-6, ry > 1e-6, p0 != p1 else {
            path.addLine(to: p1)
            return
        }

        let phi = rotationDegrees * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)

        let dx2 = (p0.x - p1.x) * 0.5
        let dy2 = (p0.y - p1.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1.0 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }

        let rxSq = rx * rx, rySq = ry * ry
        let x1pSq = x1p * x1p, y1pSq = y1p * y1p
        let num = max(0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
        let den = max(1e-9, rxSq * y1pSq + rySq * x1pSq)
        let coef = (largeArc == sweep ? -1.0 : 1.0) * sqrt(num / den)
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * (-ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) * 0.5

        func vecAngle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = max(1e-9, hypot(ux, uy) * hypot(vx, vy))
            let a = acos(max(-1, min(1, dot / len)))
            return (ux * vy - uy * vx < 0) ? -a : a
        }

        let theta1 = vecAngle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var dTheta = vecAngle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        if sweep && dTheta < 0 { dTheta += 2 * .pi }

        let segments = max(1, Int(ceil(abs(dTheta) / (.pi * 0.5))))
        let delta = dTheta / CGFloat(segments)
        let t = (8.0 / 3.0) * sin(delta * 0.25) * sin(delta * 0.25) / sin(delta * 0.5)

        var angle = theta1
        for _ in 0..<segments {
            let nextAngle = angle + delta
            let cos1 = cos(angle), sin1 = sin(angle)
            let cos2 = cos(nextAngle), sin2 = sin(nextAngle)

            let e1x = rx * (cos1 - t * sin1), e1y = ry * (sin1 + t * cos1)
            let e2x = rx * (cos2 + t * sin2), e2y = ry * (sin2 - t * cos2)
            let epx = rx * cos2, epy = ry * sin2

            let c1 = CGPoint(x: cosPhi * e1x - sinPhi * e1y + cx, y: sinPhi * e1x + cosPhi * e1y + cy)
            let c2 = CGPoint(x: cosPhi * e2x - sinPhi * e2y + cx, y: sinPhi * e2x + cosPhi * e2y + cy)
            let ep = CGPoint(x: cosPhi * epx - sinPhi * epy + cx, y: sinPhi * epx + cosPhi * epy + cy)
            path.addCurve(to: ep, control1: c1, control2: c2)
            angle = nextAngle
        }
    }
}
