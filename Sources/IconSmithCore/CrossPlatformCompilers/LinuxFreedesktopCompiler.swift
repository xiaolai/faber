import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a Freedesktop `hicolor` icon theme directory tree.
///
/// Generates:
/// - `hicolor/{16x16,24x24,32x32,48x48,64x64,128x128,256x256,512x512}/apps/<appId>.png`
public enum LinuxFreedesktopCompiler {
    public static let sizes: [Int] = [16, 24, 32, 48, 64, 128, 256, 512]

    public static func compile(
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        let safeAppId = try CrossPlatformImageCodec.validateSafeIdentifier(source.appId)

        var generatedFiles: [String] = []
        var totalBytes = 0

        for size in sizes {
            let relativePath = "hicolor/\(size)x\(size)/apps/\(safeAppId).png"
            let image = try source.flattenedImage(size: size)
            let pngData = try CrossPlatformImageCodec.encodePNG(image)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: relativePath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(relativePath)
        }

        return ExportReport(
            target: .linux,
            outputDirectory: outputDirectory,
            generatedFiles: generatedFiles,
            totalBytes: totalBytes
        )
    }
}
