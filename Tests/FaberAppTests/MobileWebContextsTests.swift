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

@Suite("FaberApp Mobile & Web Contexts Tests")
struct MobileWebContextsTests {
    @Test("Android/HarmonyOS adaptive mask switcher exposes all 6 required modes with accurate metadata")
    func androidHarmonySixMaskModes() {
        let modes = AndroidHarmonyMaskMode.allCases
        #expect(modes.count == 6)
        #expect(modes == [
            .circle,
            .squircle,
            .roundedSquare,
            .teardrop,
            .materialYouThemed,
            .harmonyOSLayered,
        ])

        for mode in modes {
            #expect(!mode.displayName.isEmpty)
            #expect(!mode.shortLabel.isEmpty)
            #expect(!mode.platformCaption.isEmpty)
        }

        #expect(AndroidHarmonyMaskMode.materialYouThemed.usesMonochromeTint == true)
        #expect(AndroidHarmonyMaskMode.circle.usesMonochromeTint == false)
        #expect(AndroidHarmonyMaskMode.harmonyOSLayered.usesLayeredDepth == true)
        #expect(AndroidHarmonyMaskMode.squircle.usesLayeredDepth == false)
    }

    @Test("AndroidAdaptiveMaskShape generates valid, geometrically distinct paths for all 6 modes")
    func adaptiveMaskShapeGeometry() {
        let rect = CGRect(x: 0, y: 0, width: 108, height: 108)
        let center = CGPoint(x: 54, y: 54)
        let extremeTopLeft = CGPoint(x: 2, y: 2)

        for mode in AndroidHarmonyMaskMode.allCases {
            let path = AndroidAdaptiveMaskShape(mode: mode).path(in: rect)
            #expect(!path.isEmpty)
            #expect(path.boundingRect.width >= 107)
            #expect(path.boundingRect.height >= 107)
            #expect(path.contains(center))
            #expect(!path.contains(extremeTopLeft))
        }

        // Verify Teardrop asymmetry: bottom-right corner has tight radius while top-left has circular radius.
        let teardropPath = AndroidAdaptiveMaskShape(mode: .teardrop).path(in: rect)
        let topLeftInsetPoint = CGPoint(x: 10, y: 10)
        let bottomRightInsetPoint = CGPoint(x: 98, y: 98)
        #expect(!teardropPath.contains(topLeftInsetPoint))
        #expect(teardropPath.contains(bottomRightInsetPoint))
    }

    @Test("iOS context uses real Apple system icons, editorial wallpapers, and 60/29/20pt scale metrics")
    @MainActor
    func iosContextStatesAndMetrics() {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        #expect(IOSNeighborApp.allCases.count == 7)
        #expect(MobileWebMetrics.iosAppIconSize == 60)
        #expect(MobileWebMetrics.iosSettingsIconSize == 29)
        #expect(MobileWebMetrics.iosNotificationIconSize == 20)
        #expect(MobileWebMetrics.iosDockIconSize == 54)

        for app in IOSNeighborApp.allCases {
            let fullBleed = SystemIconProvider.shared.iosFullBleedIcon(for: app.systemAppIcon)
            #expect(fullBleed != nil)
        }
        #expect(WallpaperProvider.shared.image(for: .iOSLight) != nil)
        #expect(WallpaperProvider.shared.image(for: .iOSDark) != nil)

        for appearance in IconAppearance.allCases {
            vm.selectedAppearance = appearance
            #expect(vm.fullBleedPreviewImage != nil)
        }

        vm.iosWallpaperDark.toggle()
        #expect(vm.iosWallpaperDark == true)
        #expect(vm.previewBadgeMode == .count3)
        vm.previewBadgeMode = .count99Plus
        #expect(vm.previewBadgeMode.badgeText == "99+")
        vm.previewBadgeMode = .off
        #expect(vm.previewBadgeMode.badgeText == nil)
        #expect(vm.previewBadgeMode.isEnabled == false)

        let view = IOSContextView(viewModel: vm)
        #expect(view.viewModel.selectedAppearance == IconAppearance.allCases.last)
    }

    @Test("Web context supports Safari & Chrome styles, Light/Dark themes, true 16x16 favicon, and 56% maskable zone")
    @MainActor
    func webContextStatesAndMetrics() {
        #expect(WebBrowserTheme.allCases == [.light, .dark])
        #expect(WebBrowserStyle.allCases == [.safari, .chrome])
        #expect(MobileWebMetrics.browserFaviconSize == 16)
        #expect(MobileWebMetrics.browserLoupeSize == 64)
        #expect(MobileWebMetrics.webClipIconSize == 60)
        #expect(abs(MobileWebMetrics.webMaskableSafeZoneRatio - 0.56) < 0.0001)

        let tabPath = ChromeActiveTabShape(topRadius: 10, bottomFillet: 8)
            .path(in: CGRect(x: 0, y: 0, width: 180, height: 32))
        #expect(!tabPath.isEmpty)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        #expect(vm.fullBleedPreviewImage != nil)
        #expect(vm.favicon16PreviewImage != nil)
        #expect(vm.favicon16PreviewImage?.width == 16)
        #expect(vm.favicon16PreviewImage?.height == 16)

        vm.webBrowserStyle = .chrome
        vm.webBrowserTheme = .dark
        let view = WebContextView(viewModel: vm)
        #expect(view.viewModel.webBrowserStyle == .chrome)
        #expect(view.viewModel.webBrowserTheme == .dark)
    }

    @Test("Android/HarmonyOS context uses split foreground/background layers, Material You wallpapers, and centralized ViewModel state")
    @MainActor
    func androidHarmonyViewInitialization() {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        #expect(AndroidNeighborApp.allCases.count == 7)
        #expect(abs(MobileWebMetrics.androidSafeZoneRatio - (66.0 / 108.0)) < 0.0001)
        #expect(vm.backgroundOnlyPreviewImage != nil)
        #expect(vm.foregroundOnlyPreviewImage != nil)
        #expect(WallpaperProvider.shared.image(for: .androidLight) != nil)
        #expect(WallpaperProvider.shared.image(for: .androidDark) != nil)

        vm.androidMaskMode = .harmonyOSLayered
        vm.androidWallpaperDark = true
        vm.androidShowSafeZone = true

        let view = AndroidHarmonyContextView(viewModel: vm)
        #expect(view.viewModel.androidMaskMode == .harmonyOSLayered)
        #expect(view.viewModel.androidWallpaperDark == true)
        #expect(view.viewModel.androidShowSafeZone == true)
    }
}
