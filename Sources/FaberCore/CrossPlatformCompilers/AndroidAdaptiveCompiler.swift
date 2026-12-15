import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a standard Android Adaptive Icon `res/` bundle.
///
/// Generates:
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher_foreground.png` (108dp trimmed-ink safe-zone scaled on transparent canvas)
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher_background.png` (108dp full-bleed opaque)
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher_monochrome.png` (108dp trimmed-ink alpha-tinted mono silhouette)
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` (48dp flattened legacy launcher icon)
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher_round.png` (48dp circular legacy launcher icon)
/// - `res/drawable-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_stat_notify.png` (24dp pure-white `#FFFFFF` monochrome status-bar notification silhouette)
/// - `res/mipmap-anydpi-v26/ic_launcher.xml`
/// - `res/mipmap-anydpi-v26/ic_launcher_round.xml`
public enum AndroidAdaptiveCompiler {
    /// Standard Android density buckets with exact 108dp adaptive, 48dp legacy, and 24dp notification pixel dimensions.
    public struct DensitySpec: Equatable, Sendable {
        public let bucket: String
        public let adaptiveSize: Int
        public let legacySize: Int
        public let notifySize: Int

        public init(bucket: String, adaptiveSize: Int, legacySize: Int, notifySize: Int) {
            self.bucket = bucket
            self.adaptiveSize = adaptiveSize
            self.legacySize = legacySize
            self.notifySize = notifySize
        }
    }

    /// Standard Android adaptive icon safe-zone diameter ratio (`66dp / 108dp`).
    public static let adaptiveSafeZoneRatio: Double = 66.0 / 108.0

    public static let densities: [DensitySpec] = [
        DensitySpec(bucket: "mdpi", adaptiveSize: 108, legacySize: 48, notifySize: 24),
        DensitySpec(bucket: "hdpi", adaptiveSize: 162, legacySize: 72, notifySize: 36),
        DensitySpec(bucket: "xhdpi", adaptiveSize: 216, legacySize: 96, notifySize: 48),
        DensitySpec(bucket: "xxhdpi", adaptiveSize: 324, legacySize: 144, notifySize: 72),
        DensitySpec(bucket: "xxxhdpi", adaptiveSize: 432, legacySize: 192, notifySize: 96),
    ]

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        var generatedFiles: [String] = []
        var totalBytes = 0

        // Trim transparent artboard padding BEFORE fitting inside the 66dp/108dp safe zone
        // so layered projects never double-shrink (`0.78 × 0.611 = 0.476`).
        // Dense squares fit at `0.611 × 0.88 ≈ 0.54`; circles/organic shapes receive optical
        // overshoot up to `0.60` while staying strictly inside the 66dp safe circle.
        let (trimmedForeground, fgMeasurement) = source.trimmedForeground()
        let baseSafeScale = adaptiveSafeZoneRatio * 0.88
        let safeForegroundScale = min(adaptiveSafeZoneRatio * 0.98, baseSafeScale * fgMeasurement.opticalOvershoot)

        for density in densities {
            let mipmapDir = "res/mipmap-\(density.bucket)"
            let drawableDir = "res/drawable-\(density.bucket)"

            // 1. Adaptive foreground (108dp, transparent canvas, trimmed-ink safe-zone scaled)
            let foregroundImage = try CrossPlatformImageCodec.renderScaledOnTransparent(
                trimmedForeground,
                size: density.adaptiveSize,
                scale: safeForegroundScale
            )
            let foregroundPath = "\(mipmapDir)/ic_launcher_foreground.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(foregroundImage),
                relativePath: foregroundPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(foregroundPath)

            // 2. Adaptive background (108dp, full-bleed opaque)
            let backgroundImage = try CrossPlatformImageCodec.resize(
                source.background,
                width: density.adaptiveSize,
                height: density.adaptiveSize,
                opaque: true
            )
            let backgroundPath = "\(mipmapDir)/ic_launcher_background.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(backgroundImage),
                relativePath: backgroundPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(backgroundPath)

            // 3. Adaptive monochrome themed icon (108dp, trimmed-ink alpha-tinted silhouette)
            let monoImage = try CrossPlatformImageCodec.renderMonochromeSilhouette(
                trimmedForeground,
                size: density.adaptiveSize,
                scale: safeForegroundScale,
                tintColor: SRGBColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
            )
            let monoPath = "\(mipmapDir)/ic_launcher_monochrome.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(monoImage),
                relativePath: monoPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(monoPath)

            // 4. Legacy flattened launcher icon (48dp, opaque)
            let legacyImage = try source.flattenedImage(size: density.legacySize)
            let legacyPath = "\(mipmapDir)/ic_launcher.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(legacyImage),
                relativePath: legacyPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(legacyPath)

            // 4b. Legacy circularly masked round launcher icon (Android 7.1 `android:roundIcon` fallback)
            let roundImage = try renderCircularMask(legacyImage, size: density.legacySize)
            let roundPath = "\(mipmapDir)/ic_launcher_round.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(roundImage),
                relativePath: roundPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(roundPath)

            // 5. Status-bar notification icon (24dp, pure `#FFFFFF` alpha-only monochrome silhouette)
            let notifyImage = try source.resolvedMonochromeNotificationImage(
                size: density.notifySize,
                scale: 0.84,
                tintColor: TrayIconRenderer.whiteTint
            )
            let notifyPath = "\(drawableDir)/ic_stat_notify.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(notifyImage),
                relativePath: notifyPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(notifyPath)
        }

        // 5. Adaptive XML descriptors (`mipmap-anydpi-v26`)
        let xmlContent = """
        <?xml version="1.0" encoding="utf-8"?>
        <adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
            <background android:drawable="@mipmap/ic_launcher_background" />
            <foreground android:drawable="@mipmap/ic_launcher_foreground" />
            <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />
        </adaptive-icon>
        """
        guard let xmlData = (xmlContent + "\n").data(using: .utf8) else {
            throw CrossPlatformExporterError.manifestEncodingFailed("Android adaptive-icon XML UTF-8 encoding failed")
        }

        for xmlName in ["ic_launcher.xml", "ic_launcher_round.xml"] {
            let xmlPath = "res/mipmap-anydpi-v26/\(xmlName)"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: xmlData,
                relativePath: xmlPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(xmlPath)
        }

        return ExportReport(
            target: .android,
            outputDirectory: outputDirectory,
            generatedFiles: generatedFiles,
            totalBytes: totalBytes
        )
    }

    private static func renderCircularMask(_ image: CGImage, size: Int) throws -> CGImage {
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
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        context.clear(rect)
        context.addEllipse(in: rect)
        context.clip()
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        guard let result = context.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return result
    }
}
