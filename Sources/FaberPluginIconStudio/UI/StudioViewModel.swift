import FaberIconCore
import AppKit
import CoreGraphics
import Foundation
import FaberCore
import FaberProtocol
import FaberRust
import Observation
import SwiftUI

/// Context Wall display modes in the center stage (`⌘1`–`⌘9`).
enum ContextMode: String, CaseIterable, Identifiable, Sendable {
    case studio
    case macOS
    case windows
    case linux
    case iOS
    case android
    case web
    case optical
    case compare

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
        case .compare: return "Compare"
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
        case .compare: return "square.grid.2x2"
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
        case .compare: return "9"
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
    private let workspace: IconWorkspace
    var project: IconProject {
        get { workspace.project }
        set { workspace.project = newValue }
    }
    var assets: [String: Data] {
        get { workspace.assets }
        set { workspace.assets = newValue }
    }
    var hiddenLayerIDs: Set<UUID> {
        get { workspace.hiddenLayerIDs }
        set { workspace.hiddenLayerIDs = newValue }
    }
    var selectedLayerID: UUID? {
        get { workspace.selectedLayerID }
        set { workspace.selectedLayerID = newValue }
    }
    var isStandaloneIconMode: Bool {
        get { workspace.isStandaloneIconMode }
        set { workspace.isStandaloneIconMode = newValue }
    }
    var hasManualProjectNameOverride: Bool {
        get { workspace.hasManualProjectNameOverride }
        set { workspace.hasManualProjectNameOverride = newValue }
    }
    var hasManualBundleIDOverride: Bool {
        get { workspace.hasManualBundleIDOverride }
        set { workspace.hasManualBundleIDOverride = newValue }
    }
    var linkedProjectURL: URL? {
        get { workspace.linkedProjectURL }
        set { workspace.linkedProjectURL = newValue }
    }
    var discoveredProjectIcons: [DiscoveredProjectIcon] {
        get { workspace.discoveredProjectIcons }
    }
    var activeProjectIconID: String? {
        get { workspace.activeProjectIconID }
    }
    var activeTrayProjectIconID: String? {
        get { workspace.activeTrayProjectIconID }
    }
    var lastSampledTextureAssetPath: String? {
        get { workspace.lastSampledTextureAssetPath }
        set { workspace.lastSampledTextureAssetPath = newValue }
    }
    var sampledTextureName: String? {
        get { workspace.sampledTextureName }
        set { workspace.sampledTextureName = newValue }
    }
    var customTrayAssetName: String? {
        get { workspace.customTrayAssetName }
        set { workspace.customTrayAssetName = newValue }
    }

    func editMetadata(_ text: String, bundle: Bool) {
        workspace.editMetadata(text, bundle: bundle)
        scheduleSessionAutosave()
    }

    func syncFromWorkbenchProject(name: String, bundleIdentifier: String?, projectURL: URL? = nil,
                                   forceReloadIcons: Bool = false) {
        if workspace.syncFromWorkbenchProject(name: name, bundleIdentifier: bundleIdentifier,
            projectURL: projectURL, forceReloadIcons: forceReloadIcons) {
            presentWorkspace()
        }
        rebindLiveFileWatch()
    }

    func resumeStandaloneIconMode() {
        guard !isolatedExportFixture else { return }
        if workspace.resumeStandalone(from: sessionDirectoryURL) {
            syncFillMode(for: project.background)
            scheduleLiveRender(previewOnly: true)
            statusMessage = workspace.statusMessage
        }
        if enableSessionAutosave {
            loadComparisonBoardState()
        }
        if let issue = workspace.sessionIssue { errorMessage = issue }
        rebindLiveFileWatch()
    }

    func enterStandaloneIconMode() {
        workspace.enterStandaloneIconMode(sessionDirectory: sessionDirectoryURL)
        presentWorkspace()
        if let issue = workspace.sessionIssue { errorMessage = issue }
        rebindLiveFileWatch()
    }

    @discardableResult
    func importDiscoveredIcons(from repoURL: URL) -> ProjectIconDiscoveryResult {
        let result = workspace.importDiscoveredIcons(from: repoURL)
        presentWorkspace()
        rebindLiveFileWatch()
        return result
    }

    func selectDiscoveredProjectIcon(_ icon: DiscoveredProjectIcon) {
        workspace.selectDiscoveredProjectIcon(icon)
        presentWorkspace()
        rebindLiveFileWatch()
    }

    private func presentWorkspace() {
        syncFillMode(for: project.background)
        scheduleLiveRender(previewOnly: true)
        errorMessage = isStandaloneIconMode ? (workspace.errorMessage ?? workspace.sessionIssue) : workspace.errorMessage
        statusMessage = workspace.statusMessage
    }

    private func syncFillMode(for spec: BackgroundSpec) {
        switch spec {
        case .solid:
            backgroundFillMode = .solid
        case .gradient:
            backgroundFillMode = .gradient
        case .proceduralMaterial:
            backgroundFillMode = .gradient
        case .fullBleedImage:
            backgroundFillMode = .image
        }
        syncBackgroundEditorControls(with: spec)
        if let texture = project.backgroundTexture {
            if texture.kind != .customImage {
                lastTextureKind = texture.kind
            }
            if texture.intensity.isFinite {
                lastTextureIntensity = min(max(texture.intensity, 0.0), 1.0)
            }
        }
    }

