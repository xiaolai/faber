import FaberIconCore
import SwiftUI

/// Hardware device chassis presets supported by `HardwareDeviceFrame`.
enum HardwareDeviceKind: String, CaseIterable, Identifiable, Sendable {
    /// iPhone Duo (folded): `322 x 680 pt` brushed titanium outer rail, `298 x 656 pt` live screen (~19.5:9).
    case iPhoneDuoFolded
    /// Pixel 12: `316 x 684 pt` matte satin aluminum frame, `294 x 660 pt` live screen (20:9).
    case pixel12

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .iPhoneDuoFolded: "iPhone Duo (Folded)"
        case .pixel12: "Pixel 12"
        }
    }

    /// Outer metal chassis dimensions in points (excluding protruding side buttons).
    var chassisSize: CGSize {
        switch self {
        case .iPhoneDuoFolded:
            CGSize(
                width: HardwareDeviceMetrics.iPhoneOuterWidth,
                height: HardwareDeviceMetrics.iPhoneOuterHeight
            )
        case .pixel12:
            CGSize(
                width: HardwareDeviceMetrics.pixelOuterWidth,
                height: HardwareDeviceMetrics.pixelOuterHeight
            )
        }
    }

    /// Live active display dimensions in points.
    var screenSize: CGSize {
        switch self {
        case .iPhoneDuoFolded:
            CGSize(
                width: HardwareDeviceMetrics.iPhoneScreenWidth,
                height: HardwareDeviceMetrics.iPhoneScreenHeight
            )
        case .pixel12:
            CGSize(
                width: HardwareDeviceMetrics.pixelScreenWidth,
                height: HardwareDeviceMetrics.pixelScreenHeight
            )
        }
    }

    /// Outer chassis continuous corner radius.
    var outerCornerRadius: CGFloat {
        switch self {
        case .iPhoneDuoFolded: HardwareDeviceMetrics.iPhoneOuterCornerRadius
        case .pixel12: HardwareDeviceMetrics.pixelOuterCornerRadius
        }
    }

    /// Inner active screen continuous corner radius (concentric with outer chassis).
    var screenCornerRadius: CGFloat {
        switch self {
        case .iPhoneDuoFolded: HardwareDeviceMetrics.iPhoneScreenCornerRadius
        case .pixel12: HardwareDeviceMetrics.pixelScreenCornerRadius
        }
    }

    /// Uniform horizontal inset between outer metal edge and live screen edge.
    var horizontalFrameInset: CGFloat {
        (chassisSize.width - screenSize.width) / HardwareDeviceMetrics.halfDivisor
    }

    /// Uniform vertical inset between outer metal edge and live screen edge.
    var verticalFrameInset: CGFloat {
        (chassisSize.height - screenSize.height) / HardwareDeviceMetrics.halfDivisor
    }

    /// Live screen aspect ratio (`height / width`).
    var screenAspectRatio: CGFloat {
        screenSize.height / screenSize.width
    }

    /// Outer chassis aspect ratio (`height / width`).
    var chassisAspectRatio: CGFloat {
        chassisSize.height / chassisSize.width
    }

    /// Camera cutout style mounted inside the top display area.
    var cameraCutout: HardwareCameraCutout {
        switch self {
        case .iPhoneDuoFolded: .dynamicIsland
        case .pixel12: .centeredPunchHole
        }
    }

    /// Physical hardware button rail configuration.
    var hasLeftRailButtons: Bool {
        switch self {
        case .iPhoneDuoFolded: true
        case .pixel12: false
        }
    }

    /// Total bounding width including protruding side buttons so layouts never clip rails.
    var totalWidthWithButtons: CGFloat {
        switch self {
        case .iPhoneDuoFolded:
            chassisSize.width + HardwareDeviceMetrics.buttonProtrusion * HardwareDeviceMetrics.halfDivisor
        case .pixel12:
            chassisSize.width + HardwareDeviceMetrics.buttonProtrusion
        }
    }
}

enum HardwareCameraCutout: String, Sendable {
    case dynamicIsland
    case centeredPunchHole
}

/// Centralized geometry, bezel, button, and metallic finish tokens for `HardwareDeviceFrame`.
/// Keeps all numeric constants out of SwiftUI view bodies for `--strict-tokens` compliance.
enum HardwareDeviceMetrics {
    static let halfDivisor: CGFloat = 2

