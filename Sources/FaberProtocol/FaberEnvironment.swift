import Darwin
import Foundation

private func faberCleanupEphemeralTestRoot() {
    let path = "/private/tmp/faber-test-isolation-\(getpid())"
    try? FileManager.default.removeItem(atPath: path)
}

/// Single centralized authority for all Faber runtime, config, cache, session,
/// SSH control-socket, `UserDefaults`, and test-isolation paths.
///
/// Invariant: when running inside a test process (`XCTest` / Swift Testing) with
/// `FABER_HOME` unset, every mutable directory routes automatically into an
/// ephemeral per-PID temp root (`/private/tmp/faber-test-isolation-<pid>/`),
/// `defaultUserDefaults` returns an ephemeral per-PID suite, and Keychain helpers
/// (in `FaberRuntime`) return an in-memory backend — guaranteeing zero leakage
/// into `~/.faber`, `~/.faber-dev`, `~/.config/faber`, `~/Library/`,
/// `UserDefaults.standard`, or macOS Keychain.
public struct FaberEnvironment: Equatable, Sendable {
    public static let strictTestIsolationEnvKey = "FABER_STRICT_TEST_ISOLATION"

    /// Task-local override for deterministic unit testing without mutating global env.
    @TaskLocal public static var currentOverride: FaberEnvironment?

    /// Cached test-process detection evaluated once per process.
    public static let isTestProcess: Bool = detectTestProcess()

    private static let testRootLock = NSLock()
    private nonisolated(unsafe) static var testCleanupRegistered = false

    private static let testDefaultsLock = NSLock()
    private nonisolated(unsafe) static var cachedTestDefaults: UserDefaults?
    private nonisolated(unsafe) static var cachedTestSuiteName: String?

    /// Ephemeral per-PID temp root used whenever `isTestProcess == true` and `FABER_HOME` is unset.
    public static var ephemeralTestRootDirectory: URL {
        let pid = ProcessInfo.processInfo.processIdentifier
        let root = URL(fileURLWithPath: "/private/tmp/faber-test-isolation-\(pid)", isDirectory: true)
            .standardizedFileURL
        testRootLock.withLock {
            if !testCleanupRegistered {
                testCleanupRegistered = true
                atexit(faberCleanupEphemeralTestRoot)
            }
        }
        return root
    }

    /// Detects XCTest and Swift Testing runner processes (including inherited child env).
    public static func detectTestProcess(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments
    ) -> Bool {
        let testEnvKeys = [
            "XCTestConfigurationFilePath",
            "XCTestBundlePath",
            "XCTestSessionIdentifier",
            "SWIFT_TESTING_ENABLED",
        ]
        if testEnvKeys.contains(where: { nonEmpty(environment[$0]) != nil }) {
            return true
        }
        if let argv0 = arguments.first, !argv0.isEmpty {
            let base = URL(fileURLWithPath: argv0).lastPathComponent.lowercased()
            if base == "xctest"
                || base == "swiftpm-testing-helper"
                || base.hasSuffix(".xctest")
                || base.hasSuffix("packagetests") {
                return true
            }
        }
        return false
    }

