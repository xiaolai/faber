import CoreGraphics
import Foundation

/// Apple platform targets supported when emitting `AppIcon.appiconset`.
public enum AppleIconPlatform: String, Codable, CaseIterable, Sendable, Hashable {
    case macOS
    case iOS
    case iPadOS
    case watchOS
}

/// Errors thrown during Apple `.icon`, `Assets.car`, `ictool`, `.icns`, and `.appiconset` compilation.
public enum AppleIconCompilerError: Error, Equatable, LocalizedError, Sendable {
    case processFailed(tool: String, exitCode: Int32, stderr: String)
    case unavailableInAppSandbox(tool: String)
    case missingOutput(path: String)
    case emptyOutput(path: String)
    case invalidICNSHeader(path: String)
    case emptyPlatforms

    public var errorDescription: String? {
        switch self {
        case .processFailed(let tool, let exitCode, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(tool) exited with status \(exitCode)\(detail.isEmpty ? "" : ": \(detail)")."
        case .unavailableInAppSandbox(let tool):
            return "\(tool) is unavailable in Mac App Store sandboxed builds; use pure-CoreGraphics .icon/.appiconset/.icns export."
        case .missingOutput(let path):
            return "Expected compiler output was not created at '\(path)'."
        case .emptyOutput(let path):
            return "Compiler output at '\(path)' is empty (0 bytes)."
        case .invalidICNSHeader(let path):
            return "File at '\(path)' does not start with valid 'icns' magic header."
        case .emptyPlatforms:
            return "At least one AppleIconPlatform must be specified for AppIcon.appiconset export."
        }
    }
}

/// Result of compiling an `.icon` bundle into `Assets.car` via `xcrun actool`.
public struct AssetsCarCompileResult: Equatable, Sendable {
    public let assetsCarURL: URL
    public let partialInfoPlistURL: URL
    public let fileSize: Int
    public let stdout: String
    public let stderr: String