    // MARK: - iPhone Duo (Folded) Exact Dimensions
    static let iPhoneOuterWidth: CGFloat = 322
    static let iPhoneOuterHeight: CGFloat = 680
    static let iPhoneScreenWidth: CGFloat = 298
    static let iPhoneScreenHeight: CGFloat = 656
    static let iPhoneOuterCornerRadius: CGFloat = 50
    static let iPhoneBezelCornerRadius: CGFloat = 46
    static let iPhoneScreenCornerRadius: CGFloat = 38
    static let iPhoneMetalRailThickness: CGFloat = 4

    // iPhone Duo Left Rail Buttons
    static let iPhoneActionButtonHeight: CGFloat = 18
    static let iPhoneActionButtonOffsetY: CGFloat = 120
    static let iPhoneVolumeUpHeight: CGFloat = 34
    static let iPhoneVolumeUpOffsetY: CGFloat = 158
    static let iPhoneVolumeDownHeight: CGFloat = 34
    static let iPhoneVolumeDownOffsetY: CGFloat = 202

    // iPhone Duo Right Rail Buttons
    static let iPhonePowerButtonHeight: CGFloat = 52
    static let iPhonePowerButtonOffsetY: CGFloat = 178
    static let iPhoneCameraControlHeight: CGFloat = 28
    static let iPhoneCameraControlWidth: CGFloat = 2
    static let iPhoneCameraControlOffsetY: CGFloat = 446

    // iPhone Duo Folded Spine & Dynamic Island
    static let iPhoneHingeGrooveWidth: CGFloat = 1.5
    static let iPhoneHingeCapHeight: CGFloat = 22
    static let iPhoneHingeCapInsetY: CGFloat = 78
    static let dynamicIslandWidth: CGFloat = 88
    static let dynamicIslandHeight: CGFloat = 26
    static let dynamicIslandTopInset: CGFloat = 10
    static let dynamicIslandLensDiameter: CGFloat = 9
    static let dynamicIslandLensRightInset: CGFloat = 9
    static let dynamicIslandSpecularDiameter: CGFloat = 2.5

    // MARK: - Pixel 12 Exact Dimensions
    static let pixelOuterWidth: CGFloat = 316
    static let pixelOuterHeight: CGFloat = 684
    static let pixelScreenWidth: CGFloat = 294
    static let pixelScreenHeight: CGFloat = 660
    static let pixelOuterCornerRadius: CGFloat = 42
    static let pixelBezelCornerRadius: CGFloat = 39
    static let pixelScreenCornerRadius: CGFloat = 35
    static let pixelMetalRailThickness: CGFloat = 3.5

    // Pixel 12 Right Rail Buttons (Power above Volume Rocker)
    static let pixelPowerButtonHeight: CGFloat = 28
    static let pixelPowerButtonOffsetY: CGFloat = 156
    static let pixelVolumeRockerHeight: CGFloat = 54
    static let pixelVolumeRockerOffsetY: CGFloat = 204

    // Pixel 12 Centered Punch-Hole Camera
    static let punchHoleDiameter: CGFloat = 11
    static let punchHoleInnerLens: CGFloat = 5.5
    static let punchHoleTopInset: CGFloat = 12
    static let punchHoleSpecularDiameter: CGFloat = 2

    // MARK: - Shared Hardware Details
    static let buttonProtrusion: CGFloat = 2.5
    static let buttonCornerRadius: CGFloat = 1.5
    static let outerChamferLineWidth: CGFloat = 1
    static let innerRecessLineWidth: CGFloat = 0.5
    static let earpieceWidth: CGFloat = 42
    static let earpieceHeight: CGFloat = 2
    static let earpieceTopInset: CGFloat = 4.5
    static let antennaBandThickness: CGFloat = 1.5
    static let antennaBandLength: CGFloat = 4
    static let antennaBandTopOffset: CGFloat = 68
    static let antennaBandBottomOffset: CGFloat = 68

    // MARK: - Dual-Layer Studio Elevation Shadows
    static let contactShadowRadius: CGFloat = 6
    static let contactShadowOffsetY: CGFloat = 3
    static let contactShadowOpacity: Double = 0.22
    static let ambientShadowRadius: CGFloat = 26
    static let ambientShadowOffsetY: CGFloat = 14
    static let ambientShadowOpacity: Double = 0.24

