import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a Windows `.ico` and MSIX/Fluent asset bundle.
///
/// Generates:
/// - `app.ico` (multi-resolution ICO embedding PNG frames for `16, 24, 32, 48, 64, 128, 256`)
/// - `tray.ico` (multi-resolution system tray ICO embedding PNG frames for `16, 24, 32`)
/// - `tray-{16,24,32}.png`
/// - `Square44x44Logo.png` (`44×44`)
/// - `Square150x150Logo.png` (`150×150`)
/// - `StoreLogo.png` (`50×50`)
/// - `Square44x44Logo.targetsize-{16,24,32,48,256}.png`
public enum WindowsIconCompiler {
    /// Standard multi-resolution frame sizes embedded inside `app.ico`.
    public static let icoSizes: [Int] = [16, 24, 32, 48, 64, 128, 256]

    /// Standard multi-resolution frame sizes embedded inside `tray.ico` and `tray-{size}.png`.
    public static let traySizes: [Int] = [16, 24, 32]

    /// Standard MSIX/Fluent targetsize PNG variants.
    public static let targetSizes: [Int] = [16, 24, 32, 48, 256]

    /// Standard MSIX/Fluent tile & Store assets.
    public static let msixAssets: [(filename: String, size: Int)] = [
        ("Square44x44Logo.png", 44),
        ("Square150x150Logo.png", 150),
        ("StoreLogo.png", 50),
    ]

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        var generatedFiles: [String] = []
        var totalBytes = 0

        // 1. Multi-resolution `app.ico`
        var icoFrames: [CGImage] = []
        icoFrames.reserveCapacity(icoSizes.count)
        for size in icoSizes {
            icoFrames.append(try source.flattenedImage(size: size))
        }
        let icoData = try CrossPlatformImageCodec.encodeICO(frames: icoFrames)
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: icoData,
            relativePath: "app.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("app.ico")

        // 2. MSIX tile & Store assets
        for asset in msixAssets {
            let image = try source.flattenedImage(size: asset.size)
            let pngData = try CrossPlatformImageCodec.encodePNG(image)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: asset.filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(asset.filename)
        }

        // 3. MSIX targetsize assets (`Square44x44Logo.targetsize-{size}.png`)
        for size in targetSizes {
            let filename = "Square44x44Logo.targetsize-\(size).png"
            let image = try source.flattenedImage(size: size)
            let pngData = try CrossPlatformImageCodec.encodePNG(image)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(filename)
        }

        // 4. Multi-resolution System Tray `tray.ico` (`16, 24, 32`) + `tray-{size}.png`
        var trayFrames: [CGImage] = []
        trayFrames.reserveCapacity(traySizes.count)
        for size in traySizes {
            let trayImage = try source.resolvedTrayImage(size: size)
            trayFrames.append(trayImage)
            let filename = "tray-\(size).png"
            let pngData = try CrossPlatformImageCodec.encodePNG(trayImage)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: filename,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(filename)
        }
        let trayICOData = try CrossPlatformImageCodec.encodeICO(frames: trayFrames)
        totalBytes += try CrossPlatformImageCodec.writeFile(
            data: trayICOData,
            relativePath: "tray.ico",
            rootDirectory: outputDirectory
        )
        generatedFiles.append("tray.ico")

        return ExportReport(
            target: .windows,
            outputDirectory: outputDirectory,
            generatedFiles: generatedFiles,
            totalBytes: totalBytes
        )
    }
}
