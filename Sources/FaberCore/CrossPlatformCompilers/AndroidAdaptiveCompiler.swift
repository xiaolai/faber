import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a standard Android Adaptive Icon `res/` bundle.
///
/// Generates:
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher_foreground.png` (108dp safe-zone scaled on transparent canvas)
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher_background.png` (108dp full-bleed opaque)
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher_monochrome.png` (108dp alpha-tinted mono silhouette)
/// - `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png` (48dp flattened legacy launcher icon)
/// - `res/mipmap-anydpi-v26/ic_launcher.xml`
/// - `res/mipmap-anydpi-v26/ic_launcher_round.xml`
public enum AndroidAdaptiveCompiler {
    /// Standard Android density buckets with exact 108dp adaptive and 48dp legacy pixel dimensions.
    public struct DensitySpec: Equatable, Sendable {
        public let bucket: String
        public let adaptiveSize: Int
        public let legacySize: Int

        public init(bucket: String, adaptiveSize: Int, legacySize: Int) {
            self.bucket = bucket
            self.adaptiveSize = adaptiveSize
            self.legacySize = legacySize
        }
    }

    /// Standard Android adaptive icon safe-zone diameter ratio (`66dp / 108dp`).
    public static let adaptiveSafeZoneRatio: Double = 66.0 / 108.0

    public static let densities: [DensitySpec] = [
        DensitySpec(bucket: "mdpi", adaptiveSize: 108, legacySize: 48),
        DensitySpec(bucket: "hdpi", adaptiveSize: 162, legacySize: 72),
        DensitySpec(bucket: "xhdpi", adaptiveSize: 216, legacySize: 96),
        DensitySpec(bucket: "xxhdpi", adaptiveSize: 324, legacySize: 144),
        DensitySpec(bucket: "xxxhdpi", adaptiveSize: 432, legacySize: 192),
    ]

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        var generatedFiles: [String] = []
        var totalBytes = 0

        // Scale the foreground strictly inside the 66dp/108dp safe zone so launcher masks never clip.
        let safeForegroundScale = min(adaptiveSafeZoneRatio, source.foregroundScale * adaptiveSafeZoneRatio)

        for density in densities {
            let dir = "res/mipmap-\(density.bucket)"

            // 1. Adaptive foreground (108dp, transparent canvas, safe-zone scaled)
            let foregroundImage = try CrossPlatformImageCodec.renderScaledOnTransparent(
                source.foreground,
                size: density.adaptiveSize,
                scale: safeForegroundScale
            )
            let foregroundPath = "\(dir)/ic_launcher_foreground.png"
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
            let backgroundPath = "\(dir)/ic_launcher_background.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(backgroundImage),
                relativePath: backgroundPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(backgroundPath)

            // 3. Adaptive monochrome (108dp, alpha-tinted monochrome silhouette)
            let monoImage = try CrossPlatformImageCodec.renderMonochromeSilhouette(
                source.foreground,
                size: density.adaptiveSize,
                scale: safeForegroundScale,
                tintColor: SRGBColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
            )
            let monoPath = "\(dir)/ic_launcher_monochrome.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(monoImage),
                relativePath: monoPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(monoPath)

            // 4. Legacy flattened launcher icon (48dp, opaque)
            let legacyImage = try source.flattenedImage(size: density.legacySize)
            let legacyPath = "\(dir)/ic_launcher.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(legacyImage),
                relativePath: legacyPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(legacyPath)

            // 4b. Legacy circularly masked round launcher icon (Android 7.1 `android:roundIcon` fallback)
            let roundImage = try renderCircularMask(legacyImage, size: density.legacySize)
            let roundPath = "\(dir)/ic_launcher_round.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(roundImage),
                relativePath: roundPath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(roundPath)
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