    // MARK: - Metallic & Glass Palette
    static let titaniumStop0 = StudioMetrics.HardwareBezelPalette.titaniumStop0
    static let titaniumStop1 = StudioMetrics.HardwareBezelPalette.titaniumStop1
    static let titaniumStop2 = StudioMetrics.HardwareBezelPalette.titaniumStop2
    static let titaniumStop3 = StudioMetrics.HardwareBezelPalette.titaniumStop3
    static let titaniumStop4 = StudioMetrics.HardwareBezelPalette.titaniumStop4

    static let pixelSatinStop0 = StudioMetrics.HardwareBezelPalette.pixelSatinStop0
    static let pixelSatinStop1 = StudioMetrics.HardwareBezelPalette.pixelSatinStop1
    static let pixelSatinStop2 = StudioMetrics.HardwareBezelPalette.pixelSatinStop2
    static let pixelSatinStop3 = StudioMetrics.HardwareBezelPalette.pixelSatinStop3

    static let obsidianBezel = StudioMetrics.HardwareBezelPalette.obsidianBezel
    static let trueMatteBlack = StudioMetrics.HardwareBezelPalette.trueMatteBlack
    static let sapphireOuter = StudioMetrics.HardwareBezelPalette.sapphireOuter
    static let sapphireCore = StudioMetrics.HardwareBezelPalette.sapphireCore
    static let antennaSlotColor = Color.black.opacity(0.38)
    static let earpieceColor = Color.white.opacity(0.14)
    static let chamferHighlightTop = Color.white.opacity(0.52)
    static let chamferHighlightBottom = Color.white.opacity(0.14)
    static let glassEdgeHighlight = Color.white.opacity(0.16)
    static let glassEdgeShadow = Color.black.opacity(0.45)
    static let hingeGrooveColor = Color.black.opacity(0.24)
    static let cameraControlRecess = Color.black.opacity(0.42)
}

/// Studio-grade multi-layer hardware phone chassis hosting arbitrary live screen content.
/// Uses exact concentric corner radii so Retina `@2x/@3x` display cutouts align to the sub-pixel.
struct HardwareDeviceFrame<ScreenContent: View>: View {
    let device: HardwareDeviceKind
    let showCameraCutout: Bool
    private let screenContent: ScreenContent

    init(
        device: HardwareDeviceKind,
        showCameraCutout: Bool = true,
        @ViewBuilder screenContent: () -> ScreenContent
    ) {
        self.device = device
        self.showCameraCutout = showCameraCutout
        self.screenContent = screenContent()
    }

    var body: some View {
        ZStack {
            sideButtonsLayer
            outerMetallicChassis
            innerObsidianBezel
            liveScreenViewport
        }
        .frame(
            width: device.totalWidthWithButtons,
            height: device.chassisSize.height
        )
        .shadow(
            color: Color.black.opacity(HardwareDeviceMetrics.contactShadowOpacity),
            radius: HardwareDeviceMetrics.contactShadowRadius,
            y: HardwareDeviceMetrics.contactShadowOffsetY
        )
        .shadow(
            color: Color.black.opacity(HardwareDeviceMetrics.ambientShadowOpacity),
            radius: HardwareDeviceMetrics.ambientShadowRadius,
            y: HardwareDeviceMetrics.ambientShadowOffsetY
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(device.displayName)
    }

    // MARK: - Outer Metallic Rail

    private var outerMetallicChassis: some View {
        let shape = RoundedRectangle(cornerRadius: device.outerCornerRadius, style: .continuous)
        return ZStack {
            shape
                .fill(outerRailGradient)
                .frame(width: device.chassisSize.width, height: device.chassisSize.height)

            // Outer machined chamfer specular highlight
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            HardwareDeviceMetrics.chamferHighlightTop,
                            HardwareDeviceMetrics.chamferHighlightBottom,
                            HardwareDeviceMetrics.chamferHighlightTop.opacity(0.6),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: HardwareDeviceMetrics.outerChamferLineWidth
                )
                .frame(width: device.chassisSize.width, height: device.chassisSize.height)

            antennaBandsOverlay

            if device == .iPhoneDuoFolded {
                foldedSpineDetailOverlay
            }
        }
    }

