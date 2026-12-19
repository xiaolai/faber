import AppKit
import CoreGraphics
import Foundation
import FaberCore
import FaberProtocol
import Observation
import SwiftUI

/// Context Wall display modes in the center stage (`⌘1`–`⌘8`).
enum ContextMode: String, CaseIterable, Identifiable, Sendable {
    case studio
    case macOS
    case windows
    case linux
    case iOS
    case android
    case web
    case optical

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .studio: return "Studio"
        case .macOS: return "macOS"
        case .windows: return "Windows"
        case .linux: return "Linux"
        case .iOS: return "iOS"
        case .android: return "Android"
        case .web: return "Web"
        case .optical: return "Optical"
        }
    }

    var systemImage: String {
        switch self {
        case .studio: return "square.dashed"
        case .macOS: return "dock.rectangle"
        case .windows: return "desktopcomputer"
        case .linux: return "terminal"
        case .iOS: return "iphone"
        case .android: return "iphone.gen3"
        case .web: return "globe"
        case .optical: return "square.grid.3x3"
        }
    }

    var shortcutDigit: KeyEquivalent {
        switch self {
        case .studio: return "1"
        case .macOS: return "2"
        case .windows: return "3"
        case .linux: return "4"
        case .iOS: return "5"
        case .android: return "6"
        case .web: return "7"
        case .optical: return "8"
        }
    }
}

/// macOS Context backdrop mode (`Light`, `Dark`, or live Mac `Wallpaper`).
enum MacWallpaperMode: String, CaseIterable, Identifiable, Sendable {
    case light
    case dark
    case desktop

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .desktop: return "Wallpaper"
        }
    }
}

/// Windows 11 DPI scaling factor for taskbar & crispness preview.
enum WindowsDPIScale: Int, CaseIterable, Identifiable, Sendable {
    case scale100 = 100
    case scale125 = 125
    case scale150 = 150

    var id: Int { rawValue }

    var displayName: String { "\(rawValue)%" }

    var taskbarIconPoints: CGFloat {
        switch self {
        case .scale100: return 24
        case .scale125: return 30
        case .scale150: return 36
        }
    }
}

/// Unified live notification/unread badge preview mode across all 6 platform context views.
enum PreviewBadgeMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case count3
    case count99Plus

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Off"
        case .count3: return "3"
        case .count99Plus: return "99+"
        }
    }

    var compactLabel: String {
        switch self {
        case .off: return "Badge"
        case .count3: return "3"
        case .count99Plus: return "99+"
        }
    }

    var menuTitle: String {
        switch self {
        case .off: return "Badge Off"
        case .count3: return "Badge: 3"
        case .count99Plus: return "Badge: 99+"
        }
    }

    var badgeText: String? {
        switch self {
        case .off: return nil
        case .count3: return "3"
        case .count99Plus: return "99+"
        }
    }

    var isEnabled: Bool {
        self != .off
    }
}

/// Browser chrome style for Web / PWA Context previews.
enum WebBrowserStyle: String, CaseIterable, Identifiable, Sendable {
    case safari
    case chrome

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Chrome"
        }
    }
}

/// Interactive inspection modes for the Full-Bleed → OS Mask Inspector in Studio stage.
enum FullBleedInspectionMode: String, CaseIterable, Identifiable, Sendable {
    case osMasked
    case splitWipe
    case xRayBleed

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .osMasked: return "OS Masked"
        case .splitWipe: return "Split Wipe"
        case .xRayBleed: return "X-Ray Bleed"
        }
    }

    var systemImage: String {
        switch self {
        case .osMasked: return "app.fill"
        case .splitWipe: return "rectangle.lefthalf.inset.filled.arrow.left"
        case .xRayBleed: return "viewfinder"
        }
    }
}

/// Human-readable display metadata for `IconAppearance`.
extension IconAppearance {
    var displayName: String {
        switch self {
        case .defaultLight: return "Light"
        case .dark: return "Dark"
        case .clear: return "Clear"
        case .tinted: return "Tinted"
        }
    }

    var systemImage: String {
        switch self {
        case .defaultLight: return "sun.max"
        case .dark: return "moon.fill"
        case .clear: return "drop"
        case .tinted: return "paintpalette"
        }
    }
}

/// Human-readable display metadata for `PlatformTarget`.
extension PlatformTarget {
    var displayName: String {
        switch self {
        case .apple: return "Apple (macOS / iOS / watchOS)"
        case .android: return "Android Adaptive"
        case .windows: return "Windows (.ico + MSIX)"
        case .linux: return "Linux Freedesktop"
        case .harmony: return "HarmonyOS NEXT"
        case .web: return "Web / PWA"
        }
    }

    var outputDescription: String {
        switch self {
        case .apple: return "AppIcon.icon, Assets.car, AppIcon.appiconset, MenuBarIcon.imageset, AppIcon.icns"
        case .android: return "Adaptive foreground/background mipmaps + monochrome + XML"
        case .windows: return "Multi-resolution app.ico + tray.ico + MSIX Store tiles"
        case .linux: return "hicolor PNG sizes (16–512px) + status symbolic PNG/SVG"
        case .harmony: return "HarmonyOS layered foreground/background PNGs + manifest"
        case .web: return "favicon.ico, favicon.svg, apple-touch-icon, maskable PNGs, site.webmanifest"
        }
    }

    var systemImage: String {
        switch self {
        case .apple: return "apple.logo"
        case .android: return "iphone.gen3"
        case .windows: return "desktopcomputer"
        case .linux: return "terminal"
        case .harmony: return "circle.hexagongrid"
        case .web: return "globe"
        }
    }
}

/// Summary returned after universal all-platform export completes.
struct StudioExportSummary: Equatable, Sendable {
    let outputDirectory: URL
    let exportedPlatforms: [PlatformTarget]
    let totalFiles: Int
    let warnings: [String]
    let assetsCarCompiled: Bool

    init(
        outputDirectory: URL,
        exportedPlatforms: [PlatformTarget],
        totalFiles: Int,
        warnings: [String],
        assetsCarCompiled: Bool = false
    ) {
        self.outputDirectory = outputDirectory
        self.exportedPlatforms = exportedPlatforms
        self.totalFiles = totalFiles
        self.warnings = warnings
        self.assetsCarCompiled = assetsCarCompiled
    }
}

/// Central `@Observable` studio state driving the 3-column SwiftUI workspace,
/// immediate calibrated in-app previews, and debounced `ictool` macOS 27 Liquid Glass refinement.
@MainActor
@Observable
final class StudioViewModel {
    // MARK: - Project & Layer State
    var project: IconProject
    var assets: [String: Data]
    var hiddenLayerIDs: Set<UUID> = []
    var selectedLayerID: UUID?
    /// Tracks whether the user explicitly detached into Standalone Icon mode (no Workbench project link).
    var isStandaloneIconMode: Bool = false
    /// Tracks manual Inspector edits so Workbench project sync does not overwrite user overrides.
    var hasManualProjectNameOverride: Bool = false
    var hasManualBundleIDOverride: Bool = false
    /// Linked Workbench project repository root, when synced with an opened project.
    var linkedProjectURL: URL?
    /// Discovered per-platform app & tray icons in the currently linked project repository.
    private(set) var discoveredProjectIcons: [DiscoveredProjectIcon] = []
    /// Identifier (`relativePath`) of the currently loaded project app icon, if any.
    private(set) var activeProjectIconID: String?
    /// Identifier (`relativePath`) of the currently loaded project tray icon, if any.
    private(set) var activeTrayProjectIconID: String?

