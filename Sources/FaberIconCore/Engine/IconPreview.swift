import FaberRust
import Foundation
import CoreGraphics

/// Native raster outputs for one immutable document snapshot.
public struct IconPreview {
    public let previewImage: CGImage?
    public let studioPreviewImage: CGImage?
    public let fullBleedCanvasImage: CGImage?
    public let fullBleedPreviewImage: CGImage?
    public let backgroundOnlyPreviewImage: CGImage?
    public let foregroundOnlyPreviewImage: CGImage?
    public let freeformDesktopPreviewImage: CGImage?
    public let favicon16PreviewImage: CGImage?
    public let platformPreviewImages: [PlatformTarget: CGImage]
    public let platformFullBleedCanvasImages: [PlatformTarget: CGImage]
    public let platformForegroundOnlyImages: [PlatformTarget: CGImage]
    public let platformFreeformDesktopImages: [PlatformTarget: CGImage]
    public let trayPreviewLight: CGImage?
    public let trayPreviewDark: CGImage?
    public let trayPreviewColor: CGImage?
    public let trayPreviewLightAttention: CGImage?
    public let trayPreviewDarkAttention: CGImage?
    public let trayPreviewColorAttention: CGImage?
    public let androidNotifyPreviewImage: CGImage?
    public let trayOpticalPlacement: OpticalTrayPlacement?
    public let craftAuditReport: OpticalCraftReport

    public init(project: IconProject, assets: [String: Data], appearance: IconAppearance,
                previewSize: Int, dockSize: Int, faviconSize: Int, traySize: Int, trayPlacementSize: Int) throws {
        let fullBleedCanvas = try IconCompositor.renderFullBleedCanvas(
            project: project,
            assets: assets,
            appearance: appearance,
            canvasSize: IconCompositor.canonicalCanvasSize
        )
        let fullBleed = try IconCompositor.resize(
            fullBleedCanvas,
            to: previewSize,
            opaque: true
        )
        let dockComposite = try IconCompositor.applyMacOSDockSquircleFrame(
            to: fullBleedCanvas,
            appearance: appearance,
            canvasSize: dockSize
        )
        let fittedDock = try IconCompositor.fitForMacDockTile(
            dockComposite,
            canvasSize: dockSize
        )
        fullBleedCanvasImage = fullBleedCanvas
        fullBleedPreviewImage = fullBleed
        studioPreviewImage = fullBleed
        previewImage = fittedDock
        var backgroundOnlyProject = project
        backgroundOnlyProject.foregroundLayers = []
        backgroundOnlyPreviewImage = try? IconCompositor.renderFullBleed(
            project: backgroundOnlyProject,
            assets: assets,
            appearance: appearance,
            canvasSize: previewSize
        )
        let fgOnly = try? IconCompositor.renderFullBleed(
            project: project,
            assets: assets,
            appearance: appearance,
            canvasSize: previewSize,
            foregroundOnly: true
        )
        foregroundOnlyPreviewImage = fgOnly
        freeformDesktopPreviewImage = Self.renderFreeformDesktopPreview(
            foregroundOnly: fgOnly,
            fallbackFullBleed: fullBleed,
            traySpec: project.trayIcon,
            canvasSize: previewSize
        )
        let useFreeform = faber_icon_preview_value_v1(faber_icon_preview_job_v1(9),
            project.usesBackgroundPlate(for: .web), freeformDesktopPreviewImage != nil) == 1

        // Cache per-platform renders by resolved transform signature so platforms without overrides share images.
        var perTargetFullBleed: [PlatformTarget: CGImage] = [.apple: fullBleed]
        var perTargetCanvas: [PlatformTarget: CGImage] = [.apple: fullBleedCanvas]
        var perTargetFG: [PlatformTarget: CGImage] = [:]
        if let fgOnly { perTargetFG[.apple] = fgOnly }
        var perTargetFreeform: [PlatformTarget: CGImage] = [:]
        if let freeformDesktopPreviewImage { perTargetFreeform[.apple] = freeformDesktopPreviewImage }

        func transformSignature(for target: PlatformTarget) -> String {
            project.foregroundLayers.map {
                let r = $0.resolved(for: target)
                return "\(r.id.uuidString):\(r.scale):\(r.offsetX):\(r.offsetY):\(r.rotationDegrees):\(r.opacity)"
            }.joined(separator: "|")
        }
        let appleSig = transformSignature(for: .apple)
        var fbCache: [String: (canvas: CGImage, preview: CGImage)] = [appleSig: (fullBleedCanvas, fullBleed)]
        var fgCache: [String: CGImage] = fgOnly.map { [appleSig: $0] } ?? [:]
        var freeformCache: [String: CGImage] = [:]
        if !project.foregroundLayers.contains(where: { $0.hasPlatformTransformOverride(for: .apple) }),
           let freeformDesktopPreviewImage {
            freeformCache[appleSig] = freeformDesktopPreviewImage
        }
        for target in PlatformTarget.allCases where target != .apple {
            let hasOverride = project.foregroundLayers.contains { $0.hasPlatformTransformOverride(for: target) }
            let sig = transformSignature(for: target)
            if let cached = fbCache[sig] {
                perTargetCanvas[target] = cached.canvas
                perTargetFullBleed[target] = cached.preview
            } else if let canvas = try? IconCompositor.renderFullBleedCanvas(
                project: project,
                assets: assets,
                appearance: appearance,
                canvasSize: IconCompositor.canonicalCanvasSize,
                platform: target
            ), let resized = try? IconCompositor.resize(canvas, to: previewSize, opaque: true) {
                fbCache[sig] = (canvas, resized)
                perTargetCanvas[target] = canvas
                perTargetFullBleed[target] = resized
            } else {
                perTargetCanvas[target] = fullBleedCanvas
                perTargetFullBleed[target] = fullBleed
            }
            if let cachedFG = fgCache[sig] {
                perTargetFG[target] = cachedFG
            } else if let renderedFG = try? IconCompositor.renderFullBleed(
                project: project,
                assets: assets,
                appearance: appearance,
                canvasSize: previewSize,
                foregroundOnly: true,
                platform: target
            ) {
                fgCache[sig] = renderedFG
                perTargetFG[target] = renderedFG
            }
            let isLinux = target == .linux
            let ffKey = isLinux ? "\(sig)|linux" : sig
            if hasOverride {
                // Preserve explicit per-platform canvas scale/offset without auto-trimming;
                // fall back to the freeform helper if foregroundOnly render failed.
                perTargetFreeform[target] = perTargetFG[target]
                    ?? Self.renderFreeformDesktopPreview(
                        foregroundOnly: nil,
                        fallbackFullBleed: perTargetFullBleed[target] ?? fullBleed,
                        traySpec: project.trayIcon,
                        canvasSize: previewSize,
                        scale: isLinux ? IconRenditions.Fit.linuxApp.scale() : nil,
                        opticalWeightCompensation: isLinux ? false : nil,
                        opticalCentering: isLinux ? false : nil
                    )
            } else if let cachedFF = freeformCache[ffKey] {
                perTargetFreeform[target] = cachedFF
            } else if let renderedFF = Self.renderFreeformDesktopPreview(
                foregroundOnly: perTargetFG[target],
                fallbackFullBleed: perTargetFullBleed[target] ?? fullBleed,
                traySpec: project.trayIcon,
                canvasSize: previewSize,
                scale: isLinux ? IconRenditions.Fit.linuxApp.scale() : nil,
                opticalWeightCompensation: isLinux ? false : nil,
                opticalCentering: isLinux ? false : nil
            ) {
                freeformCache[ffKey] = renderedFF
                perTargetFreeform[target] = renderedFF
            }
        }
        if project.foregroundLayers.contains(where: { $0.hasPlatformTransformOverride(for: .apple) }), let fgOnly {
            perTargetFreeform[.apple] = fgOnly
        }
        platformPreviewImages = perTargetFullBleed
        platformFullBleedCanvasImages = perTargetCanvas
        platformForegroundOnlyImages = perTargetFG
        platformFreeformDesktopImages = perTargetFreeform

        let webFreeform = perTargetFreeform[.web] ?? freeformDesktopPreviewImage
        let webFullBleed = perTargetFullBleed[.web] ?? fullBleed
        favicon16PreviewImage = try? IconCompositor.resize(
            useFreeform ? (webFreeform ?? webFullBleed) : webFullBleed, to: faviconSize)

        func tray(_ index: UInt64) -> CGImage? {
            let command = faber_icon_preview_job_v1(index)
            var recipe = project
            switch command {
            case 3, 7: recipe.trayIcon.renderingMode = .fullColor
            case 10:
                recipe.trayIcon.renderingMode = .templateMonochrome
                recipe.trayIcon.opticalFit = .trimmedInk
            case 1, 2, 5, 6: break
            default: return nil
            }
            let tint = command == 3 || command == 7 || command & 2 == 0
                ? TrayIconRenderer.blackTint : TrayIconRenderer.whiteTint
            if command & 4 != 0 {
                return try? TrayIconRenderer.renderAttentionTrayImage(
                    project: recipe, assets: assets, size: traySize, tintColor: tint)
            }
            return try? TrayIconRenderer.renderTrayImage(
                project: recipe, assets: assets, size: traySize, tintColor: tint)
        }
        trayPreviewLight = tray(0)
        trayPreviewDark = tray(1)
        trayPreviewColor = tray(2)
        trayPreviewLightAttention = tray(3)
        trayPreviewDarkAttention = tray(4)
        trayPreviewColorAttention = tray(5)
        androidNotifyPreviewImage = tray(6)
        trayOpticalPlacement = try? TrayIconRenderer.measureTrayPlacement(
            project: project,
            assets: assets,
            size: trayPlacementSize
        )
        craftAuditReport = OpticalCraftAuditor.audit(
            project: project,
            assets: assets
        )
    }

