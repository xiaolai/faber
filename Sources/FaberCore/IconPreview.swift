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
        let faviconSource = project.usesBackgroundPlate(for: .web)
            ? fullBleed
            : (freeformDesktopPreviewImage ?? fullBleed)
        favicon16PreviewImage = try? IconCompositor.resize(
            faviconSource,
            to: faviconSize
        )
        trayPreviewLight = try? TrayIconRenderer.renderTrayImage(
            project: project,
            assets: assets,
            size: traySize,
            tintColor: TrayIconRenderer.blackTint
        )
        trayPreviewDark = try? TrayIconRenderer.renderTrayImage(
            project: project,
            assets: assets,
            size: traySize,
            tintColor: TrayIconRenderer.whiteTint
        )
        var colorProject = project
        colorProject.trayIcon.renderingMode = .fullColor
        trayPreviewColor = try? TrayIconRenderer.renderTrayImage(
            project: colorProject,
            assets: assets,
            size: traySize,
            tintColor: TrayIconRenderer.blackTint
        )
        trayPreviewLightAttention = try? TrayIconRenderer.renderAttentionTrayImage(
            project: project,
            assets: assets,
            size: traySize,
            tintColor: TrayIconRenderer.blackTint
        )
        trayPreviewDarkAttention = try? TrayIconRenderer.renderAttentionTrayImage(
            project: project,
            assets: assets,
            size: traySize,
            tintColor: TrayIconRenderer.whiteTint
        )
        trayPreviewColorAttention = try? TrayIconRenderer.renderAttentionTrayImage(
            project: colorProject,
            assets: assets,
            size: traySize,
            tintColor: TrayIconRenderer.blackTint
        )
        var notifyProject = project
        notifyProject.trayIcon.renderingMode = .templateMonochrome
        notifyProject.trayIcon.opticalFit = .trimmedInk
        androidNotifyPreviewImage = try? TrayIconRenderer.renderTrayImage(
            project: notifyProject,
            assets: assets,
            size: traySize,
            tintColor: TrayIconRenderer.whiteTint
        )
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
        guard let fg = foregroundOnly else { return fallbackFullBleed }
        let ink = OpticalInkMetrics.measure(fg)
        guard !ink.isEmpty else { return fallbackFullBleed }
        var spec = traySpec
        spec.renderingMode = .fullColor
        spec.opticalFit = .trimmedInk
        spec.scale = 0.88
        return (try? TrayIconRenderer.renderTrayImage(from: fg, spec: spec, size: canvasSize)) ?? fg
    }
}
