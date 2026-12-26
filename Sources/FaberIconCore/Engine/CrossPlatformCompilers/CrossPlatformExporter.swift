import FaberCore
import FaberRust
import CoreGraphics
import Foundation

/// Cross-platform export targets supported by `CrossPlatformExporter`.
public enum ExportTarget: String, Codable, CaseIterable, Sendable, Hashable {
    case android
    case windows
    case linux
    case harmony
    case web

    /// Maps to the shared `PlatformTarget` enum in `FaberCore`.
    public var platformTarget: PlatformTarget {
        switch self {
        case .android: return .android
        case .windows: return .windows
        case .linux: return .linux
        case .harmony: return .harmony
        case .web: return .web
        }
    }

    /// Creates an `ExportTarget` from a `PlatformTarget`, returning `nil` for `.apple`.
    public init?(platformTarget: PlatformTarget) {
        switch platformTarget {
        case .apple: return nil
        case .android: self = .android
        case .windows: self = .windows
        case .linux: self = .linux
        case .harmony: self = .harmony
        case .web: self = .web
        }
    }
}

/// Summary report emitted by each cross-platform compiler.
public struct ExportReport: Codable, Equatable, Sendable {
    public var target: ExportTarget
    public var outputDirectory: URL
    /// Relative paths (POSIX `/` separated) of every generated file, sorted lexicographically.
    public var generatedFiles: [String]
    public var totalBytes: Int
    public var warnings: [String]

    public init(
        target: ExportTarget,
        outputDirectory: URL,
        generatedFiles: [String],
        totalBytes: Int,
        warnings: [String] = []
    ) {
        self.target = target
        self.outputDirectory = outputDirectory
        self.generatedFiles = generatedFiles.sorted()
        self.totalBytes = totalBytes
        self.warnings = warnings
    }
}

/// Errors thrown during cross-platform icon compilation and encoding.
public enum CrossPlatformExporterError: Error, Equatable, LocalizedError, Sendable {
    case invalidDimensions(width: Int, height: Int)
    case invalidAppIdentifier(String)
    case emptyICOFrames
    case invalidICOFrameSize(width: Int, height: Int)
    case icoFrameTooLarge(Int)
    case contextCreationFailed
    case imageCreationFailed
    case missingAsset(String)
    case manifestEncodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDimensions(let width, let height):
            return "Target image dimensions must be positive (got \(width)x\(height))."
        case .invalidAppIdentifier(let id):
            return "Invalid application identifier '\(id)'."
        case .emptyICOFrames:
            return "Cannot encode a Windows .ico file with zero image frames."
        case .invalidICOFrameSize(let width, let height):
            return "ICO frames must be square and between 1x1 and 256x256 (got \(width)x\(height))."
        case .icoFrameTooLarge(let byteCount):
            return "ICO frame PNG payload exceeds UInt32 size limit (\(byteCount) bytes)."
        case .contextCreationFailed:
            return "Failed to allocate CoreGraphics bitmap context."
        case .imageCreationFailed:
            return "Failed to materialize CGImage from CoreGraphics context."
        case .missingAsset(let path):
            return "Required icon asset not found at '\(path)'."
        case .manifestEncodingFailed(let detail):
            return "Failed to encode platform manifest: \(detail)"
        }
    }
}

