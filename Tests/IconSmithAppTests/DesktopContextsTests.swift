import CoreGraphics
import Foundation
import IconSmithCore
import Testing
@testable import IconSmithApp

@Suite("Desktop Contexts & Real macOS SystemIconProvider Tests")
struct DesktopContextsTests {
    @Test("SystemIconProvider resolves real macOS system app icons with valid 256×256 CGImage bounds")
    @MainActor
    func systemIconProviderResolvesRealMacOSApps() {
        let provider = SystemIconProvider(pixelSize: DesktopContextMetrics.systemIconRenderPixels)
        let requiredApps: [SystemAppIcon] = [.finder, .terminal, .notes, .systemSettings]

        for app in requiredApps {
            #expect(provider.resolvedPath(for: app) != nil, "Expected real macOS app bundle path for \(app.displayName)")
            #expect(provider.isSystemBundlePresent(for: app) == true)

            let cgImage = provider.icon(for: app)
            #expect(cgImage != nil, "Expected non-nil CGImage for \(app.displayName)")

            if let cgImage {
                #expect(cgImage.width == DesktopContextMetrics.systemIconRenderPixels)
                #expect(cgImage.height == DesktopContextMetrics.systemIconRenderPixels)
                let opaqueBounds = IconCompositor.opaqueBounds(of: cgImage, alphaThreshold: 16)
                #expect(opaqueBounds != nil, "Expected visible non-empty pixels for \(app.displayName)")
                if let opaqueBounds {
                    #expect(opaqueBounds.width > 120)
                    #expect(opaqueBounds.height > 120)
                }
            }

            let nsImage = provider.nsImage(for: app)
            #expect(nsImage != nil, "Expected cached NSImage for \(app.displayName)")
        }
    }

    @Test("SystemIconProvider loads Safari icon cleanly and caches repeated lookups")
    @MainActor
    func systemIconProviderSafariAndCaching() {
        let provider = SystemIconProvider(pixelSize: DesktopContextMetrics.systemIconRenderPixels)
        provider.preloadAll()

        let first = provider.icon(for: .safari)
        let second = provider.icon(for: .safari)
        #expect(first != nil)
        #expect(second != nil)
        if let first, let second {
            #expect(first.width == DesktopContextMetrics.systemIconRenderPixels)
            #expect(first.height == DesktopContextMetrics.systemIconRenderPixels)
            #expect(first === second, "Expected cached CGImage instance on repeated lookup")
        }
    }

    @Test("Desktop context views instantiate cleanly with live StudioViewModel state")
    @MainActor
    func desktopContextViewsInstantiateWithLiveViewModel() {
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
        #expect(vm.previewImage != nil)
        #expect(vm.fullBleedPreviewImage != nil)
        #expect(vm.trayPreviewLight != nil)
        #expect(vm.trayPreviewDark != nil)

        _ = MacOSContextView(viewModel: vm)
        _ = WindowsContextView(viewModel: vm)
        _ = LinuxContextView(viewModel: vm)

        // Verify exact 1:1 macOS Dock scale invariant (52 pt visible squircle inside 824/1024 frame).
        let visibleDockSize = StudioMetrics.dockTileFrameSize * StudioMetrics.canvasSquircleBoxRatio
        #expect(abs(visibleDockSize - StudioMetrics.dockIconSize) < 0.001)
        #expect(DesktopContextMetrics.winTaskbarIconSize == 24)
        #expect(DesktopContextMetrics.winTrayIconSize == 16)
        #expect(DesktopContextMetrics.gnomeDashIconSize == 48)
        #expect(StudioMetrics.trayPreview22Size == 22)
    }
}
