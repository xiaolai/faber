import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a Web & PWA icon bundle.
///
/// Generates:
/// - `favicon.ico` (multi-resolution ICO embedding crisp trimmed-ink `16, 32, 48` PNG frames)
/// - `favicon-16x16.png` (`16×16`, trimmed-ink crisp)
/// - `favicon-32x32.png` (`32×32`, trimmed-ink crisp)
/// - `favicon.svg` (dark-mode adaptive `512×512` viewBox SVG with `@media (prefers-color-scheme: dark)`)
/// - `apple-touch-icon.png` (`180×180`, opaque)
/// - `icon-192.png` (`192×192`, opaque)
/// - `icon-512.png` (`512×512`, opaque)
/// - `icon-maskable-192.png` (`192×192`, opaque background + trimmed-ink W3C 80% safe-zone foreground)
/// - `icon-maskable-512.png` (`512×512`, opaque background + trimmed-ink W3C 80% safe-zone foreground)
/// - `site.webmanifest` (valid W3C Web App Manifest JSON)
public enum WebPWACompiler {
    /// Standard favicon ICO frame sizes.
    public static let faviconSizes: [Int] = [16, 32, 48]

    /// Standalone PNG favicon sizes for `<link rel="icon">`.
    public static let faviconPNGSizes: [Int] = [16, 32]

    /// W3C Maskable Icon safe-zone base scale for dense squares (`0.56 <= 0.80 / sqrt(2) ≈ 0.5656`),
    /// scaling optically up to `0.66` for circular/organic trimmed marks.
    public static let maskableSafeZoneScale: Double = 0.56
    public static let maxMaskableSafeZoneScale: Double = 0.66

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

        let useFaviconPlate = source.usesBackgroundPlate(for: .web)
        let (trimmedForeground, fgMeasurement) = source.trimmedForeground()

        // 1. `favicon.ico` (16, 32, 48) + standalone `favicon-16x16.png` & `favicon-32x32.png`
        // Use trimmed-ink placement at small favicon sizes so thin artboard margins never blur or shrink the mark.
        // Honors `.freeformTransparent` override for transparent browser tab favicons while keeping
        // `apple-touch-icon` and PWA `maskable` icons strictly full-bleed opaque per W3C/iOS specs.
        let crispFaviconScale = min(0.84, 0.76 * fgMeasurement.opticalOvershoot)
        var faviconFrames: [CGImage] = []
        faviconFrames.reserveCapacity(faviconSizes.count)
        for size in faviconSizes {
            let frame: CGImage
            if useFaviconPlate {
                frame = try CrossPlatformImageCodec.composite(
                    background: source.background,
                    foreground: trimmedForeground,
                    size: size,
                    foregroundScale: crispFaviconScale,
                    opaque: true
                )
            } else {
                frame = try source.resolvedFreeformImage(size: size, scale: 0.88)
            }
            faviconFrames.append(frame)

            if faviconPNGSizes.contains(size) {
                let filename = "favicon-\(size)x\(size).png"
                totalBytes += try CrossPlatformImageCodec.writeFile(
                    data: try CrossPlatformImageCodec.encodePNG(frame),
                    relativePath: filename,
                    rootDirectory: outputDirectory
                )
                generatedFiles.append(filename)
            }
        }
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: try CrossPlatformImageCodec.encodeICO(frames: faviconFrames),
            relativePath: "favicon.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("favicon.ico")

        // 1b. Dark-mode adaptive `favicon.svg` (`512×512` viewBox with `@media (prefers-color-scheme: dark)`)
        let lightFaviconMaster = useFaviconPlate
            ? try source.flattenedImage(size: 512)
            : try source.resolvedFreeformImage(size: 512, scale: 0.88)
        let darkFaviconMaster = useFaviconPlate
            ? try source.darkFlattenedImage(size: 512)
            : try source.resolvedFreeformImage(size: 512, scale: 0.88)
        let faviconSVGData = try TrayIconRenderer.encodeAdaptiveFaviconSVG(
            lightImage: lightFaviconMaster,
            darkImage: darkFaviconMaster,
            viewBoxSize: 512
        )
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

        // 3. `icon-maskable-192.png` & `icon-maskable-512.png` (trimmed-ink inside W3C 80% safe circle, zero double-shrink)
        let overshootFraction = min(max((fgMeasurement.opticalOvershoot - 1.0) / 0.08, 0.0), 1.0)
        let maskableScale = maskableSafeZoneScale + (maxMaskableSafeZoneScale - maskableSafeZoneScale) * overshootFraction
        for maskSize in [192, 512] {
            let maskableImage = try CrossPlatformImageCodec.composite(
                background: source.background,
                foreground: trimmedForeground,
                size: maskSize,
                foregroundScale: maskableScale,
                opaque: true
            )
            let filename = "icon-maskable-\(maskSize).png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(maskableImage),
                relativePath: filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(filename)
        }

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
                WebManifest.IconEntry(src: "icon-maskable-192.png", sizes: "192x192", purpose: "maskable"),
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
