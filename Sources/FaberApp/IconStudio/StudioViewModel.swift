import AppKit
import CoreGraphics
import Foundation
import FaberCore
import FaberProtocol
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
    }

    func enterStandaloneIconMode() {
        workspace.enterStandaloneIconMode()
        presentWorkspace()
    }

    @discardableResult
    func importDiscoveredIcons(from repoURL: URL) -> ProjectIconDiscoveryResult {
        let result = workspace.importDiscoveredIcons(from: repoURL)
        presentWorkspace()
        return result
    }

    func selectDiscoveredProjectIcon(_ icon: DiscoveredProjectIcon) {
        workspace.selectDiscoveredProjectIcon(icon)
        presentWorkspace()
    }

    private func presentWorkspace() {
        syncFillMode(for: project.background)
        scheduleLiveRender()
        if let message = workspace.errorMessage { errorMessage = message }
        statusMessage = workspace.statusMessage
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

    // MARK: - Multi-Icon Comparison State (Shared CLI-First Engine, No 3-Icon Cap)
    var comparisonItems: [IconCompareItem] = []
    var compareDensity: IconCompareLayoutDensity = .comfortable {
        didSet { persistComparisonBoardState() }
    }
    var compareBackdrop: IconCompareBackdrop = .checkerboard {
        didSet { persistComparisonBoardState() }
    }
    var selectedCompareItemID: UUID? {
        didSet {
            if !isHydratingComparisonBoard {
                persistComparisonBoardState()
            }
        }
    }
    @ObservationIgnored
    weak var activeUndoManager: UndoManager?
    @ObservationIgnored
    private var comparisonSnapshotCounter: Int = 0
    @ObservationIgnored
    private var isHydratingComparisonBoard: Bool = false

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
        let pinned = comparisonItems.filter(\.isPinned)
        let unpinned = comparisonItems.filter { !$0.isPinned }
        return pinned + unpinned
    }

    // MARK: - Background & Tray UI State
    var backgroundFillMode: BackgroundFillMode = .solid
    var customBackgroundColor: Color = BackgroundFillPalette.defaultSolidSwatch.color
    var gradientStartColor: Color = BackgroundFillPalette.defaultGradientSwatch.startColor
    var gradientEndColor: Color = BackgroundFillPalette.defaultGradientSwatch.endColor
    var gradientDirection: GradientDirectionPreset = BackgroundFillPalette.defaultGradientSwatch.direction
    var lastTexturePreset: MaterialPresetID = BackgroundFillPalette.defaultTexturePreset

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
    var isImportingComparisonIcons: Bool = false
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
        fixtureMode: Bool = false,
        enableDebouncedIctool: Bool = true,
        ictoolDebounceNanoseconds: UInt64 = StudioMetrics.ictoolDebounceNanoseconds,
        enableSessionAutosave: Bool? = nil,
        sessionAutosaveDebounceNanoseconds: UInt64 = 300_000_000,
        sessionDirectoryURL: URL? = nil
    ) {
        self.isolatedExportFixture = fixtureMode
        self.enableDebouncedIctool = enableDebouncedIctool
        self.ictoolDebounceNanoseconds = ictoolDebounceNanoseconds
        self.enableSessionAutosave = enableSessionAutosave ?? enableDebouncedIctool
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

        scheduleLiveRender()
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
        case .texture:
            applyBackgroundTransition(
                to: workspace.texture(fallback: lastTexturePreset), fillMode: .texture,
                sampledName: sampledTextureName, undoManager: undoManager, actionName: "Switch Background to Texture"
            )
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
        actionName: String,
        expected: UInt64? = nil
    ) {
        let previousMode = backgroundFillMode
        guard let inverse = workspace.setBackground(newBackground, sampledName: newSampledName,
            modeChanged: previousMode != newMode, expected: expected) else { return }
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                target.applyBackgroundTransition(
                    to: inverse.spec,
                    fillMode: previousMode,
                    sampledName: inverse.sampledName,
                    undoManager: undoManager,
                    actionName: actionName, expected: inverse.generation
                )
            }
            undoManager.setActionName(actionName)
        }

        backgroundFillMode = newMode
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
        presentImport(.texture, from: url, status: "Sampling background texture…",
                      errorLabel: "Background sampling failed", undoManager: undoManager)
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
                self.applyBackgroundTransition(to: .fullBleedImage(assetPath: path), fillMode: .texture,
                    sampledName: name, undoManager: undoManager, actionName: "Sample Background Texture")
                self.statusMessage = "Sampled texture from \(name)"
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

    @discardableResult
    func moveLayers(from source: IndexSet, to destination: Int, undoManager: UndoManager? = nil) -> Bool {
        let previousOrder = project.foregroundLayers.map(\.id)
        guard workspace.moveLayers(from: source, to: destination) else { return false }
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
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
    func moveLayer(id: UUID, toDestination destination: Int, undoManager: UndoManager? = nil) -> Bool {
        guard let sourceIndex = project.foregroundLayers.firstIndex(where: { $0.id == id }) else {
            return false
        }
        return moveLayers(from: IndexSet(integer: sourceIndex), to: destination, undoManager: undoManager)
    }

    @discardableResult
    func moveLayer(id: UUID, by delta: Int, undoManager: UndoManager? = nil) -> Bool {
        guard delta != 0,
              let sourceIndex = project.foregroundLayers.firstIndex(where: { $0.id == id }) else {
            return false
        }
        let count = project.foregroundLayers.count
        let destination: Int
        if delta < 0 {
            let step = delta == Int.min ? sourceIndex : min(sourceIndex, -delta)
            destination = sourceIndex - step
        } else {
            let maxDown = max(0, count - 1 - sourceIndex)
            let step = min(maxDown, delta)
            destination = min(count, sourceIndex + step + 1)
        }
        return moveLayers(from: IndexSet(integer: sourceIndex), to: destination, undoManager: undoManager)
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
        let previousOrder = project.foregroundLayers.map(\.id)
        guard previousOrder != targetOrder,
              previousOrder.count == targetOrder.count,
              Set(previousOrder) == Set(targetOrder) else {
            return false
        }
        var changed = false
        for (targetIndex, layerID) in targetOrder.enumerated() {
            guard let currentIndex = project.foregroundLayers.firstIndex(where: { $0.id == layerID }),
                  currentIndex != targetIndex else { continue }
            if workspace.moveLayers(from: IndexSet(integer: currentIndex), to: targetIndex) {
                changed = true
            }
        }
        guard changed else { return false }
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { target in
                target.restoreLayerOrder(previousOrder, undoManager: undoManager)
            }
            undoManager.setActionName("Reorder Layers")
        }
        statusMessage = "Reordered foreground layers"
        errorMessage = nil
        scheduleLiveRender()
        return true
    }

    // MARK: - Multi-Icon Comparison Actions (Unlimited Tiles)

    func ensureLiveComparisonItem() {
        let projectTitle = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let liveTitle = projectTitle.isEmpty ? "Current Icon" : projectTitle
        if let index = comparisonItems.firstIndex(where: { $0.source.isLiveStudio }) {
            if comparisonItems[index].title != liveTitle {
                comparisonItems[index].title = liveTitle
            }
            return
        }
        let item = IconCompareItem(
            title: liveTitle,
            subtitle: "Live Studio",
            pixelDimensions: "\(project.canvasSize)×\(project.canvasSize)",
            source: .liveStudio,
            isPinned: true
        )
        comparisonItems.insert(item, at: 0)
        persistComparisonBoardState()
    }

    @discardableResult
    func captureComparisonSnapshot(label: String? = nil) -> IconCompareItem? {
        ensureLiveComparisonItem()
        guard let image = fullBleedCanvasImage ?? studioPreviewImage else {
            errorMessage = "No rendered icon available to snapshot."
            return nil
        }
        comparisonSnapshotCounter += 1
        let title = label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (title?.isEmpty == false) ? title! : "Snapshot #\(comparisonSnapshotCounter)"
        let subtitle = "\(selectedAppearance.displayName) · \(project.foregroundLayers.count) layer\(project.foregroundLayers.count == 1 ? "" : "s")"
        let itemID = UUID()
        let snapshotURL = enableSessionAutosave
            ? (try? IconComparisonBoard.writeSnapshotPNG(image, id: itemID, relativeTo: comparisonBoardStateURL))
            : nil
        let item = IconCompareItem(
            id: itemID,
            title: resolvedTitle,
            subtitle: subtitle,
            pixelDimensions: "\(image.width)×\(image.height)",
            source: .snapshot(image: image, capturedAt: Date(), fileURL: snapshotURL),
            isPinned: false
        )
        comparisonItems.append(item)
        selectedCompareItemID = item.id
        statusMessage = "Captured \(resolvedTitle) to Compare (\(comparisonItems.count) icons)"
        errorMessage = nil
        persistComparisonBoardState()
        return item
    }

    @discardableResult
    func addComparisonImage(
        _ image: CGImage,
        title: String,
        subtitle: String = "Comparison",
        pinned: Bool = false
    ) -> IconCompareItem {
        ensureLiveComparisonItem()
        let item = IconCompareItem(
            title: title,
            subtitle: subtitle,
            pixelDimensions: "\(image.width)×\(image.height)",
            source: .snapshot(image: image, capturedAt: Date()),
            isPinned: pinned
        )
        comparisonItems.append(item)
        return item
    }

    @discardableResult
    func addComparisonIcons(from urls: [URL]) -> Int {
        ensureLiveComparisonItem()
        var added = 0
        var existingPaths = Set(comparisonItems.compactMap { $0.source.sourceURL?.standardizedFileURL })
        for url in urls {
            let standardized = url.standardizedFileURL
            guard !existingPaths.contains(standardized) else { continue }
            guard let image = Self.decodeComparisonImage(from: standardized) else { continue }
            let item = IconCompareItem(
                title: standardized.deletingPathExtension().lastPathComponent,
                subtitle: standardized.pathExtension.uppercased().isEmpty ? "Image" : standardized.pathExtension.uppercased(),
                pixelDimensions: "\(image.width)×\(image.height)",
                source: .importedFile(url: standardized, image: image),
                isPinned: false
            )
            comparisonItems.append(item)
            existingPaths.insert(standardized)
            added += 1
        }
        if added > 0 {
            statusMessage = "Added \(added) icon\(added == 1 ? "" : "s") to Compare (\(comparisonItems.count) total)"
            errorMessage = nil
            persistComparisonBoardState()
        } else if !urls.isEmpty {
            errorMessage = "No new readable icons found in selection."
        }
        return added
    }

    @discardableResult
    func addDiscoveredProjectIconToCompare(_ icon: DiscoveredProjectIcon) -> Bool {
        ensureLiveComparisonItem()
        let standardized = icon.url.standardizedFileURL
        if comparisonItems.contains(where: { $0.source.sourceURL?.standardizedFileURL == standardized }) {
            return false
        }
        guard let image = Self.decodeComparisonImage(from: standardized) else { return false }
        let item = IconCompareItem(
            title: icon.displayName,
            subtitle: "\(icon.platform.displayName) · \(icon.detailSubtitle)",
            pixelDimensions: "\(image.width)×\(image.height)",
            source: .discoveredProjectIcon(icon: icon, image: image),
            isPinned: false
        )
        comparisonItems.append(item)
        persistComparisonBoardState()
        return true
    }

    @discardableResult
    func addAllDiscoveredProjectIconsToCompare() -> Int {
        ensureLiveComparisonItem()
        var added = 0
        for icon in discoveredProjectIcons {
            if addDiscoveredProjectIconToCompare(icon) {
                added += 1
            }
        }
        if added > 0 {
            statusMessage = "Loaded \(added) project icon\(added == 1 ? "" : "s") into Compare (\(comparisonItems.count) total)"
            errorMessage = nil
        } else if !discoveredProjectIcons.isEmpty {
            errorMessage = "Could not load any additional project icons into Compare."
        }
        return added
    }

    func togglePinComparisonItem(_ id: UUID) {
        guard let index = comparisonItems.firstIndex(where: { $0.id == id }) else { return }
        comparisonItems[index].isPinned.toggle()
        persistComparisonBoardState()
    }

    func removeComparisonItem(_ id: UUID) {
        guard let index = comparisonItems.firstIndex(where: { $0.id == id }) else { return }
        if comparisonItems[index].source.isLiveStudio && comparisonItems.count == 1 {
            return
        }
        comparisonItems.remove(at: index)
        if selectedCompareItemID == id {
            selectedCompareItemID = nil
        }
        persistComparisonBoardState()
    }

    func clearUnpinnedComparisonItems() {
        comparisonItems.removeAll { !$0.isPinned }
        ensureLiveComparisonItem()
        if let selected = selectedCompareItemID,
           !comparisonItems.contains(where: { $0.id == selected }) {
            selectedCompareItemID = nil
        }
        persistComparisonBoardState()
    }

    @discardableResult
    func loadComparisonBoardState() -> Bool {
        do {
            let state = try IconComparisonBoard.loadState(from: comparisonBoardStateURL)
            isHydratingComparisonBoard = true
            defer { isHydratingComparisonBoard = false }

            if let density = IconCompareLayoutDensity(rawValue: state.density) {
                compareDensity = density
            }
            if let backdrop = IconCompareBackdrop(rawValue: state.backdrop) {
                compareBackdrop = backdrop
            }

            var hydrated: [IconCompareItem] = []
            for record in state.items {
                switch record.kind {
                case .liveStudio:
                    hydrated.append(IconCompareItem(
                        id: record.id,
                        title: record.title,
                        subtitle: record.subtitle,
                        pixelDimensions: record.pixelDimensions,
                        source: .liveStudio,
                        isPinned: record.isPinned
                    ))
                case .snapshot:
                    guard let path = record.sourcePath else { continue }
                    let url = URL(fileURLWithPath: path)
                    guard let img = Self.decodeComparisonImage(from: url) else { continue }
                    hydrated.append(IconCompareItem(
                        id: record.id,
                        title: record.title,
                        subtitle: record.subtitle,
                        pixelDimensions: record.pixelDimensions,
                        source: .snapshot(image: img, capturedAt: Date(), fileURL: url),
                        isPinned: record.isPinned
                    ))
                case .projectIcon, .importedFile:
                    guard let path = record.sourcePath else { continue }
                    let url = URL(fileURLWithPath: path)
                    guard let img = Self.decodeComparisonImage(from: url) else { continue }
                    hydrated.append(IconCompareItem(
                        id: record.id,
                        title: record.title,
                        subtitle: record.subtitle,
                        pixelDimensions: record.pixelDimensions,
                        source: .importedFile(url: url, image: img),
                        isPinned: record.isPinned
                    ))
                }
            }

            comparisonItems = hydrated
            selectedCompareItemID = state.selectedItemID
            ensureLiveComparisonItem()
            return true
        } catch {
            errorMessage = "Could not load comparison board state: \(error.localizedDescription)"
            return false
        }
    }

    func persistComparisonBoardState() {
        guard enableSessionAutosave, !isHydratingComparisonBoard else { return }
        let records: [IconCompareRecord] = comparisonItems.map { item in
            let kind: IconCompareRecord.Kind
            switch item.source {
            case .liveStudio: kind = .liveStudio
            case .snapshot: kind = .snapshot
            case .discoveredProjectIcon: kind = .projectIcon
            case .importedFile: kind = .importedFile
            }
            let image = comparisonImage(for: item)
            return IconCompareRecord(
                id: item.id,
                title: item.title,
                subtitle: item.subtitle,
                pixelWidth: image?.width ?? project.canvasSize,
                pixelHeight: image?.height ?? project.canvasSize,
                kind: kind,
                sourcePath: item.source.sourceURL?.standardizedFileURL.path,
                isPinned: item.isPinned
            )
        }
        let state = IconCompareBoardState(
            items: records,
            selectedItemID: selectedCompareItemID,
            density: compareDensity.rawValue,
            backdrop: compareBackdrop.rawValue
        )
        try? IconComparisonBoard.saveState(state, to: comparisonBoardStateURL)
    }

    func moveComparisonItem(_ id: UUID, by delta: Int) {
        guard delta != 0,
              let index = comparisonItems.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(comparisonItems.count - 1, index + delta))
        guard target != index else { return }
        let item = comparisonItems.remove(at: index)
        comparisonItems.insert(item, at: target)
    }

    func loadComparisonItemIntoStudio(_ id: UUID) {
        guard let item = comparisonItems.first(where: { $0.id == id }) else { return }
        switch item.source {
        case .liveStudio:
            contextMode = .studio
        case .discoveredProjectIcon(let icon, _):
            selectDiscoveredProjectIcon(icon)
            contextMode = .studio
        case .importedFile(let url, _):
            if url.pathExtension.lowercased() == "icon" {
                do {
                    let bundle = try AppleIconBundleCodec.read(from: url)
                    let reconstructed = AppleIconBundleCodec.reconstructProject(
                        from: bundle,
                        name: url.deletingPathExtension().lastPathComponent
                    )
                    workspace.project = reconstructed
                    for (name, data) in bundle.assets {
                        workspace.assets[name] = data
                    }
                    workspace.selectedLayerID = reconstructed.foregroundLayers.first?.id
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
        switch item.source {
        case .liveStudio:
            return fullBleedCanvasImage ?? studioPreviewImage
        case .snapshot(let image, _, _),
             .discoveredProjectIcon(_, let image),
             .importedFile(_, let image):
            return image
        }
    }

    private static func decodeComparisonImage(from url: URL) -> CGImage? {
        IconComparisonBoard.decodeImage(from: url)
    }

    func deleteLayer(_ id: UUID) {
        workspace.deleteLayer(id)
        scheduleLiveRender()
    }

    func updateSelectedLayer(_ transform: (inout ForegroundLayer) -> Void) {
        workspace.updateSelectedLayer(transform)
        scheduleLiveRender()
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

    // MARK: - Live Session Autosave (Debounced ~300ms)

    func scheduleSessionAutosave() {
        guard IconFixturePolicy.autosave(enabled: enableSessionAutosave, rendered: true, fixture: isolatedExportFixture) else { return }
        workspace.scheduleAutosave(to: sessionDirectoryURL, delay: sessionAutosaveDebounceNanoseconds) { [weak self] error in
            self?.errorMessage = "Autosave failed: \(error.localizedDescription)"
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
    #endif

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

    func scheduleLiveRender() {
        isIctoolSynced = false
        usedNativeIctool = false
        isSyncingIctool = false
        do {
            let plan = try workspace.preview(
                appearance: selectedAppearance, previewSize: StudioMetrics.livePreviewCanvasSize,
                dockSize: StudioMetrics.dockIconCanvasSize, faviconSize: StudioMetrics.favicon16PixelSize,
                traySize: StudioMetrics.trayRenderPixels, trayPlacementSize: Int(StudioMetrics.trayPreview18Size),
                renderSize: StudioMetrics.ictoolRenderSize, debounce: ictoolDebounceNanoseconds,
                autosave: enableSessionAutosave, fixture: isolatedExportFixture, enabled: enableDebouncedIctool,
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
