import FaberRust
import CoreGraphics
import Foundation

/// Errors thrown by `TrayIconRenderer`.
public enum TrayIconRendererError: Error, Equatable, LocalizedError, Sendable {
    case invalidSize(Int)
    case invalidPointSize(Double)
    case missingCustomAsset(String)
    case contextCreationFailed
    case imageCreationFailed
    case pdfCreationFailed
    case svgEncodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidSize(let size):
            return "Tray icon pixel size must be > 0 (got \(size))."
        case .invalidPointSize(let pt):
            return "Tray icon PDF point size must be > 0 (got \(pt))."
        case .missingCustomAsset(let path):
            return "Custom tray icon asset '\(path)' was not found."
        case .contextCreationFailed:
            return "Failed to create CoreGraphics bitmap context for tray icon rendering."
        case .imageCreationFailed:
            return "Failed to materialize CGImage for tray icon."
        case .pdfCreationFailed:
            return "Failed to create vector PDF payload via CGPDFContext."
        case .svgEncodingFailed:
            return "Failed to encode SVG UTF-8 payload."
        }
    }
}

/// Pure CoreGraphics + Foundation renderer for first-class Tray / Menu Bar / Symbolic / Favicon assets.
public enum TrayIconRenderer {
    public static let blackTint = SRGBColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
    public static let whiteTint = SRGBColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    public static let defaultAttentionDotColor = SRGBColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 1.0)

    private static var sRGBColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Renders a tray icon `CGImage` from an `IconProject` and in-memory asset map (`[filename: Data]`).
    public static func renderTrayImage(
        project: IconProject,
        assets: [String: Data] = [:],
        size: Int,
        tintColor: SRGBColor = blackTint
    ) throws -> CGImage {
        guard size > 0 else {
            throw TrayIconRendererError.invalidSize(size)
        }

        let sourceImage = try resolveSourceArtwork(
            project: project,
            assets: assets,
            referenceCanvasSize: max(size * 4, 256)
        )
        return try renderTrayImage(
            from: sourceImage,
            spec: project.trayIcon,
            size: size,
            tintColor: tintColor
        )
    }

    /// Renders a tray icon `CGImage` directly from a resolved transparent foreground `CGImage` and `TrayIconSpec`.
    public static func renderTrayImage(
        from sourceImage: CGImage,
        spec: TrayIconSpec,
        size: Int,
        tintColor: SRGBColor = blackTint
    ) throws -> CGImage {
        guard size > 0 else {
            throw TrayIconRendererError.invalidSize(size)
        }

        let style: UInt8 = switch spec.templateStyle {
        case .silhouette: 1
        case .detailCutout: 2
        case .contour: 3
        }
        let plan = faber_icon_tray_plan_v1(spec.renderingMode == .templateMonochrome, style, size,
                                           spec.scale, spec.alphaThreshold)
        var image: CGImage
        switch spec.opticalFit {
        case .trimmedInk:
            image = try renderTrimmedOpticalTray(from: sourceImage, spec: spec, size: plan.size)
        case .canvasBounds:
            image = try CrossPlatformImageCodec.renderScaledOnTransparent(sourceImage, size: plan.size, scale: plan.scale)
        }
        if plan.mode == 0 { return image }
        if plan.mode > 1 {
            image = try applyMask(image, targetSize: size, mode: plan.mode)
        }
        if image.width != size {
            image = try CrossPlatformImageCodec.resize(image, width: size, height: size, opaque: false)
        }
        return try applyMask(image, targetSize: size, mode: 1, threshold: plan.threshold, tint: tintColor)
    }

    /// Computes live optical placement diagnostics (measured ink size in points, overshoot %, centroid shift)
    /// for an `IconProject` at a given tray canvas dimension (default `18` for macOS menu bar).
    public static func measureTrayPlacement(
        project: IconProject,
        assets: [String: Data] = [:],
        size: Int = 18
    ) throws -> OpticalTrayPlacement {
        guard size > 0 else {
            throw TrayIconRendererError.invalidSize(size)
        }
        let sourceImage = try resolveSourceArtwork(
            project: project,
            assets: assets,
            referenceCanvasSize: max(size * 4, 256)
        )
        return measureTrayPlacement(from: sourceImage, spec: project.trayIcon, size: size)
    }

    /// Computes live optical placement diagnostics directly from a resolved transparent source `CGImage`.
    public static func measureTrayPlacement(
        from sourceImage: CGImage,
        spec: TrayIconSpec,
        size: Int = 18
    ) -> OpticalTrayPlacement {
        let measurement = OpticalInkMetrics.measure(sourceImage)
        return OpticalInkMetrics.computePlacement(for: measurement, spec: spec, targetSize: max(1, size))
    }

    /// Renders a tray icon with a crisp status/attention alert dot composited at the bottom-right corner
    /// (with a subtle transparent halo cutout so it remains legible over dense silhouettes).
    public static func renderAttentionTrayImage(
        project: IconProject,
        assets: [String: Data] = [:],
        size: Int,
        tintColor: SRGBColor = blackTint,
        dotColor: SRGBColor = defaultAttentionDotColor
    ) throws -> CGImage {
        let base = try renderTrayImage(
            project: project,
            assets: assets,
            size: size,
            tintColor: tintColor
        )
        return try compositeAttentionDot(onto: base, dotColor: dotColor)
    }

    /// Renders a tray icon with a crisp status/attention alert dot from a resolved source `CGImage`.
    public static func renderAttentionTrayImage(
        from sourceImage: CGImage,
        spec: TrayIconSpec,
        size: Int,
        tintColor: SRGBColor = blackTint,
        dotColor: SRGBColor = defaultAttentionDotColor
    ) throws -> CGImage {
        let base = try renderTrayImage(
            from: sourceImage,
            spec: spec,
            size: size,
            tintColor: tintColor
        )
        return try compositeAttentionDot(onto: base, dotColor: dotColor)
    }

    /// Encodes a tray `CGImage` into a valid single-page PDF (`18×18pt` default) via `CGPDFContext`
    /// suitable for Xcode `MenuBarIcon.imageset`.
    public static func encodeTemplatePDF(
        image: CGImage,
        pointSize: CGFloat = 18.0
    ) throws -> Data {
        guard pointSize > 0, pointSize.isFinite else {
            throw TrayIconRendererError.invalidPointSize(Double(pointSize))
        }

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pointSize, height: pointSize)

        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            throw TrayIconRendererError.pdfCreationFailed
        }

        context.beginPDFPage(nil)
        context.interpolationQuality = .high
        context.draw(image, in: mediaBox)
        context.endPDFPage()
        context.closePDF()

        let result = pdfData as Data
        guard result.count > 8, result.starts(with: Data("%PDF-".utf8)) else {
            throw TrayIconRendererError.pdfCreationFailed
        }
        return result
    }

    /// Emits a clean standalone SVG (`viewBox="0 0 N N"`) embedding the crisp base64 PNG payload.
    /// Used for Linux `hicolor/scalable/status/<appId>-symbolic.svg` and Web `favicon.svg`.
    public static func encodeSymbolicSVG(
        image: CGImage,
        viewBoxSize: Int = 22
    ) throws -> Data {
        guard viewBoxSize > 0 else {
            throw TrayIconRendererError.invalidSize(viewBoxSize)
        }

        let pngData = try CrossPlatformImageCodec.encodePNG(image)
        let base64 = pngData.base64EncodedString()
        let svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(viewBoxSize) \(viewBoxSize)" width="\(viewBoxSize)" height="\(viewBoxSize)">
          <image width="\(viewBoxSize)" height="\(viewBoxSize)" href="data:image/png;base64,\(base64)" image-rendering="auto"/>
        </svg>
        """
        guard let data = svg.data(using: .utf8) else {
            throw TrayIconRendererError.svgEncodingFailed
        }
        return data
    }

    /// Emits a dark-mode-aware standalone SVG favicon using `@media (prefers-color-scheme: dark)`
    /// to switch between `lightImage` and `darkImage`.
    public static func encodeAdaptiveFaviconSVG(
        lightImage: CGImage,
        darkImage: CGImage,
        viewBoxSize: Int = 32
    ) throws -> Data {
        guard viewBoxSize > 0 else {
            throw TrayIconRendererError.invalidSize(viewBoxSize)
        }

        let lightBase64 = try CrossPlatformImageCodec.encodePNG(lightImage).base64EncodedString()
        let darkBase64 = try CrossPlatformImageCodec.encodePNG(darkImage).base64EncodedString()
        let svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(viewBoxSize) \(viewBoxSize)" width="\(viewBoxSize)" height="\(viewBoxSize)">
          <style>
            .faber-dark { display: none; }
            @media (prefers-color-scheme: dark) {
              .faber-light { display: none; }
              .faber-dark { display: inline; }
            }
          </style>
          <image class="faber-light" width="\(viewBoxSize)" height="\(viewBoxSize)" href="data:image/png;base64,\(lightBase64)" image-rendering="auto"/>
          <image class="faber-dark" width="\(viewBoxSize)" height="\(viewBoxSize)" href="data:image/png;base64,\(darkBase64)" image-rendering="auto"/>
        </svg>
        """
        guard let data = svg.data(using: .utf8) else {
            throw TrayIconRendererError.svgEncodingFailed
        }
        return data
    }

    // MARK: - Internal Helpers

    private static func renderTrimmedOpticalTray(
        from sourceImage: CGImage,
        spec: TrayIconSpec,
        size: Int
    ) throws -> CGImage {
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw TrayIconRendererError.contextCreationFailed
        }

        let canvasRect = CGRect(x: 0, y: 0, width: size, height: size)
        context.clear(canvasRect)
        context.interpolationQuality = .high

        if let (trimmed, measurement) = OpticalInkMetrics.trimmedImage(sourceImage) {
            let placement = OpticalInkMetrics.computePlacement(
                for: measurement,
                spec: spec,
                targetSize: size
            )
            if placement.drawRect.width > 0 && placement.drawRect.height > 0 {
                context.draw(trimmed, in: placement.drawRect)
            }
        }

        guard let result = context.makeImage() else {
            throw TrayIconRendererError.imageCreationFailed
        }
        return result
    }

    private static func compositeAttentionDot(
        onto baseImage: CGImage,
        dotColor: SRGBColor
    ) throws -> CGImage {
        let width = baseImage.width
        let height = baseImage.height
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw TrayIconRendererError.contextCreationFailed
        }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(fullRect)
        context.draw(baseImage, in: fullRect)

        let dot = faber_icon_dot_v1(width, height)
        let dotRect = CGRect(x: dot.x, y: dot.y, width: dot.d, height: dot.d)
        let haloRect = dotRect.insetBy(dx: -dot.halo, dy: -dot.halo)

        // Carve a crisp transparent halo around the dot so it separates cleanly from the glyph.
        context.saveGState()
        context.setBlendMode(.clear)
        context.fillEllipse(in: haloRect)
        context.restoreGState()

        let c = dotColor.clamped
        context.setFillColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
        context.fillEllipse(in: dotRect)

        guard let result = context.makeImage() else {
            throw TrayIconRendererError.imageCreationFailed
        }
        return result
    }

    static func trayAsset(_ source: TrayIconSource, resolve: Bool) -> (useForeground: Bool, path: String?) {
        let path: String? = switch source {
        case .customAsset(let path): path
        case .autoFromForeground: nil
        }
        let action = faber_icon_tray_asset_v1(path != nil, resolve)
        return (action == 1, action == 2 ? path : nil)
    }

    private static func resolveSourceArtwork(
        project: IconProject,
        assets: [String: Data],
        referenceCanvasSize: Int
    ) throws -> CGImage {
        let source = trayAsset(project.trayIcon.source, resolve: true)
        if let assetPath = source.path {
            guard let data = assets[assetPath] else {
                throw TrayIconRendererError.missingCustomAsset(assetPath)
            }
            return try LayerNormalizer.cgImage(from: data)

        } else {
            return try renderForegroundStackFromMemory(
                layers: project.foregroundLayers,
                assets: assets,
                canvasSize: referenceCanvasSize
            )
        }
    }

    /// Renders an ordered list of `ForegroundLayer` items (index 0 = frontmost) from in-memory asset bytes
    /// onto a transparent square canvas.
    internal static func renderForegroundStackFromMemory(
        layers: [ForegroundLayer],
        assets: [String: Data],
        canvasSize: Int
    ) throws -> CGImage {
        guard canvasSize > 0 else {
            throw TrayIconRendererError.invalidSize(canvasSize)
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw TrayIconRendererError.contextCreationFailed
        }

        let canvas = CGFloat(canvasSize)
        context.clear(CGRect(x: 0, y: 0, width: canvas, height: canvas))
        context.interpolationQuality = .high

        for layer in layers.reversed() {
            guard let data = assets[layer.assetPath],
                  let cgImage = try? LayerNormalizer.cgImage(from: data)
            else {
                continue
            }

            guard let draw = IconDraw(layer, canvas: canvasSize, width: cgImage.width, height: cgImage.height) else { continue }
            context.saveGState()
            draw.apply(to: context)
            context.draw(cgImage, in: draw.rect)
            context.restoreGState()
        }

        guard let result = context.makeImage() else {
            throw TrayIconRendererError.imageCreationFailed
        }
        return result
    }

    /// Draw and read back native images around the shared premultiplied RGBA operation.
    private static func applyMask(
        _ image: CGImage, targetSize: Int, mode: UInt8, threshold: Double = 0, tint: SRGBColor = blackTint
    ) throws -> CGImage {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        return try pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: sRGBColorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                throw TrayIconRendererError.contextCreationFailed
            }

            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.clear(rect)
            context.draw(image, in: rect)

            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let mask = FaberTrayMask(w: width, h: height, target: targetSize, threshold: threshold,
                                     r: tint.red, g: tint.green, b: tint.blue, mode: mode)
            guard faber_icon_mask_v1(bytes.baseAddress, bytes.count, mask),
                  let result = context.makeImage() else {
                throw TrayIconRendererError.imageCreationFailed
            }
            return result
        }
    }
}