/// Resolved raster icon inputs passed into cross-platform compilers.
public struct IconExportSource: @unchecked Sendable {
    public var appName: String
    public var appId: String
    /// Foreground artwork on a transparent canvas (`CGImageAlphaInfo.premultipliedLast`).
    public var foreground: CGImage
    /// Optional per-platform rendered foreground overrides keyed by `PlatformTarget`.
    public var foregroundByTarget: [PlatformTarget: CGImage]
    /// When `true`, compilers preserve `foreground`'s exact canvas-relative scale/offset
    /// instead of applying safe-zone auto-trimming, ensuring 1:1 WYSIWYG parity with explicit
    /// `platformTransforms` overrides (while `trayIcon` stays bound to base `foreground`).
    public var preserveForegroundTransform: Bool
    /// Full-bleed opaque background artwork (`CGImageAlphaInfo.noneSkipLast`).
    public var background: CGImage
    /// Optional Dark-mode full-bleed opaque background artwork for adaptive exports (e.g. `favicon.svg`).
    public var darkBackground: CGImage?
    /// Foreground scale factor relative to the full canvas (`0.0...1.5`, default `0.78`).
    public var foregroundScale: Double
    /// Web manifest theme color (hex string, e.g. `"#0F172A"`).
    public var themeColorHex: String
    /// Web manifest background color (hex string, e.g. `"#FFFFFF"`).
    public var backgroundColorHex: String
    /// Optional resolved tray/menu-bar source image (auto-derived from foreground when `nil`).
    public var trayIcon: CGImage?
    /// Tray/menu-bar rendering configuration.
    public var traySpec: TrayIconSpec
    /// Per-platform background plate overrides (defaults to empty = official OS HIG per platform).
    public var platformBackgroundStyles: [PlatformTarget: PlatformBackgroundStyle]

    public init(
        appName: String,
        appId: String,
        foreground: CGImage,
        background: CGImage,
        darkBackground: CGImage? = nil,
        foregroundScale: Double = 0.78,
        themeColorHex: String = "#FFFFFF",
        backgroundColorHex: String = "#FFFFFF",
        trayIcon: CGImage? = nil,
        traySpec: TrayIconSpec = .default,
        platformBackgroundStyles: [PlatformTarget: PlatformBackgroundStyle] = [:],
        foregroundByTarget: [PlatformTarget: CGImage] = [:],
        preserveForegroundTransform: Bool = false
    ) {
        self.appName = appName
        self.appId = appId
        self.foreground = foreground
        self.foregroundByTarget = foregroundByTarget
        self.preserveForegroundTransform = preserveForegroundTransform
        self.background = background
        self.darkBackground = darkBackground
        self.foregroundScale = foregroundScale
        self.themeColorHex = themeColorHex
        self.backgroundColorHex = backgroundColorHex
        self.trayIcon = trayIcon
        self.traySpec = traySpec
        self.platformBackgroundStyles = platformBackgroundStyles
    }

