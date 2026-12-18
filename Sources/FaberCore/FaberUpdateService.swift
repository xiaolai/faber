#if !FABER_APP_STORE
import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Semantic version (`major.minor.patch`) used for Faber update comparisons (Decision #272).
public struct FaberSemver: Equatable, Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
    }

    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Strip optional build metadata (+...) or prerelease (-...) for core numeric comparison.
        if let plusIdx = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIdx])
        }
        if let dashIdx = trimmed.firstIndex(of: "-") {
            trimmed = String(trimmed[..<dashIdx])
        }
        let parts = trimmed.split(separator: ".")
        guard parts.count >= 2, parts.count <= 3,
              let maj = Int(parts[0]), maj >= 0,
              let min = Int(parts[1]), min >= 0 else {
            return nil
        }
        let pat: Int
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]), parsedPatch >= 0 else { return nil }
            pat = parsedPatch
        } else {
            pat = 0
        }
        self.major = maj
        self.minor = min
        self.patch = pat
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: FaberSemver, rhs: FaberSemver) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// Identifies a Faber client build (`version` + optional monotonic `build` number).
public struct FaberVersionIdentity: Equatable, Hashable, Sendable {
    public static let fallbackVersion = "0.3.4"
    public static let fallbackBuild = 0

    public let version: String
    public let build: Int

    public init(version: String, build: Int = 0) {
        self.version = version
        self.build = build
    }

    public static var current: FaberVersionIdentity {
        let bundleShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let bundleBuild = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
        let resolvedVersion = (bundleShort?.isEmpty == false) ? bundleShort! : fallbackVersion
        let resolvedBuild = (bundleBuild ?? 0) > 0 ? bundleBuild! : fallbackBuild
        return FaberVersionIdentity(version: resolvedVersion, build: resolvedBuild)
    }

    /// Returns `true` when `self` is strictly newer than `other`.
    public func isNewer(than other: FaberVersionIdentity) -> Bool {
        if let lhsSemver = FaberSemver(parsing: version),
           let rhsSemver = FaberSemver(parsing: other.version) {
            if lhsSemver != rhsSemver {
                return lhsSemver > rhsSemver
            }
            if build > 0, other.build > 0 {
                return build > other.build
            }
            return false
        }
        if build > 0, other.build > 0 {
            return build > other.build
        }
        return false
    }
}

/// Normalized update payload parsed from GitHub Releases API (`xiaolai/faber`) or a manifest JSON.
public struct FaberAvailableUpdate: Equatable, Hashable, Sendable {
    public let version: String
    public let build: Int
    public let notes: String?
    public let publishedAt: String?
    public let downloadURL: URL?
    public let sha256: String?
    public let releasePageURL: URL?

    public init(
        version: String,
        build: Int = 0,
        notes: String? = nil,
        publishedAt: String? = nil,
        downloadURL: URL? = nil,
        sha256: String? = nil,
        releasePageURL: URL? = nil
    ) {
        self.version = version.hasPrefix("v") || version.hasPrefix("V") ? String(version.dropFirst()) : version
        self.build = build
        self.notes = notes
        self.publishedAt = publishedAt
        self.downloadURL = downloadURL
        self.sha256 = sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.releasePageURL = releasePageURL
    }

    public var identity: FaberVersionIdentity {
        FaberVersionIdentity(version: version, build: build)
    }

    public var displayVersion: String {
        "v\(version)"
    }

    public var trayMenuTitle: String {
        "Update to \(displayVersion) & Restart…"
    }
}

/// Lifecycle state machine for Faber's Direct-build update checker & installer.
public enum FaberUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(FaberAvailableUpdate)
    case downloading(progress: Double)
    case verifying
    case readyToRestart(FaberAvailableUpdate)
    case failed(String)

    public var availableUpdate: FaberAvailableUpdate? {
        switch self {
        case .available(let update), .readyToRestart(let update):
            return update
        default:
            return nil
        }
    }

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying:
            return true
        default:
            return false
        }
    }
}

