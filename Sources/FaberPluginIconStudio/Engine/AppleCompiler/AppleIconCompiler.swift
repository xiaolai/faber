import CryptoKit
import FaberRust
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
    case missingOutput(path: String)
    case emptyOutput(path: String)
    case invalidICNSHeader(path: String)
    case emptyPlatforms

    public var errorDescription: String? {
        switch self {
        case .processFailed(let tool, let exitCode, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(tool) exited with status \(exitCode)\(detail.isEmpty ? "" : ": \(detail)")."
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

    /// Returns the content-hash cache root for compiled Apple icon artifacts.
    public static func iconCacheDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["FABER_ICON_CACHE_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/com.lixiaolai.faber/icon-cache", isDirectory: true)
    }

    /// Computes a deterministic SHA-256 digest covering every file in an `.icon` bundle
    /// (sorted relative path + contents) plus caller-supplied compiler option strings.
    public static func bundleContentDigest(iconBundleURL: URL, salt: [String]) throws -> String {
        let fm = FileManager.default
        let root = iconBundleURL.standardizedFileURL.resolvingSymlinksInPath()
        var hasher = SHA256()
        for entry in salt {
            hasher.update(data: Data(entry.utf8))
            hasher.update(data: Data([0]))
        }
        let rootPath = root.path
        var files: [URL] = []
        if let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    files.append(url)
                }
            }
        }
        for url in files.sorted(by: { $0.path < $1.path }) {
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            let rel = full.hasPrefix(rootPath + "/") ? String(full.dropFirst(rootPath.count + 1)) : url.lastPathComponent
            hasher.update(data: Data(rel.utf8))
            hasher.update(data: Data([0]))
            if let bytes = try? Data(contentsOf: url) {
                hasher.update(data: bytes)
            }
            hasher.update(data: Data([0xFF]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static let actoolStampLock = NSLock()
    private nonisolated(unsafe) static var cachedActoolStamp: (key: String, value: String)?

    /// Captures the active Xcode / `actool` version identity (honoring `DEVELOPER_DIR` and `xcode-select`),
    /// instead of only the `/usr/bin/xcrun` shim binary.
    private static func actoolToolchainStamp() -> String {
        let devDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? ""
        actoolStampLock.lock()
        if let cached = cachedActoolStamp, cached.key == devDir {
            actoolStampLock.unlock()
            return cached.value
        }
        actoolStampLock.unlock()
        let selected = (try? runProcess(executablePath: "/usr/bin/xcode-select", arguments: ["-p"], toolName: "xcode-select"))?.stdout
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        let version = (try? runProcess(executablePath: "/usr/bin/xcrun", arguments: ["actool", "--version"], toolName: "xcrun actool --version"))?.stdout
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
        let stamp = "dev=\(devDir)|sel=\(selected)|ver=\(version)"
        actoolStampLock.lock()
        cachedActoolStamp = (devDir, stamp)
        actoolStampLock.unlock()
        return stamp
    }

    private static func executableStamp(at path: String) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return "missing" }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(path):\(size):\(Int64(mtime))"
    }

    /// Compiles an `.icon` bundle into `Assets.car` via `xcrun actool` (with content-hash caching of ALL
    /// output files produced by `actool`) and verifies `Assets.car` is non-empty.
    @discardableResult
    public static func compileAssetsCar(
        iconBundleURL: URL,
        outputDir: URL,
        appIconName: String = "AppIcon",
        minimumDeploymentTarget: String = "26.0"
    ) throws -> AssetsCarCompileResult {
        let fm = FileManager.default
        try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let assetsCarURL = outputDir.appendingPathComponent("Assets.car", isDirectory: false)
        let partialPlistURL = outputDir.appendingPathComponent("assetcatalog_generated_info.plist", isDirectory: false)

        let cacheKey = try? bundleContentDigest(
            iconBundleURL: iconBundleURL,
            salt: ["actool-v2", appIconName, minimumDeploymentTarget, actoolToolchainStamp()]
        )
        let cacheEntryDir = cacheKey.map { iconCacheDirectory().appendingPathComponent("actool-\($0)", isDirectory: true) }
        if let cacheEntryDir {
            let manifestURL = cacheEntryDir.appendingPathComponent("manifest.json")
            if let manifestData = try? Data(contentsOf: manifestURL),
               let fileNames = try? JSONDecoder().decode([String].self, from: manifestData),
               fileNames.contains("Assets.car"),
               fileNames.contains("assetcatalog_generated_info.plist"),
               fileNames.allSatisfy({ !$0.contains("/") && !$0.contains("..") && fm.fileExists(atPath: cacheEntryDir.appendingPathComponent($0).path) }),
               let carSize = try? verifyNonEmptyFile(at: cacheEntryDir.appendingPathComponent("Assets.car")) {
                for name in fileNames {
                    let dst = outputDir.appendingPathComponent(name, isDirectory: false)
                    let src = cacheEntryDir.appendingPathComponent(name, isDirectory: false)
                    try? fm.removeItem(at: dst)
                    try fm.copyItem(at: src, to: dst)
                }
                return AssetsCarCompileResult(
                    assetsCarURL: assetsCarURL,
                    partialInfoPlistURL: partialPlistURL,
                    fileSize: carSize,
                    stdout: "cache-hit",
                    stderr: ""
                )
            }
        }

        // Compile into a clean staging directory so we cache every output file produced by actool
        // (e.g. Assets.car, partial plist, companion .icns) without picking up unrelated files in outputDir.
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("faber-actool-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let stagedPlistURL = stagingDir.appendingPathComponent("assetcatalog_generated_info.plist", isDirectory: false)
        let args = [
            "actool",
            iconBundleURL.path,
            "--compile", stagingDir.path,
            "--platform", "macosx",
            "--minimum-deployment-target", minimumDeploymentTarget,
            "--app-icon", appIconName,
            "--output-partial-info-plist", stagedPlistURL.path,
        ]

        let output = try runProcess(executablePath: "/usr/bin/xcrun", arguments: args, toolName: "xcrun actool")
        let stagedCarURL = stagingDir.appendingPathComponent("Assets.car", isDirectory: false)
        let size = try verifyNonEmptyFile(at: stagedCarURL)

        let producedFiles = ((try? fm.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: [.isRegularFileKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map(\.lastPathComponent)
            .sorted()

        for name in producedFiles {
            let dst = outputDir.appendingPathComponent(name, isDirectory: false)
            let src = stagingDir.appendingPathComponent(name, isDirectory: false)
            try? fm.removeItem(at: dst)
            try fm.copyItem(at: src, to: dst)
        }

        if let cacheEntryDir, let manifestBytes = try? JSONEncoder().encode(producedFiles) {
            try? fm.createDirectory(at: cacheEntryDir, withIntermediateDirectories: true)
            for name in producedFiles {
                let src = stagingDir.appendingPathComponent(name, isDirectory: false)
                let tmp = cacheEntryDir.appendingPathComponent(".tmp-\(UUID().uuidString)-\(name)")
                let final = cacheEntryDir.appendingPathComponent(name, isDirectory: false)
                do {
                    try fm.copyItem(at: src, to: tmp)
                    if Darwin.rename(tmp.path, final.path) != 0 { try? fm.removeItem(at: tmp) }
                } catch {
                    try? fm.removeItem(at: tmp)
                }
            }
            let tmpManifest = cacheEntryDir.appendingPathComponent(".tmp-\(UUID().uuidString)-manifest.json")
            let finalManifest = cacheEntryDir.appendingPathComponent("manifest.json")
            if (try? manifestBytes.write(to: tmpManifest, options: .atomic)) != nil {
                if Darwin.rename(tmpManifest.path, finalManifest.path) != 0 { try? fm.removeItem(at: tmpManifest) }
            }
        }

        return AssetsCarCompileResult(
            assetsCarURL: assetsCarURL,
            partialInfoPlistURL: partialPlistURL,
            fileSize: size,
            stdout: output.stdout,
            stderr: output.stderr
        )
    }

    /// Locates Apple's `ictool` executable if installed on this Mac.
    public static func findIctool(explicitPath: String? = nil) -> URL? {
        let fm = FileManager.default
        if let explicitPath {
            return fm.isExecutableFile(atPath: explicitPath) ? URL(fileURLWithPath: explicitPath) : nil
        }
        for path in defaultIctoolSearchPaths where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// Invokes Apple's `Icon Composer.app/.../ictool` to render an authentic OS Liquid Glass preview PNG.
    /// Gracefully falls back to `IconCompositor.renderMacOSDockComposite` if `ictool` is absent.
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

        let executable = findIctool(explicitPath: ictoolPath)
        let compiler = faber_icon_compiler_v1(executable != nil, appearance == .tinted)
        let effectiveTintColor = tintColor ?? faber_icon_tint_v1(false)
        let effectiveTintStrength = tintStrength ?? faber_icon_tint_v1(true)
        if compiler != 0, let ictoolURL = executable {
            let cacheKey = try? bundleContentDigest(
                iconBundleURL: iconBundleURL,
                salt: [
                    "ictool-v1",
                    rendition,
                    "\(width)x\(height)@\(scale)",
                    compiler == 2 ? String(format: "%.3f:%.3f", effectiveTintColor, effectiveTintStrength) : "notint",
                    executableStamp(at: ictoolURL.path),
                ]
            )
            let cachedPNG = cacheKey.map { iconCacheDirectory().appendingPathComponent("ictool-\($0).png") }
            if let cachedPNG, let cachedSize = try? verifyNonEmptyFile(at: cachedPNG) {
                try? fm.removeItem(at: outputPNG)
                try fm.copyItem(at: cachedPNG, to: outputPNG)
                return IctoolRenderResult(
                    outputPNGURL: outputPNG,
                    usedIctool: true,
                    rendition: rendition,
                    fileSize: cachedSize
                )
            }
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
            if compiler == 2 {
                args.append(contentsOf: ["--tint-color", String(format: "%.3f", effectiveTintColor)])
                args.append(contentsOf: ["--tint-strength", String(format: "%.3f", effectiveTintStrength)])
            }

            _ = try runProcess(executablePath: ictoolURL.path, arguments: args, toolName: "ictool")
            let size = try verifyNonEmptyFile(at: outputPNG)
            if let cachedPNG {
                try? fm.createDirectory(at: cachedPNG.deletingLastPathComponent(), withIntermediateDirectories: true)
                let tmp = cachedPNG.deletingLastPathComponent().appendingPathComponent(".tmp-\(UUID().uuidString).png")
                do {
                    try fm.copyItem(at: outputPNG, to: tmp)
                    if Darwin.rename(tmp.path, cachedPNG.path) != 0 { try? fm.removeItem(at: tmp) }
                } catch {
                    try? fm.removeItem(at: tmp)
                }
            }
            return IctoolRenderResult(
                outputPNGURL: outputPNG,
                usedIctool: true,
                rendition: rendition,
                fileSize: size
            )
        }

        // Pure-CoreGraphics fallback when Icon Composer.app / ictool is absent or running inside App Sandbox.
        let bundle = try AppleIconBundleCodec.read(from: iconBundleURL)
        let targetPixels = faber_icon_apple_pixels_v1(Int64(width), Int64(height), Int64(scale))
        guard targetPixels > 0 else { throw IconCompositorError.invalidCanvasSize(max(width, height)) }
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
    /// Uses `iconutil -c icns`.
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

        let tempRoot = fm.temporaryDirectory.appendingPathComponent("faber-icns-\(UUID().uuidString)", isDirectory: true)
        let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset", isDirectory: true)
        try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let slots = IconRenditions.mac.slots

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

        _ = try verifyNonEmptyFile(at: outputURL)
        let header = try Data(contentsOf: outputURL, options: .mappedIfSafe).prefix(4)
        guard header == Data("icns".utf8) else {
            throw AppleIconCompilerError.invalidICNSHeader(path: outputURL.path)
        }
        return outputURL
    }

    /// Encodes a standard macOS `.icns` container using pure CoreGraphics PNG chunks (zero subprocesses).
    public static func encodePureCGICNS(master: CGImage) throws -> Data {
        let chunks = IconRenditions.mac.slots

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

        let needsFullBleed = faber_icon_master_v1(platformSet.contains(.iOS), platformSet.contains(.iPadOS), platformSet.contains(.watchOS))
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

        let families: [(AppleIconPlatform, UInt8)] = [(.macOS, 1), (.iOS, 2), (.iPadOS, 3), (.watchOS, 4)]
        for (platform, family) in families where platformSet.contains(platform) {
            var index = 0
            while true {
                let slot = faber_icon_apple_slot_v1(family, index)
                guard slot.pixels > 0 else { break }
                index += 1
                let size = String(cString: slot.label)
                let scale = slot.scale == 0 ? nil : "\(slot.scale)x"
                let os = String(cString: slot.platform)
                let suffix = scale.map { "@" + $0 } ?? ""
                let filename = "icon_\(String(cString: slot.prefix))_\(size)\(suffix).png"
                guard let master = slot.opaque ? fullBleedMaster : macMaster else {
                    throw AppleIconCompilerError.emptyPlatforms
                }
                try writeSlot(
                    filename: filename,
                    pixels: Int(slot.pixels),
                    master: master,
                    opaque: slot.opaque,
                    entry: AppIconContentsImage(
                        filename: filename, idiom: String(cString: slot.idiom),
                        platform: os.isEmpty ? nil : os, scale: scale, size: size
                    )
                )
            }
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

        let slots = IconRenditions.menu.slots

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
            size: slots[slots.count - 1].pixels,
            tintColor: TrayIconRenderer.blackTint
        )
        let pdfData = try TrayIconRenderer.encodeTemplatePDF(image: pdfSource, pointSize: Double(slots[0].pixels))
        let pdfURL = imagesetURL.appendingPathComponent("MenuBarIconTemplate.pdf", isDirectory: false)
        try pdfData.write(to: pdfURL, options: .atomic)
        generatedFiles.append(pdfURL)

        let renderingIntent = String(cString: faber_icon_apple_label_v1(project.trayIcon.renderingMode == .templateMonochrome ? 4 : 5))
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
        let id: UInt8 = switch appearance {
        case .defaultLight: 0
        case .dark: 1
        case .clear: 2
        case .tinted: 3
        }
        return String(cString: faber_icon_apple_label_v1(id))
    }

    private static func reconstructProject(from bundle: AppleIconBundle, canvasSize: Int) -> IconProject {
        AppleIconBundleCodec.reconstructProject(from: bundle, name: "FallbackIcon", canvasSize: canvasSize)
    }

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
        defer {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
        }

        try process.run()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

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