    /// Resolves an `IconProject` (and optional pre-validated `assets` map or `Assets/` directory) into an `IconExportSource`.
    public init(
        project: IconProject,
        assetsDirectory: URL? = nil,
        assets: [String: Data]? = nil,
        canvasSize: Int = IconProject.defaultCanvasSize,
        resolveTrayAsset: Bool = true
    ) throws {
        guard faber_icon_layer_v1(1, 1, Int64(canvasSize), false).error == 0 else {
            throw CrossPlatformExporterError.invalidDimensions(width: canvasSize, height: canvasSize)
        }
        let loadAsset: (String) throws -> Data = { assetPath in
            if let preloaded = assets?[assetPath] {
                return preloaded
            }
            guard let assetsDir = assetsDirectory else {
                throw CrossPlatformExporterError.missingAsset(assetPath)
            }
            guard AppleIconBundleCodec.isSafeAssetName(assetPath) else {
                throw SafeFileIOError.unsafePath(assetPath)
            }
            do {
                return try SafeFileIO.readRegularFile(relativePath: assetPath, under: assetsDir)
            } catch let error as SafeFileIOError {
                if case .ioFailed = error {
                    throw CrossPlatformExporterError.missingAsset(assetPath)
                }
                throw error
            }
        }

        let resolveBackground: (BackgroundSpec, BackgroundTextureSpec?) throws -> CGImage = { style, texture in
            var bgAssets: [String: Data] = [:]
            if case .fullBleedImage(let assetPath) = style {
                bgAssets[assetPath] = try loadAsset(assetPath)
            }
            if let texture, texture.kind == .customImage, let assetPath = texture.assetPath {
                bgAssets[assetPath] = try loadAsset(assetPath)
            }
            return try MaterialPresets.renderBackground(
                spec: style,
                texture: texture,
                assets: bgAssets,
                canvasSize: canvasSize
            )
        }

        let resolvedBackground = try resolveBackground(project.background, project.backgroundTexture)
        let resolvedDarkBackground: CGImage?
        let dark = project.appearanceBackgrounds[.dark]
        let darkTexture = project.effectiveBackgroundTexture(for: .dark)
        if faber_icon_variant_v1(0, dark != nil, false) == 1, let darkStyle = dark {
            resolvedDarkBackground = try resolveBackground(darkStyle, darkTexture)
        } else if darkTexture != nil {
            resolvedDarkBackground = try resolveBackground(.solid(.obsidianBase), darkTexture)
        } else {
            resolvedDarkBackground = try? MaterialPresets.generateSolidImage(
                color: .obsidianBase,
                canvasSize: canvasSize
            )
        }

        let resolvedForeground = try CrossPlatformImageCodec.renderForegroundStack(
            layers: project.foregroundLayers,
            assetsDirectory: assetsDirectory,
            assets: assets,
            canvasSize: canvasSize
        )

        // Render per-platform foreground overrides once per distinct resolved transform signature.
        var foregroundByTarget: [PlatformTarget: CGImage] = [:]
        var signatureCache: [String: CGImage] = [:]
        for target in PlatformTarget.allCases {
            guard project.foregroundLayers.contains(where: { $0.hasPlatformTransformOverride(for: target) }) else {
                continue
            }
            let resolvedLayers = project.foregroundLayers.map { $0.resolved(for: target) }
            let signature = resolvedLayers.map {
                "\($0.id.uuidString):\($0.scale):\($0.offsetX):\($0.offsetY):\($0.rotationDegrees):\($0.opacity)"
            }.joined(separator: "|")
            if let cached = signatureCache[signature] {
                foregroundByTarget[target] = cached
            } else {
                let rendered = try CrossPlatformImageCodec.renderForegroundStack(
                    layers: resolvedLayers,
                    assetsDirectory: assetsDirectory,
                    assets: assets,
                    canvasSize: canvasSize
                )
                signatureCache[signature] = rendered
                foregroundByTarget[target] = rendered
            }
        }

        let bgHex = CrossPlatformImageCodec.hexString(for: project.background.fallbackFillColor)
        let derivedAppId = try IconExportWorkflow.appID(bundle: project.bundleIdentifier, name: project.name)

        let resolvedTraySource: CGImage?
        let tray = TrayIconRenderer.trayAsset(project.trayIcon.source, resolve: resolveTrayAsset)
        if let path = tray.path {
            resolvedTraySource = try LayerNormalizer.cgImage(from: loadAsset(path))
        } else {
            resolvedTraySource = tray.useForeground ? resolvedForeground : nil
        }

        self.init(
            appName: project.name,
            appId: derivedAppId,
            foreground: resolvedForeground,
            background: resolvedBackground,
            darkBackground: resolvedDarkBackground,
            foregroundScale: 1.0,
            themeColorHex: bgHex,
            backgroundColorHex: bgHex,
            trayIcon: resolvedTraySource,
            traySpec: project.trayIcon,
            platformBackgroundStyles: project.platformBackgroundStyles,
            foregroundByTarget: foregroundByTarget,
            preserveForegroundTransform: false
        )
    }

    /// Returns a copy substituting `foreground` for `target` (preserving `trayIcon` on base foreground).
    public func withForeground(for target: PlatformTarget) -> IconExportSource {
        guard let overrideFG = foregroundByTarget[target] else { return self }
        var copy = self
        copy.foreground = overrideFG
        copy.preserveForegroundTransform = true
        return copy
    }

    /// Resolves whether `target` should bake an opaque background plate (`true`) or render as a
    /// freeform transparent-background foreground subject (`false`).
    public func usesBackgroundPlate(for target: PlatformTarget) -> Bool {
        IconPolicy.plate(for: target, style: platformBackgroundStyles[target] ?? .osDefault)
    }

