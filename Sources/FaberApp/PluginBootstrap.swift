import FaberPluginHostUI
import FaberPluginIconStudio

/// Sole compile-time Tier-2 plugin registration bootstrapper in `FaberApp`.
/// All other shell, workbench, and live-wall files depend strictly on `FaberPluginHostUI`.
enum FaberPluginBootstrap {
    @MainActor
    static func registerFirstPartyPlugins(fixtureMode: Bool = false) -> any FaberPluginUI {
        let iconStudio = IconStudioPluginUI(fixtureMode: fixtureMode)
        FaberPluginUIRegistry.shared.register(iconStudio)
        return iconStudio
    }
}
