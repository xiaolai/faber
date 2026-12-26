import FaberPluginConformance
import FaberPluginHostUI
import FaberPluginIconStudio
import FaberPluginUICraft
import FaberProtocol
import FaberStage
import Foundation

/// Sole compile-time Tier-2 plugin registration bootstrapper in `FaberApp`.
/// All other shell, settings, update, and Artifacts lens files depend strictly on `FaberPluginHostUI`.
enum FaberPluginBootstrap {
    struct RegisteredPlugins {
        let iconStudio: any FaberPluginUI
        let conformance: any FaberPlugin
        let uiCraft: any FaberWorkbenchHostUI
        let stageStudio: any FaberPluginUI
        let reviewFallbackProvider: any FaberReviewFallbackProviding
        let guiErrorMirror: any FaberGUIErrorMirroring
        let daemonUpdateProvider: any FaberDaemonUpdateProviding
    }

    @MainActor
    static func registerFirstPartyPlugins(
        fixtureMode: Bool = false,
        defaults: UserDefaults = FaberEnvironment.defaultUserDefaults
    ) -> RegisteredPlugins {
        let iconStudio = IconStudioPluginUI(fixtureMode: fixtureMode)
        let conformance = ConformancePlugin()
        let uiCraft = UICraftPluginUI(defaults: defaults)
        let stageStudio = StageStudioPluginUI()

        FaberPluginUIRegistry.shared.register(iconStudio)
        FaberPluginUIRegistry.shared.register(uiCraft)
        FaberPluginUIRegistry.shared.register(stageStudio)

        return RegisteredPlugins(
            iconStudio: iconStudio,
            conformance: conformance,
            uiCraft: uiCraft,
            stageStudio: stageStudio,
            reviewFallbackProvider: FaberReviewV2HostServices.makeFallbackProvider(),
            guiErrorMirror: FaberReviewV2HostServices.makeErrorMirror(),
            daemonUpdateProvider: FaberReviewV2HostServices.makeDaemonUpdateProvider()
        )
    }
}