    /// Renders a trimmed-ink full-color transparent-background subject preview matching
    /// `IconExportSource.resolvedFreeformImage` for Windows 11 & Linux desktop contexts.
    private static func renderFreeformDesktopPreview(
        foregroundOnly: CGImage?,
        fallbackFullBleed: CGImage,
        traySpec: TrayIconSpec,
        canvasSize: Int,
        scale: Double? = nil,
        opticalWeightCompensation: Bool? = nil,
        opticalCentering: Bool? = nil
    ) -> CGImage? {
        let ink = foregroundOnly.map { !OpticalInkMetrics.measure($0).isEmpty } ?? false
        guard faber_icon_preview_source_v1(foregroundOnly != nil, ink, false) == 1,
              let fg = foregroundOnly else { return fallbackFullBleed }
        var spec = traySpec
        spec.renderingMode = .fullColor
        spec.opticalFit = .trimmedInk
        spec.scale = scale ?? faber_icon_preview_value_v1(faber_icon_preview_job_v1(7), false, true)
        if let opticalWeightCompensation { spec.opticalWeightCompensation = opticalWeightCompensation }
        if let opticalCentering { spec.opticalCentering = opticalCentering }
        let rendered = try? TrayIconRenderer.renderTrayImage(from: fg, spec: spec, size: canvasSize)
        return faber_icon_preview_source_v1(true, ink, rendered != nil) == 2 ? rendered : fg
    }
}
