import CoreGraphics
import Foundation
import FaberCore
import Testing
@testable import FaberApp

@Suite("FaberApp StudioViewModel Tests")
struct StudioViewModelTests {
    @Test("StudioViewModel boots with Faber Icon starter, specular off, calibrated squircle preview, and live Dock sync")
    @MainActor
    func initialStudioStateAndCalibratedDockSync() {
        var dockImages: [CGImage] = []
        let vm = StudioViewModel(enableDebouncedIctool: false) { image in
            dockImages.append(image)
        }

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
        #expect(ContextMode.allCases.count == 8)
        #expect(dockImages.count == 1)

        // Verify studioPreviewImage is pure edge-to-edge (no baked 100px Dock padding).
        if let studioImage = vm.studioPreviewImage {
            #expect(studioImage.width == StudioMetrics.livePreviewCanvasSize)
            #expect(studioImage.height == StudioMetrics.livePreviewCanvasSize)
            #expect(alphaAt(x: 2, y: 2, in: studioImage) == 255)
        }

        // Verify Dock icon is a calibrated squircle at exact (100..923) inside 1024×1024 — NEVER oversized.
        if let dockImage = dockImages.first {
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

    @Test("Switching appearance, presets, and layer visibility keeps Canvas and Dock continuously synced")
    @MainActor
    func appearancePresetAndLayerMutationsSyncDock() {
        var dockUpdates = 0
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in
            dockUpdates += 1
        }
        let baseline = dockUpdates

        vm.selectedAppearance = .dark
        #expect(dockUpdates == baseline + 1)

        vm.selectPreset(.emeraldGlow)
        #expect(vm.project.background == .proceduralMaterial(.emeraldGlow))
        #expect(dockUpdates == baseline + 2)

        guard let layerID = vm.selectedLayerID else {
            Issue.record("Expected initial starter layer")
            return
        }
        vm.toggleLayerVisibility(layerID)
        #expect(vm.isLayerVisible(layerID) == false)
        #expect(vm.visibleProject.foregroundLayers.isEmpty)
        #expect(dockUpdates == baseline + 3)

        vm.toggleLayerVisibility(layerID)
        #expect(vm.isLayerVisible(layerID) == true)
        #expect(vm.visibleProject.foregroundLayers.count == 1)
    }

    @Test("Layer transform updates and reset respect calibrated defaults")
    @MainActor
    func layerTransformAndReset() {
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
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
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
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
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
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
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("linux/hicolor/22x22/status/com.lixiaolai.faber.macOS-symbolic.png").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("linux/hicolor/scalable/status/com.lixiaolai.faber.macOS-symbolic.svg").path))
    }

    @Test("Tray spec updates refresh live tray previews cleanly")
    @MainActor
    func traySpecMutationsRefreshPreviews() {
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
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
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }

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

    @Test("Window default size is 1320x940 with balanced sidepane top padding and StageEnvironmentBar renders across all 8 modes")
    @MainActor
    func windowBudgetAndStageEnvironmentBarAllModes() {
        #expect(StudioMetrics.windowDefaultWidth == 1320)
        #expect(StudioMetrics.windowDefaultHeight == 940)
        #expect(StudioMetrics.windowMinWidth == 1040)
        #expect(StudioMetrics.windowMinHeight == 720)
        #expect(StudioMetrics.inspectorTopPadding == 16)

        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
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
        let vm = StudioViewModel(
            enableDebouncedIctool: true,
            ictoolDebounceNanoseconds: 20_000_000
        ) { _ in }

        func waitForIctoolSync(timeoutSeconds: Double = 25.0) async -> Bool {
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
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }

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
}