    private var outerRailGradient: LinearGradient {
        switch device {
        case .iPhoneDuoFolded:
            LinearGradient(
                colors: [
                    HardwareDeviceMetrics.titaniumStop0,
                    HardwareDeviceMetrics.titaniumStop1,
                    HardwareDeviceMetrics.titaniumStop2,
                    HardwareDeviceMetrics.titaniumStop3,
                    HardwareDeviceMetrics.titaniumStop4,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .pixel12:
            LinearGradient(
                colors: [
                    HardwareDeviceMetrics.pixelSatinStop0,
                    HardwareDeviceMetrics.pixelSatinStop1,
                    HardwareDeviceMetrics.pixelSatinStop2,
                    HardwareDeviceMetrics.pixelSatinStop3,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var antennaBandsOverlay: some View {
        let halfW = device.chassisSize.width / HardwareDeviceMetrics.halfDivisor
        let halfH = device.chassisSize.height / HardwareDeviceMetrics.halfDivisor
        let bandX = halfW - HardwareDeviceMetrics.antennaBandLength / HardwareDeviceMetrics.halfDivisor
        let topY = -halfH + HardwareDeviceMetrics.antennaBandTopOffset
        let bottomY = halfH - HardwareDeviceMetrics.antennaBandBottomOffset

        return ZStack {
            antennaBandSlot.offset(x: -bandX, y: topY)
            antennaBandSlot.offset(x: bandX, y: topY)
            antennaBandSlot.offset(x: -bandX, y: bottomY)
            antennaBandSlot.offset(x: bandX, y: bottomY)
        }
    }

    private var antennaBandSlot: some View {
        Rectangle()
            .fill(HardwareDeviceMetrics.antennaSlotColor)
            .frame(
                width: HardwareDeviceMetrics.antennaBandLength,
                height: HardwareDeviceMetrics.antennaBandThickness
            )
    }

    /// Subtle folded-spine hinge detail along the left rail of iPhone Duo (folded).
    private var foldedSpineDetailOverlay: some View {
        let halfW = device.chassisSize.width / HardwareDeviceMetrics.halfDivisor
        let halfH = device.chassisSize.height / HardwareDeviceMetrics.halfDivisor
        let grooveX = -halfW + HardwareDeviceMetrics.iPhoneHingeGrooveWidth
        let capY = halfH - HardwareDeviceMetrics.iPhoneHingeCapInsetY

        return ZStack {
            Rectangle()
                .fill(HardwareDeviceMetrics.hingeGrooveColor)
                .frame(
                    width: HardwareDeviceMetrics.iPhoneHingeGrooveWidth,
                    height: device.chassisSize.height - HardwareDeviceMetrics.iPhoneOuterCornerRadius * HardwareDeviceMetrics.halfDivisor
                )
                .offset(x: grooveX)

            Capsule()
                .fill(HardwareDeviceMetrics.chamferHighlightTop.opacity(0.45))
                .frame(
                    width: HardwareDeviceMetrics.iPhoneHingeGrooveWidth,
                    height: HardwareDeviceMetrics.iPhoneHingeCapHeight
                )
                .offset(x: grooveX, y: -capY)

            Capsule()
                .fill(HardwareDeviceMetrics.chamferHighlightTop.opacity(0.45))
                .frame(
                    width: HardwareDeviceMetrics.iPhoneHingeGrooveWidth,
                    height: HardwareDeviceMetrics.iPhoneHingeCapHeight
                )
                .offset(x: grooveX, y: capY)
        }
    }

    // MARK: - Inner Obsidian Glass Bezel

    private var innerObsidianBezel: some View {
        let railThickness = device == .iPhoneDuoFolded
            ? HardwareDeviceMetrics.iPhoneMetalRailThickness
            : HardwareDeviceMetrics.pixelMetalRailThickness
        let bezelWidth = device.chassisSize.width - railThickness * HardwareDeviceMetrics.halfDivisor
        let bezelHeight = device.chassisSize.height - railThickness * HardwareDeviceMetrics.halfDivisor
        let bezelCornerRadius = device == .iPhoneDuoFolded
            ? HardwareDeviceMetrics.iPhoneBezelCornerRadius
            : HardwareDeviceMetrics.pixelBezelCornerRadius
        let bezelShape = RoundedRectangle(cornerRadius: bezelCornerRadius, style: .continuous)

        return ZStack(alignment: .top) {
            bezelShape
                .fill(HardwareDeviceMetrics.obsidianBezel)
                .frame(width: bezelWidth, height: bezelHeight)

            // Machined inner recess ring between metal rail and display glass
            bezelShape
                .strokeBorder(
                    HardwareDeviceMetrics.glassEdgeShadow,
                    lineWidth: HardwareDeviceMetrics.innerRecessLineWidth
                )
                .frame(width: bezelWidth, height: bezelHeight)

            // Top earpiece micro-slit
            Capsule()
                .fill(HardwareDeviceMetrics.earpieceColor)
                .frame(
                    width: HardwareDeviceMetrics.earpieceWidth,
                    height: HardwareDeviceMetrics.earpieceHeight
                )
                .offset(y: HardwareDeviceMetrics.earpieceTopInset)
        }
    }

    // MARK: - Live Screen Viewport & Camera Cutout

    private var liveScreenViewport: some View {
        let screenShape = RoundedRectangle(cornerRadius: device.screenCornerRadius, style: .continuous)

        return ZStack(alignment: .top) {
            screenContent
                .frame(width: device.screenSize.width, height: device.screenSize.height)
                .clipped()

            if showCameraCutout {
                cameraHardwareOverlay
            }

            // Subtle glass-edge inner specular reflection
            screenShape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            HardwareDeviceMetrics.glassEdgeHighlight,
                            Color.clear,
                            HardwareDeviceMetrics.glassEdgeHighlight.opacity(0.5),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: HardwareDeviceMetrics.innerRecessLineWidth
                )
        }
        .frame(width: device.screenSize.width, height: device.screenSize.height)
        .clipShape(screenShape)
    }

    @ViewBuilder
    private var cameraHardwareOverlay: some View {
        switch device.cameraCutout {
        case .dynamicIsland:
            dynamicIslandCutout
                .padding(.top, HardwareDeviceMetrics.dynamicIslandTopInset)
        case .centeredPunchHole:
            punchHoleCutout
                .padding(.top, HardwareDeviceMetrics.punchHoleTopInset)
        }
    }

    private var dynamicIslandCutout: some View {
        ZStack(alignment: .trailing) {
            Capsule()
                .fill(HardwareDeviceMetrics.trueMatteBlack)
                .frame(
                    width: HardwareDeviceMetrics.dynamicIslandWidth,
                    height: HardwareDeviceMetrics.dynamicIslandHeight
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            HardwareDeviceMetrics.glassEdgeHighlight.opacity(0.5),
                            lineWidth: HardwareDeviceMetrics.innerRecessLineWidth
                        )
                )

            // Optical sapphire front-camera lens aperture
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                HardwareDeviceMetrics.sapphireCore,
                                HardwareDeviceMetrics.sapphireOuter,
                                HardwareDeviceMetrics.trueMatteBlack,
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: HardwareDeviceMetrics.dynamicIslandLensDiameter / HardwareDeviceMetrics.halfDivisor
                        )
                    )
                    .frame(
                        width: HardwareDeviceMetrics.dynamicIslandLensDiameter,
                        height: HardwareDeviceMetrics.dynamicIslandLensDiameter
                    )

                Circle()
                    .fill(Color.white.opacity(0.55))
                    .frame(
                        width: HardwareDeviceMetrics.dynamicIslandSpecularDiameter,
                        height: HardwareDeviceMetrics.dynamicIslandSpecularDiameter
                    )
                    .offset(x: StudioMetrics.hardwareBadgeCornerOffset, y: StudioMetrics.hardwareBadgeCornerOffset)
            }
            .padding(.trailing, HardwareDeviceMetrics.dynamicIslandLensRightInset)
        }
    }

    private var punchHoleCutout: some View {
        ZStack {
            Circle()
                .fill(HardwareDeviceMetrics.trueMatteBlack)
                .frame(
                    width: HardwareDeviceMetrics.punchHoleDiameter,
                    height: HardwareDeviceMetrics.punchHoleDiameter
                )

            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            HardwareDeviceMetrics.sapphireCore,
                            HardwareDeviceMetrics.sapphireOuter,
                            HardwareDeviceMetrics.trueMatteBlack,
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: HardwareDeviceMetrics.punchHoleInnerLens / HardwareDeviceMetrics.halfDivisor
                    )
                )
                .frame(
                    width: HardwareDeviceMetrics.punchHoleInnerLens,
                    height: HardwareDeviceMetrics.punchHoleInnerLens
                )

            Circle()
                .fill(Color.white.opacity(0.6))
                .frame(
                    width: HardwareDeviceMetrics.punchHoleSpecularDiameter,
                    height: HardwareDeviceMetrics.punchHoleSpecularDiameter
                )
                .offset(x: StudioMetrics.hardwareBadgeCornerOffset, y: StudioMetrics.hardwareBadgeCornerOffset)
        }
    }

    // MARK: - Physical Side Buttons

    @ViewBuilder
    private var sideButtonsLayer: some View {
        let halfW = device.chassisSize.width / HardwareDeviceMetrics.halfDivisor
        let halfH = device.chassisSize.height / HardwareDeviceMetrics.halfDivisor
        let buttonOutset = halfW + HardwareDeviceMetrics.buttonProtrusion / HardwareDeviceMetrics.halfDivisor

        switch device {
        case .iPhoneDuoFolded:
            ZStack {
                // Left rail: Action + Volume Up + Volume Down
                metallicButton(height: HardwareDeviceMetrics.iPhoneActionButtonHeight, leadingEdge: true)
                    .offset(
                        x: -buttonOutset,
                        y: -halfH + HardwareDeviceMetrics.iPhoneActionButtonOffsetY
                    )
                metallicButton(height: HardwareDeviceMetrics.iPhoneVolumeUpHeight, leadingEdge: true)
                    .offset(
                        x: -buttonOutset,
                        y: -halfH + HardwareDeviceMetrics.iPhoneVolumeUpOffsetY
                    )
                metallicButton(height: HardwareDeviceMetrics.iPhoneVolumeDownHeight, leadingEdge: true)
                    .offset(
                        x: -buttonOutset,
                        y: -halfH + HardwareDeviceMetrics.iPhoneVolumeDownOffsetY
                    )

                // Right rail: Power button + flush Camera Control capacitive recess
                metallicButton(height: HardwareDeviceMetrics.iPhonePowerButtonHeight, leadingEdge: false)
                    .offset(
                        x: buttonOutset,
                        y: -halfH + HardwareDeviceMetrics.iPhonePowerButtonOffsetY
                    )
                Capsule()
                    .fill(HardwareDeviceMetrics.cameraControlRecess)
                    .frame(
                        width: HardwareDeviceMetrics.iPhoneCameraControlWidth,
                        height: HardwareDeviceMetrics.iPhoneCameraControlHeight
                    )
                    .offset(
                        x: halfW - HardwareDeviceMetrics.innerRecessLineWidth,
                        y: -halfH + HardwareDeviceMetrics.iPhoneCameraControlOffsetY
                    )
            }
        case .pixel12:
            ZStack {
                // Right rail ONLY: Power (top) + Volume Rocker (below Power)
                metallicButton(height: HardwareDeviceMetrics.pixelPowerButtonHeight, leadingEdge: false)
                    .offset(
                        x: buttonOutset,
                        y: -halfH + HardwareDeviceMetrics.pixelPowerButtonOffsetY
                    )
                metallicButton(height: HardwareDeviceMetrics.pixelVolumeRockerHeight, leadingEdge: false)
                    .offset(
                        x: buttonOutset,
                        y: -halfH + HardwareDeviceMetrics.pixelVolumeRockerOffsetY
                    )
            }
        }
    }

    private func metallicButton(height: CGFloat, leadingEdge: Bool) -> some View {
        let stops: [Color] = device == .iPhoneDuoFolded
            ? [
                HardwareDeviceMetrics.titaniumStop1,
                HardwareDeviceMetrics.titaniumStop2,
                HardwareDeviceMetrics.titaniumStop3,
            ]
            : [
                HardwareDeviceMetrics.pixelSatinStop1,
                HardwareDeviceMetrics.pixelSatinStop2,
                HardwareDeviceMetrics.pixelSatinStop3,
            ]

        return RoundedRectangle(cornerRadius: HardwareDeviceMetrics.buttonCornerRadius, style: .continuous)
            .fill(
                LinearGradient(
                    colors: stops,
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: HardwareDeviceMetrics.buttonCornerRadius, style: .continuous)
                    .strokeBorder(
                        HardwareDeviceMetrics.chamferHighlightTop.opacity(0.45),
                        lineWidth: HardwareDeviceMetrics.innerRecessLineWidth
                    )
            )
            .frame(
                width: HardwareDeviceMetrics.buttonProtrusion + HardwareDeviceMetrics.outerChamferLineWidth,
                height: height
            )
            .scaleEffect(x: leadingEdge ? 1 : 1, y: 1)
    }
}
