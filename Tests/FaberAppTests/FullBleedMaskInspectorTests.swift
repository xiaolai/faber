import CoreGraphics
import FaberCore
import SwiftUI
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("Full-Bleed → OS Mask Inspector Tests (Wave 1-C, #1643)")
struct FullBleedMaskInspectorTests {
    @Test("StudioViewModel exposes pure unmasked 1024×1024 fullBleedCanvasImage alongside studioPreviewImage")
    @MainActor
    func studioViewModelExposesPure1024FullBleedCanvas() {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )

        guard let fullBleed = vm.fullBleedCanvasImage else {
            Issue.record("Expected non-nil fullBleedCanvasImage on StudioViewModel")
            return
        }
        #expect(fullBleed.width == 1024)
        #expect(fullBleed.height == 1024)
        #expect(vm.studioPreviewImage != nil)

        // Verify corner pixels are opaque (alpha == 255) — zero pre-baked squircle clipping.
        let topLeftAlpha = pixelAlpha(in: fullBleed, x: 4, y: 4)
        let bottomRightAlpha = pixelAlpha(in: fullBleed, x: 1019, y: 1019)
        let centerAlpha = pixelAlpha(in: fullBleed, x: 512, y: 512)
        #expect(topLeftAlpha == 255)
        #expect(bottomRightAlpha == 255)
        #expect(centerAlpha == 255)
    }

    @Test("IconCompositor.renderFullBleedMaskSnapshot separates unmasked 1024×1024 canvas from OS-masked output across all 8 platforms")
    func fullBleedMaskSnapshotAcrossAllPlatforms() throws {
        let project = IconProject(
            name: "MaskTest",
            bundleIdentifier: "review.faber.test",
            background: .proceduralMaterial(.editorialPaper),
            foregroundLayers: []
        )

        #expect(FullBleedMaskPlatform.allCases.count == 8)

        for platform in FullBleedMaskPlatform.allCases {
            let snapshot = try IconCompositor.renderFullBleedMaskSnapshot(
                project: project,
                assets: [:],
                appearance: .defaultLight,
                platform: platform,
                canvasSize: 256
            )

            #expect(snapshot.canvasSize == 256)
            #expect(snapshot.fullBleedCanvasImage.width == 256)
            #expect(snapshot.fullBleedCanvasImage.height == 256)
            #expect(snapshot.maskedCompositeImage.width == 256)
            #expect(snapshot.maskedCompositeImage.height == 256)

            // Full-bleed source is always opaque edge-to-edge.
            #expect(pixelAlpha(in: snapshot.fullBleedCanvasImage, x: 2, y: 2) == 255)
            #expect(pixelAlpha(in: snapshot.fullBleedCanvasImage, x: 128, y: 128) == 255)

            // Masked output is always opaque at center.
            #expect(pixelAlpha(in: snapshot.maskedCompositeImage, x: 128, y: 128) == 255)

            // Corner pixel transparency matches OS mask contract.
            let cornerAlpha = pixelAlpha(in: snapshot.maskedCompositeImage, x: 2, y: 2)
            if platform == .windowsUnplated {
                #expect(cornerAlpha == 255)
                #expect(snapshot.trimmedBleedAreaRatio == 0.0)
            } else {
                #expect(cornerAlpha == 0)
                #expect(snapshot.trimmedBleedAreaRatio > 0.0)
            }

            // Safe-zone rect is centered and matches platform safeZoneRatio.
            let expectedSide = 256.0 * platform.safeZoneRatio
            #expect(abs(snapshot.safeZoneRect.width - expectedSide) < 0.01)
            #expect(abs(snapshot.safeZoneRect.height - expectedSide) < 0.01)
            #expect(abs(snapshot.safeZoneRect.midX - 128.0) < 0.01)
            #expect(abs(snapshot.safeZoneRect.midY - 128.0) < 0.01)
        }
    }

    @Test("FullBleedMaskPlatform spec constants match Apple, Android, HarmonyOS, Windows, and Web HIG rules")
    func platformSpecConstantsAreAccurate() {
        #expect(abs(FullBleedMaskPlatform.appleSquircle.cornerRadiusRatio - 0.2237) < 0.0001)
        #expect(abs(FullBleedMaskPlatform.appleSquircle.safeZoneRatio - 0.80) < 0.0001)
        #expect(FullBleedMaskPlatform.appleSquircle.opticalCircleRatio == 0.68)

        let expectedAndroidSafe = CGFloat(66.0 / 108.0)
        for androidMode: FullBleedMaskPlatform in [.androidCircle, .androidSquircle, .androidRoundedSquare, .androidTeardrop] {
            #expect(abs(androidMode.safeZoneRatio - expectedAndroidSafe) < 0.0001)
            #expect(androidMode.safeZoneIsCircular)
        }

        #expect(abs(FullBleedMaskPlatform.harmonyOS.safeZoneRatio - 0.72) < 0.0001)
        #expect(FullBleedMaskPlatform.windowsUnplated.cornerRadiusRatio == 0.0)
        #expect(abs(FullBleedMaskPlatform.webMaskable.safeZoneRatio - 0.80) < 0.0001)
        #expect(FullBleedMaskPlatform.webMaskable.safeZoneIsCircular)
    }

    @Test("PlatformMaskShape builds valid non-empty SwiftUI paths for all 8 platforms including Teardrop corner asymmetry")
    func platformMaskShapeGeometry() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 200)
        for platform in FullBleedMaskPlatform.allCases {
            let path = PlatformMaskShape(platform: platform).path(in: rect)
            #expect(!path.isEmpty)
            #expect(path.contains(CGPoint(x: 100, y: 100)))
        }

        // Verify Teardrop has circular top-left (outside at 15, 15) and tight bottom-right (inside at 185, 185).
        let teardropPath = PlatformMaskShape(platform: .androidTeardrop).path(in: rect)
        #expect(!teardropPath.contains(CGPoint(x: 15, y: 15)))
        #expect(teardropPath.contains(CGPoint(x: 185, y: 185)))

        // Verify Web Maskable 80% circle excludes the 10% bleed border (e.g. 10, 100) while including 80% interior.
        let webPath = PlatformMaskShape(platform: .webMaskable).path(in: rect)
        #expect(!webPath.contains(CGPoint(x: 10, y: 100)))
        #expect(webPath.contains(CGPoint(x: 100, y: 100)))
    }

    @Test("Inspector mode transitions, Split Wipe clamping, keyline toggle, and CenterStageView render cleanly")
    @MainActor
    func inspectorStateTransitionsAndViewInstantiation() {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )

        #expect(vm.maskInspectionMode == .osMasked)
        #expect(vm.selectedMaskPlatform == .appleSquircle)
        #expect(vm.maskSplitWipePosition == 0.5)
        #expect(!vm.showKeylineGrid)

        // Split Wipe position clamping bounds (full 0.0...1.0 edge-to-edge range).
        vm.setMaskSplitWipePosition(-0.5)
        #expect(vm.maskSplitWipePosition == 0.0)
        vm.setMaskSplitWipePosition(0.0)
        #expect(vm.maskSplitWipePosition == 0.0)
        vm.setMaskSplitWipePosition(1.5)
        #expect(vm.maskSplitWipePosition == 1.0)
        vm.setMaskSplitWipePosition(1.0)
        #expect(vm.maskSplitWipePosition == 1.0)
        vm.setMaskSplitWipePosition(0.42)
        #expect(abs(vm.maskSplitWipePosition - 0.42) < 0.0001)

        // Exercise every inspection mode × platform × keyline toggle.
        for mode in FullBleedInspectionMode.allCases {
            vm.maskInspectionMode = mode
            for platform in FullBleedMaskPlatform.allCases {
                vm.selectedMaskPlatform = platform
                vm.showKeylineGrid.toggle()
                _ = FullBleedMaskInspectorView(viewModel: vm).body
            }
        }

        // Verify CenterStageView in Studio mode still switches cleanly across all 8 tabs.
        vm.contextMode = .studio
        _ = CenterStageView(viewModel: vm).body
        vm.contextMode = .web
        _ = CenterStageView(viewModel: vm).body
        vm.contextMode = .studio
        _ = CenterStageView(viewModel: vm).body
    }

    // MARK: - Pixel Helper

    private func pixelAlpha(in image: CGImage, x: Int, y: Int) -> UInt8 {
        let width = image.width
        let height = image.height
        guard x >= 0, x < width, y >= 0, y < height else { return 0 }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ok = pixels.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  )
            else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return 0 }
        return pixels[(y * width + x) * 4 + 3]
    }
}
