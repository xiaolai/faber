import FaberProtocol
import Foundation

/// Centralized resolver for Faber's local runtime directories and state files.
/// Strictly forwards to `FaberEnvironment` as the single path authority (including fail-closed test isolation).
public enum FaberPaths: Sendable {
    /// Root Faber state directory (`~/.faber` in stable, `~/.faber-dev` in dev, `$FABER_HOME`, or test temp root).
    public static var rootDirectory: URL {
        FaberEnvironment.current.dataDir
    }

    public static var configDirectory: URL {
        FaberEnvironment.current.configDir
    }

    public static var logsDirectory: URL {
        FaberEnvironment.current.logsDir
    }

    public static var stateDirectory: URL {
        FaberEnvironment.current.stateDir
    }

    public static var daemonDirectory: URL {
        FaberEnvironment.current.daemonDir
    }

    public static var cacheDirectory: URL {
        FaberEnvironment.current.cacheDir
    }

    public static var workbenchStateURL: URL {
        FaberEnvironment.current.workbenchStateURL
    }

    public static var onboardingStateURL: URL {
        FaberEnvironment.current.onboardingStateURL
    }

    public static var machinesConfigURL: URL {
        FaberEnvironment.current.machinesConfigURL
    }

    public static var runnersConfigURL: URL {
        FaberEnvironment.current.runnersConfigURL
    }

    public static var aiProvidersURL: URL {
        FaberEnvironment.current.aiProvidersURL
    }

    public static var iconCompareStateURL: URL {
        FaberEnvironment.current.iconCompareStateURL
    }

    public static var studioSessionDirectory: URL {
        FaberEnvironment.current.studioSessionDir
    }

    public static var radarObjectsURL: URL {
        FaberEnvironment.current.radarObjectsURL
    }

    public static var sshControlDirectory: URL {
        FaberEnvironment.current.sshControlDirectory
    }

    public static var iconCacheDirectory: URL {
        FaberEnvironment.current.appleIconCacheDir
    }

    public static var bladesDirectory: URL {
        FaberEnvironment.current.bladesDir
    }

    public static var trustedBladesURL: URL {
        FaberEnvironment.current.trustedBladesURL
    }

    public static var pinsURL: URL {
        FaberEnvironment.current.pinsURL
    }

    public static var defaultUserDefaults: UserDefaults {
        FaberEnvironment.defaultUserDefaults
    }

    /// Read-only shared golden VM images / ISOs directory (`~/.faber/vms`, `$FABER_VM_ROOT`, or test temp root).
    public static var sharedGoldenVMRootDirectory: URL {
        FaberEnvironment.current.sharedGoldenVMRootDir
    }

    /// Root directory for isolated local VMs (`~/.faber/vms`, `$FABER_VM_ROOT`, or test temp root).
    public static var vmRootDirectory: URL {
        FaberEnvironment.current.vmRootDir
    }

    /// Per-platform VM workspace directory (`<vmRoot>/<platform>`).
    public static func vmPlatformDirectory(
        _ platform: LivePlatform,
        vmRoot: URL = vmRootDirectory
    ) -> URL {
        vmRoot.appendingPathComponent(platform.rawValue, isDirectory: true)
    }

    /// VirtioFS mailbox directory for a named isolated VM (`<vmRoot>/mailboxes/<vmName>`).
    public static func mailboxDirectory(
        vmName: String,
        vmRoot: URL = vmRootDirectory
    ) -> URL {
        vmRoot.appendingPathComponent("mailboxes/\(vmName)", isDirectory: true)
    }

    /// Persistent Playwright Web daemon state directory.
    public static var webDaemonDirectory: URL {
        FaberEnvironment.current.webDaemonDir
    }

    /// Persisted active live session registry.
    public static var liveSessionsFileURL: URL {
        FaberEnvironment.current.liveSessionsURL
    }

    /// Persisted Live Wall shared state.
    public static var liveWallStateFileURL: URL {
        FaberEnvironment.current.liveWallStateURL
    }

    /// Explicit `$FABER_LIVE_WALL_STATE_PATH` override if present and non-empty.
    public static var envLiveWallStateFileURL: URL? {
        nonEmptyEnv("FABER_LIVE_WALL_STATE_PATH").map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    /// Explicit `$FABER_LIVE_SESSIONS_PATH` override if present and non-empty.
    public static var envLiveSessionsFileURL: URL? {
        nonEmptyEnv("FABER_LIVE_SESSIONS_PATH").map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    /// Explicit `$FABER_MACHINES_CONFIG_PATH` override if present and non-empty.
    public static var envMachinesConfigURL: URL? {
        nonEmptyEnv("FABER_MACHINES_CONFIG_PATH").map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    /// Explicit `$FABER_RUNNERS_CONFIG_PATH` override if present and non-empty.
    public static var envRunnersConfigURL: URL? {
        nonEmptyEnv("FABER_RUNNERS_CONFIG_PATH").map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    /// Resolves a bundled stack/template asset relative to app bundle, executable, `~/.local/share/faber`, or cwd ancestors.
    public static func resolveBundledAssetPath(relative: String) -> String? {
        let fm = FileManager.default
        var roots: [URL] = []
        if let res = Bundle.main.resourceURL {
            roots.append(res)
        }
        let profile = FaberRuntimeProfile.current
        if let execURL = Bundle.main.executableURL {
            let dir = execURL.deletingLastPathComponent()
            roots.append(dir.appendingPathComponent("Resources", isDirectory: true))
            roots.append(dir.deletingLastPathComponent().appendingPathComponent("Resources", isDirectory: true))
            roots.append(dir.deletingLastPathComponent().appendingPathComponent("share/\(profile.shareDirName)", isDirectory: true))
            if profile.shareDirName != "faber" {
                roots.append(dir.deletingLastPathComponent().appendingPathComponent("share/faber", isDirectory: true))
            }
        }
        roots.append(FaberEnvironment.userLocalShareDirectory(shareDirName: profile.shareDirName))
        if profile.shareDirName != "faber" {
            roots.append(FaberEnvironment.userLocalShareDirectory(shareDirName: "faber"))
        }
        var walk = URL(fileURLWithPath: fm.currentDirectoryPath)
        for _ in 0..<6 {
            roots.append(walk)
            let parent = walk.deletingLastPathComponent()
            if parent.path == walk.path { break }
            walk = parent
        }
        for root in roots {
            let candidate = root.appendingPathComponent(relative, isDirectory: false)
            if fm.fileExists(atPath: candidate.path) {
                return candidate.path
            }
        }
        return nil
    }

    private static func nonEmptyEnv(_ key: String) -> String? {
        guard let raw = ProcessInfo.processInfo.environment[key]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }
}
