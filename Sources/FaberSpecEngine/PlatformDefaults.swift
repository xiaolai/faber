import FaberRust
import FaberSpecRegistry
import Foundation

extension TokenEcosystem {
    /// Canonical generated filename for this ecosystem.
    public var fileName: String {
        String(cString: faber_token_filename_v1(registryCode))
    }
}

extension PlatformID {
    private var defaults: FaberPlatformDefaults { faber_platform_defaults_v1(registryCode) }

    public var primaryTokenEcosystem: TokenEcosystem {
        TokenEcosystem.allCases.first { $0.registryCode == defaults.token }!
    }

    public var supportsMenuBarArchetype: Bool { defaults.menu }
    public var defaultIconCanvasSize: Int { defaults.canvas }
}
