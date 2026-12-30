import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a Freedesktop `hicolor` icon theme directory tree.
///
/// Generates:
/// - `hicolor/{16x16,24x24,32x32,48x48,64x64,128x128,256x256,512x512}/apps/<appId>.png`
/// - `hicolor/{16x16,22x22,24x24,32x32,44x44}/status/<appId>-symbolic.png`
/// - `hicolor/{16x16,22x22,24x24,32x32,44x44}/status/<appId>-attention-symbolic.png`
/// - `hicolor/scalable/status/<appId>-symbolic.svg`
public enum LinuxFreedesktopCompiler {
    public static let sizes: [Int] = IconRenditions.linux.sizes
    /// Covers GNOME (16px), KDE Plasma (22px), XFCE/Ubuntu (24px), and HiDPI (32px, 44px) status trays.
    public static let symbolicStatusSizes: [Int] = IconRenditions.symbolic.sizes

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        let safeAppId = try CrossPlatformImageCodec.validateSafeIdentifier(source.appId)

        var generatedFiles: [String] = []
        var totalBytes = 0

        let usePlate = source.usesBackgroundPlate(for: .linux)
        let linuxAppScale = IconRenditions.Fit.linuxApp.scale()

        // GNOME Adwaita (104/128 = 81.25%) / KDE Breeze optical grid, without overshoot inflating
        // hollow-framed subjects to 94%+ or shifting asymmetric interiors into canvas edges.
        var appSource = source
        appSource.traySpec.opticalWeightCompensation = false
        appSource.traySpec.opticalCentering = false

        for size in sizes {
            let relativePath = "hicolor/\(size)x\(size)/apps/\(safeAppId).png"
            let image = usePlate
                ? try renderPlatedIcon(try source.flattenedImage(size: size), size: size, boxScale: linuxAppScale)
                : try appSource.resolvedFreeformImage(size: size, scale: linuxAppScale)
            let pngData = try CrossPlatformImageCodec.encodePNG(image)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: relativePath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(relativePath)
        }

        // Symbolic status tray icons + attention variants (`16, 22, 24, 32, 44` PNG + scalable SVG)
        // capped to Freedesktop/KDE/GNOME bounds (`16/22 ≈ 72.7%` -> <=16px on 22x22, <=12px on 16x16).
        var symbolicSource = source
        symbolicSource.traySpec.scale = min(
            source.traySpec.scale,
            IconRenditions.Fit.linuxSymbolic.scale()
        )
        symbolicSource.traySpec.opticalWeightCompensation = false

        var hiResSymbolic: CGImage?
        for size in symbolicStatusSizes {
            let symbolicPath = "hicolor/\(size)x\(size)/status/\(safeAppId)-symbolic.png"
            let symbolicImage = try symbolicSource.resolvedTrayImage(size: size)
            if size == symbolicStatusSizes.last { hiResSymbolic = symbolicImage }
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(symbolicImage),
                relativePath: symbolicPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(symbolicPath)

            let attentionPath = "hicolor/\(size)x\(size)/status/\(safeAppId)-attention-symbolic.png"
            let attentionImage = try symbolicSource.resolvedAttentionTrayImage(size: size)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(attentionImage),
                relativePath: attentionPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(attentionPath)
        }

        guard let svgMaster = hiResSymbolic else { throw CocoaError(.coderInvalidValue) }
        let svgData = try TrayIconRenderer.encodeSymbolicSVG(image: svgMaster, viewBoxSize: 22)
        let svgRelativePath = "hicolor/scalable/status/\(safeAppId)-symbolic.svg"
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: svgData,
            relativePath: svgRelativePath,
            rootDirectory: outputDirectory
        )
        generatedFiles.append(svgRelativePath)

        return ExportReport(
            target: .linux,
            outputDirectory: outputDirectory,
            generatedFiles: generatedFiles,
            totalBytes: totalBytes
        )
    }

    /// Insets a plated Linux icon to the GNOME Adwaita `104/128` (`81.25%`) rounded-squircle box
    /// with a subtle alpha-derived drop shadow on a transparent canvas.
    private static func renderPlatedIcon(_ flattened: CGImage, size: Int, boxScale: Double) throws -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }

        let side = CGFloat(size)
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high

        let boxSize = (side * CGFloat(boxScale)).rounded()
        let inset = (side - boxSize) * 0.5
        let squircleRect = CGRect(x: inset, y: inset, width: boxSize, height: boxSize)
        let squirclePath = IconCompositor.makeAppleSquirclePath(in: squircleRect)

        context.saveGState()
        let shadowColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.18])
            ?? CGColor(gray: 0.0, alpha: 0.18)
        context.setShadow(
            offset: CGSize(width: 0.0, height: -boxSize * 0.012),
            blur: boxSize * 0.02,
            color: shadowColor
        )
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.addPath(squirclePath)
        context.clip()
        context.draw(flattened, in: squircleRect)
        context.endTransparencyLayer()
        context.restoreGState()

        guard let result = context.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return result
    }
}