    func syncFromWorkbenchProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL? = nil,
        forceReloadIcons: Bool = false
    ) {
        let normalizedURL = projectURL?.standardizedFileURL
        let didChangeRepo = normalizedURL != nil && normalizedURL != linkedProjectURL
        isStandaloneIconMode = false

        if didChangeRepo {
            hasManualProjectNameOverride = false
            hasManualBundleIDOverride = false
        }

        if !hasManualProjectNameOverride {
            project.name = name
        }
        if !hasManualBundleIDOverride, let bundleIdentifier, !bundleIdentifier.isEmpty {
            project.bundleIdentifier = bundleIdentifier
        }

        guard let repoURL = normalizedURL else { return }
        if didChangeRepo || forceReloadIcons || activeProjectIconID == nil {
            linkedProjectURL = repoURL
            importDiscoveredIcons(from: repoURL)
        }
    }

    func enterStandaloneIconMode() {
        isStandaloneIconMode = true
        hasManualProjectNameOverride = false
        hasManualBundleIDOverride = false
        discoveredProjectIcons = []
        activeProjectIconID = nil
        activeTrayProjectIconID = nil
        loadNeutralStarterCanvas(projectName: "Untitled Icon", bundleIdentifier: nil)
    }

    /// Scans `repoURL` for real project app & tray icons and loads the primary app icon
    /// (or a neutral blank canvas if the project genuinely has zero icon files — never Faber's sample icon).
    @discardableResult
    func importDiscoveredIcons(from repoURL: URL) -> ProjectIconDiscoveryResult {
        let result = ProjectIconDiscovery.discover(in: repoURL)
        discoveredProjectIcons = result.discoveredIcons

        if let primary = result.primaryAppIcon {
            loadDiscoveredProjectIcon(primary, trayIcon: result.primaryTrayIcon)
        } else {
            activeProjectIconID = nil
            activeTrayProjectIconID = nil
            loadNeutralStarterCanvas(
                projectName: project.name,
                bundleIdentifier: project.bundleIdentifier
            )
            if let tray = result.primaryTrayIcon {
                applyDiscoveredTrayIcon(tray)
                scheduleLiveRender()
            }
            statusMessage = "No app icons found in \(repoURL.lastPathComponent) — using neutral canvas"
        }
        return result
    }

    /// Loads any discovered project icon (app icon or tray icon) into the Studio canvas.
    func selectDiscoveredProjectIcon(_ icon: DiscoveredProjectIcon) {
        if icon.isTray {
            applyDiscoveredTrayIcon(icon)
            scheduleLiveRender()
        } else {
            loadDiscoveredProjectIcon(icon, trayIcon: nil)
        }
    }

    private func loadNeutralStarterCanvas(projectName: String, bundleIdentifier: String?) {
        let neutralColor = BackgroundFillPalette.defaultSolidSwatch.srgb
        assets = [:]
        hiddenLayerIDs = []
        selectedLayerID = nil
        customTrayAssetName = nil
        sampledTextureName = nil
        lastSampledTextureAssetPath = nil
        project = IconProject(
            name: projectName,
            bundleIdentifier: bundleIdentifier,
            background: .solid(neutralColor),
            foregroundLayers: []
        )
        backgroundFillMode = .solid
        syncBackgroundEditorControls(with: project.background)
        errorMessage = nil
        scheduleLiveRender()
    }

    private func loadDiscoveredProjectIcon(
        _ icon: DiscoveredProjectIcon,
        trayIcon: DiscoveredProjectIcon?
    ) {
        let preservedName = project.name
        let preservedBundleID = project.bundleIdentifier
        let preservedTray = project.trayIcon
        let preservedTrayAssetName = customTrayAssetName
        let preservedTrayAssetData: (String, Data)? = {
            if case .customAsset(let path) = preservedTray.source, let data = assets[path] {
                return (path, data)
            }
            return nil
        }()

        do {
            switch icon.kind {
            case .appleIconBundle:
                let bundle = try AppleIconBundleCodec.read(from: icon.url)
                var reconstructed = AppleIconBundleCodec.reconstructProject(
                    from: bundle,
                    name: preservedName,
                    canvasSize: project.canvasSize
                )
                reconstructed.bundleIdentifier = preservedBundleID
                reconstructed.trayIcon = preservedTray

                var nextAssets = bundle.assets
                if let (trayPath, trayData) = preservedTrayAssetData, nextAssets[trayPath] == nil {
                    nextAssets[trayPath] = trayData
                }

                assets = nextAssets
                project = reconstructed
                hiddenLayerIDs = []
                selectedLayerID = reconstructed.foregroundLayers.first?.id
                syncFillMode(for: reconstructed.background)
                sampledTextureName = nil

            case .appIconSet, .rasterImage, .vectorSVG, .macICNS:
                let rawData = try Data(contentsOf: icon.url)
                let decodedImage: CGImage
                let assetData: Data
                let assetExt: String

                if icon.kind == .macICNS {
                    guard let icnsImage = ProjectIconDiscovery.decodeHighestResolutionICNS(from: rawData) else {
                        throw LayerNormalizerError.imageDecodingFailed
                    }
                    decodedImage = icnsImage
                    assetData = try LayerNormalizer.pngData(from: icnsImage)
                    assetExt = "png"
                } else if icon.kind == .vectorSVG {
                    decodedImage = try LayerNormalizer.cgImage(from: rawData)
                    assetData = rawData
                    assetExt = "svg"
                } else {
                    decodedImage = try LayerNormalizer.cgImage(from: rawData)
                    assetData = try LayerNormalizer.pngData(from: decodedImage)
                    assetExt = "png"
                }

                let isTransparentSubject = Self.hasTransparentPerimeter(decodedImage)
                let safeAssetName = "project_icon_\(UUID().uuidString.prefix(8).lowercased()).\(assetExt)"
                let layer = ForegroundLayer(
                    name: icon.displayName,
                    assetPath: safeAssetName,
                    scale: isTransparentSubject ? StudioMetrics.defaultLayerScale : 1.0,
                    offsetX: 0,
                    offsetY: 0,
                    rotationDegrees: 0,
                    opacity: 1.0,
                    glass: isTransparentSubject,
                    specular: false,
                    contactShadow: isTransparentSubject ? .defaultContact : .none
                )

                var nextAssets: [String: Data] = [safeAssetName: assetData]
                if let (trayPath, trayData) = preservedTrayAssetData {
                    nextAssets[trayPath] = trayData
                }

                assets = nextAssets
                project = IconProject(
                    name: preservedName,
                    bundleIdentifier: preservedBundleID,
                    background: .solid(BackgroundFillPalette.defaultSolidSwatch.srgb),
                    foregroundLayers: [layer],
                    trayIcon: preservedTray
                )
                hiddenLayerIDs = []
                selectedLayerID = layer.id
                backgroundFillMode = .solid
                syncBackgroundEditorControls(with: project.background)
                sampledTextureName = nil
                lastSampledTextureAssetPath = nil
            }

            customTrayAssetName = preservedTrayAssetName
            activeProjectIconID = icon.id

            if let trayIcon {
                applyDiscoveredTrayIcon(trayIcon)
            }

            errorMessage = nil
            statusMessage = "Loaded \(icon.displayName) (\(icon.platform.displayName))"
            scheduleLiveRender()
        } catch {
            errorMessage = "Could not load project icon '\(icon.displayName)': \(error.localizedDescription)"
            loadNeutralStarterCanvas(projectName: preservedName, bundleIdentifier: preservedBundleID)
        }
    }

    private func applyDiscoveredTrayIcon(_ trayIcon: DiscoveredProjectIcon) {
        guard let rawData = try? Data(contentsOf: trayIcon.url) else { return }
        let assetName: String
        let payload: Data
        if trayIcon.kind == .vectorSVG, SafeFileIO.isValidSVGData(rawData) {
            assetName = "tray_project_\(UUID().uuidString.prefix(8).lowercased()).svg"
            payload = rawData
        } else if let cg = try? LayerNormalizer.cgImage(from: rawData),
                  let png = try? LayerNormalizer.pngData(from: cg) {
            assetName = "tray_project_\(UUID().uuidString.prefix(8).lowercased()).png"
            payload = png
        } else {
            return
        }
        assets[assetName] = payload
        project.trayIcon.source = .customAsset(assetPath: assetName)
        customTrayAssetName = trayIcon.displayName
        activeTrayProjectIconID = trayIcon.id
    }

    private func syncFillMode(for spec: BackgroundSpec) {
        switch spec {
        case .solid:
            backgroundFillMode = .solid
        case .gradient:
            backgroundFillMode = .gradient
        case .proceduralMaterial, .fullBleedImage:
            backgroundFillMode = .texture
        }
        syncBackgroundEditorControls(with: spec)
    }

    /// Returns `true` when the corners/perimeter of `image` contain transparent pixels,
    /// distinguishing floating foreground glyphs from opaque full-bleed square app icons.
    private static func hasTransparentPerimeter(_ image: CGImage) -> Bool {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return false }
        let alphaInfo = image.alphaInfo
        if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
            return false
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return false }
        let samplePoints: [(Int, Int)] = [
            (0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1),
            (w / 2, 0), (w / 2, h - 1), (0, h / 2), (w - 1, h / 2),
        ]
        var transparentCount = 0
        for (x, y) in samplePoints {
            let alpha = pixels[(y * w + x) * 4 + 3]
            if alpha < 245 {
                transparentCount += 1
            }
        }
        return transparentCount >= 4
    }

    // MARK: - Stage & Appearance State
    var selectedAppearance: IconAppearance = .defaultLight {
        didSet {
            if selectedAppearance != oldValue {
                scheduleLiveRender()
            }
        }
    }
    var contextMode: ContextMode = .studio
    var macWallpaperMode: MacWallpaperMode = .dark {
        didSet {
            let expectedDark = macWallpaperMode != .light
            if dockWallpaperDark != expectedDark {
                dockWallpaperDark = expectedDark
            }
        }
    }
    var dockWallpaperDark: Bool = true
    var windowsDPIScale: WindowsDPIScale = .scale100
    var windowsWallpaperDark: Bool = false
    var linuxWallpaperDark: Bool = true
    var iosWallpaperDark: Bool = false
    var showKeylineGrid: Bool = false
    var maskInspectionMode: FullBleedInspectionMode = .osMasked
    var selectedMaskPlatform: FullBleedMaskPlatform = .appleSquircle
    var maskSplitWipePosition: Double = 0.5
    var previewBadgeMode: PreviewBadgeMode = .count3
    var androidMaskMode: AndroidHarmonyMaskMode = .circle
    var androidWallpaperDark: Bool = false
    var androidShowSafeZone: Bool = false
    var webBrowserStyle: WebBrowserStyle = .safari
    var webBrowserTheme: WebBrowserTheme = .light

    // MARK: - Background & Tray UI State
    var backgroundFillMode: BackgroundFillMode = .solid
    var customBackgroundColor: Color = BackgroundFillPalette.defaultSolidSwatch.color
    var gradientStartColor: Color = BackgroundFillPalette.defaultGradientSwatch.startColor
    var gradientEndColor: Color = BackgroundFillPalette.defaultGradientSwatch.endColor
    var gradientDirection: GradientDirectionPreset = BackgroundFillPalette.defaultGradientSwatch.direction
    var lastTexturePreset: MaterialPresetID = BackgroundFillPalette.defaultTexturePreset
    private var lastSampledTextureAssetPath: String?
    var sampledTextureName: String?
    var customTrayAssetName: String?

    // MARK: - Preview & Sync Telemetry
    /// Dock-padded `(100, 100, 824, 824)` macOS icon strictly for in-app `MacOSContextView` & sidebar previews
    /// (never overrides `Faber.app`'s own `NSApp.applicationIconImage`).
    private(set) var previewImage: CGImage?
    /// Pure edge-to-edge Studio & Optical preview (`fullBleed` immediately -> raw untouched `ictool` on debounce).
    private(set) var studioPreviewImage: CGImage?
    /// Pure unmasked `1024×1024` full-bleed canvas composite (never overwritten by masked `ictool` output; Decision `#215`).
    private(set) var fullBleedCanvasImage: CGImage?
    private(set) var fullBleedPreviewImage: CGImage?
    private(set) var backgroundOnlyPreviewImage: CGImage?
    private(set) var foregroundOnlyPreviewImage: CGImage?
    /// Trimmed-ink full-color transparent-background subject preview for freeform OS contexts (Windows 11 Fluent 2, Linux GNOME/Freedesktop).
    private(set) var freeformDesktopPreviewImage: CGImage?
    private(set) var favicon16PreviewImage: CGImage?
    private(set) var trayPreviewLight: CGImage?
    private(set) var trayPreviewDark: CGImage?
    private(set) var trayPreviewColor: CGImage?
    private(set) var trayPreviewLightAttention: CGImage?
    private(set) var trayPreviewDarkAttention: CGImage?
    private(set) var trayPreviewColorAttention: CGImage?
    private(set) var androidNotifyPreviewImage: CGImage?
    private(set) var trayOpticalPlacement: OpticalTrayPlacement?
    private(set) var craftAuditReport: OpticalCraftReport = .emptyClean

    var trayOpticalSummary: String {
        trayOpticalPlacement?.formattedSummary(pointSize: Double(StudioMetrics.trayPreview18Size)) ?? "—"
    }

    var craftAuditWarnings: [OpticalCraftWarning] {
        craftAuditReport.warnings
    }

    private(set) var isIctoolSynced: Bool = false
    private(set) var usedNativeIctool: Bool = false
    private(set) var isSyncingIctool: Bool = false
    var statusMessage: String?
    var errorMessage: String?

    // MARK: - Sheet / Importer Presentation State
    var isImportingForeground: Bool = false
    var isSamplingBackground: Bool = false
    var isImportingCustomTray: Bool = false
    var isShowingExportSheet: Bool = false
    var isExporting: Bool = false
    var lastExportSummary: StudioExportSummary?

    // MARK: - Private Pipeline Controls
    @ObservationIgnored
    private var ictoolTask: Task<Void, Never>?
    @ObservationIgnored
    private var sessionAutosaveTask: Task<Void, Never>?
    @ObservationIgnored
    private var renderGeneration: UInt64 = 0
    @ObservationIgnored
    private let enableDebouncedIctool: Bool
    @ObservationIgnored
    private let ictoolDebounceNanoseconds: UInt64
    @ObservationIgnored
    private let enableSessionAutosave: Bool
    @ObservationIgnored
    private let sessionAutosaveDebounceNanoseconds: UInt64
    @ObservationIgnored
    private let sessionDirectoryURL: URL

    /// Default live Studio session directory (`$FABER_STUDIO_SESSION_DIR` or `~/Library/Application Support/Faber/session`).
    static var defaultSessionDirectoryURL: URL {
        if let envDir = ProcessInfo.processInfo.environment["FABER_STUDIO_SESSION_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            return URL(fileURLWithPath: envDir, isDirectory: true).standardizedFileURL
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Faber", isDirectory: true)
            .appendingPathComponent("session", isDirectory: true)
    }

    init(
        enableDebouncedIctool: Bool = true,
        ictoolDebounceNanoseconds: UInt64 = StudioMetrics.ictoolDebounceNanoseconds,
        enableSessionAutosave: Bool? = nil,
        sessionAutosaveDebounceNanoseconds: UInt64 = 300_000_000,
        sessionDirectoryURL: URL? = nil
    ) {
        self.enableDebouncedIctool = enableDebouncedIctool
        self.ictoolDebounceNanoseconds = ictoolDebounceNanoseconds
        self.enableSessionAutosave = enableSessionAutosave ?? enableDebouncedIctool
        self.sessionAutosaveDebounceNanoseconds = sessionAutosaveDebounceNanoseconds
        self.sessionDirectoryURL = sessionDirectoryURL ?? Self.defaultSessionDirectoryURL

        var starterAssets: [String: Data] = [:]
        var starterLayers: [ForegroundLayer] = []
        if let templateSVG = StarterArtwork.loadIconTemplateSVGData() {
            starterAssets[StarterArtwork.templateSVGAssetName] = templateSVG
            starterLayers.append(
                ForegroundLayer(
                    name: "Faber Icon",
                    assetPath: StarterArtwork.templateSVGAssetName,
                    scale: StarterArtwork.templateDefaultScale,
                    offsetX: 0,
                    offsetY: 0,
                    rotationDegrees: 0,
                    opacity: 1.0,
                    glass: true,
                    specular: false,
                    contactShadow: .defaultContact
                )
            )
        } else if let emblemData = try? StarterArtwork.generateStarterEmblemPNG() {
            starterAssets[StarterArtwork.defaultAssetName] = emblemData
            starterLayers.append(
                ForegroundLayer(
                    name: "Faber Emblem",
                    assetPath: StarterArtwork.defaultAssetName,
                    scale: StudioMetrics.defaultLayerScale,
                    offsetX: 0,
                    offsetY: 0,
                    rotationDegrees: 0,
                    opacity: 1.0,
                    glass: true,
                    specular: false,
                    contactShadow: .defaultContact
                )
            )
        }

        self.assets = starterAssets
        self.project = IconProject(
            name: "Faber",
            bundleIdentifier: "review.faber.app",
            background: .solid(BackgroundFillPalette.defaultSolidSwatch.srgb),
            foregroundLayers: starterLayers
        )
        self.selectedLayerID = starterLayers.first?.id

        scheduleLiveRender()
    }

    // MARK: - Derived Properties

    var selectedLayerIndex: Int? {
        guard let id = selectedLayerID else { return nil }
        return project.foregroundLayers.firstIndex { $0.id == id }
    }

    var selectedLayer: ForegroundLayer? {
        guard let idx = selectedLayerIndex else { return nil }
        return project.foregroundLayers[idx]
    }

    /// Returns a copy of `project` excluding hidden foreground layers for live rendering and export.
    var visibleProject: IconProject {
        var copy = project
        copy.foregroundLayers = project.foregroundLayers.filter { !hiddenLayerIDs.contains($0.id) }
        return copy
    }

    var syncBadgeTitle: String {
        if isIctoolSynced {
            return usedNativeIctool ? "macOS 27 Liquid Glass ✓" : "Calibrated Preview ✓"
        }
        return isSyncingIctool ? "Syncing Liquid Glass…" : "Live Preview"
    }

    /// Clamps and updates the draggable Split Wipe divider ratio (`0.0...1.0`).
    func setMaskSplitWipePosition(_ ratio: Double) {
        maskSplitWipePosition = min(max(ratio, 0.0), 1.0)
    }

    /// Returns safe-zone overflow percentage for circular-safe-zone platforms when audited.
    var activeMaskOverflow: (percent: Double, warning: Bool)? {
        let measurement: Double
        let check: OpticalCraftCheckID
        switch selectedMaskPlatform {
        case .androidCircle, .androidSquircle, .androidRoundedSquare, .androidTeardrop:
            measurement = craftAuditReport.androidSafeZoneOverflowRatio
            check = .androidSafeZoneClipping
        case .webMaskable:
            measurement = craftAuditReport.pwaSafeZoneOverflowRatio
            check = .pwaMaskableSafeZoneClipping
        case .appleSquircle, .harmonyOS, .windowsUnplated:
            return nil
        }
        return (measurement * 100, craftAuditReport.warnings.contains { $0.checkID == check })
    }

    func thumbnailImage(for layer: ForegroundLayer) -> CGImage? {
        guard let data = assets[layer.assetPath] else { return nil }
        return try? LayerNormalizer.cgImage(from: data)
    }

    // MARK: - Background Controls

    func setBackgroundFillMode(_ mode: BackgroundFillMode, undoManager: UndoManager? = nil) {
        guard mode != backgroundFillMode else { return }
        switch mode {
        case .solid:
            let srgb = BackgroundFillPalette.srgb(from: customBackgroundColor)
            applyBackgroundTransition(
                to: .solid(srgb),
                fillMode: .solid,
                sampledName: nil,
                undoManager: undoManager,
                actionName: "Switch Background to Solid"
            )
        case .gradient:
            let spec = currentGradientSpec
            applyBackgroundTransition(
                to: .gradient(spec),
                fillMode: .gradient,
                sampledName: nil,
                undoManager: undoManager,
                actionName: "Switch Background to Gradient"
            )
        case .texture:
            if let assetPath = lastSampledTextureAssetPath, assets[assetPath] != nil {
                applyBackgroundTransition(
                    to: .fullBleedImage(assetPath: assetPath),
                    fillMode: .texture,
                    sampledName: sampledTextureName,
                    undoManager: undoManager,
                    actionName: "Switch Background to Texture"
                )
            } else {
                applyBackgroundTransition(
                    to: .proceduralMaterial(lastTexturePreset),
                    fillMode: .texture,
                    sampledName: nil,
                    undoManager: undoManager,
                    actionName: "Switch Background to Texture"
                )
            }
        }
    }

    func selectSolidSwatch(_ swatch: SolidSwatchPreset, undoManager: UndoManager? = nil) {
        customBackgroundColor = swatch.color
        applyBackgroundTransition(
            to: .solid(swatch.srgb),
            fillMode: .solid,
            sampledName: nil,
            undoManager: undoManager,
            actionName: "Set Solid Background"
        )
    }

    func applyCustomSolidColor(_ color: Color, undoManager: UndoManager? = nil) {
        customBackgroundColor = color
        let srgb = BackgroundFillPalette.srgb(from: color)
        applyBackgroundTransition(
            to: .solid(srgb),
            fillMode: .solid,
            sampledName: nil,
            undoManager: undoManager,
            actionName: "Set Custom Solid Background"
        )
    }

    func selectGradientSwatch(_ swatch: GradientSwatchPreset, undoManager: UndoManager? = nil) {
        gradientStartColor = swatch.startColor
        gradientEndColor = swatch.endColor
        gradientDirection = swatch.direction
        applyBackgroundTransition(
            to: .gradient(swatch.spec),
            fillMode: .gradient,
            sampledName: nil,
            undoManager: undoManager,
            actionName: "Set Gradient Background"
        )
    }

    func applyCustomGradient(
        startColor: Color? = nil,
        endColor: Color? = nil,
        direction: GradientDirectionPreset? = nil,
        undoManager: UndoManager? = nil
    ) {
        if let startColor { gradientStartColor = startColor }
        if let endColor { gradientEndColor = endColor }
        if let direction { gradientDirection = direction }
        applyBackgroundTransition(
            to: .gradient(currentGradientSpec),
            fillMode: .gradient,
            sampledName: nil,
            undoManager: undoManager,
            actionName: "Edit Gradient Background"
        )
    }

    func selectPreset(_ preset: MaterialPresetID, undoManager: UndoManager? = nil) {
        lastTexturePreset = preset
        lastSampledTextureAssetPath = nil
        applyBackgroundTransition(
            to: .proceduralMaterial(preset),
            fillMode: .texture,
            sampledName: nil,
            undoManager: undoManager,
            actionName: "Set Background Texture"
        )
    }

    var currentGradientSpec: GradientSpec {
        GradientSpec(
            startColor: BackgroundFillPalette.srgb(from: gradientStartColor),
            endColor: BackgroundFillPalette.srgb(from: gradientEndColor),
            angleDegrees: gradientDirection.angleDegrees,
            kind: gradientDirection.kind
        )
    }

    private func applyBackgroundTransition(
        to newBackground: BackgroundSpec,
        fillMode newMode: BackgroundFillMode,
        sampledName newSampledName: String?,
        undoManager: UndoManager?,
        actionName: String
    ) {
        let previousBackground = project.background
        let previousMode = backgroundFillMode
        let previousSampledName = sampledTextureName

        if let undoManager, (previousBackground != newBackground || previousMode != newMode) {
            undoManager.registerUndo(withTarget: self) { target in
                target.applyBackgroundTransition(
                    to: previousBackground,
                    fillMode: previousMode,
                    sampledName: previousSampledName,
                    undoManager: undoManager,
                    actionName: actionName
                )
            }
            undoManager.setActionName(actionName)
        }

        project.background = newBackground
        backgroundFillMode = newMode
        sampledTextureName = newSampledName
        syncBackgroundEditorControls(with: newBackground)
        errorMessage = nil
        scheduleLiveRender()
    }

    private func syncBackgroundEditorControls(with spec: BackgroundSpec) {
        switch spec {
        case .solid(let color):
            customBackgroundColor = BackgroundFillPalette.color(from: color)
        case .gradient(let grad):
            gradientStartColor = BackgroundFillPalette.color(from: grad.startColor)
            gradientEndColor = BackgroundFillPalette.color(from: grad.endColor)
            gradientDirection = GradientDirectionPreset.matching(grad)
        case .proceduralMaterial(let preset):
            lastTexturePreset = preset
        case .fullBleedImage(let assetPath):
            lastSampledTextureAssetPath = assetPath
        }
    }

    func sampleBackground(from url: URL, undoManager: UndoManager? = nil) {
        let accessed = url.startAccessingSecurityScopedResource()
        statusMessage = "Sampling background texture…"
        errorMessage = nil

        Task {
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let result: (assetName: String, pngData: Data, displayName: String) = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: url)
                    let source = try LayerNormalizer.cgImage(from: data)
                    let sampled = try BackgroundTextureSampler.sampleFullBleedTexture(
                        from: source,
                        canvasSize: IconProject.defaultCanvasSize
                    )
                    let png = try LayerNormalizer.pngData(from: sampled)
                    let uniqueName = "bg_sampled_\(UUID().uuidString.prefix(8).lowercased()).png"
                    return (uniqueName, png, url.deletingPathExtension().lastPathComponent)
                }.value

                assets[result.assetName] = result.pngData
                lastSampledTextureAssetPath = result.assetName
                applyBackgroundTransition(
                    to: .fullBleedImage(assetPath: result.assetName),
                    fillMode: .texture,
                    sampledName: result.displayName,
                    undoManager: undoManager,
                    actionName: "Sample Background Texture"
                )
                statusMessage = "Sampled texture from \(result.displayName)"
            } catch {
                errorMessage = "Background sampling failed: \(error.localizedDescription)"
                statusMessage = nil
            }
        }
    }

    // MARK: - Foreground Layer Controls

    func importForeground(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        statusMessage = "Extracting foreground subject…"
        errorMessage = nil

        Task {
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let result: (layer: ForegroundLayer, pngData: Data, method: SubjectCutoutMethod) = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: url)
                    let source = try LayerNormalizer.cgImage(from: data)
                    let cutout = try SubjectCutoutEngine.extractForeground(
                        from: source,
                        canvasSize: IconProject.defaultCanvasSize
                    )
                    let png = try LayerNormalizer.pngData(from: cutout.image)
                    let uniqueName = "fg_\(UUID().uuidString.prefix(8).lowercased()).png"
                    let displayName = url.deletingPathExtension().lastPathComponent
                    let layer = ForegroundLayer(
                        name: displayName.isEmpty ? "Imported Layer" : displayName,
                        assetPath: uniqueName,
                        scale: StudioMetrics.defaultLayerScale,
                        offsetX: 0,
                        offsetY: 0,
                        rotationDegrees: 0,
                        opacity: 1.0,
                        glass: true,
                        specular: false,
                        contactShadow: .defaultContact
                    )
                    return (layer, png, cutout.method)
                }.value

                assets[result.layer.assetPath] = result.pngData
                project.foregroundLayers.insert(result.layer, at: 0)
                selectedLayerID = result.layer.id
                statusMessage = cutoutSummary(for: result.layer.name, method: result.method)
                scheduleLiveRender()
            } catch {
                errorMessage = "Foreground import failed: \(error.localizedDescription)"
                statusMessage = nil
            }
        }
    }

    func addStarterEmblem() {
        do {
            let suffix = UUID().uuidString.prefix(6).lowercased()
            let assetName = "fg_starter_\(suffix).png"
            let payload = try StarterArtwork.generateStarterEmblemPNG()
            let layer = ForegroundLayer(
                name: "Faber Emblem",
                assetPath: assetName,
                scale: StudioMetrics.defaultLayerScale,
                specular: false,
                contactShadow: .defaultContact
            )
            assets[assetName] = payload
            project.foregroundLayers.insert(layer, at: 0)
            selectedLayerID = layer.id
            errorMessage = nil
            scheduleLiveRender()
        } catch {
            errorMessage = "Could not create starter emblem: \(error.localizedDescription)"
        }
    }

    func toggleLayerVisibility(_ id: UUID) {
        if hiddenLayerIDs.contains(id) {
            hiddenLayerIDs.remove(id)
        } else {
            hiddenLayerIDs.insert(id)
        }
        scheduleLiveRender()
    }

    func isLayerVisible(_ id: UUID) -> Bool {
        !hiddenLayerIDs.contains(id)
    }

    func moveLayers(from source: IndexSet, to destination: Int) {
        project.foregroundLayers.move(fromOffsets: source, toOffset: destination)
        scheduleLiveRender()
    }

    func deleteLayer(_ id: UUID) {
        project.foregroundLayers.removeAll { $0.id == id }
        hiddenLayerIDs.remove(id)
        if selectedLayerID == id {
            selectedLayerID = project.foregroundLayers.first?.id
        }
        scheduleLiveRender()
    }

    func updateSelectedLayer(_ transform: (inout ForegroundLayer) -> Void) {
        guard let idx = selectedLayerIndex else { return }
        transform(&project.foregroundLayers[idx])
        scheduleLiveRender()
    }

    func resetSelectedLayerTransform() {
        updateSelectedLayer { layer in
            layer.scale = StudioMetrics.defaultLayerScale
            layer.offsetX = 0
            layer.offsetY = 0
            layer.rotationDegrees = 0
            layer.opacity = 1.0
        }
    }

    // MARK: - Platform Background Style Controls

    func backgroundStyle(for target: PlatformTarget) -> PlatformBackgroundStyle {
        project.platformBackgroundStyles[target] ?? .osDefault
    }

    func usesBackgroundPlate(for target: PlatformTarget) -> Bool {
        project.usesBackgroundPlate(for: target)
    }

    func setBackgroundStyle(_ style: PlatformBackgroundStyle, for target: PlatformTarget) {
        if style == .osDefault {
            project.platformBackgroundStyles.removeValue(forKey: target)
        } else {
            project.platformBackgroundStyles[target] = style
        }
        scheduleLiveRender()
    }

    // MARK: - Live Session Autosave (Debounced ~300ms)

    func scheduleSessionAutosave() {
        guard enableSessionAutosave else { return }
        sessionAutosaveTask?.cancel()
        let snapshotProject = visibleProject
        let snapshotAssets = assets
        let targetDir = sessionDirectoryURL
        let debounceNS = sessionAutosaveDebounceNanoseconds

        sessionAutosaveTask = Task {
            do {
                if debounceNS > 0 {
                    try await Task.sleep(nanoseconds: debounceNS)
                }
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            await Task.detached(priority: .utility) {
                Self.writeSessionSnapshot(
                    project: snapshotProject,
                    assets: snapshotAssets,
                    to: targetDir
                )
            }.value
        }
    }

    #if DirectStudio && !FABER_APP_STORE
    private struct PendingUpdateStudioSnapshot: Codable {
        let savedByPID: Int32
        let project: IconProject
        let hiddenLayerIDs: [UUID]
    }

    enum UpdateRestartPreconditionError: LocalizedError, Equatable {
        case exportInProgress
        case missingReferencedAsset(String)
        case unrecoveredPreviousSnapshot(String)

        var errorDescription: String? {
            switch self {
            case .exportInProgress:
                return "Finish the active Icon Studio export before installing the update and restarting."
            case .missingReferencedAsset(let name):
                return "Cannot preserve Icon Studio project before restart: missing asset '\(name)'."
            case .unrecoveredPreviousSnapshot(let path):
                return "An unrecovered Studio backup still exists at \(path). Inspect or clear it before starting another update."
            }
        }
    }

    static var pendingUpdateRecoveryDirectoryURL: URL {
        FaberRuntimeProfile.current.dataDir
            .appendingPathComponent("pending-update-studio-session", isDirectory: true)
    }

    static func clearPendingUpdateRecoverySnapshot(
        at directory: URL = StudioViewModel.pendingUpdateRecoveryDirectoryURL
    ) {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func referencedAssetNames(in project: IconProject) -> [String] {
        var names: Set<String> = []
        for layer in project.foregroundLayers {
            names.insert(layer.assetPath)
        }
        if case .fullBleedImage(let bgPath) = project.background {
            names.insert(bgPath)
        }
        for bgSpec in project.appearanceBackgrounds.values {
            if case .fullBleedImage(let bgPath) = bgSpec {
                names.insert(bgPath)
            }
        }
        if case .customAsset(let trayPath) = project.trayIcon.source {
            names.insert(trayPath)
        }
        return names.sorted()
    }

    /// Saves the full Icon Studio project (including hidden layer visibility and all referenced assets)
    /// into a dedicated recovery directory before self-update termination, throwing if an export is active,
    /// an unrecovered prior snapshot exists, or any asset/write fails. Leaves normal autosave untouched.
    func savePendingUpdateRecoverySnapshot(to directory: URL = StudioViewModel.pendingUpdateRecoveryDirectoryURL) throws {
        guard !isExporting else {
            throw UpdateRestartPreconditionError.exportInProgress
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: directory.path) else {
            throw UpdateRestartPreconditionError.unrecoveredPreviousSnapshot(directory.path)
        }

        let parentDir = directory.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let stagingDir = parentDir.appendingPathComponent(".pending-update-studio-stage-\(UUID().uuidString)", isDirectory: true)
        let assetsDir = stagingDir.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        for assetName in Self.referencedAssetNames(in: project) {
            guard AppleIconBundleCodec.isSafeAssetName(assetName),
                  let data = assets[assetName] else {
                throw UpdateRestartPreconditionError.missingReferencedAsset(assetName)
            }
            let assetURL = assetsDir.appendingPathComponent(assetName, isDirectory: false)
            try data.write(to: assetURL, options: .atomic)
        }

        let snapshot = PendingUpdateStudioSnapshot(
            savedByPID: ProcessInfo.processInfo.processIdentifier,
            project: project,
            hiddenLayerIDs: Array(hiddenLayerIDs)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = try encoder.encode(snapshot)
        try jsonData.write(to: stagingDir.appendingPathComponent("faber.json", isDirectory: false), options: .atomic)
        try fm.moveItem(at: stagingDir, to: directory)
    }

    /// Restores a pending pre-update Icon Studio project snapshot on relaunch (if present).
    /// Never restores a snapshot saved by the currently running process, and fails closed
    /// WITHOUT deleting the recovery directory if any referenced asset is missing or unreadable.
    @discardableResult
    func restorePendingUpdateRecoverySnapshotIfPresent(
        from directory: URL = StudioViewModel.pendingUpdateRecoveryDirectoryURL,
        allowSamePIDForTesting: Bool = false
    ) -> Bool {
        let fm = FileManager.default
        let projectURL = directory.appendingPathComponent("faber.json", isDirectory: false)
        guard fm.fileExists(atPath: projectURL.path),
              let jsonData = try? Data(contentsOf: projectURL),
              let snapshot = try? JSONDecoder().decode(PendingUpdateStudioSnapshot.self, from: jsonData) else {
            return false
        }
        if !allowSamePIDForTesting && snapshot.savedByPID == ProcessInfo.processInfo.processIdentifier {
            return false
        }

        let assetsDir = directory.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        var restoredAssets: [String: Data] = [:]
        for assetName in Self.referencedAssetNames(in: snapshot.project) {
            guard AppleIconBundleCodec.isSafeAssetName(assetName) else {
                sessionAutosaveTask?.cancel()
                sessionAutosaveTask = nil
                return false
            }
            let assetURL = assetsDir.appendingPathComponent(assetName, isDirectory: false)
            guard fm.fileExists(atPath: assetURL.path),
                  let data = try? Data(contentsOf: assetURL),
                  !data.isEmpty else {
                // Fail closed, preserve recovery directory intact, and prevent starter autosave overwrite.
                sessionAutosaveTask?.cancel()
                sessionAutosaveTask = nil
                return false
            }
            // Verify asset decodes cleanly BEFORE replacing live state or deleting the recovery directory.
            if assetName.lowercased().hasSuffix(".svg") {
                guard SafeFileIO.isValidSVGData(data) else {
                    sessionAutosaveTask?.cancel()
                    sessionAutosaveTask = nil
                    return false
                }
            } else {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      CGImageSourceGetCount(source) > 0,
                      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
                    sessionAutosaveTask?.cancel()
                    sessionAutosaveTask = nil
                    return false
                }
            }
            restoredAssets[assetName] = data
        }

        for (name, data) in restoredAssets {
            assets[name] = data
        }
        project = snapshot.project
        hiddenLayerIDs = Set(snapshot.hiddenLayerIDs)
        selectedLayerID = snapshot.project.foregroundLayers.first?.id
        switch snapshot.project.background {
        case .solid:
            backgroundFillMode = .solid
        case .gradient:
            backgroundFillMode = .gradient
        case .proceduralMaterial, .fullBleedImage:
            backgroundFillMode = .texture
        }
        syncBackgroundEditorControls(with: snapshot.project.background)
        try? fm.removeItem(at: directory)
        scheduleLiveRender()
        return true
    }
    #endif

    private nonisolated static func writeSessionSnapshot(
        project: IconProject,
        assets: [String: Data],
        to sessionDir: URL
    ) {
        let fm = FileManager.default
        let assetsDir = sessionDir.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        do {
            try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

            var referencedAssets: Set<String> = []
            for layer in project.foregroundLayers {
                referencedAssets.insert(layer.assetPath)
            }
            if case .fullBleedImage(let bgPath) = project.background {
                referencedAssets.insert(bgPath)
            }
            for bgSpec in project.appearanceBackgrounds.values {
                if case .fullBleedImage(let bgPath) = bgSpec {
                    referencedAssets.insert(bgPath)
                }
            }
            if case .customAsset(let trayPath) = project.trayIcon.source {
                referencedAssets.insert(trayPath)
            }

            for assetName in referencedAssets.sorted() where AppleIconBundleCodec.isSafeAssetName(assetName) {
                if let data = assets[assetName] {
                    let assetURL = assetsDir.appendingPathComponent(assetName, isDirectory: false)
                    try data.write(to: assetURL, options: .atomic)
                }
            }

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let jsonData = try encoder.encode(project)
            let projectURL = sessionDir.appendingPathComponent("faber.json", isDirectory: false)
            try jsonData.write(to: projectURL, options: .atomic)
        } catch {
            // Non-fatal best-effort autosave; never interrupt live Studio interaction.
        }
    }

    // MARK: - Tray / Menu Bar Controls

    func updateTraySpec(_ transform: (inout TrayIconSpec) -> Void) {
        transform(&project.trayIcon)
        scheduleLiveRender()
    }

    func resetTrayToAutoFromForeground() {
        project.trayIcon.source = .autoFromForeground
        customTrayAssetName = nil
        statusMessage = "Tray icon synced from foreground layers"
        scheduleLiveRender()
    }

    func importCustomTray(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        statusMessage = "Importing custom tray glyph…"
        errorMessage = nil

        Task {
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let result: (assetName: String, pngData: Data, displayName: String) = try await Task.detached(priority: .userInitiated) {
                    let data = try Data(contentsOf: url)
                    let source = try LayerNormalizer.cgImage(from: data)
                    let cutout = try SubjectCutoutEngine.extractForeground(
                        from: source,
                        canvasSize: 256
                    )
                    let png = try LayerNormalizer.pngData(from: cutout.image)
                    let uniqueName = "tray_\(UUID().uuidString.prefix(8).lowercased()).png"
                    return (uniqueName, png, url.deletingPathExtension().lastPathComponent)
                }.value

                assets[result.assetName] = result.pngData
                project.trayIcon.source = .customAsset(assetPath: result.assetName)
                customTrayAssetName = result.displayName
                statusMessage = "Loaded custom tray glyph: \(result.displayName)"
                scheduleLiveRender()
            } catch {
                errorMessage = "Custom tray import failed: \(error.localizedDescription)"
                statusMessage = nil
            }
        }
    }

    // MARK: - Always-Synced Live Preview + Debounced ictool Pipeline

    func scheduleLiveRender() {
        renderGeneration &+= 1
        let currentGen = renderGeneration
        let snapshotProject = visibleProject
        let snapshotAssets = assets
        let snapshotAppearance = selectedAppearance

        // 1. Immediate calibrated CoreGraphics render (pure 1024×1024 full-bleed canvas + live Dock squircle, zero double-clipping).
        do {
            let fullBleedCanvas = try IconCompositor.renderFullBleedCanvas(
                project: snapshotProject,
                assets: snapshotAssets,
                appearance: snapshotAppearance,
                canvasSize: IconCompositor.canonicalCanvasSize
            )
            let fullBleed = try IconCompositor.resize(
                fullBleedCanvas,
                to: StudioMetrics.livePreviewCanvasSize,
                opaque: true
            )
            let dockComposite = try IconCompositor.applyMacOSDockSquircleFrame(
                to: fullBleedCanvas,
                appearance: snapshotAppearance,
                canvasSize: StudioMetrics.dockIconCanvasSize
            )
            let fittedDock = try IconCompositor.fitForMacDockTile(
                dockComposite,
                canvasSize: StudioMetrics.dockIconCanvasSize
            )
            fullBleedCanvasImage = fullBleedCanvas
            fullBleedPreviewImage = fullBleed
            studioPreviewImage = fullBleed
            previewImage = fittedDock
            var backgroundOnlyProject = snapshotProject
            backgroundOnlyProject.foregroundLayers = []
            backgroundOnlyPreviewImage = try? IconCompositor.renderFullBleed(
                project: backgroundOnlyProject,
                assets: snapshotAssets,
                appearance: snapshotAppearance,
                canvasSize: StudioMetrics.livePreviewCanvasSize
            )
            let fgOnly = Self.renderForegroundOnly(
                project: snapshotProject,
                assets: snapshotAssets,
                appearance: snapshotAppearance,
                canvasSize: StudioMetrics.livePreviewCanvasSize
            )
            foregroundOnlyPreviewImage = fgOnly
            freeformDesktopPreviewImage = Self.renderFreeformDesktopPreview(
                foregroundOnly: fgOnly,
                fallbackFullBleed: fullBleed,
                traySpec: snapshotProject.trayIcon,
                canvasSize: StudioMetrics.livePreviewCanvasSize
            )
            let faviconSource = snapshotProject.usesBackgroundPlate(for: .web)
                ? fullBleed
                : (freeformDesktopPreviewImage ?? fullBleed)
            favicon16PreviewImage = Self.downsampleImage(
                faviconSource,
                pixelSize: StudioMetrics.favicon16PixelSize
            )
            trayPreviewLight = try? TrayIconRenderer.renderTrayImage(
                project: snapshotProject,
                assets: snapshotAssets,
                size: StudioMetrics.trayRenderPixels,
                tintColor: TrayIconRenderer.blackTint
            )
            trayPreviewDark = try? TrayIconRenderer.renderTrayImage(
                project: snapshotProject,
                assets: snapshotAssets,
                size: StudioMetrics.trayRenderPixels,
                tintColor: TrayIconRenderer.whiteTint
            )
            var colorProject = snapshotProject
            colorProject.trayIcon.renderingMode = .fullColor
            trayPreviewColor = try? TrayIconRenderer.renderTrayImage(
                project: colorProject,
                assets: snapshotAssets,
                size: StudioMetrics.trayRenderPixels,
                tintColor: TrayIconRenderer.blackTint
            )
            trayPreviewLightAttention = try? TrayIconRenderer.renderAttentionTrayImage(
                project: snapshotProject,
                assets: snapshotAssets,
                size: StudioMetrics.trayRenderPixels,
                tintColor: TrayIconRenderer.blackTint
            )
            trayPreviewDarkAttention = try? TrayIconRenderer.renderAttentionTrayImage(
                project: snapshotProject,
                assets: snapshotAssets,
                size: StudioMetrics.trayRenderPixels,
                tintColor: TrayIconRenderer.whiteTint
            )
            trayPreviewColorAttention = try? TrayIconRenderer.renderAttentionTrayImage(
                project: colorProject,
                assets: snapshotAssets,
                size: StudioMetrics.trayRenderPixels,
                tintColor: TrayIconRenderer.blackTint
            )
            var notifyProject = snapshotProject
            notifyProject.trayIcon.renderingMode = .templateMonochrome
            notifyProject.trayIcon.opticalFit = .trimmedInk
            androidNotifyPreviewImage = try? TrayIconRenderer.renderTrayImage(
                project: notifyProject,
                assets: snapshotAssets,
                size: StudioMetrics.trayRenderPixels,
                tintColor: TrayIconRenderer.whiteTint
            )
            trayOpticalPlacement = try? TrayIconRenderer.measureTrayPlacement(
                project: snapshotProject,
                assets: snapshotAssets,
                size: Int(StudioMetrics.trayPreview18Size)
            )
            craftAuditReport = OpticalCraftAuditor.audit(
                project: snapshotProject,
                assets: snapshotAssets
            )
            errorMessage = nil
            scheduleSessionAutosave()
        } catch {
            errorMessage = "Preview render failed: \(error.localizedDescription)"
            return
        }

        isIctoolSynced = false
        usedNativeIctool = false
        ictoolTask?.cancel()

        guard enableDebouncedIctool else {
            isSyncingIctool = false
            return
        }

        // 2. Debounced (0.6s) background Apple `ictool` compile & render for exact current selection.
        isSyncingIctool = true
        let debounceNS = ictoolDebounceNanoseconds
        ictoolTask = Task { [weak self] in
            do {
                if debounceNS > 0 {
                    try await Task.sleep(nanoseconds: debounceNS)
                }
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            // Skip overwriting the immediate CoreGraphics preview if an appearance-specific
            // background override is active (not representable in single-manifest icon.json).
            if snapshotProject.appearanceBackgrounds[snapshotAppearance] != nil {
                self?.isSyncingIctool = false
                return
            }

            let rendered: (dockImage: CGImage, studioImage: CGImage, usedIctool: Bool)? = await Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return nil }
                let fm = FileManager.default
                let tempDir = fm.temporaryDirectory
                    .appendingPathComponent("faber-live-\(UUID().uuidString)", isDirectory: true)
                let iconBundleURL = tempDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
                let outputPNG = tempDir.appendingPathComponent("preview.png", isDirectory: false)
                defer { try? fm.removeItem(at: tempDir) }

                do {
                    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    try AppleIconCompiler.compileIconBundle(
                        project: snapshotProject,
                        assets: snapshotAssets,
                        to: iconBundleURL
                    )
                    guard !Task.isCancelled else { return nil }
                    let result = try AppleIconCompiler.renderWithIctool(
                        iconBundleURL: iconBundleURL,
                        appearance: snapshotAppearance,
                        outputPNG: outputPNG,
                        width: StudioMetrics.ictoolRenderSize,
                        height: StudioMetrics.ictoolRenderSize,
                        scale: 1
                    )
                    let pngBytes = try Data(contentsOf: result.outputPNGURL)
                    let rawImage = try LayerNormalizer.cgImage(from: pngBytes)
                    let fittedDock = try IconCompositor.fitForMacDockTile(
                        rawImage,
                        canvasSize: StudioMetrics.dockIconCanvasSize
                    )
                    return (dockImage: fittedDock, studioImage: rawImage, usedIctool: result.usedIctool)
                } catch {
                    return nil
                }
            }.value

            guard !Task.isCancelled,
                  let self,
                  self.renderGeneration == currentGen,
                  self.selectedAppearance == snapshotAppearance
            else {
                return
            }

            if let rendered {
                self.previewImage = rendered.dockImage
                if rendered.usedIctool {
                    self.studioPreviewImage = rendered.studioImage
                }
                self.isIctoolSynced = true
                self.usedNativeIctool = rendered.usedIctool
            }
            self.isSyncingIctool = false
        }
    }

    // MARK: - Universal All-Platform Export

    func exportPlatforms(
        _ targets: Set<PlatformTarget>,
        to outputDirectory: URL,
        revealInFinder: Bool = true
    ) async throws -> StudioExportSummary {
        let accessed = outputDirectory.startAccessingSecurityScopedResource()
        isExporting = true
        errorMessage = nil

        defer {
            isExporting = false
            if accessed { outputDirectory.stopAccessingSecurityScopedResource() }
        }

        let snapshotProject = visibleProject
        let snapshotAssets = assets
        let snapshotAppearance = selectedAppearance
        let orderedTargets = PlatformTarget.allCases.filter { targets.contains($0) }

        let summary: StudioExportSummary = try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

            var totalFiles = 0
            var warnings: [String] = []
            var assetsCarCompiled = false

            if targets.contains(.apple) {
                let appleDir = outputDirectory.appendingPathComponent("apple", isDirectory: true)
                let stageDir = fm.temporaryDirectory
                    .appendingPathComponent("faber-apple-stage-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: stageDir) }

                let stagedIconBundle = stageDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
                _ = try AppleIconCompiler.compileIconBundle(
                    project: snapshotProject,
                    assets: snapshotAssets,
                    to: stagedIconBundle
                )
                totalFiles += 1

                do {
                    _ = try AppleIconCompiler.compileAssetsCar(
                        iconBundleURL: stagedIconBundle,
                        outputDir: stageDir,
                        appIconName: "AppIcon"
                    )
                    assetsCarCompiled = true
                    totalFiles += 1
                } catch {
                    assetsCarCompiled = false
                    warnings.append("Assets.car compilation skipped: \(error.localizedDescription)")
                }

                let stagedAppIconSet = stageDir.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
                let iconSetResult = try AppleIconCompiler.exportAppIconSet(
                    project: snapshotProject,
                    assets: snapshotAssets,
                    platforms: AppleIconPlatform.allCases,
                    to: stagedAppIconSet,
                    appearance: snapshotAppearance
                )
                totalFiles += iconSetResult.generatedFiles.count + 1

                let stagedIcns = stageDir.appendingPathComponent("AppIcon.icns", isDirectory: false)
                _ = try AppleIconCompiler.exportLegacyMacICNS(
                    project: snapshotProject,
                    assets: snapshotAssets,
                    to: stagedIcns,
                    appearance: snapshotAppearance
                )
                totalFiles += 1

                let stagedMenuBar = stageDir.appendingPathComponent("MenuBarIcon.imageset", isDirectory: true)
                let menuBarResult = try AppleIconCompiler.exportMenuBarTemplateSet(
                    project: snapshotProject,
                    assets: snapshotAssets,
                    to: stagedMenuBar
                )
                totalFiles += menuBarResult.generatedFiles.count + 1

                // Publish staged Apple outputs cleanly after verifying apple/ is not a symlink,
                // and only publish Assets.car when compilation succeeded.
                try SafeFileIO.assertNoSymlinkPath(relativePath: "apple", under: outputDirectory)
                try fm.createDirectory(at: appleDir, withIntermediateDirectories: true)
                var publishItems = [
                    "AppIcon.icon",
                    "AppIcon.appiconset",
                    "AppIcon.icns",
                    "MenuBarIcon.imageset",
                ]
                if assetsCarCompiled {
                    publishItems.append("Assets.car")
                } else {
                    try SafeFileIO.assertNoSymlinkPath(relativePath: "apple/Assets.car", under: outputDirectory)
                    let staleCar = appleDir.appendingPathComponent("Assets.car")
                    if fm.fileExists(atPath: staleCar.path) {
                        try fm.removeItem(at: staleCar)
                    }
                }
                for item in publishItems {
                    try SafeFileIO.assertNoSymlinkPath(relativePath: "apple/\(item)", under: outputDirectory)
                    let dst = appleDir.appendingPathComponent(item)
                    if fm.fileExists(atPath: dst.path) {
                        try fm.removeItem(at: dst)
                    }
                    let src = stageDir.appendingPathComponent(item)
                    if fm.fileExists(atPath: src.path) {
                        try fm.copyItem(at: src, to: dst)
                    }
                }
            }

            let crossTargets = orderedTargets.compactMap(ExportTarget.init(platformTarget:))
            if !crossTargets.isEmpty {
                let needsTray = crossTargets.contains(.windows) || crossTargets.contains(.linux)
                let exportSource = try IconExportSource(
                    project: snapshotProject,
                    assets: snapshotAssets,
                    canvasSize: snapshotProject.canvasSize,
                    resolveTrayAsset: needsTray
                )
                let reports = try CrossPlatformExporter.export(
                    targets: crossTargets,
                    source: exportSource,
                    outputDirectory: outputDirectory
                )
                for report in reports {
                    totalFiles += report.generatedFiles.count
                    warnings.append(contentsOf: report.warnings)
                }
            }

            return StudioExportSummary(
                outputDirectory: outputDirectory,
                exportedPlatforms: orderedTargets,
                totalFiles: totalFiles,
                warnings: warnings,
                assetsCarCompiled: assetsCarCompiled
            )
        }.value

        lastExportSummary = summary
        statusMessage = "Exported \(summary.totalFiles) files across \(summary.exportedPlatforms.count) platforms"

        if revealInFinder {
            NSWorkspace.shared.activateFileViewerSelecting([outputDirectory])
        }
        return summary
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Helpers

    private func cutoutSummary(for name: String, method: SubjectCutoutMethod) -> String {
        switch method {
        case .preservedTransparency:
            return "Imported \(name) (preserved alpha, trimmed 100%)"
        case .visionForegroundInstanceMask:
            return "Imported \(name) via Apple Vision cutout"
        case .borderDistanceFloodFill:
            return "Imported \(name) via backdrop cutout"
        }
    }

    /// Renders foreground layers onto a transparent `canvasSize × canvasSize` RGBA bitmap
    /// using the exact transform geometry as `IconCompositor` so Android/HarmonyOS parallax previews
    /// can move foreground independently of background with zero double-foreground ghosting.
    private static func renderForegroundOnly(
        project: IconProject,
        assets: [String: Data],
        appearance: IconAppearance,
        canvasSize: Int
    ) -> CGImage? {
        guard canvasSize > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: canvasSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let size = CGFloat(canvasSize)
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

        let scaleRatio = size / CGFloat(IconCompositor.canonicalCanvasSize)
        for layer in project.foregroundLayers.reversed() {
            if let allowed = layer.appearances, !allowed.contains(appearance) {
                continue
            }
            guard let rawData = assets[layer.assetPath],
                  let fgImage = try? LayerNormalizer.cgImage(from: rawData)
            else {
                continue
            }

            let drawSize = size * CGFloat(layer.scale)
            let centerX = size * 0.5 + CGFloat(layer.offsetX) * scaleRatio
            let centerY = size * 0.5 - CGFloat(layer.offsetY) * scaleRatio

            ctx.saveGState()
            ctx.setAlpha(CGFloat(layer.opacity))
            ctx.translateBy(x: centerX, y: centerY)
            if layer.rotationDegrees != 0 {
                ctx.rotate(by: -CGFloat(layer.rotationDegrees) * .pi / 180.0)
            }
            if layer.contactShadow.kind != .none, layer.contactShadow.opacity > 0 {
                let shadowColor = CGColor(
                    colorSpace: colorSpace,
                    components: [0, 0, 0, CGFloat(layer.contactShadow.opacity)]
                )
                ctx.setShadow(
                    offset: CGSize(width: 0, height: -10.0 * scaleRatio),
                    blur: 24.0 * scaleRatio,
                    color: shadowColor
                )
            }
            let drawRect = CGRect(
                x: -drawSize * 0.5,
                y: -drawSize * 0.5,
                width: drawSize,
                height: drawSize
            )
            ctx.draw(fgImage, in: drawRect)
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    /// Renders a trimmed-ink full-color transparent-background subject preview matching
    /// `IconExportSource.resolvedFreeformImage` for Windows 11 & Linux desktop contexts.
    private static func renderFreeformDesktopPreview(
        foregroundOnly: CGImage?,
        fallbackFullBleed: CGImage,
        traySpec: TrayIconSpec,
        canvasSize: Int
    ) -> CGImage? {
        guard let fg = foregroundOnly else { return fallbackFullBleed }
        let ink = OpticalInkMetrics.measure(fg)
        guard !ink.isEmpty else { return fallbackFullBleed }
        var spec = traySpec
        spec.renderingMode = .fullColor
        spec.opticalFit = .trimmedInk
        spec.scale = 0.88
        return (try? TrayIconRenderer.renderTrayImage(from: fg, spec: spec, size: canvasSize)) ?? fg
    }

    /// Downsamples a `CGImage` to an exact `pixelSize × pixelSize` bitmap (e.g. `16×16` favicon)
    /// so nearest-neighbor 4× pixel loupes display authentic pixelation.
    private static func downsampleImage(_ image: CGImage, pixelSize: Int) -> CGImage? {
        guard pixelSize > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: pixelSize * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
        return ctx.makeImage()
    }
}