    /// Produces a flattened opaque square `CGImage` at the requested pixel dimension.
    public func flattenedImage(size: Int) throws -> CGImage {
        try CrossPlatformImageCodec.composite(
            background: background,
            foreground: foreground,
            size: size,
            foregroundScale: foregroundScale,
            opaque: true
        )
    }

    /// Produces a dark-mode flattened opaque square `CGImage` using `darkBackground` (or obsidian fallback).
    public func darkFlattenedImage(size: Int) throws -> CGImage {
        let darkBG: CGImage
        if let existing = darkBackground {
            darkBG = existing
        } else {
            darkBG = try MaterialPresets.generateSolidImage(color: .obsidianBase, canvasSize: max(size, 64))
        }
        return try CrossPlatformImageCodec.composite(
            background: darkBG,
            foreground: foreground,
            size: size,
            foregroundScale: foregroundScale,
            opaque: true
        )
    }

    /// Returns the tight ink-trimmed foreground `CGImage` and its `OpticalInkMeasurement`,
    /// falling back to the untrimmed `foreground` if completely transparent.
    public func trimmedForeground() -> (image: CGImage, measurement: OpticalInkMeasurement) {
        if let trimmed = OpticalInkMetrics.trimmedImage(foreground) {
            return trimmed
        }
        return (foreground, OpticalInkMetrics.measure(foreground))
    }

    private var selectedTrayArtwork: CGImage {
        if faber_icon_variant_v1(1, trayIcon != nil, false) == 3, let trayIcon { return trayIcon }
        return foreground
    }

    /// Renders a tray/status/symbolic `CGImage` at `size×size` using `trayIcon` (or `foreground` fallback)
    /// and `traySpec`.
    public func resolvedTrayImage(
        size: Int,
        tintColor: SRGBColor = TrayIconRenderer.blackTint
    ) throws -> CGImage {
        let base = selectedTrayArtwork
        return try TrayIconRenderer.renderTrayImage(
            from: base,
            spec: traySpec,
            size: size,
            tintColor: tintColor
        )
    }

    /// Renders a tray/status/symbolic `CGImage` with an accent attention dot at the bottom-right corner.
    public func resolvedAttentionTrayImage(
        size: Int,
        tintColor: SRGBColor = TrayIconRenderer.blackTint,
        dotColor: SRGBColor = TrayIconRenderer.defaultAttentionDotColor
    ) throws -> CGImage {
        let base = selectedTrayArtwork
        return try TrayIconRenderer.renderAttentionTrayImage(
            from: base,
            spec: traySpec,
            size: size,
            tintColor: tintColor,
            dotColor: dotColor
        )
    }

    /// Renders a pure monochrome trimmed-ink silhouette (default `#FFFFFF` pure white) for OS
    /// notification icons and badge overlays (`ic_stat_notify`, `BadgeLogo`, `ic_notification`).
    public func resolvedMonochromeNotificationImage(
        size: Int,
        scale: Double = 0.84,
        tintColor: SRGBColor = TrayIconRenderer.whiteTint
    ) throws -> CGImage {
        let base = selectedTrayArtwork
        var spec = traySpec
        spec.renderingMode = .templateMonochrome
        spec.opticalFit = .trimmedInk
        spec.scale = faber_icon_clamp_v1(2, scale)
        return try TrayIconRenderer.renderTrayImage(
            from: base,
            spec: spec,
            size: size,
            tintColor: tintColor
        )
    }

    /// Renders a trimmed-ink transparent-canvas unplated icon (used for Windows `_altform-unplated`
    /// and `_altform-lightunplated` taskbar icons) preserving full color while eliminating excess padding.
    public func resolvedUnplatedImage(
        size: Int,
        scale: Double = 0.88
    ) throws -> CGImage {
        if preserveForegroundTransform {
            return try CrossPlatformImageCodec.resize(foreground, width: size, height: size, opaque: false)
        }
        var spec = traySpec
        spec.renderingMode = .fullColor
        spec.opticalFit = .trimmedInk
        spec.scale = faber_icon_clamp_v1(2, scale)
        return try TrayIconRenderer.renderTrayImage(
            from: foreground,
            spec: spec,
            size: size
        )
    }

