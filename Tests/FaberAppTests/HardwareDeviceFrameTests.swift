import CoreGraphics
import SwiftUI
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("FaberApp Hardware Chassis & OS Vector Icon Catalog Tests")
struct HardwareDeviceFrameTests {
    @Test("iPhone Duo (folded) hardware chassis matches exact 322x680pt geometry and concentric corners")
    func iPhoneDuoFoldedChassisGeometry() {
        let device = HardwareDeviceKind.iPhoneDuoFolded
        #expect(device.chassisSize == CGSize(width: 322, height: 680))
        #expect(device.screenSize == CGSize(width: 298, height: 656))
        #expect(device.horizontalFrameInset == 12)
        #expect(device.verticalFrameInset == 12)

        // Exact concentricity: outer radius (50) - uniform frame+bezel inset (12) == screen radius (38).
        #expect(device.outerCornerRadius == 50)
        #expect(device.screenCornerRadius == 38)
        #expect(device.outerCornerRadius - device.horizontalFrameInset == device.screenCornerRadius)

        // Tall ~19.5:9 display ratio (656 / 298 ≈ 2.201; 19.5 / 9 ≈ 2.167).
        #expect(abs(device.screenAspectRatio - (656.0 / 298.0)) < 0.001)
        #expect(device.screenAspectRatio > 2.15 && device.screenAspectRatio < 2.25)

        // Hardware features: Dynamic Island + left & right rail buttons.
        #expect(device.cameraCutout == .dynamicIsland)
        #expect(device.hasLeftRailButtons == true)
        #expect(device.totalWidthWithButtons == 327)
    }

    @Test("Pixel 12 hardware chassis matches exact 316x684pt geometry, 20:9 ratio, and right-rail buttons")
    func pixel12ChassisGeometry() {
        let device = HardwareDeviceKind.pixel12
        #expect(device.chassisSize == CGSize(width: 316, height: 684))
        #expect(device.screenSize == CGSize(width: 294, height: 660))
        #expect(device.horizontalFrameInset == 11)
        #expect(device.verticalFrameInset == 12)

        // Concentric screen corners inside ultra-thin bezel.
        #expect(device.outerCornerRadius == 42)
        #expect(device.screenCornerRadius == 35)
        #expect(device.outerCornerRadius > device.screenCornerRadius)

        // True 20:9 tall display ratio (20 / 9 = 2.222...; 660 / 294 ≈ 2.245).
        #expect(abs(device.screenAspectRatio - (660.0 / 294.0)) < 0.001)
        #expect(device.screenAspectRatio > 2.20 && device.screenAspectRatio < 2.28)

        // Hardware features: centered punch-hole + right-rail-only Power/Volume buttons.
        #expect(device.cameraCutout == .centeredPunchHole)
        #expect(device.hasLeftRailButtons == false)
        #expect(device.totalWidthWithButtons == 318.5)
    }

    @Test("HardwareDeviceFrame constructs cleanly for every HardwareDeviceKind")
    @MainActor
    func hardwareDeviceFrameInstantiation() {
        #expect(HardwareDeviceKind.allCases == [.iPhoneDuoFolded, .pixel12])

        for device in HardwareDeviceKind.allCases {
            #expect(!device.displayName.isEmpty)
            let framed = HardwareDeviceFrame(device: device) {
                Color.clear
            }
            #expect(framed.device == device)
            #expect(framed.showCameraCutout == true)

            let withoutCutout = HardwareDeviceFrame(device: device, showCameraCutout: false) {
                Color.clear
            }
            #expect(withoutCutout.showCameraCutout == false)
        }
    }

    @Test("Fluent 2 vector icon catalog exposes all 5 required Windows 11 neighbor icons")
    @MainActor
    func fluentVectorIconCatalog() {
        let expected: [FluentVectorIconKind] = [
            .start,
            .fileExplorer,
            .edge,
            .terminal,
            .settings,
        ]
        #expect(FluentVectorIconKind.allCases == expected)

        for kind in expected {
            #expect(!kind.displayName.isEmpty)
            let view = FluentVectorIconView(kind: kind, size: 24)
            #expect(view.kind == kind)
            #expect(view.size == 24)
        }
    }

    @Test("Adwaita vector icon catalog exposes all 5 required GNOME 47 neighbor icons")
    @MainActor
    func adwaitaVectorIconCatalog() {
        let expected: [AdwaitaVectorIconKind] = [
            .files,
            .firefox,
            .terminal,
            .software,
            .settings,
        ]
        #expect(AdwaitaVectorIconKind.allCases == expected)

        for kind in expected {
            #expect(!kind.displayName.isEmpty)
            let view = AdwaitaVectorIconView(kind: kind, size: 48)
            #expect(view.kind == kind)
            #expect(view.size == 48)
        }
    }

    @Test("Android / HarmonyOS vector icon catalog exposes all 6 neighbor icons in color and monochrome modes")
    @MainActor
    func androidVectorIconCatalog() {
        let expected: [AndroidVectorIconKind] = [
            .phone,
            .messages,
            .chrome,
            .camera,
            .settings,
            .gallery,
        ]
        #expect(AndroidVectorIconKind.allCases == expected)

        for kind in expected {
            #expect(!kind.displayName.isEmpty)

            let colorView = AndroidVectorIconView(kind: kind, size: 56)
            #expect(colorView.kind == kind)
            #expect(colorView.isMonochrome == false)

            let monoView = AndroidVectorIconView(kind: kind, size: 56, isMonochrome: true)
            #expect(monoView.kind == kind)
            #expect(monoView.isMonochrome == true)
        }
    }
}
