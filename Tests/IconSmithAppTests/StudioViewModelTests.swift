import CoreGraphics
import Foundation
import IconSmithCore
import Testing
@testable import IconSmithApp

@Suite("IconSmithApp StudioViewModel Tests")
struct StudioViewModelTests {
    @Test("StudioViewModel boots with starter emblem, calibrated squircle preview, and live Dock sync")
    @MainActor
    func initialStudioStateAndCalibratedDockSync() {
        var dockImages: [CGImage] = []
        let vm = StudioViewModel(enableDebouncedIctool: false) { image in
            dockImages.append(image)
        }

        #expect(vm.project.foregroundLayers.count == 1)
        #expect(vm.selectedLayer != nil)
        #expect(vm.previewImage != nil)
        #expect(vm.fullBleedPreviewImage != nil)
        #expect(dockImages.count == 1)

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

    @Test("Universal export writes Apple and Cross-Platform outputs cleanly")
    @MainActor
    func universalExportPipeline() async throws {
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iconsmith-app-export-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targets: Set<PlatformTarget> = [.apple, .web, .windows]
        let summary = try await vm.exportPlatforms(targets, to: tempDir, revealInFinder: false)

        #expect(summary.exportedPlatforms.count == 3)
        #expect(summary.totalFiles > 10)
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("apple/AppIcon.icon/icon.json").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("apple/AppIcon.icns").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("web/site.webmanifest").path))
        #expect(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("windows/app.ico").path))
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
}
