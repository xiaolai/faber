import Foundation

/// Single source of truth for canonical CLI remediation commands across doctor,
/// canaries, VM backends, live adapters, and warm guest helpers.
public enum FaberRemediation {
    /// Canonical provisioning command (`faber target provision <platform>`).
    public static func command(
        for platform: FaberPlatform,
        cliName: String = FaberRuntimeProfile.current.cliName
    ) -> String {
        "\(cliName) target provision \(platform.rawValue)"
    }

    /// Canonical provisioning command with an optional VM/instance name flag.
    public static func command(
        for platform: FaberPlatform,
        name: String?,
        cliName: String = FaberRuntimeProfile.current.cliName
    ) -> String {
        let base = command(for: platform, cliName: cliName)
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return base
        }
        return "\(base) --name \(trimmed)"
    }

    /// Returns a concise sentence directing the user to provision the platform.
    public static func instruction(
        for platform: FaberPlatform,
        name: String? = nil,
        cliName: String = FaberRuntimeProfile.current.cliName
    ) -> String {
        "Run '\(command(for: platform, name: name, cliName: cliName))'."
    }
}
