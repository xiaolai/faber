import CoreGraphics
import Foundation
import FaberCore
import SwiftUI
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("FaberApp StudioViewModel Tests")
struct StudioViewModelTests {
    @MainActor
    private func makeIsolatedStudioViewModel(
        enableDebouncedIctool: Bool = false,
        ictoolDebounceNanoseconds: UInt64 = StudioMetrics.ictoolDebounceNanoseconds,
        sessionDirectoryURL: URL? = nil
    ) -> StudioViewModel {
        let dir = sessionDirectoryURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        return StudioViewModel(
            enableDebouncedIctool: enableDebouncedIctool,
            ictoolDebounceNanoseconds: ictoolDebounceNanoseconds,
            enableSessionAutosave: false,
            sessionDirectoryURL: dir
        )
    }

    @Test("StudioViewModel boots with calibrated squircle preview without overriding NSApp Dock icon")
    @MainActor
    func initialStudioStateAndCalibratedPreview() {
        let vm = makeIsolatedStudioViewModel()

        #expect(vm.project.foregroundLayers.count == 1)
        #expect(vm.selectedLayer != nil)
        #expect(vm.selectedLayer?.name == "Faber Icon")
        #expect(vm.selectedLayer?.assetPath == StarterArtwork.templateSVGAssetName)
        #expect(vm.selectedLayer?.specular == false)
        #expect(vm.previewImage != nil)
        #expect(vm.studioPreviewImage != nil)
        #expect(vm.fullBleedPreviewImage != nil)
        #expect(vm.trayPreviewLight != nil)
        #expect(vm.trayPreviewDark != nil)
        #expect(vm.trayPreviewColor != nil)
        #expect(vm.contextMode == .studio)
        #expect(ContextMode.allCases.count == 9)

        // Verify studioPreviewImage is pure edge-to-edge (no baked 100px Dock padding).
        if let studioImage = vm.studioPreviewImage {
            #expect(studioImage.width == StudioMetrics.livePreviewCanvasSize)
            #expect(studioImage.height == StudioMetrics.livePreviewCanvasSize)
            #expect(alphaAt(x: 2, y: 2, in: studioImage) == 255)
        }

        // Verify in-app macOS Dock preview image is a calibrated squircle at exact (100..923) inside 1024×1024.
        if let dockImage = vm.previewImage {
            #expect(dockImage.width == StudioMetrics.dockIconCanvasSize)
            #expect(dockImage.height == StudioMetrics.dockIconCanvasSize)
            #expect(alphaAt(x: 2, y: 2, in: dockImage) == 0)
            #expect(alphaAt(x: dockImage.width / 2, y: dockImage.height / 2, in: dockImage) == 255)
            let bounds = IconCompositor.opaqueBounds(of: dockImage, alphaThreshold: 128)
            #expect(bounds != nil)
            if let bounds {
                #expect(abs(bounds.minX - 100) <= 1)
                #expect(abs(bounds.minY - 100) <= 1)
                #expect(abs(bounds.maxX - 924) <= 1)
                #expect(abs(bounds.maxY - 924) <= 1)
            }
        }
    }

    @Test("Switching appearance, presets, and layer visibility keeps in-app previews continuously synced")
    @MainActor
    func appearancePresetAndLayerMutationsSyncPreviews() {
        let vm = makeIsolatedStudioViewModel()
        let initialPreview = vm.previewImage

        vm.selectedAppearance = .dark
        #expect(vm.previewImage != nil)
        #expect(vm.previewImage !== initialPreview)

        let darkPreview = vm.previewImage
        vm.selectPreset(.emeraldGlow)
        #expect(vm.project.background == .proceduralMaterial(.emeraldGlow))
        #expect(vm.previewImage != nil)
        #expect(vm.previewImage !== darkPreview)

        guard let layerID = vm.selectedLayerID else {
            Issue.record("Expected initial starter layer")
            return
        }
        vm.toggleLayerVisibility(layerID)
        #expect(vm.isLayerVisible(layerID) == false)
        #expect(vm.visibleProject.foregroundLayers.isEmpty)
        #expect(vm.previewImage != nil)

        vm.toggleLayerVisibility(layerID)
        #expect(vm.isLayerVisible(layerID) == true)
        #expect(vm.visibleProject.foregroundLayers.count == 1)
    }