    /// Renders a freeform transparent-background foreground subject icon for OSes whose guidelines
    /// prefer unplated silhouettes (Windows 11 Fluent 2 `app.ico` / MSIX, Linux GNOME Adwaita / Freedesktop `hicolor`).
    /// Falls back to `flattenedImage(size:)` only when the foreground layer contains zero visible ink.
    public func resolvedFreeformImage(
        size: Int,
        scale: Double = 0.88
    ) throws -> CGImage {
        let ink = OpticalInkMetrics.measure(foreground)
        guard faber_icon_variant_v1(2, false, !ink.isEmpty) == 5 else {
            return try flattenedImage(size: size)
        }
        if preserveForegroundTransform {
            return try CrossPlatformImageCodec.resize(foreground, width: size, height: size, opaque: false)
        }
        return try resolvedUnplatedImage(size: size, scale: scale)
    }
}

/// Unified entry point for compiling an `IconExportSource` across one or more non-Apple platforms.
public enum CrossPlatformExporter {
    /// Compiles a single platform target into `outputDirectory`.
    public static func export(
        target: ExportTarget,
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> ExportReport {
        switch target {
        case .android:
            return try AndroidAdaptiveCompiler.compile(source: source, outputDirectory: outputDirectory)
        case .windows:
            return try WindowsIconCompiler.compile(source: source, outputDirectory: outputDirectory)
        case .linux:
            return try LinuxFreedesktopCompiler.compile(source: source, outputDirectory: outputDirectory)
        case .harmony:
            return try HarmonyOSCompiler.compile(source: source, outputDirectory: outputDirectory)
        case .web:
            return try WebPWACompiler.compile(source: source, outputDirectory: outputDirectory)
        }
    }

    /// Compiles multiple platform targets into per-target subdirectories (`<outputDirectory>/<target>/`).
    public static func export(
        targets: [ExportTarget] = ExportTarget.allCases,
        source: IconExportSource,
        outputDirectory: URL
    ) throws -> [ExportReport] {
        var reports: [ExportReport] = []
        reports.reserveCapacity(targets.count)
        for target in targets {
            let targetDir = outputDirectory.appendingPathComponent(target.rawValue, isDirectory: true)
            let report = try export(target: target, source: source, outputDirectory: targetDir)
            reports.append(report)
        }
        return reports
    }
}

/// Pure Foundation + CoreGraphics/ImageIO helpers for PNG/ICO encoding, scaling, compositing, and file writes.
public enum CrossPlatformImageCodec {
    private static var sRGBColorSpace: CGColorSpace {
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }

    /// Encodes a `CGImage` to lossless PNG `Data`.
    public static func encodePNG(_ image: CGImage) throws -> Data {
        try LayerNormalizer.pngData(from: image)
    }

