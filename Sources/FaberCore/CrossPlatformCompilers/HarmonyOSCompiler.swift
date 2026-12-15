import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a HarmonyOS NEXT layered icon bundle.
///
/// Generates:
/// - `foreground.png` (`1024×1024`, trimmed-ink transparent RGBA canvas)
/// - `background.png` (`1024×1024`, opaque RGB canvas)
/// - `ic_notification.png` (`72×72` @3x canonical pure-white monochrome silhouette)
/// - `ic_notification_24.png` (`24×24` @1x pure-white monochrome silhouette)
/// - `ic_notification_48.png` (`48×48` @2x pure-white monochrome silhouette)
/// - `layered_image.json` referencing `$media:background` and `$media:foreground`
public enum HarmonyOSCompiler {
    public static let canonicalSize: Int = 1024
    /// HarmonyOS NEXT notification icon specs (`24px` @1x, `48px` @2x, `72px` @3x canonical).
    public static let notificationAssets: [(filename: String, size: Int)] = [
        ("ic_notification_24.png", 24),
        ("ic_notification_48.png", 48),
        ("ic_notification.png", 72),
    ]

    public struct LayeredImageManifest: Codable, Equatable, Sendable {
        public struct LayerReferences: Codable, Equatable, Sendable {
            public let background: String
            public let foreground: String

            public init(background: String = "$media:background", foreground: String = "$media:foreground") {
                self.background = background
                self.foreground = foreground
            }
        }

        public let layeredImage: LayerReferences

        public init(layeredImage: LayerReferences = LayerReferences()) {
            self.layeredImage = layeredImage
        }

        enum CodingKeys: String, CodingKey {
            case layeredImage = "layered-image"
        }
    }

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        var generatedFiles: [String] = []
        var totalBytes = 0

        // 1. Foreground (`1024×1024`, trimmed-ink transparent canvas inside HarmonyOS optical safe zone)
        let (trimmedForeground, fgMeasurement) = source.trimmedForeground()
        let baseScale = min(0.76, max(0.66, source.foregroundScale))
        let harmonyForegroundScale = min(0.80, baseScale * fgMeasurement.opticalOvershoot)
        let foregroundImage = try CrossPlatformImageCodec.renderScaledOnTransparent(
            trimmedForeground,
            size: canonicalSize,
            scale: harmonyForegroundScale
        )
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: try CrossPlatformImageCodec.encodePNG(foregroundImage),
            relativePath: "foreground.png",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("foreground.png")

        // 2. Background (`1024×1024`, full-bleed opaque)
        let backgroundImage = try CrossPlatformImageCodec.resize(
            source.background,
            width: canonicalSize,
            height: canonicalSize,
            opaque: true
        )
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: try CrossPlatformImageCodec.encodePNG(backgroundImage),
            relativePath: "background.png",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("background.png")

        // 3. Monochrome notification icons (`24px`, `48px`, and canonical `72px` `ic_notification.png`)
        for asset in notificationAssets {
            let notifyImage = try source.resolvedMonochromeNotificationImage(
                size: asset.size,
                scale: 0.84,
                tintColor: TrayIconRenderer.whiteTint
            )
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(notifyImage),
                relativePath: asset.filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(asset.filename)
        }

        // 3. `layered_image.json`
        let manifest = LayeredImageManifest()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData: Data
        do {
            manifestData = try encoder.encode(manifest)
        } catch {
            throw CrossPlatformExporterError.manifestEncodingFailed(error.localizedDescription)
        }
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: manifestData,
            relativePath: "layered_image.json",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("layered_image.json")

        return ExportReport(
            target: .harmony,
            outputDirectory: outputDirectory,
            generatedFiles: generatedFiles,
            totalBytes: totalBytes
        )
    }
}
