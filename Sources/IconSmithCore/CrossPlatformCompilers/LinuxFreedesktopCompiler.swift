import CoreGraphics
import Foundation

/// Compiles an `IconExportSource` into a Freedesktop `hicolor` icon theme directory tree.
///
/// Generates:
/// - `hicolor/{16x16,24x24,32x32,48x48,64x64,128x128,256x256,512x512}/apps/<appId>.png`
/// - `hicolor/22x22/status/<appId>-symbolic.png`
/// - `hicolor/44x44/status/<appId>-symbolic.png`
/// - `hicolor/scalable/status/<appId>-symbolic.svg`
public enum LinuxFreedesktopCompiler {
    public static let sizes: [Int] = [16, 24, 32, 48, 64, 128, 256, 512]
    public static let symbolicStatusSizes: [Int] = [22, 44]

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

        // Symbolic status tray icons (`22×22`, `44×44` PNG + scalable SVG)
        var hiResSymbolic: CGImage?
        for size in symbolicStatusSizes {
            let relativePath = "hicolor/\(size)x\(size)/status/\(safeAppId)-symbolic.png"
            let symbolicImage = try source.resolvedTrayImage(size: size)
            if size == 44 { hiResSymbolic = symbolicImage }
            let pngData = try CrossPlatformImageCodec.encodePNG(symbolicImage)
            totalBytes += try CrossPlatformImageCodec.writeFile(
                data: pngData,
                relativePath: relativePath,
                rootDirectory: outputDirectory
            )
            generatedFiles.append(relativePath)
        }

        let svgMaster = try hiResSymbolic ?? source.resolvedTrayImage(size: 44)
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
}