    /// Sole authorized lookup of the current user's home directory in `Sources/`.
    static var realHomeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    }

    /// Home directory honoring `$HOME` when set (used for read-only toolchain discovery and `~` expansion).
    public static var systemHomeDirectory: URL {
        if let envHome = nonEmpty(ProcessInfo.processInfo.environment["HOME"]) {
            return URL(fileURLWithPath: envHome, isDirectory: true).standardizedFileURL
        }
        return realHomeDirectory
    }

    /// Expands a leading `~` or `~/` using `systemHomeDirectory`.
    public static func expandTilde(_ path: String) -> String {
        if path == "~" {
            return systemHomeDirectory.path
        }
        if path.hasPrefix("~/") {
            return systemHomeDirectory.path + "/" + path.dropFirst(2)
        }
        return path
    }

    /// Abbreviates a path under `systemHomeDirectory` with `~` for human display.
    public static func abbreviatedPath(_ path: String) -> String {
        let home = systemHomeDirectory.path
        if !home.isEmpty, path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    // MARK: - Active Environment

    public static var current: FaberEnvironment {
        currentOverride ?? resolve()
    }

    public let profile: FaberRuntimeProfile
    public let isTestIsolated: Bool
    public let hasExplicitHomeOverride: Bool
    public let dataDir: URL
    public let configDir: URL
    public let logsDir: URL
    public let stateDir: URL
    public let daemonDir: URL
    public let cacheDir: URL
    public let vmRootDir: URL
    public let sharedGoldenVMRootDir: URL
    public let webDaemonDir: URL
    public let liveSessionsURL: URL
    public let liveWallStateURL: URL
    public let workbenchStateURL: URL
    public let onboardingStateURL: URL
    public let iconCompareStateURL: URL
    public let studioSessionDir: URL
    public let appleIconCacheDir: URL
    public let machinesConfigURL: URL
    public let runnersConfigURL: URL
    public let aiProvidersURL: URL
    public let bladesDir: URL
    public let trustedBladesURL: URL
    public let radarObjectsURL: URL
    public let sshControlDirectory: URL
    public let pinsURL: URL

    /// One-time read-only legacy fallback for `~/.config/faber/runners.json` on stable profile only.
    public let legacyRunnersConfigURL: URL?

    /// One-time read-only legacy fallback for `~/.faber/icon-compare-state.json` on stable profile only.
    public let legacyIconCompareStateURL: URL?

    /// Alias matching `FaberPaths.rootDirectory`.
    public var rootDirectory: URL { dataDir }

    /// OpenSSH `ControlPath` template scoped to `sshControlDirectory`.
    public var sshControlPathTemplate: String {
        let raw = sshControlDirectory.appendingPathComponent("%C", isDirectory: false).path
        // OpenSSH expands %C to 40 hex chars; keep the resulting socket under sun_path's 104-byte limit.
        let expandedLen = raw.utf8.count - 2 + 40
        if expandedLen < 104 {
            return raw
        }
        let home = Self.realHomeDirectory.path
        if !isTestIsolated, !hasExplicitHomeOverride, raw.hasPrefix(home + "/") {
            return "~" + raw.dropFirst(home.count)
        }
        return raw
    }

    public static func resolve(
        profile: FaberRuntimeProfile = .current,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        explicitHomeDirectory: URL? = nil,
        isTestProcess: Bool = FaberEnvironment.isTestProcess,
        ephemeralRoot: URL? = nil
    ) -> FaberEnvironment {
        let envHome = nonEmpty(environment["FABER_HOME"])
        let hasExplicitHomeOverride = envHome != nil
        let isTestIsolated = isTestProcess && explicitHomeDirectory == nil && !hasExplicitHomeOverride
        let testRoot = (ephemeralRoot ?? ephemeralTestRootDirectory).standardizedFileURL

        let resolvedDataDir: URL = {
            if let envHome {
                return URL(fileURLWithPath: envHome, isDirectory: true).standardizedFileURL
            }
            if let explicitHomeDirectory {
                return explicitHomeDirectory
                    .appendingPathComponent(profile.dataDirName, isDirectory: true)
                    .standardizedFileURL
            }
            if isTestIsolated {
                return testRoot
                    .appendingPathComponent(profile.dataDirName, isDirectory: true)
                    .standardizedFileURL
            }
            return realHomeDirectory
                .appendingPathComponent(profile.dataDirName, isDirectory: true)
                .standardizedFileURL
        }()

        let envConfigHome = nonEmpty(environment["FABER_CONFIG_HOME"])
        let xdgConfigHome = nonEmpty(environment["XDG_CONFIG_HOME"])
        let resolvedConfigDir: URL = {
            if let envConfigHome {
                return URL(fileURLWithPath: envConfigHome, isDirectory: true).standardizedFileURL
            }
            if hasExplicitHomeOverride {
                return resolvedDataDir.appendingPathComponent("config", isDirectory: true).standardizedFileURL
            }
            if let explicitHomeDirectory {
                return explicitHomeDirectory
                    .appendingPathComponent(".config/\(profile.shareDirName)", isDirectory: true)
                    .standardizedFileURL
            }
            if isTestIsolated {
                return testRoot
                    .appendingPathComponent("config/\(profile.shareDirName)", isDirectory: true)
                    .standardizedFileURL
            }
            if let xdgConfigHome {
                return URL(fileURLWithPath: xdgConfigHome, isDirectory: true)
                    .appendingPathComponent(profile.shareDirName, isDirectory: true)
                    .standardizedFileURL
            }
            return realHomeDirectory
                .appendingPathComponent(".config/\(profile.shareDirName)", isDirectory: true)
                .standardizedFileURL
        }()

        let logsDir = resolvedDataDir.appendingPathComponent("logs", isDirectory: true).standardizedFileURL
        let stateDir = resolvedDataDir.appendingPathComponent("state", isDirectory: true).standardizedFileURL
        let daemonDir: URL = {
            if let envDaemon = nonEmpty(environment["FABER_DAEMON_DIR"]) {
                return URL(fileURLWithPath: envDaemon, isDirectory: true).standardizedFileURL
            }
            return resolvedDataDir.appendingPathComponent("daemon", isDirectory: true).standardizedFileURL
        }()

        let cacheDir: URL = {
            if hasExplicitHomeOverride {
                return resolvedDataDir.appendingPathComponent("cache", isDirectory: true).standardizedFileURL
            }
            if let explicitHomeDirectory {
                return explicitHomeDirectory
                    .appendingPathComponent("Library/Caches/\(profile.bundleIdentifier)", isDirectory: true)
                    .standardizedFileURL
            }
            if isTestIsolated {
                return resolvedDataDir.appendingPathComponent("cache", isDirectory: true).standardizedFileURL
            }
            return realHomeDirectory
                .appendingPathComponent("Library/Caches/\(profile.bundleIdentifier)", isDirectory: true)
                .standardizedFileURL
        }()

        let envVMRoot = nonEmpty(environment["FABER_VM_ROOT"])
        let vmRootDir: URL = {
            if let envVMRoot {
                return URL(fileURLWithPath: envVMRoot, isDirectory: true).standardizedFileURL
            }
            return resolvedDataDir.appendingPathComponent("vms", isDirectory: true).standardizedFileURL
        }()

        let sharedGoldenVMRootDir: URL = {
            if let envVMRoot {
                return URL(fileURLWithPath: envVMRoot, isDirectory: true).standardizedFileURL
            }
            if hasExplicitHomeOverride {
                return resolvedDataDir.appendingPathComponent("vms", isDirectory: true).standardizedFileURL
            }
            if let explicitHomeDirectory {
                return explicitHomeDirectory
                    .appendingPathComponent(".faber/vms", isDirectory: true)
                    .standardizedFileURL
            }
            if isTestIsolated {
                return testRoot.appendingPathComponent("shared-vms", isDirectory: true).standardizedFileURL
            }
            return realHomeDirectory.appendingPathComponent(".faber/vms", isDirectory: true).standardizedFileURL
        }()

        let webDaemonDir: URL = {
            if let envWeb = nonEmpty(environment["FABER_WEB_DAEMON_DIR"]) {
                return URL(fileURLWithPath: envWeb, isDirectory: true).standardizedFileURL
            }
            return resolvedDataDir.appendingPathComponent("web-daemon", isDirectory: true).standardizedFileURL
        }()

        let liveSessionsURL: URL = {
            if let envSessions = nonEmpty(environment["FABER_LIVE_SESSIONS_PATH"]) {
                return URL(fileURLWithPath: envSessions, isDirectory: false).standardizedFileURL
            }
            return stateDir.appendingPathComponent("live-sessions.json", isDirectory: false).standardizedFileURL
        }()

        let liveWallStateURL: URL = {
            if let envWall = nonEmpty(environment["FABER_LIVE_WALL_STATE_PATH"]) {
                return URL(fileURLWithPath: envWall, isDirectory: false).standardizedFileURL
            }
            return resolvedDataDir.appendingPathComponent("live-wall-state.json", isDirectory: false).standardizedFileURL
        }()

        let workbenchStateURL = resolvedDataDir
            .appendingPathComponent("workbench-state.json", isDirectory: false)
            .standardizedFileURL
        let onboardingStateURL = resolvedDataDir
            .appendingPathComponent("onboarding-state.json", isDirectory: false)
            .standardizedFileURL
        let iconCompareStateURL = resolvedDataDir
            .appendingPathComponent("icon-compare-state.json", isDirectory: false)
            .standardizedFileURL

        let studioSessionDir: URL = {
            if let envStudio = nonEmpty(environment["FABER_STUDIO_SESSION_DIR"]) {
                return URL(fileURLWithPath: envStudio, isDirectory: true).standardizedFileURL
            }
            if hasExplicitHomeOverride {
                return resolvedDataDir.appendingPathComponent("session", isDirectory: true).standardizedFileURL
            }
            if let explicitHomeDirectory {
                return explicitHomeDirectory
                    .appendingPathComponent("Library/Application Support/\(profile.appName)/session", isDirectory: true)
                    .standardizedFileURL
            }
            if isTestIsolated {
                return resolvedDataDir.appendingPathComponent("session", isDirectory: true).standardizedFileURL
            }
            return realHomeDirectory
                .appendingPathComponent("Library/Application Support/\(profile.appName)/session", isDirectory: true)
                .standardizedFileURL
        }()

        let appleIconCacheDir: URL = {
            if let envCache = nonEmpty(environment["FABER_ICON_CACHE_DIR"]) {
                return URL(fileURLWithPath: envCache, isDirectory: true).standardizedFileURL
            }
            return cacheDir.appendingPathComponent("icon-cache", isDirectory: true).standardizedFileURL
        }()

        let envMachines = nonEmpty(environment["FABER_MACHINES_CONFIG_PATH"])
        let machinesConfigURL: URL = {
            if let envMachines {
                return URL(fileURLWithPath: envMachines, isDirectory: false).standardizedFileURL
            }
            return resolvedDataDir.appendingPathComponent("machines.json", isDirectory: false).standardizedFileURL
        }()

        let envRunners = nonEmpty(environment["FABER_RUNNERS_CONFIG_PATH"])
        let runnersConfigURL: URL = {
            if let envRunners {
                return URL(fileURLWithPath: envRunners, isDirectory: false).standardizedFileURL
            }
            return resolvedConfigDir.appendingPathComponent("runners.json", isDirectory: false).standardizedFileURL
        }()

        let aiProvidersURL: URL = {
            if let envAI = nonEmpty(environment["FABER_AI_PROVIDERS_CONFIG_PATH"]) {
                return URL(fileURLWithPath: envAI, isDirectory: false).standardizedFileURL
            }
            return resolvedConfigDir.appendingPathComponent("ai-providers.json", isDirectory: false).standardizedFileURL
        }()

        let bladesDir = resolvedConfigDir.appendingPathComponent("blades", isDirectory: true).standardizedFileURL
        let trustedBladesURL = resolvedDataDir.appendingPathComponent("trusted-blades.json", isDirectory: false).standardizedFileURL
        let radarObjectsURL = resolvedDataDir.appendingPathComponent("radar/objects", isDirectory: true).standardizedFileURL
        let sshControlDirectory = resolvedDataDir.appendingPathComponent("ssh", isDirectory: true).standardizedFileURL

        let pinsURL: URL = {
            if let envPins = nonEmpty(environment["FABER_PINS_PATH"]) {
                return URL(fileURLWithPath: envPins, isDirectory: false).standardizedFileURL
            }
            return resolvedDataDir.appendingPathComponent("pins.json", isDirectory: false).standardizedFileURL
        }()

        // One-time read-only legacy fallback on stable profile only (never in isolated/dev/test mode).
        let allowLegacyStableFallback = !profile.isDev && !isTestIsolated && !hasExplicitHomeOverride && explicitHomeDirectory == nil
        let legacyRunnersConfigURL: URL? = {
            guard allowLegacyStableFallback, envRunners == nil else { return nil }
            let candidate = realHomeDirectory
                .appendingPathComponent(".config/faber/runners.json", isDirectory: false)
                .standardizedFileURL
            return candidate == runnersConfigURL ? nil : candidate
        }()
        let legacyIconCompareStateURL: URL? = {
            guard allowLegacyStableFallback else { return nil }
            let candidate = realHomeDirectory
                .appendingPathComponent(".faber/icon-compare-state.json", isDirectory: false)
                .standardizedFileURL
            return candidate == iconCompareStateURL ? nil : candidate
        }()

        return FaberEnvironment(
            profile: profile,
            isTestIsolated: isTestIsolated,
            hasExplicitHomeOverride: hasExplicitHomeOverride,
            dataDir: resolvedDataDir,
            configDir: resolvedConfigDir,
            logsDir: logsDir,
            stateDir: stateDir,
            daemonDir: daemonDir,
            cacheDir: cacheDir,
            vmRootDir: vmRootDir,
            sharedGoldenVMRootDir: sharedGoldenVMRootDir,
            webDaemonDir: webDaemonDir,
            liveSessionsURL: liveSessionsURL,
            liveWallStateURL: liveWallStateURL,
            workbenchStateURL: workbenchStateURL,
            onboardingStateURL: onboardingStateURL,
            iconCompareStateURL: iconCompareStateURL,
            studioSessionDir: studioSessionDir,
            appleIconCacheDir: appleIconCacheDir,
            machinesConfigURL: machinesConfigURL,
            runnersConfigURL: runnersConfigURL,
            aiProvidersURL: aiProvidersURL,
            bladesDir: bladesDir,
            trustedBladesURL: trustedBladesURL,
            radarObjectsURL: radarObjectsURL,
            sshControlDirectory: sshControlDirectory,
            pinsURL: pinsURL,
            legacyRunnersConfigURL: legacyRunnersConfigURL,
            legacyIconCompareStateURL: legacyIconCompareStateURL
        )
    }

    /// Resolves `machines.json` for a specific `dataDir` without ever escaping into parent directories.
    public func machinesConfigURL(
        forDataDir targetDataDir: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let envMachines = Self.nonEmpty(environment["FABER_MACHINES_CONFIG_PATH"]) {
            return URL(fileURLWithPath: envMachines, isDirectory: false).standardizedFileURL
        }
        if targetDataDir.standardizedFileURL == dataDir.standardizedFileURL {
            return machinesConfigURL
        }
        return targetDataDir
            .standardizedFileURL
            .appendingPathComponent("machines.json", isDirectory: false)
            .standardizedFileURL
    }

    /// Resolves `runners.json` for a specific `dataDir` without ever escaping into parent directories.
    public func runnersConfigURL(
        forDataDir targetDataDir: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let envRunners = Self.nonEmpty(environment["FABER_RUNNERS_CONFIG_PATH"]) {
            return URL(fileURLWithPath: envRunners, isDirectory: false).standardizedFileURL
        }
        if targetDataDir.standardizedFileURL == dataDir.standardizedFileURL {
            return runnersConfigURL
        }
        return targetDataDir
            .standardizedFileURL
            .appendingPathComponent("config/runners.json", isDirectory: false)
            .standardizedFileURL
    }

    /// Resolves `ai-providers.json` for a specific `daemonRoot` without ever calling `deletingLastPathComponent()`.
    public func aiProvidersURL(
        forDataDir targetDataDir: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let envAI = Self.nonEmpty(environment["FABER_AI_PROVIDERS_CONFIG_PATH"]) {
            return URL(fileURLWithPath: envAI, isDirectory: false).standardizedFileURL
        }
        if targetDataDir.standardizedFileURL == dataDir.standardizedFileURL {
            return aiProvidersURL
        }
        return targetDataDir
            .standardizedFileURL
            .appendingPathComponent("config/ai-providers.json", isDirectory: false)
            .standardizedFileURL
    }

    /// Resolves the readable `runners.json` URL, falling back read-only to legacy `~/.config/faber/runners.json`
    /// on the stable profile when the resolved path does not exist yet.
    public var readableRunnersConfigURL: URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: runnersConfigURL.path),
           let legacy = legacyRunnersConfigURL,
           fm.fileExists(atPath: legacy.path) {
            return legacy
        }
        return runnersConfigURL
    }

    /// Resolves the readable `icon-compare-state.json` URL, falling back read-only to legacy stable path when absent.
    public var readableIconCompareStateURL: URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: iconCompareStateURL.path),
           let legacy = legacyIconCompareStateURL,
           fm.fileExists(atPath: legacy.path) {
            return legacy
        }
        return iconCompareStateURL
    }

    // MARK: - UserDefaults Isolation

    /// Returns an ephemeral suite-scoped `UserDefaults` during tests (even if `FABER_HOME` is set),
    /// profile-scoped defaults for `faber-dev` (avoiding Foundation's own-bundle-id suite warning),
    /// and `.standard` strictly in stable production runs.
    public static var defaultUserDefaults: UserDefaults {
        if isTestProcess {
            return testDefaultsLock.withLock {
                if let cachedTestDefaults {
                    return cachedTestDefaults
                }
                let suite = "review.faber.test-isolation.\(ProcessInfo.processInfo.processIdentifier)"
                let defaults = UserDefaults(suiteName: suite) ?? UserDefaults()
                defaults.removePersistentDomain(forName: suite)
                cachedTestSuiteName = suite
                cachedTestDefaults = defaults
                return defaults
            }
        }
        let profile = current.profile
        if let suite = profile.userDefaultsSuiteName,
           suite != Bundle.main.bundleIdentifier,
           let scoped = UserDefaults(suiteName: suite) {
            return scoped
        }
        return .standard
    }

    // MARK: - System / Toolchain Discovery Helpers (Read-Only)

    public static var userLocalBinDirectory: URL {
        systemHomeDirectory.appendingPathComponent(".local/bin", isDirectory: true).standardizedFileURL
    }

    public static func userLocalShareDirectory(shareDirName: String = current.profile.shareDirName) -> URL {
        systemHomeDirectory.appendingPathComponent(".local/share/\(shareDirName)", isDirectory: true).standardizedFileURL
    }

    public static var userLaunchAgentsDirectory: URL {
        if isTestProcess {
            return ephemeralTestRootDirectory.appendingPathComponent("Library/LaunchAgents", isDirectory: true).standardizedFileURL
        }
        return systemHomeDirectory.appendingPathComponent("Library/LaunchAgents", isDirectory: true).standardizedFileURL
    }

    public static var userApplicationsDirectory: URL {
        systemHomeDirectory.appendingPathComponent("Applications", isDirectory: true).standardizedFileURL
    }

    public static var userDownloadsDirectory: URL {
        systemHomeDirectory.appendingPathComponent("Downloads", isDirectory: true).standardizedFileURL
    }

    public static var userSSHConfigURL: URL {
        systemHomeDirectory.appendingPathComponent(".ssh/config", isDirectory: false).standardizedFileURL
    }

    public static var userAndroidSDKDirectory: URL {
        systemHomeDirectory.appendingPathComponent("Library/Android/sdk", isDirectory: true).standardizedFileURL
    }

    public static var userHarmonySystemImagesDirectory: URL {
        systemHomeDirectory.appendingPathComponent("Library/Huawei/Sdk/system-image", isDirectory: true).standardizedFileURL
    }

    public static var userHarmonyDeployedDirectory: URL {
        systemHomeDirectory.appendingPathComponent(".Huawei/Emulator/deployed", isDirectory: true).standardizedFileURL
    }

    public static var userHarmonyOSEmulatorDeployedDirectory: URL {
        systemHomeDirectory.appendingPathComponent(".Huawei/HarmonyOSEmulator/deployed", isDirectory: true).standardizedFileURL
    }

    public static var userDockerSocketURL: URL {
        systemHomeDirectory.appendingPathComponent(".docker/run/docker.sock", isDirectory: false).standardizedFileURL
    }

    public static var userLimaHomeDirectory: URL {
        if let env = nonEmpty(ProcessInfo.processInfo.environment["LIMA_HOME"]) {
            return URL(fileURLWithPath: expandTilde(env), isDirectory: true).standardizedFileURL
        }
        return systemHomeDirectory.appendingPathComponent(".lima", isDirectory: true).standardizedFileURL
    }

    public static var userMiseNodeDirectory: URL {
        systemHomeDirectory.appendingPathComponent(".local/share/mise/installs/node", isDirectory: true).standardizedFileURL
    }

    public static var userMiseShimsDirectory: URL {
        systemHomeDirectory.appendingPathComponent(".local/share/mise/shims", isDirectory: true).standardizedFileURL
    }

    public static var userNpmNpxDirectory: URL {
        systemHomeDirectory.appendingPathComponent(".npm/_npx", isDirectory: true).standardizedFileURL
    }

    public static var userLocalNodeBinary: URL {
        systemHomeDirectory.appendingPathComponent(".local/bin/node", isDirectory: false).standardizedFileURL
    }

    public static var userMiseNodeShimBinary: URL {
        systemHomeDirectory.appendingPathComponent(".local/share/mise/shims/node", isDirectory: false).standardizedFileURL
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
