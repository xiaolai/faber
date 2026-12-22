import FaberPluginConformance
import FaberPluginHostUI
import FaberPluginIconStudio
import FaberPluginUICraft
import FaberProtocol
import Foundation

/// Sole compile-time Tier-2 plugin registration bootstrapper in `FaberApp`.
/// All other shell, settings, update, and Artifacts lens files depend strictly on `FaberPluginHostUI`.
enum FaberPluginBootstrap {
    struct RegisteredPlugins {
        let iconStudio: any FaberPluginUI
        let conformance: any FaberPlugin
        let uiCraft: any FaberWorkbenchHostUI
    }

    @MainActor
    static func registerFirstPartyPlugins(
        fixtureMode: Bool = false,
        defaults: UserDefaults = .standard
    ) -> RegisteredPlugins {
        let iconStudio = IconStudioPluginUI(fixtureMode: fixtureMode)
        let conformance = ConformancePlugin()
        let uiCraft = UICraftPluginUI(defaults: defaults)

        FaberPluginUIRegistry.shared.register(iconStudio)
        FaberPluginRegistry.shared.register(conformance)
        FaberPluginUIRegistry.shared.register(uiCraft)

        return RegisteredPlugins(
            iconStudio: iconStudio,
            conformance: conformance,
            uiCraft: uiCraft
        )
    }
}
