import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a Web & PWA icon bundle.
///
/// Generates:
/// - `favicon.ico` (multi-resolution ICO embedding `16, 32, 48` PNG frames)
/// - `favicon.svg` (scalable `512×512` viewBox SVG favicon)
/// - `apple-touch-icon.png` (`180×180`, opaque)
/// - `icon-192.png` (`192×192`, opaque)
/// - `icon-512.png` (`512×512`, opaque)
/// - `icon-maskable-512.png` (`512×512`, opaque background + W3C safe-zone inset foreground)
/// - `site.webmanifest` (valid W3C Web App Manifest JSON)
public enum WebPWACompiler {
    /// Standard favicon ICO frame sizes.
    public static let faviconSizes: [Int] = [16, 32, 48]

    /// W3C Maskable Icon safe-zone inset ratio (`<= 0.80 / sqrt(2) ≈ 0.5656` so even square foreground
    /// corners stay strictly inside the guaranteed 80%-diameter / 40%-radius circular safe zone).
    public static let maskableSafeZoneScale: Double = 0.56

    public struct WebManifest: Codable, Equatable, Sendable {
        public struct IconEntry: Codable, Equatable, Sendable {
            public let src: String
            public let sizes: String
            public let type: String
            public let purpose: String

            public init(src: String, sizes: String, type: String = "image/png", purpose: String) {
                self.src = src
                self.sizes = sizes
                self.type = type
                self.purpose = purpose
            }
        }

        public let name: String
        public let shortName: String
        public let themeColor: String
        public let backgroundColor: String
        public let display: String
        public let icons: [IconEntry]

        public init(
            name: String,
            shortName: String,
            themeColor: String,
            backgroundColor: String,
            display: String = "standalone",
            icons: [IconEntry]
        ) {
            self.name = name
            self.shortName = shortName
            self.themeColor = themeColor
            self.backgroundColor = backgroundColor
            self.display = display
            self.icons = icons
        }

        enum CodingKeys: String, CodingKey {
            case name
            case shortName = "short_name"
            case themeColor = "theme_color"
            case backgroundColor = "background_color"
            case display
            case icons
        }
    }

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        var generatedFiles: [String] = []
        var totalBytes = 0

        // 1. `favicon.ico` (16, 32, 48)
        var faviconFrames: [CGImage] = []
        faviconFrames.reserveCapacity(faviconSizes.count)
        for size in faviconSizes {
            faviconFrames.append(try source.flattenedImage(size: size))
        }
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: try CrossPlatformImageCodec.encodeICO(frames: faviconFrames),
            relativePath: "favicon.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("favicon.ico")

        // 1b. `favicon.svg` (scalable 512×512 viewBox SVG)
        let faviconMaster = try source.flattenedImage(size: 512)
        let faviconSVGData = try TrayIconRenderer.encodeSymbolicSVG(image: faviconMaster, viewBoxSize: 512)
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: faviconSVGData,
            relativePath: "favicon.svg",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("favicon.svg")

        // 2. `apple-touch-icon.png` (180×180), `icon-192.png` (192×192), `icon-512.png` (512×512)
        let standardPNGs: [(filename: String, size: Int)] = [
            ("apple-touch-icon.png", 180),
            ("icon-192.png", 192),
            ("icon-512.png", 512),
        ]
        for entry in standardPNGs {
            let image = try source.flattenedImage(size: entry.size)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(image),
                relativePath: entry.filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(entry.filename)
        }

        // 3. `icon-maskable-512.png` (512×512 with W3C safe-zone inset)
        let maskableScale = min(maskableSafeZoneScale, source.foregroundScale * maskableSafeZoneScale)
        let maskableImage = try CrossPlatformImageCodec.composite(
            background: source.background,
            foreground: source.foreground,
            size: 512,
            foregroundScale: maskableScale,
            opaque: true
        )
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: try CrossPlatformImageCodec.encodePNG(maskableImage),
            relativePath: "icon-maskable-512.png",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("icon-maskable-512.png")

        // 4. `site.webmanifest`
        let manifest = WebManifest(
            name: source.appName,
            shortName: source.appName,
            themeColor: source.themeColorHex,
            backgroundColor: source.backgroundColorHex,
            display: "standalone",
            icons: [
                WebManifest.IconEntry(src: "icon-192.png", sizes: "192x192", purpose: "any"),
                WebManifest.IconEntry(src: "icon-512.png", sizes: "512x512", purpose: "any"),
                WebManifest.IconEntry(src: "icon-maskable-512.png", sizes: "512x512", purpose: "maskable"),
            ]
        )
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
            relativePath: "site.webmanifest",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("site.webmanifest")

        return ExportReport(
            target: .web,
            outputDirectory: outputDirectory,
            generatedFiles: generatedFiles,
            totalBytes: totalBytes
        )
    }
}