/// Deterministic Dock & Menu Bar tray badge presentation derived from `availableUpdate` (Decision #272).
public struct FaberUpdateBadgeState: Equatable, Sendable {
    public let showsBadge: Bool
    public let dockBadgeLabel: String?
    public let trayMenuTitle: String?
    public let isTemplateTrayIcon: Bool

    public static func from(availableUpdate: FaberAvailableUpdate?) -> FaberUpdateBadgeState {
        guard let update = availableUpdate else {
            return FaberUpdateBadgeState(
                showsBadge: false,
                dockBadgeLabel: nil,
                trayMenuTitle: nil,
                isTemplateTrayIcon: true
            )
        }
        return FaberUpdateBadgeState(
            showsBadge: true,
            dockBadgeLabel: "●",
            trayMenuTitle: update.trayMenuTitle,
            isTemplateTrayIcon: false
        )
    }
}

/// Minimal HTTP response abstraction for zero-dependency update feed testing.
public struct FaberUpdateHTTPResponse: Sendable {
    public let statusCode: Int
    public let data: Data
    public let etag: String?

    public init(statusCode: Int, data: Data, etag: String? = nil) {
        self.statusCode = statusCode
        self.data = data
        self.etag = etag
    }
}

/// Injectable network transport for update checks.
public protocol FaberUpdateTransport: Sendable {
    func fetch(url: URL, etag: String?) async throws -> FaberUpdateHTTPResponse
}

public struct URLSessionFaberUpdateTransport: FaberUpdateTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(url: URL, etag: String?) async throws -> FaberUpdateHTTPResponse {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Faber/\(FaberVersionIdentity.current.version) (macOS)", forHTTPHeaderField: "User-Agent")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FaberUpdateError.invalidResponse
        }
        let responseETag = http.value(forHTTPHeaderField: "ETag")
        return FaberUpdateHTTPResponse(statusCode: http.statusCode, data: data, etag: responseETag)
    }
}

public enum FaberUpdateError: Error, LocalizedError, Equatable, Sendable {
    case invalidResponse
    case httpStatus(Int)
    case invalidManifest
    case missingDownloadURL
    case insecureDownloadURL(String)
    case invalidTargetBundle(String)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case codeSignatureInvalid(String)
    case bundleIdentifierMismatch(expected: String, actual: String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid update server response."
        case .httpStatus(let code):
            return "Update server returned HTTP \(code)."
        case .invalidManifest:
            return "Update release metadata could not be parsed."
        case .missingDownloadURL:
            return "No downloadable macOS installer package was found in the release."
        case .insecureDownloadURL(let raw):
            return "Refusing non-HTTPS update download URL: \(raw)"
        case .invalidTargetBundle(let path):
            return "Self-update requires running from an installed Faber.app bundle (found \(path))."
        case .checksumMismatch(let expected, let actual):
            return "Update checksum mismatch (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
        case .extractionFailed(let detail):
            return "Failed to unpack update archive: \(detail)"
        case .codeSignatureInvalid(let detail):
            return "Update signature verification failed: \(detail)"
        case .bundleIdentifierMismatch(let expected, let actual):
            return "Update bundle identifier mismatch (expected \(expected), got \(actual))."
        }
    }
}

/// Parses GitHub Releases API payloads (`xiaolai/faber`) or structured manifest JSON.
public enum FaberUpdateFeedParser {
    private struct PlatformArtifactPayload: Decodable {
        let url: String?
        let sha256: String?
    }

    private struct ManifestPayload: Decodable {
        let version: String?
        let build: Int?
        let notes: String?
        let published_at: String?
        let release_url: String?
        let url: String?
        let sha256: String?
        let platforms: [String: PlatformArtifactPayload]?
    }