    // MARK: - Stage & Appearance State
    var selectedAppearance: IconAppearance = .defaultLight {
        didSet {
            if selectedAppearance != oldValue {
                scheduleLiveRender(previewOnly: true)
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

    // MARK: - Multi-Icon Comparison State (Shared CLI-First Engine, No 3-Icon Cap)
    private var board = IconCompareBoardState()
    private var comparisonSources: [UUID: IconCompareSource] = [:]
    var comparisonItems: [IconCompareItem] { board.items.map(comparisonTile) }
    var compareDensity: IconCompareLayoutDensity {
        get { IconCompareLayoutDensity(rawValue: board.density) ?? .comfortable }
        set { updateComparison { $0.density = newValue.rawValue } }
    }
    var compareBackdrop: IconCompareBackdrop {
        get { IconCompareBackdrop(rawValue: board.backdrop) ?? .checkerboard }
        set { updateComparison { $0.backdrop = newValue.rawValue } }
    }
    var selectedCompareItemID: UUID? {
        get { board.selectedItemID }
        set { updateComparison { _ = IconComparisonBoard.select(id: newValue, in: &$0) } }
    }
    @ObservationIgnored
    weak var activeUndoManager: UndoManager?

    /// Shared CLI-first comparison state path: defaults to `~/.faber/icon-compare-state.json`
    /// in production (matching `faber icon-compare`), or isolated inside `sessionDirectoryURL` in tests.
    var comparisonBoardStateURL: URL {
        if sessionDirectoryURL == Self.defaultSessionDirectoryURL {
            return IconComparisonBoard.defaultStateURL
        }
        return sessionDirectoryURL.appendingPathComponent("icon-compare-state.json")
    }

    /// Comparison items ordered with pinned items anchored at the front while preserving relative order.
    var orderedComparisonItems: [IconCompareItem] {
        board.orderedItems.map(comparisonTile)
    }

    // MARK: - Background & Tray UI State
    var backgroundFillMode: BackgroundFillMode = .solid
    var customBackgroundColor: Color = BackgroundFillPalette.defaultSolidSwatch.color
    var gradientStartColor: Color = BackgroundFillPalette.defaultGradientSwatch.startColor
    var gradientEndColor: Color = BackgroundFillPalette.defaultGradientSwatch.endColor
    var gradientDirection: GradientDirectionPreset = BackgroundFillPalette.defaultGradientSwatch.direction
    var lastTexturePreset: MaterialPresetID = BackgroundFillPalette.defaultTexturePreset
    var lastTextureKind: BackgroundTextureKind = .paperGrain
    var lastTextureIntensity: Double = BackgroundTextureSpec.defaultIntensity
    var customOverlayName: String?

    private var activeUITexture: BackgroundTextureSpec? {
        project.backgroundTexture ?? project.background.decomposedBaseAndTexture().texture
    }
    var isTextureEnabled: Bool { activeUITexture != nil }
    var activeTextureKind: BackgroundTextureKind? { activeUITexture?.kind }
    var activeTextureIntensity: Double {
        let raw = activeUITexture?.intensity ?? lastTextureIntensity
        return raw.isFinite ? min(max(raw, 0.0), 1.0) : lastTextureIntensity
    }
    var activeCustomOverlayLabel: String? {
        guard project.backgroundTexture?.kind == .customImage else { return nil }
        return customOverlayName ?? project.backgroundTexture?.assetPath
    }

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
    private(set) var platformPreviewImages: [PlatformTarget: CGImage] = [:]
    private(set) var platformFullBleedCanvasImages: [PlatformTarget: CGImage] = [:]
    private(set) var platformForegroundOnlyImages: [PlatformTarget: CGImage] = [:]
    private(set) var platformFreeformDesktopImages: [PlatformTarget: CGImage] = [:]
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
    enum StudioImporterKind: String, Identifiable, Equatable, Sendable {
        case foreground
        case backgroundSample
        case textureOverlay
        case customTray
        case comparisonIcons

        var id: String { rawValue }
    }

    var activeImporter: StudioImporterKind?
    var isImportingForeground: Bool {
        get { activeImporter == .foreground }
        set {
            if newValue {
                activeImporter = .foreground
            } else if activeImporter == .foreground {
                activeImporter = nil
            }
        }
    }
    var isSamplingBackground: Bool {
        get { activeImporter == .backgroundSample }
        set {
            if newValue {
                activeImporter = .backgroundSample
            } else if activeImporter == .backgroundSample {
                activeImporter = nil
            }
        }
    }
    var isImportingTextureOverlay: Bool {
        get { activeImporter == .textureOverlay }
        set {
            if newValue {
                activeImporter = .textureOverlay
            } else if activeImporter == .textureOverlay {
                activeImporter = nil
            }
        }
    }
    var isImportingCustomTray: Bool {
        get { activeImporter == .customTray }
        set {
            if newValue {
                activeImporter = .customTray
            } else if activeImporter == .customTray {
                activeImporter = nil
            }
        }
    }
    var isImportingComparisonIcons: Bool {
        get { activeImporter == .comparisonIcons }
        set {
            if newValue {
                activeImporter = .comparisonIcons
            } else if activeImporter == .comparisonIcons {
                activeImporter = nil
            }
        }
    }
    var isShowingExportSheet: Bool = false
    private var isolatedExportFixture = false
    var isExporting: Bool = false

    func presentIsolatedExportFixture() {
        workspace.cancelAutosave()
        isolatedExportFixture = true
        isShowingExportSheet = true
    }

    enum ExportRequestError: LocalizedError, Equatable {
        case busy, emptySelection

        var errorDescription: String? {
            switch self {
            case .busy: "An export is already in progress."
            case .emptySelection: "Select at least one export platform."
            }
        }
    }
    var lastExportSummary: StudioExportSummary?

    // MARK: - Private Pipeline Controls
    @ObservationIgnored
    private let enableDebouncedIctool: Bool
    @ObservationIgnored
    private let ictoolDebounceNanoseconds: UInt64
    @ObservationIgnored
    private let enableSessionAutosave: Bool
    @ObservationIgnored
    private let enableLiveFileWatch: Bool
    @ObservationIgnored
    private let sessionAutosaveDebounceNanoseconds: UInt64
    @ObservationIgnored
    private let sessionDirectoryURL: URL
    @ObservationIgnored
    private var fileWatcher: IconStudioFileWatcher?

    var externalConflictPending: Bool { workspace.externalConflictPending }
    var externalReloadCount: Int { workspace.externalReloadCount }
    var autosaveWriteCount: Int { workspace.autosaveWriteCount }
    var hasSessionIssue: Bool { workspace.sessionIssue != nil }

    /// Default live Studio session directory routed strictly through `FaberEnvironment`.
    static var defaultSessionDirectoryURL: URL {
        FaberEnvironment.current.studioSessionDir
    }

    init(
        fixtureMode: Bool = false,
        enableDebouncedIctool: Bool = true,
        ictoolDebounceNanoseconds: UInt64 = StudioMetrics.ictoolDebounceNanoseconds,
        enableSessionAutosave: Bool? = nil,
        sessionAutosaveDebounceNanoseconds: UInt64 = 300_000_000,
        sessionDirectoryURL: URL? = nil,
        enableLiveFileWatch: Bool? = nil
    ) {
        self.isolatedExportFixture = fixtureMode
        self.enableDebouncedIctool = enableDebouncedIctool
        self.ictoolDebounceNanoseconds = ictoolDebounceNanoseconds
        let resolvedAutosave = enableSessionAutosave ?? enableDebouncedIctool
        self.enableSessionAutosave = resolvedAutosave
        self.enableLiveFileWatch = enableLiveFileWatch ?? (resolvedAutosave && !fixtureMode)
        self.sessionAutosaveDebounceNanoseconds = sessionAutosaveDebounceNanoseconds
        self.sessionDirectoryURL = sessionDirectoryURL ?? Self.defaultSessionDirectoryURL

        let starterArt = IconFixturePolicy.starter(
            template: StarterArtwork.loadIconTemplateSVGData(), templateName: StarterArtwork.templateSVGAssetName,
            emblem: try? StarterArtwork.generateStarterEmblemPNG(), emblemName: StarterArtwork.defaultAssetName)
        let starter = IconProject(
            name: "Faber",
            bundleIdentifier: "review.faber.app",
            background: .solid(BackgroundFillPalette.defaultSolidSwatch.srgb),
            foregroundLayers: starterArt.layers
        )
        self.workspace = IconWorkspace(project: starter, assets: starterArt.assets, neutral: BackgroundFillPalette.defaultSolidSwatch.srgb)

        scheduleLiveRender(previewOnly: true)
    }

    // MARK: - Derived Properties

    var selectedLayerIndex: Int? { workspace.selectedLayerIndex }
    var selectedLayer: ForegroundLayer? { workspace.selectedLayer }
    var visibleProject: IconProject { workspace.visibleProject }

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
        guard let check = selectedMaskPlatform.overflowCheck else { return nil }
        let measurement = check == .androidSafeZoneClipping
            ? craftAuditReport.androidSafeZoneOverflowRatio : craftAuditReport.pwaSafeZoneOverflowRatio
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
        case .image:
            if let path = lastSampledTextureAssetPath, assets[path]?.isEmpty == false {
                applyBackgroundTransition(
                    to: .fullBleedImage(assetPath: path),
                    fillMode: .image,
                    sampledName: sampledTextureName,
                    undoManager: undoManager,
                    actionName: "Switch Background to Image"
                )
            } else {
                isSamplingBackground = true
            }
        }
    }

    func setTextureEnabled(_ enabled: Bool, undoManager: UndoManager? = nil) {
        let currentBase = project.background
        let decomposed = currentBase.decomposedBaseAndTexture()
        let isLegacyMaterial: Bool = {
            if case .proceduralMaterial = currentBase { return true }
            return false
        }()
        let targetBase = isLegacyMaterial ? decomposed.base : currentBase
        let targetMode: BackgroundFillMode = isLegacyMaterial ? .gradient : backgroundFillMode
        let targetTexture: BackgroundTextureSpec?
        let targetDarkTexture: BackgroundTextureSpec?
        if enabled {
            if let existing = project.backgroundTexture {
                targetTexture = existing
            } else if isLegacyMaterial, let legacyOverlay = decomposed.texture {
                targetTexture = legacyOverlay
            } else {
                targetTexture = BackgroundTextureSpec(kind: lastTextureKind, intensity: lastTextureIntensity)
            }
            if let targetTexture, targetTexture.kind != .customImage {
                lastTextureKind = targetTexture.kind
            }
            targetDarkTexture = project.appearanceBackgroundTextures?[.dark]
        } else {
            targetTexture = nil
            targetDarkTexture = nil
        }
        applyBackgroundStateTransition(
            to: targetBase,
            texture: targetTexture,
            darkTexture: targetDarkTexture,
            fillMode: targetMode,
            sampledName: isLegacyMaterial ? nil : sampledTextureName,
            undoManager: undoManager,
            actionName: enabled ? "Enable Background Texture" : "Disable Background Texture"
        )
    }

    func selectTextureKind(_ kind: BackgroundTextureKind, undoManager: UndoManager? = nil) {
        if kind == .customImage,
           project.backgroundTexture?.kind != .customImage || project.backgroundTexture?.assetPath == nil {
            isImportingTextureOverlay = true
            return
        }
        let currentBase = project.background
        let isLegacyMaterial: Bool = {
            if case .proceduralMaterial = currentBase { return true }
            return false
        }()
        let targetBase = isLegacyMaterial ? currentBase.decomposedBaseAndTexture().base : currentBase
        let targetMode: BackgroundFillMode = isLegacyMaterial ? .gradient : backgroundFillMode
        let intensity = project.backgroundTexture?.intensity ?? lastTextureIntensity
        let assetPath = kind == .customImage ? project.backgroundTexture?.assetPath : nil
        lastTextureKind = kind
        applyBackgroundStateTransition(
            to: targetBase,
            texture: BackgroundTextureSpec(kind: kind, intensity: intensity, assetPath: assetPath),
            darkTexture: project.appearanceBackgroundTextures?[.dark],
            fillMode: targetMode,
            sampledName: isLegacyMaterial ? nil : sampledTextureName,
            undoManager: undoManager,
            actionName: "Change Background Texture"
        )
    }

    func setTextureIntensity(_ intensity: Double, undoManager: UndoManager? = nil) {
        let clamped = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : lastTextureIntensity
        lastTextureIntensity = clamped
        let currentBase = project.background
        let decomposed = currentBase.decomposedBaseAndTexture()
        let isLegacyMaterial: Bool = {
            if case .proceduralMaterial = currentBase { return true }
            return false
        }()
        let targetBase = isLegacyMaterial ? decomposed.base : currentBase
        let targetMode: BackgroundFillMode = isLegacyMaterial ? .gradient : backgroundFillMode
        let activeKind = project.backgroundTexture?.kind ?? decomposed.texture?.kind ?? lastTextureKind
        let assetPath = activeKind == .customImage ? project.backgroundTexture?.assetPath : nil
        let seed = project.backgroundTexture?.seed
        applyBackgroundStateTransition(
            to: targetBase,
            texture: BackgroundTextureSpec(kind: activeKind, intensity: clamped, assetPath: assetPath, seed: seed),
            darkTexture: project.appearanceBackgroundTextures?[.dark],
            fillMode: targetMode,
            sampledName: isLegacyMaterial ? nil : sampledTextureName,
            undoManager: undoManager,
            actionName: "Adjust Texture Intensity"
        )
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
        applyBackgroundTransition(
            to: .proceduralMaterial(preset),
            fillMode: .gradient,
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
        actionName: String,
        expected: UInt64? = nil
    ) {
        applyBackgroundStateTransition(
            to: newBackground,
            texture: project.backgroundTexture,
            darkTexture: project.appearanceBackgroundTextures?[.dark],
            fillMode: newMode,
            sampledName: newSampledName,
            undoManager: undoManager,
            actionName: actionName,
            expected: expected,
            updatingTexture: false
        )
    }

    private func applyBackgroundStateTransition(
        to newBackground: BackgroundSpec,
        texture newTexture: BackgroundTextureSpec?,
        darkTexture newDarkTexture: BackgroundTextureSpec?,
        fillMode newMode: BackgroundFillMode,
        sampledName newSampledName: String?,
        undoManager: UndoManager?,
        actionName: String,
        expected: UInt64? = nil,
        updatingTexture: Bool = true
    ) {
        let previousMode = backgroundFillMode
        guard let inverse = workspace.applyBackgroundState(
            newBackground,
            texture: newTexture,
            darkTexture: newDarkTexture,
            sampledName: newSampledName,
            modeChanged: previousMode != newMode,
            expected: expected,
            updatingTexture: updatingTexture
        ) else { return }
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                target.applyBackgroundStateTransition(
                    to: inverse.spec,
                    texture: inverse.texture,
                    darkTexture: inverse.darkTexture,
                    fillMode: previousMode,
                    sampledName: inverse.sampledName,
                    undoManager: undoManager,
                    actionName: actionName,
                    expected: inverse.generation,
                    updatingTexture: true
                )
            }
            undoManager.setActionName(actionName)
        }

        backgroundFillMode = newMode
        syncBackgroundEditorControls(with: newBackground)
        if let activeTex = project.backgroundTexture {
            if activeTex.kind != .customImage { lastTextureKind = activeTex.kind }
            if activeTex.intensity.isFinite { lastTextureIntensity = min(max(activeTex.intensity, 0.0), 1.0) }
        }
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
            if case .gradient(let grad) = spec.decomposedBaseAndTexture().base {
                gradientStartColor = BackgroundFillPalette.color(from: grad.startColor)
                gradientEndColor = BackgroundFillPalette.color(from: grad.endColor)
                gradientDirection = GradientDirectionPreset.matching(grad)
            }
        case .fullBleedImage(let assetPath):
            lastSampledTextureAssetPath = assetPath
        }
    }

    func sampleBackground(from url: URL, undoManager: UndoManager? = nil) {
        presentImport(.texture, from: url, status: "Sampling background image…",
                      errorLabel: "Background sampling failed", undoManager: undoManager)
    }

    func importTextureOverlay(from url: URL, undoManager: UndoManager? = nil) {
        presentImport(.textureOverlay, from: url, status: "Importing texture overlay…",
                      errorLabel: "Texture overlay import failed", undoManager: undoManager)
    }

    func importForeground(from url: URL) {
        presentImport(.foreground, from: url, status: "Extracting foreground subject…",
                      errorLabel: "Foreground import failed")
    }

    private func presentImport(_ input: IconWorkspace.ArtworkInput, from url: URL, status: String,
                               errorLabel: String, undoManager: UndoManager? = nil) {
        statusMessage = status
        errorMessage = nil
        workspace.importArtwork(input, from: url) { [weak self] change in
            guard let self else { return }
            switch change {
            case .texture(let path, let name):
                self.applyBackgroundTransition(to: .fullBleedImage(assetPath: path), fillMode: .image,
                    sampledName: name, undoManager: undoManager, actionName: "Sample Background Image")
                self.statusMessage = "Sampled background from \(name)"
            case .textureOverlay(let path, let name):
                let currentBase = self.project.background
                let isLegacy: Bool = {
                    if case .proceduralMaterial = currentBase { return true }
                    return false
                }()
                let targetBase = isLegacy ? currentBase.decomposedBaseAndTexture().base : currentBase
                let targetMode: BackgroundFillMode = isLegacy ? .gradient : self.backgroundFillMode
                self.customOverlayName = name
                let overlay = BackgroundTextureSpec(kind: .customImage, intensity: self.activeTextureIntensity, assetPath: path)
                self.applyBackgroundStateTransition(
                    to: targetBase,
                    texture: overlay,
                    darkTexture: self.project.appearanceBackgroundTextures?[.dark],
                    fillMode: targetMode,
                    sampledName: isLegacy ? nil : self.sampledTextureName,
                    undoManager: undoManager,
                    actionName: "Import Texture Overlay"
                )
                self.statusMessage = "Applied texture overlay from \(name)"
            case .foreground(let name, let method):
                self.statusMessage = self.cutoutSummary(for: name, method: method)
                self.scheduleLiveRender()
            case .tray(let name):
                self.statusMessage = "Loaded custom tray glyph: \(name)"
                self.scheduleLiveRender()
            case .failure(let error):
                self.errorMessage = "\(errorLabel): \(error.localizedDescription)"
                self.statusMessage = nil
            }
        }
    }

    func addStarterEmblem() {
        do {
            workspace.insertStarter(try StarterArtwork.generateStarterEmblemPNG())
            errorMessage = nil
            scheduleLiveRender()
        } catch {
            errorMessage = "Could not create starter emblem: \(error.localizedDescription)"
        }
    }

    func toggleLayerVisibility(_ id: UUID) {
        workspace.toggleLayerVisibility(id)
        scheduleLiveRender()
    }

    func isLayerVisible(_ id: UUID) -> Bool { workspace.isLayerVisible(id) }

    private func reorder(_ undoManager: UndoManager?, applying edit: () -> Bool) -> Bool {
        let previousOrder = project.foregroundLayers.map(\.id)
        guard edit() else { return false }
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { [weak undoManager] target in
                target.restoreLayerOrder(previousOrder, undoManager: undoManager)
            }
            undoManager.setActionName("Reorder Layers")
        }
        statusMessage = "Reordered foreground layers"
        errorMessage = nil
        scheduleLiveRender()
        return true
    }

    @discardableResult
    func moveLayers(from source: IndexSet, to destination: Int, undoManager: UndoManager? = nil) -> Bool {
        reorder(undoManager) { workspace.moveLayers(from: source, to: destination) }
    }

    @discardableResult
    func moveLayer(id: UUID, toDestination destination: Int, undoManager: UndoManager? = nil) -> Bool {
        reorder(undoManager) { workspace.moveLayer(id: id, to: destination) }
    }

    @discardableResult
    func moveLayer(id: UUID, by delta: Int, undoManager: UndoManager? = nil) -> Bool {
        reorder(undoManager) { workspace.moveLayer(id: id, by: delta) }
    }

    @discardableResult
    func moveSelectedLayer(by delta: Int, undoManager: UndoManager? = nil) -> Bool {
        guard let id = selectedLayerID else { return false }
        return moveLayer(id: id, by: delta, undoManager: undoManager ?? activeUndoManager)
    }

    @discardableResult
    func bringLayerToFront(_ id: UUID, undoManager: UndoManager? = nil) -> Bool {
        moveLayer(id: id, toDestination: 0, undoManager: undoManager)
    }

    @discardableResult
    func sendLayerToBack(_ id: UUID, undoManager: UndoManager? = nil) -> Bool {
        moveLayer(id: id, toDestination: project.foregroundLayers.count, undoManager: undoManager)
    }

    @discardableResult
    func restoreLayerOrder(_ targetOrder: [UUID], undoManager: UndoManager? = nil) -> Bool {
        reorder(undoManager) { workspace.restoreLayerOrder(targetOrder) }
    }

    // MARK: - Comparison board projection

    private var comparisonFile: URL? { enableSessionAutosave ? comparisonBoardStateURL : nil }
    private var hasLoadedComparisonBoard = false

    private func comparisonTile(_ row: IconCompareRecord) -> IconCompareItem {
        let source = comparisonSources[row.id] ?? .unavailable(nil)
        let subtitle: String
        if case .unavailable = source { subtitle = "Image unavailable" } else { subtitle = row.subtitle }
        return IconCompareItem(id: row.id, title: row.title, subtitle: subtitle,
                               pixelDimensions: row.pixelDimensions, source: source, isPinned: row.isPinned)
    }

    @discardableResult
    private func updateComparison(live: Bool = false, reload: Bool = false,
                                  _ edit: (inout IconCompareBoardState) throws -> Void = { _ in }) -> Bool {
        do {
            let needsDiskHydration = reload || (!hasLoadedComparisonBoard && comparisonFile != nil)
            let initial = faber_icon_compare_initial_load_v1(needsDiskHydration, comparisonFile != nil)
                ? try IconComparisonBoard.loadState(from: comparisonBoardStateURL) : board
            let next = try IconComparisonBoard.update(at: comparisonFile, initial: initial) { state in
                if live { IconComparisonBoard.ensureLive(title: project.name, size: project.canvasSize, in: &state) }
                try edit(&state)
            }
            var sources: [UUID: IconCompareSource] = [:]
            for row in next.items {
                let rowKind: UInt8 = switch row.kind {
                case .liveStudio: 0
                case .snapshot: 1
                case .projectIcon: 2
                case .importedFile: 3
                }
                let file = row.sourcePath.map { URL(fileURLWithPath: $0).standardizedFileURL }
                let cached = comparisonSources[row.id]
                let hasCached = cached.map { $0.sourceURL?.standardizedFileURL == file && $0.staticImage != nil } ?? false
                // In-memory snapshots (file == nil) have no backing file to reload from; preserve cached images.
                let reloadFromDisk = reload && file != nil
                let preAction = faber_icon_compare_hydrate_source_v1(rowKind, reloadFromDisk, hasCached, file != nil, true, false)
                if preAction == 0 { sources[row.id] = .liveStudio; continue }
                if preAction == 1, let existing = cached { sources[row.id] = existing; continue }
                let decoded = file.flatMap { IconComparisonBoard.decodeImage(from: $0) }
                let matchedProject = file.flatMap { url in
                    discoveredProjectIcons.first { $0.url.standardizedFileURL == url }
                }
                let action = faber_icon_compare_hydrate_source_v1(
                    rowKind, reloadFromDisk, hasCached, file != nil, decoded != nil, matchedProject != nil
                )
                switch action {
                case 3:
                    if let image = decoded, let url = file {
                        sources[row.id] = .snapshot(image: image, capturedAt: Date(), fileURL: url)
                    }
                case 4:
                    if let image = decoded, let icon = matchedProject {
                        sources[row.id] = .discoveredProjectIcon(icon: icon, image: image)
                    }
                case 5:
                    if let image = decoded, let url = file {
                        sources[row.id] = .importedFile(url: url, image: image)
                    }
                default:
                    sources[row.id] = .unavailable(file)
                }
            }
            comparisonSources = sources
            board = next
            hasLoadedComparisonBoard = true
            errorMessage = nil
            return true
        } catch {
            errorMessage = "Could not update comparison board: \(error.localizedDescription)"
            return false
        }
    }

    func ensureLiveComparisonItem() { updateComparison(live: true) }

    @discardableResult
    func loadComparisonBoardState() -> Bool { updateComparison(live: true, reload: true) }

    @discardableResult
    func captureComparisonSnapshot(label: String? = nil) -> IconCompareItem? {
        guard let image = fullBleedCanvasImage ?? studioPreviewImage else {
            errorMessage = "No rendered icon available to snapshot."
            return nil
        }
        let subtitle = "\(selectedAppearance.displayName) · \(project.foregroundLayers.count) layers"
        return addComparisonImage(image, title: label ?? "", subtitle: subtitle)
    }

    @discardableResult
    func addComparisonImage(_ image: CGImage, title: String, subtitle: String = "Comparison",
                            pinned: Bool = false) -> IconCompareItem? {
        var created: IconCompareRecord?
        guard updateComparison(live: true, { state in
            created = try IconComparisonBoard.snapshot(image, title: title, subtitle: subtitle, pinned: pinned,
                                                       at: comparisonFile, in: &state)
        }), let row = created else { return nil }
        comparisonSources[row.id] = .snapshot(image: image, capturedAt: Date(),
            fileURL: row.sourcePath.map { URL(fileURLWithPath: $0).standardizedFileURL })
        statusMessage = "Captured \(row.title) to Compare (\(board.items.count) icons)"
        return comparisonTile(row)
    }

    @discardableResult
    func addComparisonIcons(from urls: [URL]) -> Int {
        var added = 0
        guard updateComparison(live: true, { state in
            added = IconComparisonBoard.addFiles(urls, to: &state).count
        }) else { return 0 }
        if added > 0 { statusMessage = "Added \(added) icons to Compare (\(board.items.count) total)" }
        else if !urls.isEmpty { errorMessage = "Could not add any new icons." }
        return added
    }

    @discardableResult
    func addDiscoveredProjectIconToCompare(_ icon: DiscoveredProjectIcon) -> Bool {
        addDiscoveredIcons([icon]) > 0
    }

    @discardableResult
    func addAllDiscoveredProjectIconsToCompare() -> Int {
        let added = addDiscoveredIcons(discoveredProjectIcons)
        if added == 0, !discoveredProjectIcons.isEmpty, errorMessage == nil {
            errorMessage = "Could not load any additional project icons into Compare."
        }
        return added
    }

    private func addDiscoveredIcons(_ icons: [DiscoveredProjectIcon]) -> Int {
        var added = 0
        guard updateComparison(live: true, { state in
            for icon in icons {
                let url = icon.url.standardizedFileURL
                guard let image = IconComparisonBoard.decodeImage(from: url) else { continue }
                let row = IconCompareRecord(title: icon.displayName,
                    subtitle: "\(icon.platform.displayName) · \(icon.detailSubtitle)",
                    pixelWidth: image.width, pixelHeight: image.height, kind: .projectIcon, sourcePath: url.path)
                if IconComparisonBoard.append(row, in: &state) { added += 1 }
            }
        }) else { return 0 }
        if added > 0 { statusMessage = "Loaded \(added) project icons into Compare" }
        return added
    }

    func togglePinComparisonItem(_ id: UUID) {
        updateComparison { _ = IconComparisonBoard.togglePin(id: id, in: &$0) }
    }

    func removeComparisonItem(_ id: UUID) {
        updateComparison { _ = IconComparisonBoard.remove(id: id, from: &$0) }
    }

    func clearUnpinnedComparisonItems() {
        updateComparison(live: true) { IconComparisonBoard.clearUnpinned(in: &$0) }
    }

    func moveComparisonItem(_ id: UUID, by delta: Int) {
        updateComparison { _ = IconComparisonBoard.move(id, by: delta, in: &$0) }
    }

    func loadComparisonItemIntoStudio(_ id: UUID) {
        guard let item = comparisonItems.first(where: { $0.id == id }) else { return }
        switch item.source {
        case .unavailable:
            errorMessage = "Comparison image unavailable."
        case .liveStudio:
            contextMode = .studio
        case .discoveredProjectIcon(let icon, _):
            selectDiscoveredProjectIcon(icon)
            contextMode = .studio
        case .importedFile(let url, _):
            if url.pathExtension.lowercased() == "icon" {
                do {
                    try workspace.loadComparisonBundle(url)
                    statusMessage = "Loaded Apple icon bundle: \(url.lastPathComponent)"
                    errorMessage = nil
                    scheduleLiveRender()
                } catch {
                    errorMessage = "Could not open icon bundle: \(error.localizedDescription)"
                }
            } else {
                importForeground(from: url)
            }
            contextMode = .studio
        case .snapshot:
            selectedCompareItemID = id
        }
    }

    func comparisonImage(for item: IconCompareItem) -> CGImage? {
        item.source.isLiveStudio ? fullBleedCanvasImage ?? studioPreviewImage : item.source.staticImage
    }

    func deleteLayer(_ id: UUID) {
        workspace.deleteLayer(id)
        scheduleLiveRender()
    }

    func updateSelectedLayer(_ transform: (inout ForegroundLayer) -> Void) {
        workspace.updateSelectedLayer(transform)
        scheduleLiveRender()
    }

    func fullBleedPreviewImage(for target: PlatformTarget) -> CGImage? {
        platformPreviewImages[target] ?? fullBleedPreviewImage
    }

    func fullBleedCanvasImage(for target: PlatformTarget) -> CGImage? {
        platformFullBleedCanvasImages[target] ?? fullBleedCanvasImage
    }

    func foregroundOnlyPreviewImage(for target: PlatformTarget) -> CGImage? {
        platformForegroundOnlyImages[target] ?? foregroundOnlyPreviewImage
    }

    func freeformDesktopPreviewImage(for target: PlatformTarget) -> CGImage? {
        platformFreeformDesktopImages[target]
            ?? platformForegroundOnlyImages[target]
            ?? freeformDesktopPreviewImage
            ?? foregroundOnlyPreviewImage
    }

    func activePlatformTarget(for mode: ContextMode? = nil) -> PlatformTarget? {
        switch mode ?? contextMode {
        case .macOS, .iOS: return .apple
        case .android: return androidMaskMode.usesLayeredDepth ? .harmony : .android
        case .windows: return .windows
        case .linux: return .linux
        case .web: return .web
        case .studio, .optical, .compare: return nil
        }
    }

    func setSelectedLayerPlatformScale(_ scale: Double, for target: PlatformTarget) {
        guard scale.isFinite else { return }
        let clamped = min(
            max(scale, ForegroundLayer.validScaleRange.lowerBound),
            ForegroundLayer.validScaleRange.upperBound
        )
        updateSelectedLayer { layer in
            var ov = layer.platformTransforms?[target] ?? LayerTransformOverride()
            ov.scale = clamped
            layer.setPlatformTransform(ov, for: target)
        }
    }

    func resetSelectedLayerPlatformTransform(for target: PlatformTarget) {
        updateSelectedLayer { layer in
            layer.setPlatformTransform(nil, for: target)
        }
    }

    func autoFitSelectedLayerScale(for target: PlatformTarget) {
        guard let layer = selectedLayer,
              let assetData = assets[layer.assetPath],
              let suggested = OpticalInkMetrics.suggestedSafeZoneScale(layer: layer, assetData: assetData, for: target) else {
            return
        }
        setSelectedLayerPlatformScale(suggested, for: target)
    }

    func resetSelectedLayerTransform() {
        workspace.resetSelectedLayerTransform()
        scheduleLiveRender()
    }

    func backgroundStyle(for target: PlatformTarget) -> PlatformBackgroundStyle {
        workspace.backgroundStyle(for: target)
    }

    func usesBackgroundPlate(for target: PlatformTarget) -> Bool {
        workspace.usesBackgroundPlate(for: target)
    }

    func setBackgroundStyle(_ style: PlatformBackgroundStyle, for target: PlatformTarget) {
        workspace.setBackgroundStyle(style, for: target)
        scheduleLiveRender()
    }

    // MARK: - Live Session Autosave (Debounced ~300ms) & Live File Watching

    func scheduleSessionAutosave(isDirtyDoc: Bool = true) {
        if isDirtyDoc {
            workspace.markDocumentDirty()
        }
        guard faber_icon_workspace_autosave_gate_v1(
            enableSessionAutosave, true, isolatedExportFixture, workspace.sessionIssue != nil || workspace.externalConflictPending, false
        ) else { return }
        workspace.scheduleAutosave(
            to: sessionDirectoryURL,
            delay: sessionAutosaveDebounceNanoseconds,
            isDirtyDoc: isDirtyDoc
        ) { [weak self] error in
            self?.errorMessage = "Autosave failed: \(error.localizedDescription)"
        }
    }

    private func currentWatchTarget() -> IconStudioFileWatcher.Target? {
        if isStandaloneIconMode {
            return IconStudioFileWatcher.Target(
                directory: sessionDirectoryURL,
                manifestName: "faber.json",
                isStandalone: true,
                singleFileURL: nil,
                activeIconID: nil
            )
        }
        guard let activeID = activeProjectIconID,
              let icon = discoveredProjectIcons.first(where: { $0.id == activeID }) else {
            return nil
        }
        if icon.kind == .appleIconBundle {
            return IconStudioFileWatcher.Target(
                directory: icon.url,
                manifestName: "icon.json",
                isStandalone: false,
                singleFileURL: nil,
                activeIconID: icon.id
            )
        }
        return IconStudioFileWatcher.Target(
            directory: icon.url.deletingLastPathComponent(),
            manifestName: nil,
            isStandalone: false,
            singleFileURL: icon.url,
            activeIconID: icon.id
        )
    }

    private func computeDigest(for target: IconStudioFileWatcher.Target) -> String? {
        if let manifestName = target.manifestName {
            return try? IconSession.bundleContentDigest(directory: target.directory, manifestName: manifestName)
        }
        guard let singleFile = target.singleFileURL,
              let raw = try? Data(contentsOf: singleFile) else {
            return nil
        }
        return SafeFileIO.sha256Hex(raw)
    }

    func rebindLiveFileWatch() {
        let target = currentWatchTarget()
        if let target {
            workspace.recordDiskBaseline(digest: computeDigest(for: target))
        } else {
            workspace.recordDiskBaseline(digest: nil)
        }
        guard enableLiveFileWatch, !isolatedExportFixture else {
            fileWatcher?.stop()
            return
        }
        if fileWatcher == nil {
            fileWatcher = IconStudioFileWatcher { [weak self] firedTarget in
                self?.handleWatcherEvent(firedTarget)
            }
        }
        fileWatcher?.updateTarget(target)
    }

    func stopLiveFileWatch() {
        fileWatcher?.stop()
        fileWatcher = nil
    }

    private func handleWatcherEvent(_ firedTarget: IconStudioFileWatcher.Target) {
        let activeTarget = currentWatchTarget()
        let activeMatches = activeTarget == firedTarget
        let linkedIcon: DiscoveredProjectIcon? = firedTarget.isStandalone
            ? nil
            : firedTarget.activeIconID.flatMap { id in discoveredProjectIcons.first(where: { $0.id == id }) }
        applyExternalEvent(
            directory: firedTarget.directory,
            manifestName: firedTarget.manifestName,
            activeModeMatches: activeMatches,
            linkedIcon: linkedIcon
        )
    }

    /// Manually or test-driven external reload check routed through the same Rust decision kernel as `IconStudioFileWatcher`.
    func reloadFromDiskNow(
        fromDirectory overrideDirectory: URL? = nil,
        manifestName overrideManifestName: String? = nil,
        isStandaloneEvent: Bool? = nil
    ) {
        let directory = overrideDirectory ?? currentWatchTarget()?.directory ?? sessionDirectoryURL
        let manifestName = overrideManifestName ?? currentWatchTarget()?.manifestName ?? "faber.json"
        let eventIsStandalone = isStandaloneEvent ?? (overrideDirectory == nil ? isStandaloneIconMode : (manifestName == "faber.json"))
        let activeMatches = (eventIsStandalone == isStandaloneIconMode)
            && (overrideDirectory == nil || directory.standardizedFileURL == (currentWatchTarget()?.directory ?? sessionDirectoryURL).standardizedFileURL)
        let linkedIcon: DiscoveredProjectIcon? = eventIsStandalone
            ? nil
            : activeProjectIconID.flatMap { id in discoveredProjectIcons.first(where: { $0.id == id }) }
        applyExternalEvent(
            directory: directory,
            manifestName: manifestName,
            activeModeMatches: activeMatches,
            linkedIcon: linkedIcon
        )
    }

    private func applyExternalEvent(
        directory: URL,
        manifestName: String?,
        activeModeMatches: Bool,
        linkedIcon: DiscoveredProjectIcon?
    ) {
        let plan = workspace.applyExternalReloadEvent(
            directory: directory,
            manifestName: manifestName,
            activeModeMatches: activeModeMatches,
            linkedIcon: linkedIcon
        )
        switch plan.action {
        case 1:
            syncFillMode(for: project.background)
            if plan.render_preview_only {
                scheduleLiveRender(previewOnly: true)
            }
            if plan.clear_error {
                errorMessage = nil
            }
        case 2, 3:
            errorMessage = isStandaloneIconMode ? (workspace.errorMessage ?? workspace.sessionIssue) : workspace.errorMessage
        default:
            if plan.clear_error && workspace.sessionIssue == nil && !workspace.externalConflictPending {
                errorMessage = nil
            }
        }
    }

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
        try workspace.saveRecovery(exporting: isExporting, to: directory)
    }

    /// Restores a pending pre-update Icon Studio project snapshot on relaunch (if present).
    /// Never restores a snapshot saved by the currently running process, and fails closed
    /// WITHOUT deleting the recovery directory if any referenced asset is missing or unreadable.
    @discardableResult
    func restorePendingUpdateRecoverySnapshotIfPresent(
        from directory: URL = StudioViewModel.pendingUpdateRecoveryDirectoryURL,
        allowSamePIDForTesting: Bool = false
    ) -> Bool {
        guard workspace.restoreUpdate(from: directory, allowSamePID: allowSamePIDForTesting) else { return false }
        syncFillMode(for: project.background)
        scheduleLiveRender()
        return true
    }

    // MARK: - Tray / Menu Bar Controls

    func updateTraySpec(_ transform: (inout TrayIconSpec) -> Void) {
        workspace.updateTray(transform)
        scheduleLiveRender()
    }

    func resetTrayToAutoFromForeground() {
        workspace.resetTray()
        statusMessage = "Tray icon synced from foreground layers"
        scheduleLiveRender()
    }

    func importCustomTray(from url: URL) {
        presentImport(.tray, from: url, status: "Importing custom tray glyph…", errorLabel: "Custom tray import failed")
    }

    // MARK: - Always-Synced Live Preview + Debounced ictool Pipeline

    func scheduleLiveRender(previewOnly: Bool = false) {
        isIctoolSynced = false
        usedNativeIctool = false
        isSyncingIctool = false
        do {
            let plan = try workspace.preview(
                appearance: selectedAppearance, previewSize: StudioMetrics.livePreviewCanvasSize,
                dockSize: StudioMetrics.dockIconCanvasSize, faviconSize: StudioMetrics.favicon16PixelSize,
                traySize: StudioMetrics.trayRenderPixels, trayPlacementSize: Int(StudioMetrics.trayPreview18Size),
                renderSize: StudioMetrics.ictoolRenderSize, debounce: ictoolDebounceNanoseconds,
                autosave: workspace.sessionWritable(enabled: enableSessionAutosave, previewOnly: previewOnly),
                fixture: isolatedExportFixture, enabled: enableDebouncedIctool,
                currentAppearance: { [weak self] in self?.selectedAppearance }
            ) { [weak self] images in
                guard let self else { return }
                if let images {
                    self.previewImage = images.dock
                    if let studio = images.studio { self.studioPreviewImage = studio }
                    self.isIctoolSynced = true
                    self.usedNativeIctool = images.native
                }
                self.isSyncingIctool = false
            }
            isSyncingIctool = plan.refining
            if plan.save { scheduleSessionAutosave() }
            let preview = plan.images
            previewImage = preview.previewImage
            studioPreviewImage = preview.studioPreviewImage
            fullBleedCanvasImage = preview.fullBleedCanvasImage
            fullBleedPreviewImage = preview.fullBleedPreviewImage
            backgroundOnlyPreviewImage = preview.backgroundOnlyPreviewImage
            foregroundOnlyPreviewImage = preview.foregroundOnlyPreviewImage
            freeformDesktopPreviewImage = preview.freeformDesktopPreviewImage
            platformPreviewImages = preview.platformPreviewImages
            platformFullBleedCanvasImages = preview.platformFullBleedCanvasImages
            platformForegroundOnlyImages = preview.platformForegroundOnlyImages
            platformFreeformDesktopImages = preview.platformFreeformDesktopImages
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
            errorMessage = isStandaloneIconMode ? (workspace.errorMessage ?? workspace.sessionIssue) : workspace.errorMessage
        } catch {
            errorMessage = "Preview render failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Universal All-Platform Export

    func exportPlatforms(
        _ targets: Set<PlatformTarget>,
        to outputDirectory: URL,
        revealInFinder: Bool = true
    ) async throws -> StudioExportSummary {
        // Recheck at the effect boundary. A picker callback can outlive the original button state.
        switch IconFixturePolicy.authorization(fixture: isolatedExportFixture, picker: false,
            count: targets.count, busy: isExporting) {
        case 0: break
        case 1: throw ExportSceneFixtureError.realExportForbiddenInFixtureMode
        case 2: throw ExportRequestError.busy
        default: throw ExportRequestError.emptySelection
        }
        let accessed = outputDirectory.startAccessingSecurityScopedResource()
        isExporting = true
        errorMessage = nil

        defer {
            isExporting = false
            if accessed { outputDirectory.stopAccessingSecurityScopedResource() }
        }

        let result = try await workspace.export(targets, to: outputDirectory, appearance: selectedAppearance)
        let summary = StudioExportSummary(
            outputDirectory: outputDirectory,
            exportedPlatforms: result.outputs.compactMap { PlatformTarget(rawValue: $0.target) },
            totalFiles: result.totalFiles,
            warnings: result.outputs.flatMap(\.warnings),
            assetsCarCompiled: result.assetsCarCompiled
        )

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
