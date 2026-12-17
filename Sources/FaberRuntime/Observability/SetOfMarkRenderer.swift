import CoreGraphics
import CoreText
import FaberProtocol
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Agent-only Set-of-Mark overlay. Callouts are never composited into the clean frame.
public struct SetOfMarkRenderer: Sendable {
    public struct Pill: Equatable, Sendable {
        public let ref: String
        public let rect: CGRect
    }

    public init() {}

    /// Draws `@eN` pills. Placement order is top-left, top-right, bottom-left, bottom-right, then a clamped in-viewport slot.
    public func render(cleanPNG: Data, nodes: [InspectNode], toPx: [Double]) throws -> (png: Data, pills: [Pill]) {
        guard toPx.count == 6, toPx.allSatisfy(\.isFinite) else {
            throw AgentContractError.invalid("toPx must have six finite components")
        }
        guard let image = cgImage(from: cleanPNG) else {
            throw AgentContractError.invalid("clean frame is not a PNG")
        }
        let width = image.width
        let height = image.height
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AgentContractError.invalid("unable to allocate a Set-of-Mark buffer")
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        var placed: [CGRect] = []
        var pills: [Pill] = []
        let viewport = CGRect(x: 0, y: 0, width: width, height: height)
        for node in nodes {
            guard let ref = node.ref, node.visible != false,
                  node.bounds.width > 0, node.bounds.height > 0 else { continue }
            let mapped = map(node.bounds, toPx).intersection(viewport)
            // Clamping a fully offscreen element invents a mark at the edge.
            guard !mapped.isNull, !mapped.isEmpty else { continue }
            let pill = place(ref: ref, anchor: mapped, width: CGFloat(width), height: CGFloat(height), placed: placed)
            placed.append(pill)
            pills.append(Pill(ref: ref, rect: pill))
            draw(pill, label: ref, in: ctx)
        }
        guard let out = ctx.makeImage() else {
            throw AgentContractError.invalid("unable to encode the Set-of-Mark frame")
        }
        return (try pngData(from: out), pills)
    }

    private func map(_ rect: AgentRect, _ toPx: [Double]) -> CGRect {
        let transform = CGAffineTransform(a: toPx[0], b: toPx[1], c: toPx[2], d: toPx[3], tx: toPx[4], ty: toPx[5])
        return CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height).applying(transform)
    }

    private func place(ref: String, anchor: CGRect, width: CGFloat, height: CGFloat, placed: [CGRect]) -> CGRect {
        let pillW = max(36, CGFloat(ref.count) * 7 + 10)
        let pillH: CGFloat = 16
        let gap: CGFloat = 2
        let preferred = [
            CGRect(x: anchor.minX, y: anchor.minY - pillH - gap, width: pillW, height: pillH),
            CGRect(x: anchor.maxX - pillW, y: anchor.minY - pillH - gap, width: pillW, height: pillH),
            CGRect(x: anchor.minX, y: anchor.maxY + gap, width: pillW, height: pillH),
            CGRect(x: anchor.maxX - pillW, y: anchor.maxY + gap, width: pillW, height: pillH),
        ]
        for candidate in preferred {
            let clamped = clamp(candidate, width: width, height: height)
            if fits(clamped, placed: placed, width: width, height: height) {
                return clamped
            }
        }
        var y = min(max(0, anchor.midY - pillH / 2), max(0, height - pillH))
        let x = min(max(0, anchor.midX - pillW / 2), max(0, width - pillW))
        var guardSteps = 0
        while guardSteps < 64 {
            let candidate = CGRect(x: x, y: y, width: min(pillW, width), height: min(pillH, height))
            if fits(candidate, placed: placed, width: width, height: height) {
                return candidate
            }
            y = min(y + pillH + gap, max(0, height - pillH))
            guardSteps += 1
        }
        return clamp(CGRect(x: x, y: y, width: pillW, height: pillH), width: width, height: height)
    }

    private func clamp(_ rect: CGRect, width: CGFloat, height: CGFloat) -> CGRect {
        var origin = rect.origin
        let size = CGSize(width: min(rect.width, width), height: min(rect.height, height))
        origin.x = min(max(0, origin.x), max(0, width - size.width))
        origin.y = min(max(0, origin.y), max(0, height - size.height))
        return CGRect(origin: origin, size: size)
    }

    private func fits(_ rect: CGRect, placed: [CGRect], width: CGFloat, height: CGFloat) -> Bool {
        guard rect.minX >= 0, rect.minY >= 0, rect.maxX <= width + 0.5, rect.maxY <= height + 0.5 else {
            return false
        }
        let padded = rect.insetBy(dx: -1, dy: -1)
        return placed.allSatisfy { !$0.intersects(padded) }
    }

    private func draw(_ rect: CGRect, label: String, in ctx: CGContext) {
        ctx.setFillColor(CGColor(red: 0.10, green: 0.36, blue: 0.86, alpha: 0.94))
        ctx.fill(rect)
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 10, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1),
        ]
        let text = NSAttributedString(string: label, attributes: attrs)
        let line = CTLineCreateWithAttributedString(text)
        ctx.saveGState()
        ctx.translateBy(x: rect.minX + 4, y: rect.maxY - 3)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private func cgImage(from png: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func pngData(from image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw AgentContractError.invalid("unable to create a PNG destination")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw AgentContractError.invalid("unable to finalize the Set-of-Mark PNG")
        }
        return data as Data
    }
}
