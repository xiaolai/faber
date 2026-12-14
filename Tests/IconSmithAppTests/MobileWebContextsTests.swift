import CoreGraphics
import Foundation
import IconSmithCore
import SwiftUI
import Testing
@testable import IconSmithApp

@Suite("IconSmithApp Mobile & Web Contexts Tests")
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

    @Test("iOS context model covers neighbor apps, 60/29/20pt scale metrics, and ViewModel appearance states")
    @MainActor
    func iosContextStatesAndMetrics() {
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
        #expect(IOSNeighborApp.allCases.count == 7)
        #expect(MobileWebMetrics.iosAppIconSize == 60)
        #expect(MobileWebMetrics.iosSettingsIconSize == 29)
        #expect(MobileWebMetrics.iosNotificationIconSize == 20)

        for appearance in IconAppearance.allCases {
            vm.selectedAppearance = appearance
            #expect(vm.fullBleedPreviewImage != nil)
        }

        vm.iosWallpaperDark.toggle()
        #expect(vm.iosWallpaperDark == true)
        vm.showIOSBadge.toggle()
        #expect(vm.showIOSBadge == false)

        let view = IOSContextView(viewModel: vm)
        #expect(view.viewModel.selectedAppearance == IconAppearance.allCases.last)
    }

    @Test("Web context supports Light and Dark browser chrome with 16px favicon and 4x loupe metrics")
    @MainActor
    func webContextStatesAndMetrics() {
        #expect(WebBrowserTheme.allCases == [.light, .dark])
        #expect(MobileWebMetrics.browserFaviconSize == 16)
        #expect(MobileWebMetrics.browserLoupeSize == 64)
        #expect(MobileWebMetrics.webClipIconSize == 60)

        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
        #expect(vm.fullBleedPreviewImage != nil)
        #expect(vm.trayPreviewLight != nil)
        #expect(vm.trayPreviewColor != nil)

        let lightView = WebContextView(viewModel: vm, browserTheme: .light)
        let darkView = WebContextView(viewModel: vm, browserTheme: .dark)
        #expect(lightView.browserTheme == .light)
        #expect(darkView.browserTheme == .dark)
    }

    @Test("Android/HarmonyOS context view initializes cleanly across neighbor apps and safe-zone ratio")
    @MainActor
    func androidHarmonyViewInitialization() {
        let vm = StudioViewModel(enableDebouncedIctool: false) { _ in }
        #expect(AndroidNeighborApp.allCases.count == 7)
        #expect(abs(MobileWebMetrics.androidSafeZoneRatio - (66.0 / 108.0)) < 0.0001)

        let view = AndroidHarmonyContextView(
            viewModel: vm,
            maskMode: .harmonyOSLayered,
            wallpaperDark: true,
            showSafeZone: true
        )
        #expect(view.maskMode == .harmonyOSLayered)
        #expect(view.wallpaperDark == true)
        #expect(view.showSafeZone == true)
    }
}