    @Test("Layer transform updates and reset respect calibrated defaults")
    @MainActor
    func layerTransformAndReset() {
        let vm = makeIsolatedStudioViewModel()
        vm.updateSelectedLayer { layer in
            layer.scale = 0.90
            layer.offsetX = 24
            layer.offsetY = -16
            layer.rotationDegrees = 15
            layer.opacity = 0.85
        }
        #expect(vm.selectedLayer?.scale == 0.90)
        #expect(vm.selectedLayer?.offsetX == 24)
        #expect(vm.selectedLayer?.offsetY == -16)

        vm.resetSelectedLayerTransform()
        #expect(vm.selectedLayer?.scale == StudioMetrics.defaultLayerScale)
        #expect(vm.selectedLayer?.offsetX == 0)
        #expect(vm.selectedLayer?.offsetY == 0)
        #expect(vm.selectedLayer?.rotationDegrees == 0)
        #expect(vm.selectedLayer?.opacity == 1.0)
    }

    @Test("addStarterEmblem inserts optional Faber Emblem F monogram with specular disabled")
    @MainActor
    func addStarterEmblemPresetStillAvailable() {
        let vm = makeIsolatedStudioViewModel()
        #expect(vm.project.foregroundLayers.count == 1)
        #expect(vm.selectedLayer?.name == "Faber Icon")

        vm.addStarterEmblem()
        #expect(vm.project.foregroundLayers.count == 2)
        #expect(vm.selectedLayer?.name == "Faber Emblem")
        #expect(vm.selectedLayer?.specular == false)
    }