    private struct GitHubAssetPayload: Decodable {
        let name: String
        let browser_download_url: String
        let digest: String?
    }

    private struct GitHubReleasePayload: Decodable {
        let tag_name: String?
        let body: String?
        let html_url: String?
        let published_at: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [GitHubAssetPayload]?
    }

    public static func parse(data: Data, platformKey: String = "macos") throws -> FaberAvailableUpdate {
        let decoder = JSONDecoder()

        if let manifest = try? decoder.decode(ManifestPayload.self, from: data),
           let rawVersion = manifest.version,
           FaberSemver(parsing: rawVersion) != nil {
            let platformArtifact = manifest.platforms?[platformKey]
            let downloadURLString = platformArtifact?.url ?? manifest.url
            let sha = platformArtifact?.sha256 ?? manifest.sha256
            return FaberAvailableUpdate(
                version: rawVersion,
                build: manifest.build ?? 0,
                notes: manifest.notes,
                publishedAt: manifest.published_at,
                downloadURL: downloadURLString.flatMap(URL.init(string:)),
                sha256: normalizeDigest(sha),
                releasePageURL: manifest.release_url.flatMap(URL.init(string:))
            )
        }

        if let release = try? decoder.decode(GitHubReleasePayload.self, from: data),
           let tagName = release.tag_name,
           FaberSemver(parsing: tagName) != nil {
            guard release.draft != true, release.prerelease != true else {
                throw FaberUpdateError.invalidManifest
            }
            let matchingAsset = pickAsset(from: release.assets ?? [], platformKey: platformKey)
            return FaberAvailableUpdate(
                version: tagName,
                build: 0,
                notes: release.body,
                publishedAt: release.published_at,
                downloadURL: matchingAsset.flatMap { URL(string: $0.browser_download_url) },
                sha256: normalizeDigest(matchingAsset?.digest),
                releasePageURL: release.html_url.flatMap(URL.init(string:))
            )
        }

        throw FaberUpdateError.invalidManifest
    }

    private static func pickAsset(from assets: [GitHubAssetPayload], platformKey: String) -> GitHubAssetPayload? {
        let lowerKey = platformKey.lowercased()
        guard lowerKey == "macos" else { return nil }
        return assets.first(where: { nameMatches($0.name, suffixes: [".dmg", ".zip"], keywords: ["arm64", "macos", "darwin", "mac"]) })
            ?? assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
            ?? assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
    }

    private static func nameMatches(_ name: String, suffixes: [String], keywords: [String]) -> Bool {
        let lower = name.lowercased()
        let hasSuffix = suffixes.contains { lower.hasSuffix($0) }
        let hasKeyword = keywords.contains { lower.contains($0) }
        return hasSuffix && hasKeyword
    }

    private static func normalizeDigest(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("sha256:") {
            trimmed = String(trimmed.dropFirst("sha256:".count))
        }
        return trimmed.lowercased()
    }
}

/// Zero-dependency, ETag-cached update checker polling `xiaolai/faber` GitHub Releases every 4 hours (Decision #272).
@MainActor
public final class FaberUpdateChecker {
    public static let defaultFeedURL = URL(string: "https://api.github.com/repos/xiaolai/faber/releases/latest")!
    public static let defaultReleasePageURL = URL(string: "https://github.com/xiaolai/faber/releases/latest")!
    public static let defaultCheckInterval: TimeInterval = 4 * 60 * 60

    public let feedURL: URL
    public let currentVersion: FaberVersionIdentity
    public let checkInterval: TimeInterval
    private let transport: any FaberUpdateTransport
    private let platformKey: String

    public private(set) var state: FaberUpdateState = .idle
    public private(set) var availableUpdate: FaberAvailableUpdate?
    public private(set) var lastCheckedAt: Date?
    public private(set) var cachedETag: String?

    public var onStateChanged: ((FaberUpdateState, FaberAvailableUpdate?) -> Void)?

