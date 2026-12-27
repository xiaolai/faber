import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation

/// Isolates CLI subprocess and in-process tests completely from the user's real `~/.faber` directory.
enum TestFaberEnvironment {
    private static let inheritedOverrideKeys = [
        "FABER_HOME",
        "FABER_CONFIG_HOME",
        "XDG_CONFIG_HOME",
        "FABER_DAEMON_DIR",
        "FABER_CONTROL_SOCK",
        "FABER_PINS_PATH",
        "FABER_MACHINES_CONFIG_PATH",
        "FABER_RUNNERS_CONFIG_PATH",
        "FABER_AI_PROVIDERS_CONFIG_PATH",
        "FABER_ARTIFACTS_DIR",
        "FABER_WEB_DAEMON_DIR",
        "FABER_STUDIO_SESSION_DIR",
        "FABER_ICON_CACHE_DIR",
        "FABER_LIVE_SESSIONS_PATH",
        "FABER_LIVE_WALL_STATE_PATH",
        "FABER_VM_ROOT",
        "FABER_BASELINES_DIR",
    ]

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
        for key in inheritedOverrideKeys {
            env.removeValue(forKey: key)
        }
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

    static func withIsolated<T>(
        root: URL,
        controlMode: String = "local",
        webTransport: String = "memory",
        pinsURL: URL? = nil,
        overrides: [String: String] = [:],
        _ body: (FaberEnvironment) throws -> T
    ) throws -> T {
        var merged = overrides
        merged["FABER_CONTROL_MODE"] = controlMode
        merged["FABER_WEB_TRANSPORT"] = webTransport
        if let pinsURL {
            merged["FABER_PINS_PATH"] = pinsURL.path
        }
        let envMap = try isolated(root: root, overrides: merged)
        let resolved = FaberEnvironment.resolve(environment: envMap)
        let artifacts = root.appendingPathComponent("artifacts", isDirectory: true)
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        let plane: WebControlPlane
        switch webTransport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "playwright":
            plane = WebControlPlane(transport: try PlaywrightBridge(), artifacts: artifacts)
        default:
            plane = WebControlPlane(transport: InMemoryWebTransport(), artifacts: artifacts)
        }
        return try FaberRuntimeProfile.$currentOverride.withValue(resolved.profile) {
            try FaberEnvironment.$currentOverride.withValue(resolved) {
                try FaberDaemonClient.$controlModeOverride.withValue(controlMode) {
                    try FaberErrorLog.$directoryOverride.withValue(resolved.logsDir) {
                        try WebControlPlane.$transportOverride.withValue(webTransport) {
                            try SharedWebControl.$planeOverride.withValue(plane) {
                                try PinRecordStore.$pathOverride.withValue(pinsURL ?? resolved.pinsURL) {
                                    try body(resolved)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