    /// Encodes one or more square `CGImage` frames (`1...256` px) into a valid multi-resolution
    /// Windows `.ico` binary payload embedding PNG frames.
    ///
    /// Layout per Microsoft ICO specification:
    /// - 6-byte `ICONDIR` header (`00 00 01 00` + little-endian frame count)
    /// - `N × 16`-byte `ICONDIRENTRY` directory table (`0` denotes `256` px)
    /// - Concatenated raw PNG frame payloads
    public static func encodeICO(frames: [CGImage]) throws -> Data {
        switch faber_icon_ico_count_v1(frames.count) {
        case 1: throw CrossPlatformExporterError.emptyICOFrames
        case 2: throw CrossPlatformExporterError.icoFrameTooLarge(frames.count)
        default: break
        }

        var entries: [FaberICOFrame] = []
        var payloads: [Data] = []
        for frame in frames {
            guard faber_icon_ico_dimension_v1(frame.width, frame.height) else {
                throw CrossPlatformExporterError.invalidICOFrameSize(width: frame.width, height: frame.height)
            }
            let png = try encodePNG(frame)
            entries.append(FaberICOFrame(side: frame.width, len: png.count))
            payloads.append(png)
        }
        var data = Data(count: 6 + 16 * entries.count)
        let encoded = data.withUnsafeMutableBytes { buffer in
            faber_icon_ico_v1(entries, entries.count, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
        }
        guard encoded else {
            throw CrossPlatformExporterError.icoFrameTooLarge(payloads.reduce(0) { $0 + $1.count })
        }
        for payload in payloads { data.append(payload) }
        return data
    }

    /// Resizes a `CGImage` to exact `(width, height)` pixel dimensions.
    public static func resize(
        _ image: CGImage,
        width: Int,
        height: Int,
        opaque: Bool
    ) throws -> CGImage {
        guard width > 0, height > 0 else {
            throw CrossPlatformExporterError.invalidDimensions(width: width, height: height)
        }

        let bitmapInfo: UInt32 = (opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)
            | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if opaque {
            context.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            context.fill(rect)
        } else {
            context.clear(rect)
        }
        context.interpolationQuality = .high
        context.draw(image, in: rect)

        guard let result = context.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return result
    }

    /// Composites a full-bleed background with a centered, scaled foreground onto a square canvas.
    public static func composite(
        background: CGImage,
        foreground: CGImage,
        size: Int,
        foregroundScale: Double = 1.0,
        opaque: Bool = true
    ) throws -> CGImage {
        guard size > 0 else {
            throw CrossPlatformExporterError.invalidDimensions(width: size, height: size)
        }

        let bitmapInfo: UInt32 = (opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)
            | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }

        let canvas = CGFloat(size)
        let fullRect = CGRect(x: 0, y: 0, width: canvas, height: canvas)
        context.interpolationQuality = .high
        context.draw(background, in: fullRect)

        let drawRect = centeredAspectFitRect(
            sourceWidth: foreground.width,
            sourceHeight: foreground.height,
            canvasSize: canvas,
            scale: foregroundScale
        )
        context.draw(foreground, in: drawRect)

        guard let result = context.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return result
    }

    /// Draws `image` centered and scaled on a transparent `size × size` RGBA canvas.
    public static func renderScaledOnTransparent(
        _ image: CGImage,
        size: Int,
        scale: Double
    ) throws -> CGImage {
        guard size > 0 else {
            throw CrossPlatformExporterError.invalidDimensions(width: size, height: size)
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }

        let canvas = CGFloat(size)
        context.clear(CGRect(x: 0, y: 0, width: canvas, height: canvas))
        context.interpolationQuality = .high

        let drawRect = centeredAspectFitRect(
            sourceWidth: image.width,
            sourceHeight: image.height,
            canvasSize: canvas,
            scale: scale
        )
        context.draw(image, in: drawRect)

        guard let result = context.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return result
    }

    /// Renders a monochrome alpha-tinted silhouette of `image` centered and scaled on a transparent `size × size` canvas.
    ///
    /// Preserves the source alpha channel while replacing all RGB channels with `tintColor`.
    public static func renderMonochromeSilhouette(
        _ image: CGImage,
        size: Int,
        scale: Double,
        tintColor: SRGBColor = SRGBColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
    ) throws -> CGImage {
        let scaled = try renderScaledOnTransparent(image, size: size, scale: scale)

        let bytesPerRow = size * 4
        var pixels = [UInt8](repeating: 0, count: size * bytesPerRow)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        return try pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let context = CGContext(
                      data: baseAddress,
                      width: size,
                      height: size,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: sRGBColorSpace,
                      bitmapInfo: bitmapInfo
                  )
            else {
                throw CrossPlatformExporterError.contextCreationFailed
            }

            let fullRect = CGRect(x: 0, y: 0, width: size, height: size)
            context.clear(fullRect)
            context.draw(scaled, in: fullRect)

            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let mask = FaberTrayMask(w: size, h: size, target: size, threshold: 0,
                                     r: tintColor.red, g: tintColor.green, b: tintColor.blue, mode: 4)
            guard faber_icon_mask_v1(bytes.baseAddress, bytes.count, mask) else {
                throw CrossPlatformExporterError.imageCreationFailed
            }

            guard let result = context.makeImage() else {
                throw CrossPlatformExporterError.imageCreationFailed
            }
            return result
        }
    }