    private var periodicTask: Task<Void, Never>?

    public init(
        feedURL: URL? = nil,
        currentVersion: FaberVersionIdentity = .current,
        checkInterval: TimeInterval = FaberUpdateChecker.defaultCheckInterval,
        platformKey: String = "macos",
        transport: any FaberUpdateTransport = URLSessionFaberUpdateTransport()
    ) {
        if let feedURL {
            self.feedURL = feedURL
        } else if let envURL = ProcessInfo.processInfo.environment["FABER_UPDATE_FEED_URL"],
                  let parsed = URL(string: envURL),
                  parsed.scheme == "https" || parsed.scheme == "http" {
            self.feedURL = parsed
        } else {
            self.feedURL = Self.defaultFeedURL
        }
        self.currentVersion = currentVersion
        self.checkInterval = max(60, checkInterval)
        self.platformKey = platformKey
        self.transport = transport
    }

    public var badgeState: FaberUpdateBadgeState {
        FaberUpdateBadgeState.from(availableUpdate: availableUpdate)
    }

    public func startPeriodicChecks() {
        guard periodicTask == nil else { return }
        let interval = checkInterval
        periodicTask = Task { [weak self] in
            // Initial background check shortly after launch.
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await self?.checkForUpdates(manual: false)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.checkForUpdates(manual: false)
            }
        }
    }

    public func stopPeriodicChecks() {
        periodicTask?.cancel()
        periodicTask = nil
    }

    @discardableResult
    public func checkForUpdates(manual: Bool = false) async -> FaberUpdateState {
        if case .downloading = state { return state }
        if case .verifying = state { return state }

        transition(to: .checking, available: availableUpdate)
        do {
            let response = try await transport.fetch(url: feedURL, etag: manual ? nil : cachedETag)
            lastCheckedAt = Date()

            if response.statusCode == 304 {
                let nextState: FaberUpdateState = availableUpdate.map { .available($0) } ?? .upToDate
                transition(to: nextState, available: availableUpdate)
                return nextState
            }

            guard (200...299).contains(response.statusCode) else {
                let err = FaberUpdateError.httpStatus(response.statusCode)
                transition(to: .failed(err.localizedDescription), available: availableUpdate)
                return state
            }

            if let etag = response.etag, !etag.isEmpty {
                cachedETag = etag
            }

            let remote = try FaberUpdateFeedParser.parse(data: response.data, platformKey: platformKey)
            if remote.identity.isNewer(than: currentVersion) {
                transition(to: .available(remote), available: remote)
            } else {
                transition(to: .upToDate, available: nil)
            }
            return state
        } catch {
            transition(to: .failed(error.localizedDescription), available: availableUpdate)
            return state
        }
    }

    /// Deterministic test / preview state injection.
    public func setSimulatedAvailableUpdate(_ update: FaberAvailableUpdate?) {
        if let update {
            transition(to: .available(update), available: update)
        } else {
            transition(to: .upToDate, available: nil)
        }
    }

    public func markState(_ newState: FaberUpdateState) {
        let nextAvailable = newState.availableUpdate ?? availableUpdate
        transition(to: newState, available: newState == .upToDate ? nil : nextAvailable)
    }

    private func transition(to newState: FaberUpdateState, available: FaberAvailableUpdate?) {
        state = newState
        availableUpdate = available
        onStateChanged?(newState, available)
    }
}

/// Cryptographic, LaunchAgent plist, and atomic swap helpers for Direct Faber.app updates (Decision #272).
public enum FaberUpdateVerifier {
    public static let expectedBundleIdentifier = "com.lixiaolai.faber.macOS"
    public static let daemonLaunchAgentLabel = "com.lixiaolai.faber.daemon"

