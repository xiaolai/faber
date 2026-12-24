import Foundation

/// Isolates CLI subprocess tests completely from the user's real `~/.faber` directory.
enum TestFaberEnvironment {
    static func isolated(
        root: URL,
        base: [String: String] = ProcessInfo.processInfo.environment,
        overrides: [String: String] = [:]
    ) throws -> [String: String] {
        let home = root.appendingPathComponent("faber-home", isDirectory: true)
        let vmRoot = root.appendingPathComponent("vms", isDirectory: true)
        let baselines = root.appendingPathComponent("baselines", isDirectory: true)
        for dir in [home, vmRoot, baselines] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        var env = base
        env["FABER_HOME"] = home.path
        env["FABER_LIVE_SESSIONS_PATH"] = home.appendingPathComponent("sessions.json").path
        env["FABER_LIVE_WALL_STATE_PATH"] = home.appendingPathComponent("live-wall-state.json").path
        env["FABER_RUNNERS_CONFIG_PATH"] = home.appendingPathComponent("runners.json").path
        env["FABER_VM_ROOT"] = vmRoot.path
        env["FABER_BASELINES_DIR"] = baselines.path
        // Allow temp-path manifests only when targeting an isolated FABER_HOME.
        env["FABER_ALLOW_TEMP_MANIFEST"] = "1"
        for (key, value) in overrides {
            env[key] = value
        }
        return env
    }
}
