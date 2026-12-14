import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a HarmonyOS NEXT layered icon bundle.
///
/// Generates:
/// - `foreground.png` (`1024×1024`, transparent RGBA canvas)
/// - `background.png` (`1024×1024`, opaque RGB canvas)
/// - `layered_image.json` referencing `$media:background` and `$media:foreground`
public enum HarmonyOSCompiler {
    public static let canonicalSize: Int = 1024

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

        // 1. Foreground (`1024×1024`, transparent canvas)
        let foregroundImage = try CrossPlatformImageCodec.renderScaledOnTransparent(
            source.foreground,
            size: canonicalSize,
            scale: source.foregroundScale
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
