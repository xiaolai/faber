import CoreGraphics
import Foundation
import FaberCore
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("Desktop Contexts & Real macOS SystemIconProvider Tests")
struct DesktopContextsTests {
    @Test("SystemIconProvider resolves real macOS system app icons with valid 256×256 CGImage bounds")
    @MainActor
    func systemIconProviderResolvesRealMacOSApps() {
        let provider = SystemIconProvider(pixelSize: DesktopContextMetrics.systemIconRenderPixels)
        let requiredApps: [SystemAppIcon] = [.finder, .messages, .terminal, .notes, .systemSettings]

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

    @Test("WallpaperProvider resolves all 6 bundled desktop wallpapers with valid dimensions")
    @MainActor
    func wallpaperProviderResolvesDesktopWallpapers() {
        let provider = WallpaperProvider.shared
        let desktopKinds: [OSWallpaperKind] = [
            .macOSLight,
            .macOSDark,
            .windowsLight,
            .windowsDark,
            .linuxLight,
            .linuxDark,
        ]

        for kind in desktopKinds {
            let image = provider.image(for: kind)
            #expect(image != nil, "Expected non-nil CGImage for \(kind.rawValue)")
            if let image {
                #expect(image.width >= 640)
                #expect(image.height >= 400)
            }
        }
    }

    @Test("Desktop context views instantiate cleanly across all StageEnvironmentBar modes and metrics invariants")
    @MainActor
    func desktopContextViewsInstantiateWithLiveViewModel() {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        #expect(vm.previewImage != nil)
        #expect(vm.fullBleedPreviewImage != nil)
        #expect(vm.trayPreviewLight != nil)
        #expect(vm.trayPreviewDark != nil)
        #expect(vm.trayPreviewLightAttention != nil)
        #expect(vm.trayPreviewDarkAttention != nil)

        for badgeMode in PreviewBadgeMode.allCases {
            vm.previewBadgeMode = badgeMode
            _ = MacOSContextView(viewModel: vm)
            _ = WindowsContextView(viewModel: vm)
            _ = LinuxContextView(viewModel: vm)
        }

        for mode in MacWallpaperMode.allCases {
            vm.macWallpaperMode = mode
            _ = MacOSContextView(viewModel: vm)
        }

        for isDark in [false, true] {
            vm.windowsWallpaperDark = isDark
            for scale in WindowsDPIScale.allCases {
                vm.windowsDPIScale = scale
                _ = WindowsContextView(viewModel: vm)
            }
        }

        for isDark in [false, true] {
            vm.linuxWallpaperDark = isDark
            vm.setBackgroundStyle(.osDefault, for: .linux)
            _ = LinuxContextView(viewModel: vm)
            vm.setBackgroundStyle(.platedBackground, for: .linux)
            _ = LinuxContextView(viewModel: vm)
        }
        vm.setBackgroundStyle(.osDefault, for: .linux)

        // Verify exact 1:1 macOS Dock scale invariant (52 pt visible squircle inside 824/1024 frame).
        let visibleDockSize = StudioMetrics.dockTileFrameSize * StudioMetrics.canvasSquircleBoxRatio
        #expect(abs(visibleDockSize - StudioMetrics.dockIconSize) < 0.001)

        // Verify OS-native bare-subject defaults on Windows, Linux, and Web Favicon vs Containerized on Apple/Android/HarmonyOS
        #expect(vm.usesBackgroundPlate(for: .windows) == false)
        #expect(vm.usesBackgroundPlate(for: .linux) == false)
        #expect(vm.usesBackgroundPlate(for: .web) == false)
        #expect(vm.usesBackgroundPlate(for: .apple) == true)
        #expect(vm.usesBackgroundPlate(for: .android) == true)
        #expect(vm.usesBackgroundPlate(for: .harmony) == true)
        #expect(vm.freeformDesktopPreviewImage != nil)

        vm.setBackgroundStyle(.platedBackground, for: .windows)
        #expect(vm.usesBackgroundPlate(for: .windows) == true)
        vm.setBackgroundStyle(.osDefault, for: .windows)
        #expect(vm.usesBackgroundPlate(for: .windows) == false)

        // Verify designer-grade desktop chrome proportions.
        #expect(DesktopContextMetrics.desktopViewportMaxWidth == 780)
        #expect(DesktopContextMetrics.desktopViewportHeight == 464)
        #expect(DesktopContextMetrics.macMenuBarHeight == 26)
        #expect(DesktopContextMetrics.winTaskbarHeight == 48)
        #expect(DesktopContextMetrics.winTaskbarButtonSize == 40)
        #expect(DesktopContextMetrics.winTaskbarIconSize == 24)
        #expect(DesktopContextMetrics.winTrayIconSize == 16)
        #expect(DesktopContextMetrics.gnomeTopBarHeight == 28)
        #expect(DesktopContextMetrics.gnomeTopBarTraySize == 16)
        #expect(DesktopContextMetrics.gnomeDashIconSize == 48)
        #expect(abs(DesktopContextMetrics.gnomeDashAppIconScale - (104.0 / 128.0)) < 0.0001)
        #expect(StudioMetrics.trayPreview22Size == 22)
    }

    @Test("StudioViewModel debounced session autosave writes valid faber.json and Assets/ to session directory")
    @MainActor
    func sessionAutosaveWritesProjectAndAssets() async throws {
        let tempSession = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-session-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempSession) }

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 20_000_000,
            sessionDirectoryURL: tempSession
        )
        vm.project.name = "Mochie"
        vm.setBackgroundStyle(.platedBackground, for: .windows)

        let jsonURL = tempSession.appendingPathComponent("faber.json")
        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: jsonURL.path) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(FileManager.default.fileExists(atPath: jsonURL.path))
        let data = try Data(contentsOf: jsonURL)
        let decoded = try JSONDecoder().decode(IconProject.self, from: data)
        #expect(decoded.name == "Mochie")
        #expect(decoded.platformBackgroundStyles[.windows] == .platedBackground)
        #expect(decoded.validate().isEmpty)
    }
}