    public static func sha256Hex(of data: Data) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return ""
        #endif
    }

    public static func verifySHA256(data: Data, expectedHex: String) throws {
        let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let actual = sha256Hex(of: data)
        guard !normalizedExpected.isEmpty, actual == normalizedExpected else {
            throw FaberUpdateError.checksumMismatch(expected: normalizedExpected, actual: actual)
        }
    }

    /// Generates the `com.lixiaolai.faber.daemon` LaunchAgent XML plist matching `DaemonLaunchAgent.job`.
    public static func buildDaemonLaunchAgentPlistXML(
        executablePath: String,
        label: String = daemonLaunchAgentLabel
    ) -> String {
        let escapedLabel = xmlEscape(label)
        let escapedExec = xmlEscape(executablePath)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(escapedLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(escapedExec)</string>
            </array>
            <key>ProcessType</key>
            <string>Interactive</string>
            <key>RunAtLoad</key>
            <false/>
            <key>Umask</key>
            <integer>63</integer>
            <key>ThrottleInterval</key>
            <integer>1</integer>
        </dict>
        </plist>
        """
    }

    /// Generates a detached POSIX shell script that:
    /// 1. Waits for `parentPID` (`Faber.app`) to exit cleanly,
    /// 2. Boots out the existing `com.lixiaolai.faber.daemon` LaunchAgent (`faberd`),
    /// 3. Atomically swaps `stagedAppPath` into `targetAppPath` (with rollback on error),
    /// 4. Refreshes regular-file copies in `~/.local/bin/{faber,faberd}` if present,
    /// 5. Syncs the `com.lixiaolai.faber.daemon` LaunchAgent plist to the new bundled `faberd` and kickstarts it,
    /// 6. Relaunches `Faber.app` and cleans up temporary staging files.
    public static func buildAtomicSwapScript(
        parentPID: Int32,
        stagedAppPath: String,
        targetAppPath: String,
        daemonPlistPath: String,
        daemonLabel: String = daemonLaunchAgentLabel,
        cliInstallDir: String? = nil,
        stagingRootPath: String? = nil
    ) -> String {
        let qStaged = shellQuote(stagedAppPath)
        let qTarget = shellQuote(targetAppPath)
        let qBackup = shellQuote("\(targetAppPath).faber-update-backup")
        let qDaemonLabel = shellQuote(daemonLabel)
        let qDaemonPlist = shellQuote(daemonPlistPath)
        let qDaemonDir = shellQuote(URL(fileURLWithPath: daemonPlistPath).deletingLastPathComponent().path)
        let qNewFaberd = shellQuote("\(targetAppPath)/Contents/Helpers/faberd")
        let qNewFaber = shellQuote("\(targetAppPath)/Contents/Helpers/faber")
        let qCLIDir = cliInstallDir.map(shellQuote) ?? ""
        let qStagingRoot = stagingRootPath.map(shellQuote) ?? ""

        let plistContent = buildDaemonLaunchAgentPlistXML(
            executablePath: "\(targetAppPath)/Contents/Helpers/faberd",
            label: daemonLabel
        )
        let qPlistContent = shellQuote(plistContent)

        let cliSyncBlock: String
        if !qCLIDir.isEmpty {
            cliSyncBlock = """
            if [ -d \(qCLIDir) ]; then
              for helper_name in faber faberd; do
                if [ "$helper_name" = "faber" ]; then
                  helper_src=\(qNewFaber)
                else
                  helper_src=\(qNewFaberd)
                fi
                helper_dst=\(qCLIDir)"/${helper_name}"
                if [ -x "$helper_src" ] && [ -f "$helper_dst" ] && [ ! -L "$helper_dst" ]; then
                  tmp_dst=\(qCLIDir)"/.${helper_name}.update.$$"
                  if cp "$helper_src" "$tmp_dst" && chmod 755 "$tmp_dst"; then
                    mv -f "$tmp_dst" "$helper_dst" || rm -f "$tmp_dst"
                  else
                    rm -f "$tmp_dst"
                  fi
                fi
              done
            fi
            """
        } else {
            cliSyncBlock = ""
        }

        let cleanupBlock = qStagingRoot.isEmpty
            ? "rm -f \"$0\" 2>/dev/null || true"
            : "rm -rf \(qStagingRoot) 2>/dev/null || true\nrm -f \"$0\" 2>/dev/null || true"

        return """
        #!/bin/sh
        set -e
        UID_NUM="$(id -u)"
        DOMAIN="gui/${UID_NUM}"
        SERVICE="${DOMAIN}/"\(qDaemonLabel)

        # 1. Wait up to 30s for parent Faber.app to terminate cleanly.
        WAITED=0
        while kill -0 \(parentPID) 2>/dev/null; do
          sleep 0.2
          WAITED=$((WAITED + 1))
          if [ "$WAITED" -ge 150 ]; then
            break
          fi
        done

        # 2. Boot out existing faberd LaunchAgent before swapping the app bundle.
        /bin/launchctl bootout "$SERVICE" 2>/dev/null || true

        # 3. Atomic bundle swap with rollback on failure.
        rm -rf \(qBackup)
        if [ -e \(qTarget) ]; then
          mv \(qTarget) \(qBackup)
        fi
        if mv \(qStaged) \(qTarget); then
          rm -rf \(qBackup)
        else
          if [ -e \(qBackup) ]; then
            mv \(qBackup) \(qTarget)
          fi
          exit 1
        fi

        # 4. Refresh ~/.local/bin helper copies if installed as regular files.
        \(cliSyncBlock)

        # 5. Sync and kickstart com.lixiaolai.faber.daemon pointing to the new bundled faberd.
        if [ -x \(qNewFaberd) ]; then
          mkdir -p \(qDaemonDir)
          chmod 700 \(qDaemonDir) 2>/dev/null || true
          printf '%s\\n' \(qPlistContent) > \(qDaemonPlist)".tmp.$$"
          mv -f \(qDaemonPlist)".tmp.$$" \(qDaemonPlist)
          /bin/launchctl bootstrap "$DOMAIN" \(qDaemonPlist) 2>/dev/null || true
          /bin/launchctl kickstart -k "$SERVICE" 2>/dev/null || true
        fi

        # 6. Relaunch Faber.app and clean up staging artifacts.
        /usr/bin/open -n \(qTarget)
        \(cleanupBlock)
        """
    }

    private static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

#if os(macOS)
/// Direct-distribution macOS self-updater:
/// download -> SHA-256 -> extract DMG/ZIP -> codesign & bundle-ID verify -> bootout faberd -> atomic swap -> sync & kickstart LaunchAgent -> relaunch.
@MainActor
public final class FaberMacUpdateInstaller {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func downloadVerifyAndStage(
        update: FaberAvailableUpdate,
        allowInsecureHTTP: Bool = false,
        onState: @escaping @MainActor (FaberUpdateState) -> Void
    ) async throws -> (stagedAppURL: URL, stagingRootURL: URL) {
        guard let downloadURL = update.downloadURL else {
            throw FaberUpdateError.missingDownloadURL
        }
        let scheme = downloadURL.scheme?.lowercased()
        if scheme != "https" && !(allowInsecureHTTP && scheme == "http") {
            throw FaberUpdateError.insecureDownloadURL(downloadURL.absoluteString)
        }

        onState(.downloading(progress: 0.1))
        let (data, response) = try await session.data(from: downloadURL)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw FaberUpdateError.invalidResponse
        }

        onState(.verifying)
        if let expectedSHA = update.sha256, !expectedSHA.isEmpty {
            try FaberUpdateVerifier.verifySHA256(data: data, expectedHex: expectedSHA)
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        let ext = downloadURL.pathExtension.lowercased()
        let downloadedFile = stagingRoot.appendingPathComponent("update.\(ext.isEmpty ? "dmg" : ext)")
        try data.write(to: downloadedFile, options: .atomic)

        let stagedAppURL: URL
        if ext == "dmg" {
            stagedAppURL = try extractAppFromDMG(downloadedFile, into: stagingRoot)
        } else {
            stagedAppURL = try extractAppFromZip(downloadedFile, into: stagingRoot)
        }

        try verifyBundleIdentity(of: stagedAppURL)
        try verifyCodeSignature(of: stagedAppURL)
        onState(.readyToRestart(update))
        return (stagedAppURL, stagingRoot)
    }

    public func syncDaemonAndLaunchSwap(
        stagedAppURL: URL,
        stagingRootURL: URL? = nil,
        targetAppURL: URL = Bundle.main.bundleURL,
        daemonPlistURL: URL? = nil,
        requestAppTermination: @escaping @MainActor () -> Void
    ) throws {
        guard targetAppURL.pathExtension.lowercased() == "app" else {
            throw FaberUpdateError.invalidTargetBundle(targetAppURL.path)
        }

        let resolvedDaemonPlist = daemonPlistURL
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".faber/daemon/\(FaberUpdateVerifier.daemonLaunchAgentLabel).plist")
        let cliInstallDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin").path

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: ProcessInfo.processInfo.processIdentifier,
            stagedAppPath: stagedAppURL.path,
            targetAppPath: targetAppURL.path,
            daemonPlistPath: resolvedDaemonPlist.path,
            cliInstallDir: cliInstallDir,
            stagingRootPath: stagingRootURL?.path
        )
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-swap-\(UUID().uuidString).sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [scriptURL.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()

        requestAppTermination()
    }

    private func extractAppFromZip(_ zipURL: URL, into stagingRoot: URL) throws -> URL {
        let unpackDir = stagingRoot.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        let status = try runTool("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, unpackDir.path])
        guard status.exitCode == 0 else {
            throw FaberUpdateError.extractionFailed(status.stderr)
        }
        guard let appURL = findAppBundle(in: unpackDir) else {
            throw FaberUpdateError.extractionFailed("No .app bundle found in archive.")
        }
        return appURL
    }

    private func extractAppFromDMG(_ dmgURL: URL, into stagingRoot: URL) throws -> URL {
        let mountDir = stagingRoot.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        let attach = try runTool("/usr/bin/hdiutil", arguments: ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path])
        guard attach.exitCode == 0 else {
            throw FaberUpdateError.extractionFailed(attach.stderr)
        }
        defer {
            _ = try? runTool("/usr/bin/hdiutil", arguments: ["detach", mountDir.path, "-quiet"])
        }
        guard let mountedApp = findAppBundle(in: mountDir) else {
            throw FaberUpdateError.extractionFailed("No .app bundle found in DMG.")
        }
        let copiedApp = stagingRoot.appendingPathComponent(mountedApp.lastPathComponent, isDirectory: true)
        try FileManager.default.copyItem(at: mountedApp, to: copiedApp)
        return copiedApp
    }

    private func verifyBundleIdentity(of appURL: URL) throws {
        guard let bundle = Bundle(url: appURL),
              let identifier = bundle.bundleIdentifier,
              identifier == FaberUpdateVerifier.expectedBundleIdentifier else {
            let actual = Bundle(url: appURL)?.bundleIdentifier ?? "<missing>"
            throw FaberUpdateError.bundleIdentifierMismatch(
                expected: FaberUpdateVerifier.expectedBundleIdentifier,
                actual: actual
            )
        }
    }

    private func verifyCodeSignature(of appURL: URL) throws {
        let result = try runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
        guard result.exitCode == 0 else {
            throw FaberUpdateError.codeSignatureInvalid(result.stderr)
        }
    }

    private func findAppBundle(in directory: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return items.first(where: { $0.pathExtension.lowercased() == "app" })
    }

    private func runTool(_ executable: String, arguments: [String]) throws -> (exitCode: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, errText)
    }
}
#endif
#endif