    @Test("Universal export writes Apple and Cross-Platform outputs cleanly")
    @MainActor
    func universalExportPipeline() async throws {
        let vm = makeIsolatedStudioViewModel()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-app-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targets: Set<PlatformTarget> = [.apple, .web, .windows, .linux]
        let summary = try await vm.exportPlatforms(targets, to: tempDir, revealInFinder: false)

        #expect(summary.exportedPlatforms.count == 4)
        #expect(summary.totalFiles > 20)
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("apple/AppIcon.icon/icon.json").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("apple/AppIcon.icns").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("apple/MenuBarIcon.imageset/Contents.json").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("apple/MenuBarIcon.imageset/MenuBarIconTemplate.pdf").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("web/site.webmanifest").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("web/favicon.svg").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("windows/app.ico").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("windows/tray.ico").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("linux/hicolor/22x22/status/review.faber.app-symbolic.png").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("linux/hicolor/scalable/status/review.faber.app-symbolic.svg").path))
    }

    @Test("Tray spec updates refresh live tray previews cleanly")
    @MainActor
    func traySpecMutationsRefreshPreviews() {
        let vm = makeIsolatedStudioViewModel()
        #expect(vm.project.trayIcon.renderingMode == .templateMonochrome)

        vm.updateTraySpec { spec in
            spec.renderingMode = .fullColor
            spec.scale = 0.92
            spec.alphaThreshold = 0.25
        }
        #expect(vm.project.trayIcon.renderingMode == .fullColor)
        #expect(vm.project.trayIcon.scale == 0.92)
        #expect(vm.trayPreviewLight != nil)
        #expect(vm.trayPreviewDark != nil)
    }

    @Test("StudioViewModel renders backgroundOnly, foregroundOnly (transparent alpha), and exact 16x16 favicon previews")
    @MainActor
    func backgroundForegroundAndFavicon16Previews() {
        let vm = makeIsolatedStudioViewModel()

        #expect(vm.backgroundOnlyPreviewImage?.width == StudioMetrics.livePreviewCanvasSize)
        #expect(vm.backgroundOnlyPreviewImage?.height == StudioMetrics.livePreviewCanvasSize)

        let fg = vm.foregroundOnlyPreviewImage
        #expect(fg?.width == StudioMetrics.livePreviewCanvasSize)
        #expect(fg?.height == StudioMetrics.livePreviewCanvasSize)
        if let fg {
            #expect(alphaAt(x: 2, y: 2, in: fg) == 0, "Foreground-only preview must preserve transparent corners")
            #expect(alphaAt(x: fg.width / 2, y: fg.height / 2, in: fg) > 0, "Foreground-only preview must contain centered emblem")
        }

        let fav16 = vm.favicon16PreviewImage
        #expect(fav16?.width == StudioMetrics.favicon16PixelSize)
        #expect(fav16?.height == StudioMetrics.favicon16PixelSize)
    }

    @Test("Window default size is 1312x889 (collapsed 16:9 default, minHeight 640) with unified 304pt sidebars, balanced sidepane top padding, and StageEnvironmentBar renders across all 8 modes")
    @MainActor
    func windowBudgetAndStageEnvironmentBarAllModes() {
        #expect(StudioMetrics.windowDefaultWidth == 1312)
        #expect(StudioMetrics.windowDefaultHeight == 889)
        #expect(StudioMetrics.windowMinWidth == 1080)
        #expect(StudioMetrics.windowMinHeight == 640)
        #expect(StudioMetrics.sidebarWidth == 304)
        #expect(WorkbenchMetrics.sidebarWidth == 304)
        #expect(FaberShellMetrics.sidebarWidth == 304)
        #expect(StudioMetrics.inspectorTopPadding == 16)

        let vm = makeIsolatedStudioViewModel()
        for mode in ContextMode.allCases {
            vm.contextMode = mode
            _ = StageEnvironmentBar(viewModel: vm).body
        }
        vm.macWallpaperMode = .light
        #expect(vm.dockWallpaperDark == false)
        vm.macWallpaperMode = .desktop
        #expect(vm.dockWallpaperDark == true)
        #expect(MacWallpaperMode.desktop.displayName == "Wallpaper")
    }

    @Test("Switching appearance to Dark, Clear, and Tinted preserves distinct non-light imagery after async ictool sync completes")
    @MainActor
    func asyncIctoolPreservesDarkClearTintedAppearances() async throws {
        let tempSessionDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-ictool-session-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempSessionDir) }
        let vm = makeIsolatedStudioViewModel(
            enableDebouncedIctool: true,
            ictoolDebounceNanoseconds: 20_000_000,
            sessionDirectoryURL: tempSessionDir
        )

        func waitForIctoolSync(timeoutSeconds: Double = 60.0) async -> Bool {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if vm.isIctoolSynced && !vm.isSyncingIctool {
                    return true
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return vm.isIctoolSynced
        }

        // 1. Light baseline
        let lightSynced = await waitForIctoolSync()
        #expect(lightSynced == true)
        #expect(vm.selectedAppearance == .defaultLight)
        let lightStudio = try #require(vm.studioPreviewImage)
        let lightLuma = meanOpaqueLuminance(of: lightStudio)

        // 2. Dark mode must stay dark even after async ictool completes
        vm.selectedAppearance = .dark
        let darkSynced = await waitForIctoolSync()
        #expect(darkSynced == true)
        #expect(vm.selectedAppearance == .dark)
        let darkStudio = try #require(vm.studioPreviewImage)
        let darkLuma = meanOpaqueLuminance(of: darkStudio)
        #expect(lightLuma - darkLuma > 60.0, "Expected Dark appearance (luma=\(darkLuma)) to be substantially darker than Light (luma=\(lightLuma)) after async ictool sync")

        // 3. Clear mode must remain distinct from Light after async ictool completes
        vm.selectedAppearance = .clear
        let clearSynced = await waitForIctoolSync()
        #expect(clearSynced == true)
        #expect(vm.selectedAppearance == .clear)
        let clearStudio = try #require(vm.studioPreviewImage)
        let clearLuma = meanOpaqueLuminance(of: clearStudio)
        #expect(abs(lightLuma - clearLuma) > 15.0, "Expected Clear appearance (luma=\(clearLuma)) to differ visibly from Light (luma=\(lightLuma)) after async ictool sync")

        // 4. Tinted mode must remain richly tinted & distinct from Light after async ictool completes
        vm.selectedAppearance = .tinted
        let tintedSynced = await waitForIctoolSync()
        #expect(tintedSynced == true)
        #expect(vm.selectedAppearance == .tinted)
        let tintedStudio = try #require(vm.studioPreviewImage)
        let tintedLuma = meanOpaqueLuminance(of: tintedStudio)
        #expect(lightLuma - tintedLuma > 60.0, "Expected Tinted appearance (luma=\(tintedLuma)) to be substantially distinct from Light (luma=\(lightLuma)) after async ictool sync")
    }

    @Test("SystemIconProvider loads all 12 real Apple system icons and produces 256x256 full-bleed iOS crops")
    @MainActor
    func systemIconProviderAllAppleAppsAndIOSFullBleedCrop() {
        let provider = SystemIconProvider(pixelSize: DesktopContextMetrics.systemIconRenderPixels)
        let iosApps: [SystemAppIcon] = [.calendar, .photos, .mail, .notes, .weather, .music, .phone, .messages, .safari, .systemSettings]
        for app in iosApps {
            #expect(provider.isSystemBundlePresent(for: app) == true, "Expected real Apple bundle for \(app.displayName)")
            let cropped = provider.iosFullBleedIcon(for: app)
            #expect(cropped != nil)
            if let cropped {
                #expect(cropped.width == DesktopContextMetrics.systemIconRenderPixels)
                #expect(cropped.height == DesktopContextMetrics.systemIconRenderPixels)
                #expect(alphaAt(x: cropped.width / 2, y: cropped.height / 2, in: cropped) > 200)
            }
        }
    }

    @Test("WallpaperProvider resolves all 10 bundled photographic OS wallpapers and caches lookups")
    @MainActor
    func wallpaperProviderLoadsAllTenBundledWallpapers() {
        let provider = WallpaperProvider()
        #expect(OSWallpaperKind.allCases.count == 10)
        for kind in OSWallpaperKind.allCases {
            #expect(provider.bundledWallpaperURL(for: kind) != nil, "Expected bundled JPG for \(kind.resourceName)")
            let first = provider.image(for: kind)
            let second = provider.image(for: kind)
            #expect(first != nil)
            #expect(first === second)
            if let first {
                #expect(first.width >= 400)
                #expect(first.height >= 400)
            }
        }
    }

    @Test("Wave 3 unified PreviewBadgeMode, Optical Ink diagnostics, and Craft Auditor state")
    @MainActor
    func unifiedBadgeModeOpticalMetricsAndCraftAudit() {
        let vm = makeIsolatedStudioViewModel()

        #expect(PreviewBadgeMode.allCases == [.off, .count3, .count99Plus])
        #expect(vm.previewBadgeMode == .count3)
        #expect(vm.previewBadgeMode.badgeText == "3")
        #expect(vm.previewBadgeMode.isEnabled == true)

        #expect(vm.trayPreviewLightAttention != nil)
        #expect(vm.trayPreviewDarkAttention != nil)
        #expect(vm.trayPreviewColorAttention != nil)
        #expect(vm.androidNotifyPreviewImage != nil)

        // Default trimmed-ink optical placement should land in Apple HIG 14-16pt range inside 18pt.
        #expect(vm.trayOpticalPlacement != nil)
        #expect(vm.trayOpticalSummary.contains("pt / 18 pt"))
        let trimmedMeasured = vm.trayOpticalPlacement?.measuredInkDimension ?? 0
        #expect(trimmedMeasured >= 13.5 && trimmedMeasured <= 17.0)

        // Toggling to legacy canvasBounds shrinks rendered ink measurably vs trimmedInk.
        vm.updateTraySpec { $0.opticalFit = .canvasBounds }
        let legacyMeasured = vm.trayOpticalPlacement?.measuredInkDimension ?? 0
        #expect(legacyMeasured < trimmedMeasured)

        // Toggling back to trimmedInk restores optical measurement.
        vm.updateTraySpec {
            $0.opticalFit = .trimmedInk
            $0.opticalWeightCompensation = true
            $0.opticalCentering = true
        }
        #expect(vm.trayOpticalPlacement?.measuredInkDimension == trimmedMeasured)

        // Craft audit report is populated cleanly.
        #expect(vm.craftAuditReport.inkCoverage16px >= 0.0)
        #expect(vm.craftAuditReport.strokeSurvival18px >= 0.0)
        vm.selectedMaskPlatform = .androidCircle
        let androidWarning = vm.craftAuditReport.warnings.contains { $0.checkID == .androidSafeZoneClipping }
        #expect(vm.activeMaskOverflow?.warning == androidWarning)
        #expect(vm.activeMaskOverflow?.percent == vm.craftAuditReport.androidSafeZoneOverflowRatio * 100)
        vm.selectedMaskPlatform = .webMaskable
        let webWarning = vm.craftAuditReport.warnings.contains { $0.checkID == .pwaMaskableSafeZoneClipping }
        #expect(vm.activeMaskOverflow?.warning == webWarning)
        #expect(vm.activeMaskOverflow?.percent == vm.craftAuditReport.pwaSafeZoneOverflowRatio * 100)
        vm.selectedMaskPlatform = .appleSquircle
        #expect(vm.activeMaskOverflow == nil)
    }

    @Test("Background Fill Studio composes Base Fill (Solid | Gradient | Image) orthogonally with Texture overlay and Undo")
    @MainActor
    func backgroundFillStudioModeSwitchingAndUndo() throws {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let vm = makeIsolatedStudioViewModel()

        #expect(BackgroundFillPalette.solidSwatches.count == 12)
        #expect(BackgroundFillPalette.gradientSwatches.count == 12)
        #expect(BackgroundFillPalette.textureOverlaySwatches.count == 3)
        #expect(BackgroundFillMode.allCases == [.solid, .gradient, .image])
        #expect(vm.backgroundFillMode == .solid)
        #expect(vm.isTextureEnabled == false)

        // 1. Select a curated solid swatch (Cobalt)
        let cobalt = try #require(BackgroundFillPalette.solidSwatches.first { $0.id == "cobalt" })
        undoManager.beginUndoGrouping()
        vm.selectSolidSwatch(cobalt, undoManager: undoManager)
        undoManager.endUndoGrouping()
        #expect(vm.backgroundFillMode == .solid)
        #expect(vm.project.background == .solid(cobalt.srgb))
        let solidBG = try #require(vm.backgroundOnlyPreviewImage)
        let solidCenter = pixelRGB(x: solidBG.width / 2, y: solidBG.height / 2, in: solidBG)
        #expect(solidCenter.b > solidCenter.r && solidCenter.b > 0.8)

        // 2. Switch to Gradient mode & apply macOS Sapphire
        let sapphire = try #require(BackgroundFillPalette.gradientSwatches.first { $0.id == "macos-sapphire" })
        undoManager.beginUndoGrouping()
        vm.selectGradientSwatch(sapphire, undoManager: undoManager)
        undoManager.endUndoGrouping()
        #expect(vm.backgroundFillMode == .gradient)
        #expect(vm.project.background == .gradient(sapphire.spec))

        // 3. Toggle Texture ON -> select Brushed Titanium -> drag intensity to 0.7; base gradient stays sapphire
        undoManager.beginUndoGrouping()
        vm.setTextureEnabled(true, undoManager: undoManager)
        undoManager.endUndoGrouping()
        #expect(vm.isTextureEnabled == true)
        #expect(vm.project.background == .gradient(sapphire.spec))

        undoManager.beginUndoGrouping()
        vm.selectTextureKind(.brushedTitanium, undoManager: undoManager)
        undoManager.endUndoGrouping()
        #expect(vm.project.backgroundTexture?.kind == .brushedTitanium)
        #expect(vm.project.background == .gradient(sapphire.spec))

        undoManager.beginUndoGrouping()
        vm.setTextureIntensity(0.7, undoManager: undoManager)
        undoManager.endUndoGrouping()
        #expect(vm.project.backgroundTexture?.intensity == 0.7)
        #expect(vm.project.background == .gradient(sapphire.spec))

        // 4. Undo reverses intensity -> kind -> toggle while preserving macOS Sapphire
        #expect(undoManager.canUndo == true)
        undoManager.undo()
        #expect(vm.project.backgroundTexture?.kind == .brushedTitanium)
        #expect(vm.project.backgroundTexture?.intensity == BackgroundTextureSpec.defaultIntensity)
        #expect(vm.project.background == .gradient(sapphire.spec))
        undoManager.undo()
        #expect(vm.project.backgroundTexture?.kind == .paperGrain)
        #expect(vm.project.background == .gradient(sapphire.spec))
        undoManager.undo()
        #expect(vm.project.backgroundTexture == nil)
        #expect(vm.project.background == .gradient(sapphire.spec))

        // 5. Legacy proceduralMaterial exposes its built-in texture immediately and promotes cleanly on edit
        vm.selectPreset(.editorialPaper)
        #expect(vm.project.background == .proceduralMaterial(.editorialPaper))
        #expect(vm.isTextureEnabled == true)
        #expect(vm.activeTextureKind == .paperGrain)
        #expect(vm.activeTextureIntensity == BackgroundTextureSpec.defaultIntensity)
        undoManager.beginUndoGrouping()
        vm.setTextureEnabled(false, undoManager: undoManager)
        undoManager.endUndoGrouping()
        if case .gradient = vm.project.background {} else {
            Issue.record("Expected legacy editorialPaper to promote to gradient base when toggled OFF")
        }
        #expect(vm.project.backgroundTexture == nil)
        #expect(vm.isTextureEnabled == false)
        undoManager.undo()
        #expect(vm.project.background == .proceduralMaterial(.editorialPaper))
        #expect(vm.project.backgroundTexture == nil)
        #expect(vm.isTextureEnabled == true)

        // 6. Disabling texture clears dark appearance texture override; Undo restores both
        vm.selectGradientSwatch(sapphire)
        vm.project.backgroundTexture = BackgroundTextureSpec(kind: .brushedTitanium, intensity: 0.5)
        vm.project.appearanceBackgroundTextures = [
            .dark: BackgroundTextureSpec(kind: .paperGrain, intensity: 0.4)
        ]
        undoManager.beginUndoGrouping()
        vm.setTextureEnabled(false, undoManager: undoManager)
        undoManager.endUndoGrouping()
        #expect(vm.project.backgroundTexture == nil)
        #expect(vm.project.appearanceBackgroundTextures == nil)
        #expect(vm.isTextureEnabled == false)
        undoManager.undo()
        #expect(vm.project.backgroundTexture?.kind == .brushedTitanium)
        #expect(vm.project.appearanceBackgroundTextures?[.dark]?.kind == .paperGrain)

        // 7. Image mode without a sampled asset opens picker instead of desyncing UI from document
        vm.lastSampledTextureAssetPath = nil
        vm.isSamplingBackground = false
        vm.setBackgroundFillMode(.image)
        #expect(vm.isSamplingBackground == true)
        #expect(vm.backgroundFillMode == .gradient)

        // 8. SidebarView renders cleanly across all 3 base fill modes with texture ON
        vm.isSamplingBackground = false
        let sampleImg = try MaterialPresets.generateSolidImage(color: .obsidianBase, canvasSize: 32)
        vm.assets["bg_sampled_test.png"] = try LayerNormalizer.pngData(from: sampleImg)
        vm.lastSampledTextureAssetPath = "bg_sampled_test.png"
        vm.setTextureEnabled(true)
        for mode in BackgroundFillMode.allCases {
            vm.setBackgroundFillMode(mode)
            _ = SidebarView(viewModel: vm).body
        }
    }

    @Test("Custom 2-stop Gradient renders distinct Vertical, Diagonal, and Radial backgrounds")
    @MainActor
    func customTwoStopGradientDirectionsRenderDistinctPixels() throws {
        let vm = makeIsolatedStudioViewModel()
        let warmStart = Color(red: 0.96, green: 0.22, blue: 0.18)
        let coolEnd = Color(red: 0.08, green: 0.28, blue: 0.94)

        // Top -> Bottom linear gradient
        vm.applyCustomGradient(startColor: warmStart, endColor: coolEnd, direction: .topToBottom)
        #expect(vm.backgroundFillMode == .gradient)
        #expect(vm.gradientDirection == .topToBottom)
        let verticalBG = try #require(vm.backgroundOnlyPreviewImage)
        let vTop = pixelRGB(x: verticalBG.width / 2, y: 8, in: verticalBG)
        let vBottom = pixelRGB(x: verticalBG.width / 2, y: verticalBG.height - 9, in: verticalBG)
        #expect(vTop.r > vTop.b, "Top of vertical gradient should match warm startColor")
        #expect(vBottom.b > vBottom.r, "Bottom of vertical gradient should match cool endColor")

        // Diagonal (top-left -> bottom-right)
        vm.applyCustomGradient(direction: .diagonal)
        #expect(vm.gradientDirection == .diagonal)
        let diagBG = try #require(vm.backgroundOnlyPreviewImage)
        let dTopLeft = pixelRGB(x: 8, y: 8, in: diagBG)
        let dBottomRight = pixelRGB(x: diagBG.width - 9, y: diagBG.height - 9, in: diagBG)
        #expect(dTopLeft.r > dTopLeft.b, "Top-left of diagonal gradient should match warm startColor")
        #expect(dBottomRight.b > dBottomRight.r, "Bottom-right of diagonal gradient should match cool endColor")

        // Radial (center -> edge)
        vm.applyCustomGradient(direction: .radial)
        #expect(vm.gradientDirection == .radial)
        if case .gradient(let spec) = vm.project.background {
            #expect(spec.kind == .radial)
        } else {
            Issue.record("Expected radial gradient spec")
        }
        let radialBG = try #require(vm.backgroundOnlyPreviewImage)
        let rCenter = pixelRGB(x: radialBG.width / 2, y: radialBG.height / 2, in: radialBG)
        let rCorner = pixelRGB(x: 4, y: 4, in: radialBG)
        #expect(rCenter.r > rCenter.b, "Center of radial gradient should match warm startColor")
        #expect(rCorner.b > rCorner.r, "Corner of radial gradient should match cool endColor")
    }

    @Test("Per-platform foreground scale overrides render distinct previews and Inspector renders cleanly")
    @MainActor
    func perPlatformForegroundScaleOverridesAndPreviews() throws {
        let vm = makeIsolatedStudioViewModel()
        let baseScale = try #require(vm.selectedLayer?.scale)

        vm.setSelectedLayerPlatformScale(0.50, for: .android)
        vm.setSelectedLayerPlatformScale(0.95, for: .windows)
        #expect(vm.selectedLayer?.scale == baseScale)
        #expect(vm.selectedLayer?.platformTransforms?[.android]?.scale == 0.50)
        #expect(vm.selectedLayer?.platformTransforms?[.windows]?.scale == 0.95)

        let androidFG = try #require(vm.foregroundOnlyPreviewImage(for: .android))
        let windowsFG = try #require(vm.foregroundOnlyPreviewImage(for: .windows))
        let appleFG = try #require(vm.foregroundOnlyPreviewImage(for: .apple))
        let androidWidth = OpticalInkMetrics.measure(androidFG).inkBounds.width
        let appleWidth = OpticalInkMetrics.measure(appleFG).inkBounds.width
        let windowsWidth = OpticalInkMetrics.measure(windowsFG).inkBounds.width
        #expect(androidWidth < appleWidth)
        #expect(appleWidth < windowsWidth)

        // Clamping rejects out-of-range inputs and ignores non-finite values.
        vm.setSelectedLayerPlatformScale(9.0, for: .linux)
        #expect(vm.selectedLayer?.platformTransforms?[.linux]?.scale == ForegroundLayer.validScaleRange.upperBound)
        vm.setSelectedLayerPlatformScale(.nan, for: .linux)
        #expect(vm.selectedLayer?.platformTransforms?[.linux]?.scale == ForegroundLayer.validScaleRange.upperBound)

        // activePlatformTarget maps Android context to .harmony when layered depth mask is active.
        vm.contextMode = .android
        vm.androidMaskMode = .circle
        #expect(vm.activePlatformTarget() == .android)
        vm.androidMaskMode = .harmonyOSLayered
        #expect(vm.activePlatformTarget() == .harmony)

        // Reset removes override cleanly.
        vm.resetSelectedLayerPlatformTransform(for: .android)
        #expect(vm.selectedLayer?.platformTransforms?[.android] == nil)
        #expect(vm.selectedLayer?.platformTransforms?[.windows]?.scale == 0.95)

        // Auto-fit computes and applies a valid Android safe-zone scale.
        vm.autoFitSelectedLayerScale(for: .android)
        let autoScale = try #require(vm.selectedLayer?.platformTransforms?[.android]?.scale)
        #expect(ForegroundLayer.validScaleRange.contains(autoScale))

        // InspectorView renders cleanly with DisclosureGroup expanded.
        _ = InspectorView(viewModel: vm).body
    }

    private func pixelRGB(x: Int, y: Int, in image: CGImage) -> (r: Double, g: Double, b: Double) {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return (0, 0, 0)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let offset = (y * width + x) * 4
        return (
            Double(pixels[offset]) / 255.0,
            Double(pixels[offset + 1]) / 255.0,
            Double(pixels[offset + 2]) / 255.0
        )
    }

    private func alphaAt(x: Int, y: Int, in image: CGImage) -> UInt8 {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return 0
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels[(y * width + x) * 4 + 3]
    }

    private func meanOpaqueLuminance(of image: CGImage) -> Double {
        let sampleSize = 64
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return 0
        }
        ctx.clear(CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))
        var sum = 0.0
        var count = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[i + 3]
            if a > 128 {
                let r = Double(pixels[i])
                let g = Double(pixels[i + 1])
                let b = Double(pixels[i + 2])
                sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                count += 1
            }
        }
        return count > 0 ? sum / count : 0
    }

    @Test("Single-enum StudioImporterKind keeps all 5 boolean accessors mutually exclusive")
    @MainActor
    func studioImporterKindTransitionsAndCompatAccessors() {
        let vm = makeIsolatedStudioViewModel()
        #expect(vm.activeImporter == nil)
        #expect(!vm.isImportingForeground && !vm.isSamplingBackground && !vm.isImportingTextureOverlay && !vm.isImportingCustomTray && !vm.isImportingComparisonIcons)

        vm.isImportingForeground = true
        #expect(vm.activeImporter == .foreground)
        #expect(vm.isImportingForeground && !vm.isSamplingBackground)

        vm.isSamplingBackground = true
        #expect(vm.activeImporter == .backgroundSample)
        #expect(!vm.isImportingForeground && vm.isSamplingBackground)

        // Clearing a different accessor must not dismiss the active importer.
        vm.isImportingForeground = false
        #expect(vm.activeImporter == .backgroundSample)

        vm.isImportingTextureOverlay = true
        #expect(vm.activeImporter == .textureOverlay)
        #expect(!vm.isSamplingBackground && vm.isImportingTextureOverlay)

        vm.isImportingCustomTray = true
        #expect(vm.activeImporter == .customTray)
        #expect(!vm.isImportingTextureOverlay && vm.isImportingCustomTray)

        vm.isImportingComparisonIcons = true
        #expect(vm.activeImporter == .comparisonIcons)
        #expect(!vm.isImportingCustomTray && vm.isImportingComparisonIcons)

        vm.isImportingComparisonIcons = false
        #expect(vm.activeImporter == nil)
        #expect(!vm.isImportingComparisonIcons)
    }
}
