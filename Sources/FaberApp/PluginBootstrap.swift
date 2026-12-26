import FaberPluginConformance
import FaberPluginHostUI
import FaberPluginIconStudio
import FaberPluginUICraft
import FaberProtocol
import FaberStageUI
import Foundation

/// Sole compile-time Tier-2 plugin registration bootstrapper in `FaberApp`.
/// All other shell, settings, update, and Artifacts lens files depend strictly on `FaberPluginHostUI`.
enum FaberPluginBootstrap {
    struct BootstrapResult {
        let primaryHost: any FaberWorkbenchHostUI
        let conformance: any FaberPlugin
        let reviewFallbackProvider: any FaberReviewFallbackProviding
        let guiErrorMirror: any FaberGUIErrorMirroring
        let daemonUpdateProvider: any FaberDaemonUpdateProviding
    }

    @MainActor
    static func registerFirstPartyPlugins(
        fixtureMode: Bool = false,
        defaults: UserDefaults = FaberEnvironment.defaultUserDefaults,
        registry: FaberPluginUIRegistry = .shared
    ) -> BootstrapResult {
        let iconStudio = IconStudioPluginUI(fixtureMode: fixtureMode)
        let conformance = ConformancePlugin()
        let uiCraft = UICraftPluginUI(defaults: defaults)
        let reviewFallbackProvider = FaberReviewV2HostServices.makeFallbackProvider()
        let guiErrorMirror = FaberReviewV2HostServices.makeErrorMirror()
        let artifactsReview = ArtifactsReviewPluginUI(
            workbenchHost: uiCraft,
            fallbackProvider: reviewFallbackProvider,
            errorMirror: guiErrorMirror
        )
        let stageStudio = StageStudioPluginUI()

        registry.register(iconStudio)
        registry.register(uiCraft)
        registry.register(artifactsReview)
        registry.register(stageStudio)

        return BootstrapResult(
            primaryHost: uiCraft,
            conformance: conformance,
            reviewFallbackProvider: reviewFallbackProvider,
            guiErrorMirror: guiErrorMirror,
            daemonUpdateProvider: FaberReviewV2HostServices.makeDaemonUpdateProvider()
        )
    }
}
