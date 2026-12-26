import ApplicationServices
import CoreGraphics
import FaberCore
import FaberDaemonCore
import FaberProtocol
import Foundation

// MARK: - Permissions Status (Read-Only, Never Prompts)

enum PermissionsVerb: Equatable, Sendable {
    case status(json: Bool)
}

private struct StoredBookmarkSnapshot: Decodable {
    let id: String
    let path: String
    let displayName: String
    let bookmarkData: Data
    let addedAt: Date
}

struct PermissionsBookmarkStatus: Codable, Equatable, Sendable {
    let id: String
    let path: String
    let displayName: String
    let exists: Bool
    let isReadable: Bool
    let isStale: Bool
    let addedAt: String
}

struct PermissionsStatusReceipt: Codable, Equatable, Sendable {
    let ok: Bool
    let readOnly: Bool
    let prompted: Bool
    let accessibility: String
    let screenRecording: String
    let preferencesDomain: String
    let bookmarksStorageKey: String
    let bookmarks: [PermissionsBookmarkStatus]
}

// MARK: - Update Status (Read-Only, Zero Network Calls)

enum UpdateVerb: Equatable, Sendable {
    case status(json: Bool)
}

struct UpdateStatusReceipt: Codable, Equatable, Sendable {
    let ok: Bool
    let readOnly: Bool
    let appName: String
    let bundleIdentifier: String
    let profile: String
    let channel: String
    let version: String
    let build: Int
    let metadataSource: String
    let selfUpdateEnabled: Bool
    let appcastURL: String
    let appcastSource: String
    let releasesFeedURL: String
    let checkIntervalSeconds: Double
    let lastUpdateError: String?
    let message: String
}

enum HostStatusCommands {
    static let folderBookmarksStorageKey = "faber.permissions.projectFolderBookmarks"
    static let defaultAppcastURL = "https://github.com/xiaolai/faber/releases/latest/download/appcast.xml"
    static let devUpdateDisabledMessage = "Dev build — update via scripts/install-local.sh"

