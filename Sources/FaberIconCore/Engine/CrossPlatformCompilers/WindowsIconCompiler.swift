import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a Windows `.ico` and MSIX/Fluent asset bundle.
///
/// Generates:
/// - `app.ico` (multi-resolution ICO embedding PNG frames for `16, 24, 32, 48, 64, 128, 256`)
/// - `tray.ico`, `tray-light.ico` (black ink for Light taskbar), `tray-dark.ico` (white ink for Dark taskbar) (`16, 24, 32`)
/// - `tray-{16,24,32}.png`
/// - `Square44x44Logo.png` (`44×44`)
/// - `Square150x150Logo.png` (`150×150`)
/// - `StoreLogo.png` (`50×50`)
/// - `Square44x44Logo.targetsize-{16,24,32,48,256}.png` (plated)
/// - `Square44x44Logo.targetsize-{16,24,32,48,256}_altform-unplated.png` (unplated transparent dark-taskbar)
/// - `Square44x44Logo.targetsize-{16,24,32,48,256}_altform-lightunplated.png` (unplated transparent light-taskbar)
/// - `BadgeLogo.scale-{100,125,150,200,400}.png` (`24, 30, 36, 48, 96px` pure-white `#FFFFFF` monochrome silhouette)
public enum WindowsIconCompiler {
    /// Standard multi-resolution frame sizes embedded inside `app.ico`.
    public static let icoSizes: [Int] = IconRenditions.windows.sizes

    /// Standard multi-resolution frame sizes embedded inside `tray.ico`, `tray-light.ico`, `tray-dark.ico`, and `tray-{size}.png`.
    public static let traySizes: [Int] = IconRenditions.tray.sizes

    /// Standard MSIX/Fluent targetsize PNG variants.
    public static let targetSizes: [Int] = IconRenditions.fluent.sizes

    /// Standard MSIX `BadgeLogo` scale factors (`24px` base -> `24, 30, 36, 48, 96px`).
    public static let badgeLogoScales: [(scale: Int, size: Int)] = IconRenditions.badge.slots.map { ($0.percent, $0.pixels) }

    /// Standard MSIX/Fluent tile & Store assets.
    public static let msixAssets: [(filename: String, size: Int)] = IconRenditions.msix.assets

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        var generatedFiles: [String] = []
        var totalBytes = 0

        let usePlate = source.usesBackgroundPlate(for: .windows)

        // 1. Multi-resolution `app.ico` (Fluent Design 2: freeform transparent foreground by default;
        //    plated only when explicitly requested via `platformBackgroundStyles[.windows] = .platedBackground`).
        var icoFrames: [CGImage] = []
        icoFrames.reserveCapacity(icoSizes.count)
        for size in icoSizes {
            let frame = usePlate
                ? try source.flattenedImage(size: size)
                : try source.resolvedFreeformImage(size: size, scale: IconRenditions.Fit.freeform.scale())
            icoFrames.append(frame)
        }
        let icoData = try CrossPlatformImageCodec.encodeICO(frames: icoFrames)
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: icoData,
            relativePath: "app.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("app.ico")

        // 2. MSIX tile & Store assets (freeform transparent foreground by default on Windows 11)
        for asset in msixAssets {
            let image = usePlate
                ? try source.flattenedImage(size: asset.size)
                : try source.resolvedFreeformImage(size: asset.size, scale: IconRenditions.Fit.freeform.scale())
            let pngData = try CrossPlatformImageCodec.encodePNG(image)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: asset.filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(asset.filename)
        }

        // 3. MSIX targetsize assets: plated fallback, `_altform-unplated`, and `_altform-lightunplated`
        for size in targetSizes {
            // 3a. Plated (`Square44x44Logo.targetsize-{size}.png`)
            let platedFilename = "Square44x44Logo.targetsize-\(size).png"
            let platedImage = try source.flattenedImage(size: size)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(platedImage),
                relativePath: platedFilename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(platedFilename)

            // 3b. Unplated dark-taskbar (`Square44x44Logo.targetsize-{size}_altform-unplated.png`)
            let unplatedFilename = "Square44x44Logo.targetsize-\(size)_altform-unplated.png"
            let unplatedImage = try source.resolvedUnplatedImage(size: size, scale: IconRenditions.Fit.freeform.scale())
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(unplatedImage),
                relativePath: unplatedFilename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(unplatedFilename)

            // 3c. Unplated light-taskbar (`Square44x44Logo.targetsize-{size}_altform-lightunplated.png`)
            let lightUnplatedFilename = "Square44x44Logo.targetsize-\(size)_altform-lightunplated.png"
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(unplatedImage),
                relativePath: lightUnplatedFilename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(lightUnplatedFilename)
        }

        // 4. MSIX Lock Screen / Taskbar BadgeLogo (`BadgeLogo.scale-{100..400}.png`, pure white monochrome)
        for badge in badgeLogoScales {
            let filename = "BadgeLogo.scale-\(badge.scale).png"
            let badgeImage = try source.resolvedMonochromeNotificationImage(
                size: badge.size,
                scale: IconRenditions.Fit.notification.scale(),
                tintColor: TrayIconRenderer.whiteTint
            )
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: try CrossPlatformImageCodec.encodePNG(badgeImage),
                relativePath: filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(filename)
        }

        // 5. Multi-resolution System Tray `tray.ico`, `tray-light.ico`, `tray-dark.ico` (`16, 24, 32`) + `tray-{size}.png`
        var lightTrayFrames: [CGImage] = []
        var darkTrayFrames: [CGImage] = []
        lightTrayFrames.reserveCapacity(traySizes.count)
        darkTrayFrames.reserveCapacity(traySizes.count)

        for size in traySizes {
            let lightTrayImage = try source.resolvedTrayImage(size: size, tintColor: TrayIconRenderer.blackTint)
            let darkTrayImage = try source.resolvedTrayImage(size: size, tintColor: TrayIconRenderer.whiteTint)
            lightTrayFrames.append(lightTrayImage)
            darkTrayFrames.append(darkTrayImage)

            let filename = "tray-\(size).png"
            let pngData = try CrossPlatformImageCodec.encodePNG(lightTrayImage)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(filename)
        }

        let lightTrayICOData = try CrossPlatformImageCodec.encodeICO(frames: lightTrayFrames)
        let darkTrayICOData = try CrossPlatformImageCodec.encodeICO(frames: darkTrayFrames)

        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: lightTrayICOData,
            relativePath: "tray.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("tray.ico")

        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: lightTrayICOData,
            relativePath: "tray-light.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("tray-light.ico")

        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: darkTrayICOData,
            relativePath: "tray-dark.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("tray-dark.ico")

        return ExportReport(
            target: .windows,
            outputDirectory: outputDirectory,
            generatedFiles: generatedFiles,
            totalBytes: totalBytes
        )
    }
}
