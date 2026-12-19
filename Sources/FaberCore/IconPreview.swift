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
        favicon16PreviewImage = try? IconCompositor.resize(
            useFreeform ? (freeformDesktopPreviewImage ?? fullBleed) : fullBleed, to: faviconSize)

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
        canvasSize: Int
    ) -> CGImage? {
        let ink = foregroundOnly.map { !OpticalInkMetrics.measure($0).isEmpty } ?? false
        guard faber_icon_preview_source_v1(foregroundOnly != nil, ink, false) == 1,
              let fg = foregroundOnly else { return fallbackFullBleed }
        var spec = traySpec
        spec.renderingMode = .fullColor
        spec.opticalFit = .trimmedInk
        spec.scale = faber_icon_preview_value_v1(faber_icon_preview_job_v1(7), false, true)
        let rendered = try? TrayIconRenderer.renderTrayImage(from: fg, spec: spec, size: canvasSize)
        return faber_icon_preview_source_v1(true, ink, rendered != nil) == 2 ? rendered : fg
    }
}