    static func parsePermissions(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else {
            throw CLIError.usage("Usage: faber permissions status [--json]")
        }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "permissions") }
        guard verb == "status" else {
            throw CLIError.usage("Unknown permissions verb '\(verb)'. Valid: status.")
        }
        var json = false
        for arg in args.dropFirst() {
            if arg == "--json" { json = true }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "permissions") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'permissions status'.") }
        }
        return .permissions(.status(json: json))
    }

    static func parseUpdate(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else {
            throw CLIError.usage("Usage: faber update status [--json]")
        }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "update") }
        guard verb == "status" else {
            throw CLIError.usage("Unknown update verb '\(verb)'. Valid: status.")
        }
        var json = false
        for arg in args.dropFirst() {
            if arg == "--json" { json = true }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "update") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'update status'.") }
        }
        return .update(.status(json: json))
    }

    static func resolveBookmarksStore(
        profile: FaberRuntimeProfile = .current
    ) -> (defaults: UserDefaults, domain: String) {
        if FaberEnvironment.isTestProcess {
            return (FaberEnvironment.defaultUserDefaults, "test-isolated")
        }
        if let suite = profile.userDefaultsSuiteName {
            if suite == Bundle.main.bundleIdentifier {
                return (.standard, suite)
            }
            if let scoped = UserDefaults(suiteName: suite) {
                return (scoped, suite)
            }
        }
        if Bundle.main.bundleIdentifier == profile.bundleIdentifier {
            return (.standard, profile.bundleIdentifier)
        }
        // Standalone stable CLI runs outside Faber.app's bundle ID; target the app's domain directly.
        if let appDefaults = UserDefaults(suiteName: profile.bundleIdentifier) {
            return (appDefaults, profile.bundleIdentifier)
        }
        return (FaberEnvironment.defaultUserDefaults, Bundle.main.bundleIdentifier ?? "standard")
    }

    static func resolveInstalledAppBundleInfo(
        profile: FaberRuntimeProfile = .current,
        executableURL: URL? = CommandLine.arguments.first.map { URL(fileURLWithPath: $0) },
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    ) -> (info: [String: Any]?, source: String) {
        if Bundle.main.bundleIdentifier == profile.bundleIdentifier,
           let info = Bundle.main.infoDictionary {
            return (info, "main-bundle")
        }
        var candidates: [URL] = []
        if let executableURL {
            var current = executableURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
            for _ in 0..<5 {
                if current.pathExtension == "app" {
                    candidates.append(current.appendingPathComponent("Contents/Info.plist"))
                    break
                }
                let parent = current.deletingLastPathComponent()
                if parent == current { break }
                current = parent
            }
        }
        candidates.append(
            applicationsDirectory
                .appendingPathComponent("\(profile.appName).app", isDirectory: true)
                .appendingPathComponent("Contents/Info.plist")
        )
        for plistURL in candidates {
            guard FileManager.default.fileExists(atPath: plistURL.path),
                  let data = try? Data(contentsOf: plistURL),
                  let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                  (plist["CFBundleIdentifier"] as? String) == profile.bundleIdentifier else {
                continue
            }
            return (plist, "app-bundle")
        }
        return (Bundle.main.infoDictionary, "cli-fallback")
    }

    static func runPermissions(
        _ verb: PermissionsVerb,
        userDefaults: UserDefaults? = nil,
        preferencesDomain: String? = nil,
        accessibilityGranted: () -> Bool = { AXIsProcessTrusted() },
        screenRecordingGranted: () -> Bool = { CGPreflightScreenCaptureAccess() }
    ) throws -> CLIOutput {
        switch verb {
        case .status(let json):
            let resolvedStore = userDefaults.map { ($0, preferencesDomain ?? "injected") } ?? resolveBookmarksStore()
            let receipt = buildPermissionsReceipt(
                userDefaults: resolvedStore.0,
                preferencesDomain: resolvedStore.1,
                accessibilityGranted: accessibilityGranted(),
                screenRecordingGranted: screenRecordingGranted()
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            var lines = [
                "Permissions Status (read-only, no prompt):",
                "  Accessibility:    \(receipt.accessibility)",
                "  Screen Recording: \(receipt.screenRecording)",
                "  Domain:           \(receipt.preferencesDomain)",
                "  Folder Bookmarks: \(receipt.bookmarks.count)",
            ]
            for b in receipt.bookmarks {
                let state = b.isReadable ? "readable" : (b.exists ? "unreadable" : "missing")
                let stale = b.isStale ? ", stale" : ""
                lines.append("    - \(b.displayName): \(b.path) [\(state)\(stale)]")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
        }
    }

    static func buildPermissionsReceipt(
        userDefaults: UserDefaults = FaberEnvironment.defaultUserDefaults,
        preferencesDomain: String = "standard",
        accessibilityGranted: Bool,
        screenRecordingGranted: Bool
    ) -> PermissionsStatusReceipt {
        let formatter = ISO8601DateFormatter()
        let bookmarks: [PermissionsBookmarkStatus]
        if let data = userDefaults.data(forKey: folderBookmarksStorageKey),
           let decoded = try? JSONDecoder().decode([StoredBookmarkSnapshot].self, from: data) {
            bookmarks = decoded.map { entry in
                var isStale = false
                let resolvedURL = (try? URL(
                    resolvingBookmarkData: entry.bookmarkData,
                    options: [.withSecurityScope, .withoutUI],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )) ?? (try? URL(
                    resolvingBookmarkData: entry.bookmarkData,
                    options: [.withoutUI],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ))
                let path = (resolvedURL ?? URL(fileURLWithPath: entry.path, isDirectory: true)).standardizedFileURL.path
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
                let readable = exists && FileManager.default.isReadableFile(atPath: path)
                return PermissionsBookmarkStatus(
                    id: entry.id,
                    path: path,
                    displayName: entry.displayName,
                    exists: exists,
                    isReadable: readable,
                    isStale: isStale,
                    addedAt: formatter.string(from: entry.addedAt)
                )
            }
        } else {
            bookmarks = []
        }
        return PermissionsStatusReceipt(
            ok: true,
            readOnly: true,
            prompted: false,
            accessibility: accessibilityGranted ? "granted" : "notGranted",
            screenRecording: screenRecordingGranted ? "granted" : "notGranted",
            preferencesDomain: preferencesDomain,
            bookmarksStorageKey: folderBookmarksStorageKey,
            bookmarks: bookmarks
        )
    }

    static func runUpdate(
        _ verb: UpdateVerb,
        profile: FaberRuntimeProfile = .current,
        versionIdentity: FaberVersionIdentity? = nil,
        bundleInfo: [String: Any]? = nil,
        metadataSource: String? = nil,
        failureLogURL: URL = DaemonPaths.standard.directory.appendingPathComponent(FaberUpdateVerifier.lastUpdateErrorFilename)
    ) throws -> CLIOutput {
        switch verb {
        case .status(let json):
            let resolvedBundle: (info: [String: Any]?, source: String) =
                bundleInfo != nil ? (bundleInfo, metadataSource ?? "injected") : resolveInstalledAppBundleInfo(profile: profile)
            let receipt = buildUpdateReceipt(
                profile: profile,
                versionIdentity: versionIdentity,
                bundleInfo: resolvedBundle.info,
                metadataSource: resolvedBundle.source,
                failureLogURL: failureLogURL
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            var lines = [
                "Update Status (read-only):",
                "  App:          \(receipt.appName) (\(receipt.bundleIdentifier))",
                "  Version:      \(receipt.version) (build \(receipt.build)) [\(receipt.metadataSource)]",
                "  Profile:      \(receipt.profile) (channel=\(receipt.channel), selfUpdate=\(receipt.selfUpdateEnabled))",
                "  Appcast:      \(receipt.appcastURL) [\(receipt.appcastSource)]",
                "  Status:       \(receipt.message)",
            ]
            if let err = receipt.lastUpdateError {
                lines.append("  Last Error:   \(err)")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
        }
    }

    static func buildUpdateReceipt(
        profile: FaberRuntimeProfile = .current,
        versionIdentity: FaberVersionIdentity? = nil,
        bundleInfo: [String: Any]? = nil,
        metadataSource: String = "cli-fallback",
        failureLogURL: URL = DaemonPaths.standard.directory.appendingPathComponent(FaberUpdateVerifier.lastUpdateErrorFilename)
    ) -> UpdateStatusReceipt {
        let shortVersion = (bundleInfo?["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleBuild = (bundleInfo?["CFBundleVersion"] as? String).flatMap(Int.init)
        let resolvedVersion = versionIdentity ?? FaberVersionIdentity(
            version: (shortVersion?.isEmpty == false) ? shortVersion! : FaberVersionIdentity.current.version,
            build: (bundleBuild ?? 0) > 0 ? bundleBuild! : FaberVersionIdentity.current.build
        )
        let rawFeed = (bundleInfo?["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasBundleFeed = (rawFeed?.isEmpty == false)
        let appcastURL = hasBundleFeed ? rawFeed! : defaultAppcastURL
        let lastError: String? = {
            guard FileManager.default.fileExists(atPath: failureLogURL.path),
                  let raw = try? String(contentsOf: failureLogURL, encoding: .utf8) else {
                return nil
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }()
        let message: String
        if !profile.selfUpdateEnabled {
            message = devUpdateDisabledMessage
        } else if let lastError {
            message = lastError
        } else {
            message = "Ready to check for updates"
        }
        return UpdateStatusReceipt(
            ok: true,
            readOnly: true,
            appName: profile.appName,
            bundleIdentifier: profile.bundleIdentifier,
            profile: profile.isDev ? "dev" : "stable",
            channel: profile.isDev ? "dev" : "stable",
            version: resolvedVersion.version,
            build: resolvedVersion.build,
            metadataSource: metadataSource,
            selfUpdateEnabled: profile.selfUpdateEnabled,
            appcastURL: appcastURL,
            appcastSource: hasBundleFeed ? "bundle" : "default",
            releasesFeedURL: FaberUpdateChecker.defaultFeedURL.absoluteString,
            checkIntervalSeconds: FaberUpdateChecker.defaultCheckInterval,
            lastUpdateError: lastError,
            message: message
        )
    }
}
