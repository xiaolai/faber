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
    private let autosaveWriter = IconAutosave()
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
        IconSession.visible(project, hiding: hiddenLayerIDs)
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

        if let undoManager, IconSession.shouldRegisterUndo(from: previousBackground, to: newBackground, modeChanged: previousMode != newMode) {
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
        if project.moveLayers(from: source, to: destination) {
            scheduleLiveRender()
        }
    }

    func deleteLayer(_ id: UUID) {
        if project.deleteLayer(id, selection: &selectedLayerID, hidden: &hiddenLayerIDs) {
            scheduleLiveRender()
        }
    }

    func updateSelectedLayer(_ transform: (inout ForegroundLayer) -> Void) {
        guard let id = selectedLayerID, project.editLayer(id, transform) else { return }
        scheduleLiveRender()
    }

    func resetSelectedLayerTransform() {
        updateSelectedLayer { $0.resetTransform() }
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
        let snapshotProject = project
        let snapshotHidden = hiddenLayerIDs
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

            do {
                try await autosaveWriter.write(project: snapshotProject, assets: snapshotAssets,
                                               hidden: snapshotHidden, to: targetDir)
            } catch {
                if !Task.isCancelled { errorMessage = "Autosave failed: \(error.localizedDescription)" }
            }
        }
    }

    #if DirectStudio && !FABER_APP_STORE
    typealias UpdateRestartPreconditionError = IconSession.UpdateRestartPreconditionError

    static var pendingUpdateRecoveryDirectoryURL: URL {
        FaberRuntimeProfile.current.dataDir
            .appendingPathComponent("pending-update-studio-session", isDirectory: true)
    }

    static func clearPendingUpdateRecoverySnapshot(
        at directory: URL = StudioViewModel.pendingUpdateRecoveryDirectoryURL
    ) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Saves the full Icon Studio project (including hidden layer visibility and all referenced assets)
    /// into a dedicated recovery directory before self-update termination, throwing if an export is active,
    /// an unrecovered prior snapshot exists, or any asset/write fails. Leaves normal autosave untouched.
    func savePendingUpdateRecoverySnapshot(to directory: URL = StudioViewModel.pendingUpdateRecoveryDirectoryURL) throws {
        try IconSession.save(project: project, assets: assets, hidden: hiddenLayerIDs,
                             recovery: true, exporting: isExporting, to: directory)
    }

    /// Restores a pending pre-update Icon Studio project snapshot on relaunch (if present).
    /// Never restores a snapshot saved by the currently running process, and fails closed
    /// WITHOUT deleting the recovery directory if any referenced asset is missing or unreadable.
    @discardableResult
    func restorePendingUpdateRecoverySnapshotIfPresent(
        from directory: URL = StudioViewModel.pendingUpdateRecoveryDirectoryURL,
        allowSamePIDForTesting: Bool = false
    ) -> Bool {
        let snapshot: (project: IconProject, hidden: Set<UUID>, assets: [String: Data])
        do {
            guard let recovered = try IconSession.restore(from: directory, allowSamePIDForTesting: allowSamePIDForTesting)
                else { return false }
            snapshot = recovered
        } catch {
            sessionAutosaveTask?.cancel()
            sessionAutosaveTask = nil
            return false
        }
        assets = snapshot.assets
        project = snapshot.project
        hiddenLayerIDs = snapshot.hidden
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
        Self.clearPendingUpdateRecoverySnapshot(at: directory)
        scheduleLiveRender()
        return true
    }
    #endif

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
            let preview = try IconPreview(project: snapshotProject, assets: snapshotAssets, appearance: snapshotAppearance,
                previewSize: StudioMetrics.livePreviewCanvasSize, dockSize: StudioMetrics.dockIconCanvasSize,
                faviconSize: StudioMetrics.favicon16PixelSize, traySize: StudioMetrics.trayRenderPixels,
                trayPlacementSize: Int(StudioMetrics.trayPreview18Size))
            previewImage = preview.previewImage
            studioPreviewImage = preview.studioPreviewImage
            fullBleedCanvasImage = preview.fullBleedCanvasImage
            fullBleedPreviewImage = preview.fullBleedPreviewImage
            backgroundOnlyPreviewImage = preview.backgroundOnlyPreviewImage
            foregroundOnlyPreviewImage = preview.foregroundOnlyPreviewImage
            freeformDesktopPreviewImage = preview.freeformDesktopPreviewImage
            favicon16PreviewImage = preview.favicon16PreviewImage
            trayPreviewLight = preview.trayPreviewLight
            trayPreviewDark = preview.trayPreviewDark
            trayPreviewColor = preview.trayPreviewColor
            trayPreviewLightAttention = preview.trayPreviewLightAttention
            trayPreviewDarkAttention = preview.trayPreviewDarkAttention
            trayPreviewColorAttention = preview.trayPreviewColorAttention
            androidNotifyPreviewImage = preview.androidNotifyPreviewImage
            trayOpticalPlacement = preview.trayOpticalPlacement
            craftAuditReport = preview.craftAuditReport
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
            let result = try IconExportWorkflow.export(project: snapshotProject, assets: snapshotAssets,
                targets: orderedTargets, to: outputDirectory, requireCar: false, appearance: snapshotAppearance)
            return StudioExportSummary(
                outputDirectory: outputDirectory,
                exportedPlatforms: result.outputs.compactMap { PlatformTarget(rawValue: $0.target) },
                totalFiles: result.totalFiles,
                warnings: result.outputs.flatMap(\.warnings),
                assetsCarCompiled: result.assetsCarCompiled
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
}
