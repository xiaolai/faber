import FaberProtocol
import Foundation

/// Centralized resolver for Faber's local runtime directories and state files under `~/.faber/`.
/// Honors environment variable overrides (`FABER_HOME`, `FABER_VM_ROOT`, `FABER_WEB_DAEMON_DIR`,
/// `FABER_LIVE_SESSIONS_PATH`, `FABER_LIVE_WALL_STATE_PATH`, `FABER_RUNNERS_CONFIG_PATH`).
public enum FaberPaths: Sendable {
    /// Root Faber state directory (`~/.faber` in stable, `~/.faber-dev` in dev, or `$FABER_HOME` when set).
    public static var rootDirectory: URL {
        FaberRuntimeProfile.current.dataDir
    }

    /// Read-only shared golden VM images / ISOs directory (`~/.faber/vms`, or `$FABER_VM_ROOT` when set).
    /// Dev profile shares golden base images/ISOs read-only while keeping mutable VM runtime state under `rootDirectory`.
    public static var sharedGoldenVMRootDirectory: URL {
        FaberRuntimeProfile.current.sharedGoldenVMRootDir
    }

    /// Root directory for isolated local VMs (`~/.faber/vms`, or `$FABER_VM_ROOT` when set).
    public static var vmRootDirectory: URL {
        if let env = nonEmptyEnv("FABER_VM_ROOT") {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return rootDirectory.appendingPathComponent("vms", isDirectory: true)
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

    /// Persistent Playwright Web daemon state directory (`~/.faber/web-daemon`, or `$FABER_WEB_DAEMON_DIR`).
    public static var webDaemonDirectory: URL {
        if let env = nonEmptyEnv("FABER_WEB_DAEMON_DIR") {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return rootDirectory.appendingPathComponent("web-daemon", isDirectory: true)
    }

    /// Persisted active live session registry (`~/.faber/state/live-sessions.json`, or `$FABER_LIVE_SESSIONS_PATH`).
    /// Shared as the single canonical path across CLI and `faberd` (`DaemonPaths.liveSessionsURL`).
    public static var liveSessionsFileURL: URL {
        if let env = nonEmptyEnv("FABER_LIVE_SESSIONS_PATH") {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return rootDirectory.appendingPathComponent("state/live-sessions.json", isDirectory: false)
    }

    /// Persisted Live Wall shared state (`~/.faber/live-wall-state.json`, or `$FABER_LIVE_WALL_STATE_PATH`).
    public static var liveWallStateFileURL: URL {
        if let env = nonEmptyEnv("FABER_LIVE_WALL_STATE_PATH") {
            return URL(fileURLWithPath: env).standardizedFileURL
        }
        return rootDirectory.appendingPathComponent("live-wall-state.json", isDirectory: false)
    }

    /// Explicit `$FABER_LIVE_WALL_STATE_PATH` override if present and non-empty.
    public static var envLiveWallStateFileURL: URL? {
        nonEmptyEnv("FABER_LIVE_WALL_STATE_PATH").map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    /// Explicit `$FABER_LIVE_SESSIONS_PATH` override if present and non-empty.
    public static var envLiveSessionsFileURL: URL? {
        nonEmptyEnv("FABER_LIVE_SESSIONS_PATH").map { URL(fileURLWithPath: $0).standardizedFileURL }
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
        roots.append(
            fm.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/share/\(profile.shareDirName)", isDirectory: true)
        )
        if profile.shareDirName != "faber" {
            roots.append(
                fm.homeDirectoryForCurrentUser
                    .appendingPathComponent(".local/share/faber", isDirectory: true)
            )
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
