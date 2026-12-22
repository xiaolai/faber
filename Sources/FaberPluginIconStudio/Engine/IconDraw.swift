import CoreGraphics
import FaberRust

/// Platform adapter for the shared document-to-device transform.
struct IconDraw {
    let center: CGPoint
    let radians: CGFloat
    let rect: CGRect
    let alpha: CGFloat
    let shadowOffset: CGFloat
    let shadowBlur: CGFloat

    init?(_ layer: ForegroundLayer, canvas: Int, width: Int, height: Int) {
        guard let side = UInt32(exactly: canvas), let w = UInt32(exactly: width),
              let h = UInt32(exactly: height), side > 0, w > 0, h > 0 else { return nil }
        let p = faber_icon_draw_v1(FaberIconTransform(scale: layer.scale, x: layer.offsetX,
            y: layer.offsetY, rotation: layer.rotationDegrees, opacity: layer.opacity), side, w, h)
        guard p.alpha > 0 else { return nil }
        center = CGPoint(x: p.x, y: p.y)
        radians = p.radians
        alpha = p.alpha
        shadowOffset = p.shadow_offset
        shadowBlur = p.shadow_blur
        let size = CGSize(width: p.width, height: p.height)
        rect = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    }

    func apply(to context: CGContext) {
        context.setAlpha(alpha)
        context.translateBy(x: center.x, y: center.y)
        if radians != 0 { context.rotate(by: radians) }
    }
}