    public init(
        assetsCarURL: URL,
        partialInfoPlistURL: URL,
        fileSize: Int,
        stdout: String,
        stderr: String
    ) {
        self.assetsCarURL = assetsCarURL
        self.partialInfoPlistURL = partialInfoPlistURL
        self.fileSize = fileSize
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Result of rendering an `.icon` preview via Apple's `ictool` (or graceful CoreGraphics fallback).
public struct IctoolRenderResult: Equatable, Sendable {
    public let outputPNGURL: URL
    public let usedIctool: Bool
    public let rendition: String
    public let fileSize: Int

    public init(outputPNGURL: URL, usedIctool: Bool, rendition: String, fileSize: Int) {
        self.outputPNGURL = outputPNGURL
        self.usedIctool = usedIctool
        self.rendition = rendition
        self.fileSize = fileSize
    }
}

/// Result of exporting a multi-platform `AppIcon.appiconset` directory.
public struct AppIconSetExportResult: Equatable, Sendable {
    public let appIconSetURL: URL
    public let contentsJSONURL: URL
    public let generatedFiles: [URL]

    public init(appIconSetURL: URL, contentsJSONURL: URL, generatedFiles: [URL]) {
        self.appIconSetURL = appIconSetURL
        self.contentsJSONURL = contentsJSONURL
        self.generatedFiles = generatedFiles
    }
}

/// Result of exporting a macOS `MenuBarIcon.imageset` directory (`@1x/@2x/@3x` PNGs + `18×18pt` PDF + `Contents.json`).
public struct MenuBarTemplateSetExportResult: Equatable, Sendable {
    public let imagesetURL: URL
    public let contentsJSONURL: URL
    public let pdfURL: URL
    public let generatedFiles: [URL]

    public init(imagesetURL: URL, contentsJSONURL: URL, pdfURL: URL, generatedFiles: [URL]) {
        self.imagesetURL = imagesetURL
        self.contentsJSONURL = contentsJSONURL
        self.pdfURL = pdfURL
        self.generatedFiles = generatedFiles
    }
}

/// End-to-end Apple icon compiler bridging `IconProject` to:
/// - Native macOS 26/27 `.icon` bundles (`AppleIconBundleCodec`)
/// - Compiled `Assets.car` via `xcrun actool`
/// - OS Liquid Glass previews via Apple's `Icon Composer.app/.../ictool` (with graceful fallback)
/// - Legacy macOS `.icns` via `iconutil -c icns` using the calibrated `824×824`-in-`1024×1024` squircle
/// - Multi-platform `AppIcon.appiconset` (`Contents.json` + PNGs)
public enum AppleIconCompiler {
    /// Standard locations for Apple's `Icon Composer.app` CLI binary (`ictool`).
    public static let defaultIctoolSearchPaths: [String] = [
        "/Applications/Icon Composer.app/Contents/Executables/ictool",
        "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool",
    ]

    /// Emits a validated native Apple `.icon` bundle (`icon.json` + `Assets/`) to `bundleURL`.
    @discardableResult
    public static func compileIconBundle(
        project: IconProject,
        assets: [String: Data] = [:],
        to bundleURL: URL
    ) throws -> AppleIconBundle {
        let bundle = try AppleIconBundleCodec.makeBundle(from: project, assets: assets)
        try AppleIconBundleCodec.write(bundle, to: bundleURL)
        return bundle
    }

    /// Compiles an `.icon` bundle into `Assets.car` via `xcrun actool` and verifies `Assets.car` is non-empty.
    /// Under `#if FABER_APP_STORE`, subprocess invocation is disabled and `.unavailableInAppSandbox` is thrown.
    @discardableResult
    public static func compileAssetsCar(
        iconBundleURL: URL,
        outputDir: URL,
        appIconName: String = "AppIcon",
        minimumDeploymentTarget: String = "26.0"
    ) throws -> AssetsCarCompileResult {
        #if FABER_APP_STORE
        _ = (iconBundleURL, outputDir, appIconName, minimumDeploymentTarget)
        throw AppleIconCompilerError.unavailableInAppSandbox(tool: "xcrun actool")
        #else
        let fm = FileManager.default
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let partialPlistURL = outputDir.appendingPathComponent("assetcatalog_generated_info.plist", isDirectory: false)
        let args = [
            "actool",
            iconBundleURL.path,
            "--compile", outputDir.path,
            "--platform", "macosx",
            "--minimum-deployment-target", minimumDeploymentTarget,
            "--app-icon", appIconName,
            "--output-partial-info-plist", partialPlistURL.path,
        ]

        let output = try runProcess(executablePath: "/usr/bin/xcrun", arguments: args, toolName: "xcrun actool")
        let assetsCarURL = outputDir.appendingPathComponent("Assets.car", isDirectory: false)
        let size = try verifyNonEmptyFile(at: assetsCarURL)

        return AssetsCarCompileResult(
            assetsCarURL: assetsCarURL,
            partialInfoPlistURL: partialPlistURL,
            fileSize: size,
            stdout: output.stdout,
            stderr: output.stderr
        )
        #endif
    }

    /// Locates Apple's `ictool` executable if installed on this Mac.
    /// Always returns `nil` under `#if FABER_APP_STORE` so sandboxed builds never spawn external CLI tools.
    public static func findIctool(explicitPath: String? = nil) -> URL? {
        #if FABER_APP_STORE
        _ = explicitPath
        return nil
        #else
        let fm = FileManager.default
        if let explicitPath {
            return fm.isExecutableFile(atPath: explicitPath) ? URL(fileURLWithPath: explicitPath) : nil
        }
        for path in defaultIctoolSearchPaths where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
        #endif
    }

    /// Invokes Apple's `Icon Composer.app/.../ictool` to render an authentic OS Liquid Glass preview PNG.
    /// Gracefully falls back to `IconCompositor.renderMacOSDockComposite` if `ictool` is absent or under `#if FABER_APP_STORE`.
    @discardableResult
    public static func renderWithIctool(
        iconBundleURL: URL,
        appearance: IconAppearance = .defaultLight,
        outputPNG: URL,
        width: Int = 1024,
        height: Int = 1024,
        scale: Int = 1,
        tintColor: Double? = nil,
        tintStrength: Double? = nil,
        ictoolPath: String? = nil
    ) throws -> IctoolRenderResult {
        let fm = FileManager.default
        let parentDir = outputPNG.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let rendition = ictoolRendition(for: appearance)

        #if !FABER_APP_STORE
        if let ictoolURL = findIctool(explicitPath: ictoolPath) {
            var args = [
                iconBundleURL.path,
                "--export-image",
                "--output-file", outputPNG.path,
                "--platform", "macOS",
                "--rendition", rendition,
                "--width", String(width),
                "--height", String(height),
                "--scale", String(scale),
            ]
            if appearance == .tinted {
                let effectiveTintColor = tintColor ?? 0.60
                let effectiveTintStrength = tintStrength ?? 0.72
                args.append(contentsOf: ["--tint-color", String(format: "%.3f", effectiveTintColor)])
                args.append(contentsOf: ["--tint-strength", String(format: "%.3f", effectiveTintStrength)])
            }

            _ = try runProcess(executablePath: ictoolURL.path, arguments: args, toolName: "ictool")
            let size = try verifyNonEmptyFile(at: outputPNG)
            return IctoolRenderResult(
                outputPNGURL: outputPNG,
                usedIctool: true,
                rendition: rendition,
                fileSize: size
            )
        }
        #endif

        // Pure-CoreGraphics fallback when Icon Composer.app / ictool is absent or running inside App Sandbox.
        let bundle = try AppleIconBundleCodec.read(from: iconBundleURL)
        let targetPixels = max(1, max(width, height) * max(1, scale))
        let fallbackProject = reconstructProject(from: bundle, canvasSize: targetPixels)
        let rendered = try IconCompositor.renderMacOSDockComposite(
            project: fallbackProject,
            assets: bundle.assets,
            appearance: appearance,
            canvasSize: targetPixels
        )
        let pngBytes = try LayerNormalizer.pngData(from: rendered)
        try pngBytes.write(to: outputPNG, options: .atomic)
        let size = try verifyNonEmptyFile(at: outputPNG)

        return IctoolRenderResult(
            outputPNGURL: outputPNG,
            usedIctool: false,
            rendition: rendition,
            fileSize: size
        )
    }

    /// Builds a legacy macOS `.icns` file using the calibrated `824×824`-in-`1024×1024` continuous squircle composite.
    /// Uses `iconutil -c icns` in direct builds and pure-CoreGraphics PNG-chunk `.icns` encoding under `#if FABER_APP_STORE`.
    @discardableResult
    public static func exportLegacyMacICNS(
        project: IconProject,
        assets: [String: Data] = [:],
        to outputURL: URL,
        appearance: IconAppearance = .defaultLight
    ) throws -> URL {
        let fm = FileManager.default
        let master = try IconCompositor.renderMacOSDockComposite(
            project: project,
            assets: assets,
            appearance: appearance,
            canvasSize: IconCompositor.canonicalCanvasSize
        )

        try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        #if FABER_APP_STORE
        let icnsData = try encodePureCGICNS(master: master)
        try icnsData.write(to: outputURL, options: .atomic)
        #else
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("faber-icns-\(UUID().uuidString)", isDirectory: true)
        let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset", isDirectory: true)
        try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let slots: [(filename: String, pixels: Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024),
        ]

        var cachedResized: [Int: Data] = [:]
        for slot in slots {
            let pngBytes: Data
            if let existing = cachedResized[slot.pixels] {
                pngBytes = existing
            } else {
                let resized = (slot.pixels == master.width)
                    ? master
                    : try IconCompositor.resize(master, to: slot.pixels, opaque: false)
                let encoded = try LayerNormalizer.pngData(from: resized)
                cachedResized[slot.pixels] = encoded
                pngBytes = encoded
            }
            let fileURL = iconsetURL.appendingPathComponent(slot.filename, isDirectory: false)
            try pngBytes.write(to: fileURL, options: .atomic)
        }

        _ = try runProcess(
            executablePath: "/usr/bin/iconutil",
            arguments: ["-c", "icns", iconsetURL.path, "-o", outputURL.path],
            toolName: "iconutil"
        )
        #endif

        _ = try verifyNonEmptyFile(at: outputURL)
        let header = try Data(contentsOf: outputURL, options: .mappedIfSafe).prefix(4)
        guard header == Data("icns".utf8) else {
            throw AppleIconCompilerError.invalidICNSHeader(path: outputURL.path)
        }
        return outputURL
    }

    /// Encodes a standard macOS `.icns` container using pure CoreGraphics PNG chunks (zero subprocesses).
    public static func encodePureCGICNS(master: CGImage) throws -> Data {
        let chunks: [(osType: String, pixels: Int)] = [
            ("icp4", 16),
            ("icp5", 32),
            ("ic11", 32),
            ("ic12", 64),
            ("ic07", 128),
            ("ic13", 256),
            ("ic08", 256),
            ("ic14", 512),
            ("ic09", 512),
            ("ic10", 1024),
        ]

        var cachedPNGs: [Int: Data] = [:]
        var body = Data()

        for chunk in chunks {
            let pngBytes: Data
            if let existing = cachedPNGs[chunk.pixels] {
                pngBytes = existing
            } else {
                let resized = (chunk.pixels == master.width && chunk.pixels == master.height)
                    ? master
                    : try IconCompositor.resize(master, to: chunk.pixels, opaque: false)
                let encoded = try LayerNormalizer.pngData(from: resized)
                cachedPNGs[chunk.pixels] = encoded
                pngBytes = encoded
            }

            let entryLength = UInt32(8 + pngBytes.count).bigEndian
            body.append(contentsOf: chunk.osType.utf8)
            withUnsafeBytes(of: entryLength) { body.append(contentsOf: $0) }
            body.append(pngBytes)
        }

        var container = Data()
        let totalLength = UInt32(8 + body.count).bigEndian
        container.append(contentsOf: "icns".utf8)
        withUnsafeBytes(of: totalLength) { container.append(contentsOf: $0) }
        container.append(body)
        return container
    }

    /// Emits an `AppIcon.appiconset` directory (`Contents.json` + PNGs) for the requested Apple platforms.
    @discardableResult
    public static func exportAppIconSet(
        project: IconProject,
        assets: [String: Data] = [:],
        platforms: [AppleIconPlatform] = AppleIconPlatform.allCases,
        to outputURL: URL,
        appearance: IconAppearance = .defaultLight
    ) throws -> AppIconSetExportResult {
        guard !platforms.isEmpty else {
            throw AppleIconCompilerError.emptyPlatforms
        }

        let fm = FileManager.default
        try fm.createDirectory(at: outputURL, withIntermediateDirectories: true)

        let platformSet = Set(platforms)
        let macMaster: CGImage? = platformSet.contains(.macOS)
            ? try IconCompositor.renderMacOSDockComposite(
                project: project,
                assets: assets,
                appearance: appearance,
                canvasSize: IconCompositor.canonicalCanvasSize
            )
            : nil

        let needsFullBleed = platformSet.contains(.iOS) || platformSet.contains(.iPadOS) || platformSet.contains(.watchOS)
        let fullBleedMaster: CGImage? = needsFullBleed
            ? try IconCompositor.renderFullBleed(
                project: project,
                assets: assets,
                appearance: appearance,
                canvasSize: IconCompositor.canonicalCanvasSize
            )
            : nil

        var entries: [AppIconContentsImage] = []
        var generatedFiles: [URL] = []
        var writtenFilenames: Set<String> = []

        func writeSlot(
            filename: String,
            pixels: Int,
            master: CGImage,
            opaque: Bool,
            entry: AppIconContentsImage
        ) throws {
            entries.append(entry)
            if writtenFilenames.insert(filename).inserted {
                let image = (pixels == master.width)
                    ? master
                    : try IconCompositor.resize(master, to: pixels, opaque: opaque)
                let pngBytes = try LayerNormalizer.pngData(from: image)
                let fileURL = outputURL.appendingPathComponent(filename, isDirectory: false)
                try pngBytes.write(to: fileURL, options: .atomic)
                generatedFiles.append(fileURL)
            }
        }

        if let macMaster {
            let macSlots: [(size: String, scale: String, pixels: Int)] = [
                ("16x16", "1x", 16),
                ("16x16", "2x", 32),
                ("32x32", "1x", 32),
                ("32x32", "2x", 64),
                ("128x128", "1x", 128),
                ("128x128", "2x", 256),
                ("256x256", "1x", 256),
                ("256x256", "2x", 512),
                ("512x512", "1x", 512),
                ("512x512", "2x", 1024),
            ]
            for slot in macSlots {
                let filename = "icon_mac_\(slot.size)@\(slot.scale).png"
                try writeSlot(
                    filename: filename,
                    pixels: slot.pixels,
                    master: macMaster,
                    opaque: false,
                    entry: AppIconContentsImage(
                        filename: filename,
                        idiom: "mac",
                        platform: nil,
                        scale: slot.scale,
                        size: slot.size
                    )
                )
            }
        }

        if platformSet.contains(.iOS), let fullBleedMaster {
            try writeSlot(
                filename: "icon_ios_1024x1024.png",
                pixels: 1024,
                master: fullBleedMaster,
                opaque: true,
                entry: AppIconContentsImage(
                    filename: "icon_ios_1024x1024.png",
                    idiom: "universal",
                    platform: "ios",
                    scale: nil,
                    size: "1024x1024"
                )
            )
            let iosSlots: [(size: String, scale: String, pixels: Int)] = [
                ("20x20", "2x", 40),
                ("20x20", "3x", 60),
                ("29x29", "2x", 58),
                ("29x29", "3x", 87),
                ("40x40", "2x", 80),
                ("40x40", "3x", 120),
                ("60x60", "2x", 120),
                ("60x60", "3x", 180),
            ]
            for slot in iosSlots {
                let filename = "icon_ios_\(slot.size)@\(slot.scale).png"
                try writeSlot(
                    filename: filename,
                    pixels: slot.pixels,
                    master: fullBleedMaster,
                    opaque: true,
                    entry: AppIconContentsImage(
                        filename: filename,
                        idiom: "iphone",
                        platform: nil,
                        scale: slot.scale,
                        size: slot.size
                    )
                )
            }
        }

        if platformSet.contains(.iPadOS), let fullBleedMaster {
            let ipadSlots: [(size: String, scale: String, pixels: Int)] = [
                ("20x20", "1x", 20),
                ("20x20", "2x", 40),
                ("29x29", "1x", 29),
                ("29x29", "2x", 58),
                ("40x40", "1x", 40),
                ("40x40", "2x", 80),
                ("76x76", "1x", 76),
                ("76x76", "2x", 152),
                ("83.5x83.5", "2x", 167),
            ]
            for slot in ipadSlots {
                let filename = "icon_ipad_\(slot.size)@\(slot.scale).png"
                try writeSlot(
                    filename: filename,
                    pixels: slot.pixels,
                    master: fullBleedMaster,
                    opaque: true,
                    entry: AppIconContentsImage(
                        filename: filename,
                        idiom: "ipad",
                        platform: nil,
                        scale: slot.scale,
                        size: slot.size
                    )
                )
            }
        }

        if platformSet.contains(.watchOS), let fullBleedMaster {
            try writeSlot(
                filename: "icon_watchos_1024x1024.png",
                pixels: 1024,
                master: fullBleedMaster,
                opaque: true,
                entry: AppIconContentsImage(
                    filename: "icon_watchos_1024x1024.png",
                    idiom: "universal",
                    platform: "watchos",
                    scale: nil,
                    size: "1024x1024"
                )
            )
        }

        let contents = AppIconContents(
            images: entries,
            info: AppIconContentsInfo(author: "faber", version: 1)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let jsonData = try encoder.encode(contents)
        let contentsURL = outputURL.appendingPathComponent("Contents.json", isDirectory: false)
        try jsonData.write(to: contentsURL, options: .atomic)

        return AppIconSetExportResult(
            appIconSetURL: outputURL,
            contentsJSONURL: contentsURL,
            generatedFiles: generatedFiles
        )
    }

    /// Emits a macOS `MenuBarIcon.imageset` directory containing `@1x` (`18×18`), `@2x` (`36×36`), `@3x` (`54×54`)
    /// PNGs, an `18×18pt` vector-wrapped PDF (`MenuBarIconTemplate.pdf`), and `Contents.json` with
    /// `"template-rendering-intent": "template"` (or `"original"` for full-color tray mode).
    @discardableResult
    public static func exportMenuBarTemplateSet(
        project: IconProject,
        assets: [String: Data] = [:],
        to imagesetURL: URL
    ) throws -> MenuBarTemplateSetExportResult {
        let fm = FileManager.default
        try fm.createDirectory(at: imagesetURL, withIntermediateDirectories: true)

        let slots: [(filename: String, scale: String, pixels: Int)] = [
            ("MenuBarIconTemplate.png", "1x", 18),
            ("MenuBarIconTemplate@2x.png", "2x", 36),
            ("MenuBarIconTemplate@3x.png", "3x", 54),
        ]

        var generatedFiles: [URL] = []
        var imageEntries: [MenuBarContentsImage] = []

        for slot in slots {
            let rendered = try TrayIconRenderer.renderTrayImage(
                project: project,
                assets: assets,
                size: slot.pixels,
                tintColor: TrayIconRenderer.blackTint
            )
            let pngData = try LayerNormalizer.pngData(from: rendered)
            let fileURL = imagesetURL.appendingPathComponent(slot.filename, isDirectory: false)
            try pngData.write(to: fileURL, options: .atomic)
            generatedFiles.append(fileURL)
            imageEntries.append(MenuBarContentsImage(filename: slot.filename, idiom: "mac", scale: slot.scale))
        }

        // Vector PDF at 18×18pt backed by crisp @3x (54px) master
        let pdfSource = try TrayIconRenderer.renderTrayImage(
            project: project,
            assets: assets,
            size: 54,
            tintColor: TrayIconRenderer.blackTint
        )
        let pdfData = try TrayIconRenderer.encodeTemplatePDF(image: pdfSource, pointSize: 18.0)
        let pdfURL = imagesetURL.appendingPathComponent("MenuBarIconTemplate.pdf", isDirectory: false)
        try pdfData.write(to: pdfURL, options: .atomic)
        generatedFiles.append(pdfURL)

        let renderingIntent = (project.trayIcon.renderingMode == .templateMonochrome) ? "template" : "original"
        let contents = MenuBarImagesetContents(
            images: imageEntries,
            info: AppIconContentsInfo(author: "faber", version: 1),
            properties: MenuBarImagesetProperties(templateRenderingIntent: renderingIntent)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let jsonData = try encoder.encode(contents)
        let contentsURL = imagesetURL.appendingPathComponent("Contents.json", isDirectory: false)
        try jsonData.write(to: contentsURL, options: .atomic)

        return MenuBarTemplateSetExportResult(
            imagesetURL: imagesetURL,
            contentsJSONURL: contentsURL,
            pdfURL: pdfURL,
            generatedFiles: generatedFiles
        )
    }

    // MARK: - Internal Helpers

    private static func ictoolRendition(for appearance: IconAppearance) -> String {
        switch appearance {
        case .defaultLight: return "Default"
        case .dark: return "Dark"
        case .clear: return "ClearLight"
        case .tinted: return "TintedDark"
        }
    }

    private static func reconstructProject(from bundle: AppleIconBundle, canvasSize: Int) -> IconProject {
        AppleIconBundleCodec.reconstructProject(from: bundle, name: "FallbackIcon", canvasSize: canvasSize)
    }

    #if !FABER_APP_STORE
    private struct ProcessOutput {
        let stdout: String
        let stderr: String
    }

    private static func runProcess(
        executablePath: String,
        arguments: [String],
        toolName: String
    ) throws -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        // Drain stdout and stderr concurrently to prevent pipe buffer deadlocks.
        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.wait()
        process.waitUntilExit()

        let stdout = String(data: stdoutBox.data, encoding: .utf8) ?? ""
        let stderr = String(data: stderrBox.data, encoding: .utf8) ?? ""

        guard process.terminationStatus == 0 else {
            throw AppleIconCompilerError.processFailed(
                tool: toolName,
                exitCode: process.terminationStatus,
                stderr: stderr.isEmpty ? stdout : stderr
            )
        }
        return ProcessOutput(stdout: stdout, stderr: stderr)
    }
    #endif

    private static func verifyNonEmptyFile(at url: URL) throws -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw AppleIconCompilerError.missingOutput(path: url.path)
        }
        let attrs = try fm.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else {
            throw AppleIconCompilerError.emptyOutput(path: url.path)
        }
        return size
    }
}

// MARK: - AppIcon.appiconset Contents.json Schema

private struct AppIconContents: Codable {
    let images: [AppIconContentsImage]
    let info: AppIconContentsInfo
}

private struct AppIconContentsImage: Codable {
    let filename: String
    let idiom: String
    let platform: String?
    let scale: String?
    let size: String
}

private struct AppIconContentsInfo: Codable {
    let author: String
    let version: Int
}

// MARK: - MenuBarIcon.imageset Contents.json Schema

private struct MenuBarImagesetContents: Codable {
    let images: [MenuBarContentsImage]
    let info: AppIconContentsInfo
    let properties: MenuBarImagesetProperties
}

private struct MenuBarContentsImage: Codable {
    let filename: String
    let idiom: String
    let scale: String
}

private struct MenuBarImagesetProperties: Codable {
    let templateRenderingIntent: String

    enum CodingKeys: String, CodingKey {
        case templateRenderingIntent = "template-rendering-intent"
    }
}