    /// Renders an ordered list of `ForegroundLayer` items (index 0 = frontmost) onto a transparent square canvas.
    public static func renderForegroundStack(
        layers: [ForegroundLayer],
        assetsDirectory: URL?,
        assets: [String: Data]? = nil,
        canvasSize: Int
    ) throws -> CGImage {
        guard faber_icon_layer_v1(1, 1, Int64(canvasSize), false).error == 0 else {
            throw CrossPlatformExporterError.invalidDimensions(width: canvasSize, height: canvasSize)
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CrossPlatformExporterError.contextCreationFailed
        }

        let canvas = CGFloat(canvasSize)
        context.clear(CGRect(x: 0, y: 0, width: canvas, height: canvas))
        context.interpolationQuality = .high

        // Draw back-to-front so index 0 ends up on top.
        for layer in layers.reversed() {
            let data: Data
            if let preloaded = assets?[layer.assetPath] {
                data = preloaded
            } else {
                guard let assetsDir = assetsDirectory else {
                    throw CrossPlatformExporterError.missingAsset(layer.assetPath)
                }
                guard AppleIconBundleCodec.isSafeAssetName(layer.assetPath) else {
                    throw SafeFileIOError.unsafePath(layer.assetPath)
                }
                do {
                    data = try SafeFileIO.readRegularFile(relativePath: layer.assetPath, under: assetsDir)
                } catch let error as SafeFileIOError {
                    if case .ioFailed = error {
                        throw CrossPlatformExporterError.missingAsset(layer.assetPath)
                    }
                    throw error
                }
            }
            let cgImage = try LayerNormalizer.cgImage(from: data)

            guard let draw = IconDraw(layer, canvas: canvasSize, width: cgImage.width, height: cgImage.height) else { continue }
            context.saveGState()
            draw.apply(to: context)
            context.draw(cgImage, in: draw.rect)
            context.restoreGState()
        }

        guard let result = context.makeImage() else {
            throw CrossPlatformExporterError.imageCreationFailed
        }
        return result
    }

    /// Writes `data` to `rootDirectory/<relativePath>` without following symlinks or escaping `rootDirectory`.
    @discardableResult
    public static func writeFile(
        data: Data,
        relativePath: String,
        rootDirectory: URL
    ) throws -> Int {
        _ = try SafeFileIO.writeFile(data, relativePath: relativePath, under: rootDirectory)
        return data.count
    }

    /// Formats an `SRGBColor` as an uppercase `#RRGGBB` hex string (safely clamping out-of-range/non-finite channels).
    public static func hexString(for color: SRGBColor) -> String {
        let c = color.clamped
        let r = Int((c.red * 255.0).rounded())
        let g = Int((c.green * 255.0).rounded())
        let b = Int((c.blue * 255.0).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// Validates that an identifier is safe for use as a single filename component (no slashes or `..`).
    public static func validateSafeIdentifier(_ identifier: String) throws -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard faber_icon_identifier_v1(bytes, bytes.count) else {
            throw CrossPlatformExporterError.invalidAppIdentifier(identifier)
        }
        return trimmed
    }

    // MARK: - Private Helpers

    private static func centeredAspectFitRect(
        sourceWidth: Int,
        sourceHeight: Int,
        canvasSize: CGFloat,
        scale: Double
    ) -> CGRect {
        let fit = faber_icon_aspect_v1(sourceWidth, sourceHeight, canvasSize, scale)
        return CGRect(x: fit.x, y: fit.y, width: fit.w, height: fit.h)
    }
}
