import FaberRust
import FaberProtocol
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
        let bytes = Array(raw.utf8)
        var fields = [Int64](repeating: 0, count: 3)
        guard faber_update_version_v1(bytes, bytes.count, &fields),
              let major = Int(exactly: fields[0]), let minor = Int(exactly: fields[1]),
              let patch = Int(exactly: fields[2]) else { return nil }
        self.init(major: major, minor: minor, patch: patch)
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: FaberSemver, rhs: FaberSemver) -> Bool {
        faber_update_less_v1(Int64(lhs.major), Int64(lhs.minor), Int64(lhs.patch),
                             Int64(rhs.major), Int64(rhs.minor), Int64(rhs.patch))
    }
}

/// Identifies a Faber client build (`version` + optional monotonic `build` number).
public struct FaberVersionIdentity: Equatable, Hashable, Sendable {
    public static let fallbackVersion = "0.5.3"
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
        let lhs = FaberSemver(parsing: version)
        let rhs = FaberSemver(parsing: other.version)
        let higher = lhs.flatMap { left in rhs.map { left > $0 } } ?? false
        return faber_update_newer_v1(lhs != nil && rhs != nil, lhs == rhs, higher,
                                     build > 0, other.build > 0, build > other.build)
    }
}

/// Normalized update payload from Sparkle, GitHub Releases, or a JSON manifest.
public struct FaberAvailableUpdate: Equatable, Hashable, Sendable {
    public let version: String
    public let build: Int
    public let notes: String?
    public let publishedAt: String?
    public let downloadURL: URL?
    public let sha256: String?
    public let releasePageURL: URL?
    public let edSignature: String?
    public let archiveLength: Int64?

    public init(
        version: String,
        build: Int = 0,
        notes: String? = nil,
        publishedAt: String? = nil,
        downloadURL: URL? = nil,
        sha256: String? = nil,
        releasePageURL: URL? = nil,
        edSignature: String? = nil,
        archiveLength: Int64? = nil
    ) {
        self.version = version.hasPrefix("v") || version.hasPrefix("V") ? String(version.dropFirst()) : version
        self.build = build
        self.notes = notes
        self.publishedAt = publishedAt
        self.downloadURL = downloadURL
        self.sha256 = sha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.releasePageURL = releasePageURL
        self.edSignature = edSignature
        self.archiveLength = archiveLength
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
    case downloading(progress: Double?)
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
        case .checking, .downloading, .verifying, .readyToRestart:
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
    case readOnlyTargetBundle(String)
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case codeSignatureInvalid(String)
    case publisherIdentityMismatch(expected: String, actual: String)
    case bundleIdentifierMismatch(expected: String, actual: String)
    case bundleVersionMismatch(expected: String, actual: String)
    case bundleNotNewer(installed: String, staged: String)
    case missingDirectHelpers(String)
    case daemonBusy(String)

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
        case .readOnlyTargetBundle(let path):
            return "Cannot update read-only or non-writable installation at \(path). Move Faber.app to Applications first."
        case .checksumMismatch(let expected, let actual):
            return "Update checksum mismatch (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
        case .extractionFailed(let detail):
            return "Failed to unpack update archive: \(detail)"
        case .codeSignatureInvalid(let detail):
            return "Update signature verification failed: \(detail)"
        case .publisherIdentityMismatch(let expected, let actual):
            return "Update publisher signing team mismatch (expected \(expected), got \(actual))."
        case .bundleIdentifierMismatch(let expected, let actual):
            return "Update bundle identifier mismatch (expected \(expected), got \(actual))."
        case .bundleVersionMismatch(let expected, let actual):
            return "Update bundle version mismatch (expected \(expected), got \(actual))."
        case .bundleNotNewer(let installed, let staged):
            return "Refusing to install non-newer build \(staged) over installed \(installed)."
        case .missingDirectHelpers(let detail):
            return "Staged update is missing required Direct-build helpers: \(detail)"
        case .daemonBusy(let reason):
            return reason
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

        let manifest = try? decoder.decode(ManifestPayload.self, from: data)
        let release = try? decoder.decode(GitHubReleasePayload.self, from: data)
        let feed = faber_update_feed_v1(
            manifest?.version.flatMap { FaberSemver(parsing: $0) } != nil,
            release?.tag_name.flatMap { FaberSemver(parsing: $0) } != nil,
            release?.draft == true, release?.prerelease == true
        )
        if feed == 1, let manifest, let rawVersion = manifest.version {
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

        if feed == 2, let release, let tagName = release.tag_name {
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
        let mac = platformKey.lowercased() == "macos"
        let ranks = assets.map { asset in
            let bytes = Array(asset.name.utf8)
            return faber_update_asset_rank_v1(mac, bytes, bytes.count)
        }
        let index = faber_rule_selection_v1(ranks, ranks.count)
        return assets.indices.contains(index) ? assets[index] : nil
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

/// Periodic and manual update checks with optional discovery and a legacy ETag-cached JSON feed.
@MainActor
public final class FaberUpdateChecker {
    public static let defaultFeedURL = URL(string: "https://api.github.com/repos/xiaolai/faber/releases/latest")!
    public static let defaultReleasePageURL = URL(string: "https://github.com/xiaolai/faber/releases/latest")!
    public static let defaultCheckInterval: TimeInterval = faber_update_interval_v1(.nan)

    public let feedURL: URL
    public let currentVersion: FaberVersionIdentity
    public let checkInterval: TimeInterval
    private let transport: any FaberUpdateTransport
    private let platformKey: String
    private let discovery: (@MainActor () async throws -> FaberAvailableUpdate?)?

    public private(set) var state: FaberUpdateState = .idle
    public private(set) var availableUpdate: FaberAvailableUpdate?
    public private(set) var lastCheckedAt: Date?
    public private(set) var cachedETag: String?

    public var onStateChanged: ((FaberUpdateState, FaberAvailableUpdate?) -> Void)?

    private var periodicTask: Task<Void, Never>?
    private var stateGeneration: UInt64 = 0

    public init(
        feedURL: URL? = nil,
        currentVersion: FaberVersionIdentity = .current,
        checkInterval: TimeInterval = FaberUpdateChecker.defaultCheckInterval,
        platformKey: String = "macos",
        transport: any FaberUpdateTransport = URLSessionFaberUpdateTransport(),
        discovery: (@MainActor () async throws -> FaberAvailableUpdate?)? = nil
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
        self.checkInterval = faber_update_interval_v1(checkInterval)
        self.platformKey = platformKey
        self.transport = transport
        self.discovery = discovery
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
        // Never overlap an in-flight check or overwrite an active download/verify/restart flow.
        let start = faber_update_start_v1(state.isBusy, discovery != nil, manual, cachedETag != nil)
        guard start != 0 else { return state }

        transition(to: .checking, available: availableUpdate)
        let fetchGeneration = stateGeneration
        do {
            let remote: FaberAvailableUpdate?
            if start == 1, let discovery {
                remote = try await discovery()
                guard stateGeneration == fetchGeneration else { return state }
                lastCheckedAt = Date()
            } else {
                let response = try await transport.fetch(url: feedURL, etag: start == 3 ? cachedETag : nil)
                let plan = faber_update_response_v1(stateGeneration == fetchGeneration, Int64(response.statusCode),
                                                    availableUpdate != nil)
                guard plan != 0 else { return state }
                lastCheckedAt = Date()
                switch plan {
                case 1, 2:
                    let nextState: FaberUpdateState = availableUpdate.map { .available($0) } ?? .upToDate
                    transition(to: nextState, available: availableUpdate)
                    return nextState
                case 3: break
                default: throw FaberUpdateError.httpStatus(response.statusCode)
                }
                remote = try FaberUpdateFeedParser.parse(data: response.data, platformKey: platformKey)
                // Commit the validator only after successful parsing.
                cachedETag = faber_flow_update_validator_v1(true, response.etag?.isEmpty == false) ? response.etag : nil
            }

            if faber_flow_update_candidate_v1(remote != nil, remote?.identity.isNewer(than: currentVersion) == true),
               let remote {
                transition(to: .available(remote), available: remote)
            } else {
                transition(to: .upToDate, available: nil)
            }
            return state
        } catch {
            guard stateGeneration == fetchGeneration else { return state }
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
        stateGeneration &+= 1
        state = newState
        availableUpdate = available
        onStateChanged?(newState, available)
    }
}

/// Cryptographic, publisher-identity, LaunchAgent plist, and atomic swap helpers for Direct Faber.app updates (Decision #272).
public enum FaberUpdateVerifier {
    public static var expectedBundleIdentifier: String { FaberRuntimeProfile.current.bundleIdentifier }
    public static var daemonLaunchAgentLabel: String { FaberRuntimeProfile.current.daemonLabel }
    public static let legacyDaemonLaunchAgentLabel = "com.lixiaolai.faber.daemon"
    public static let legacyRadarLaunchAgentLabel = "com.lixiaolai.faber.radar"
    public static let lastUpdateErrorFilename = "last-update-error.txt"
    public static let cliAssetDirectories = ["conformance", "stacks", "guidelines", "schemas"]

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
        guard faber_flow_update_hash_v1(!normalizedExpected.isEmpty, actual == normalizedExpected) else {
            throw FaberUpdateError.checksumMismatch(expected: normalizedExpected, actual: actual)
        }
    }

    /// Legacy builds may omit Sparkle entirely. A partial configuration must never bypass verification.
    static func verifySparkleArchive(data: Data, update: FaberAvailableUpdate, publicKey: String?) throws {
        guard faber_flow_update_archive_check_v1(publicKey != nil, update.edSignature != nil, update.archiveLength != nil) else { return }
        guard let length = update.archiveLength, faber_flow_update_length_v1(length > 0, length == Int64(data.count)) else {
            throw FaberUpdateError.codeSignatureInvalid("Missing or incorrect Sparkle archive length.")
        }
        #if canImport(CryptoKit)
        guard let publicKey, let keyData = Data(base64Encoded: publicKey), keyData.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            throw FaberUpdateError.codeSignatureInvalid("Missing or invalid Sparkle public key.")
        }
        guard let encoded = update.edSignature, let signature = Data(base64Encoded: encoded),
              signature.count == 64, key.isValidSignature(signature, for: data) else {
            throw FaberUpdateError.codeSignatureInvalid("Missing or invalid Sparkle archive signature.")
        }
        #else
        throw FaberUpdateError.codeSignatureInvalid("Sparkle archive verification requires CryptoKit.")
        #endif
    }

    /// Extracts the `TeamIdentifier` from `codesign -dvv` stderr output.
    public static func parseTeamIdentifier(fromCodesignInfo output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("TeamIdentifier=") {
                let value = String(trimmed.dropFirst("TeamIdentifier=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if faber_flow_update_team_v1(!value.isEmpty, value.lowercased() != "not set") {
                    return value
                }
                return nil
            }
        }
        return nil
    }

    /// Validates staged bundle identifier, advertised semver + build number, non-downgrade vs installed bundle,
    /// and presence of all required Direct-build helper binaries.
    public static func verifyStagedBundleMetadata(
        stagedAppURL: URL,
        expectedUpdate: FaberAvailableUpdate,
        installedVersion: FaberVersionIdentity?
    ) throws {
        guard let bundle = Bundle(url: stagedAppURL),
              let identifier = bundle.bundleIdentifier,
              identifier == expectedBundleIdentifier else {
            let actual = Bundle(url: stagedAppURL)?.bundleIdentifier ?? "<missing>"
            throw FaberUpdateError.bundleIdentifierMismatch(
                expected: expectedBundleIdentifier,
                actual: actual
            )
        }

        let stagedVersion = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
        let stagedBuild = (bundle.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
        let expected = FaberSemver(parsing: expectedUpdate.version)
        let actual = FaberSemver(parsing: stagedVersion)
        let stagedIdentity = FaberVersionIdentity(version: stagedVersion, build: stagedBuild)
        let validation = faber_update_staged_v1(
            expected != nil, expected == actual, expectedUpdate.build > 0, stagedBuild == expectedUpdate.build,
            installedVersion != nil, installedVersion.map { stagedIdentity.isNewer(than: $0) } ?? false
        )
        if validation == 1 {
            throw FaberUpdateError.bundleVersionMismatch(
                expected: expected?.description ?? expectedUpdate.version,
                actual: stagedVersion.isEmpty ? "<missing>" : stagedVersion
            )
        }
        if validation == 2 {
            throw FaberUpdateError.bundleVersionMismatch(
                expected: "\(expectedUpdate.version) (build \(expectedUpdate.build))",
                actual: "\(stagedVersion) (build \(stagedBuild))"
            )
        }
        if validation == 3, let installedVersion {
            throw FaberUpdateError.bundleNotNewer(
                installed: "\(installedVersion.version) (build \(installedVersion.build))",
                staged: "\(stagedIdentity.version) (build \(stagedIdentity.build))"
            )
        }

        let conformance = FileManager.default.fileExists(atPath: stagedAppURL.appendingPathComponent(
            "Contents/Resources/conformance/core_adapter.py").path)
        for (helperName, required) in [("faber", true), ("faberd", true), ("faber-conformance", conformance)] {
            let helperURL = stagedAppURL.appendingPathComponent("Contents/Helpers/\(helperName)")
            if faber_flow_update_helper_v1(required, !FileManager.default.isExecutableFile(atPath: helperURL.path)) {
                throw FaberUpdateError.missingDirectHelpers("Contents/Helpers/\(helperName)")
            }
        }
    }

    /// Validates that `targetAppURL` is an existing `.app` bundle inside a writable parent directory
    /// BEFORE terminating the app or modifying any daemon state.
    public static func validateTargetBundleWritable(_ targetAppURL: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        let exists = fm.fileExists(atPath: targetAppURL.path, isDirectory: &isDirectory)
        guard faber_flow_update_target_v1(targetAppURL.pathExtension.lowercased() == "app", exists, isDirectory.boolValue) else {
            throw FaberUpdateError.invalidTargetBundle(targetAppURL.path)
        }
        let parentDir = targetAppURL.deletingLastPathComponent()
        let probeURL = parentDir.appendingPathComponent(".faber-update-write-probe-\(UUID().uuidString)")
        do {
            try Data().write(to: probeURL, options: .withoutOverwriting)
            try? fm.removeItem(at: probeURL)
        } catch {
            throw FaberUpdateError.readOnlyTargetBundle(targetAppURL.path)
        }
    }

    /// Generates the `review.faber.daemon` LaunchAgent XML plist matching `DaemonLaunchAgent.job`.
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

    /// Generates a detached POSIX shell script with full transactional rollback, CLI ownership verification,
    /// `daemon.health` readiness verification, and persistent post-termination failure logging:
    /// 1. `trap cleanup_staging EXIT` removes temporary staging & script; preserves recovery backups if rollback failed!
    /// 2. Waits for `parentPID` to exit cleanly; ABORTS without modifying anything if still alive at timeout.
    /// 3. Boots out `review.faber.daemon` (and cleans up any legacy `com.lixiaolai.faber.daemon` / `com.lixiaolai.faber.radar` plist) and records `BOOTED_OUT=1`.
    /// 4. Moves `targetAppPath` to a unique backup path and moves same-volume `stagedAppPath` into place.
    /// 5. Only refreshes standalone `cliInstallDir/{faber,faberd}` files that match `${BACKUP}/Contents/Helpers/{faber,faberd}` (never overwrites user-owned wrappers!) and transactionally backs up/restores both binaries and `share/faber/{conformance,stacks,guidelines,schemas}` (including removing newly added dirs on rollback).
    /// 6. Atomically writes the updated `review.faber.daemon` LaunchAgent plist, bootstraps it, kickstarts it, and verifies bounded `faber daemon status --json` (`daemon.health`) readiness — rolling back on ANY failure.
    /// 7. Relaunches `Faber.app` (`open -n`); persists failure diagnostics to `failureLogPath` on rollback so the reopened app surfaces why the update failed.
    public static func buildAtomicSwapScript(
        parentPID: Int32,
        stagedAppPath: String,
        targetAppPath: String,
        daemonPlistPath: String,
        daemonLabel: String = daemonLaunchAgentLabel,
        cliInstallDir: String? = nil,
        stagingRootPath: String? = nil,
        failureLogPath: String? = nil,
        backupToken: String = UUID().uuidString,
        parentWaitMaxIterations: Int = 150,
        readinessMaxIterations: Int = 10,
        launchctlPath: String = "/bin/launchctl",
        openPath: String = "/usr/bin/open"
    ) -> String {
        let qStaged = shellQuote(stagedAppPath)
        let qTarget = shellQuote(targetAppPath)
        let qBackup = shellQuote("\(targetAppPath).faber-backup-\(backupToken)")
        let qFailedTarget = shellQuote("\(targetAppPath).faber-failed-\(backupToken)")
        let qCLIBackupDir = shellQuote("\(targetAppPath).faber-cli-backup-\(backupToken)")
        let qDaemonLabel = shellQuote(daemonLabel)
        let qDaemonPlist = shellQuote(daemonPlistPath)
        let qDaemonPlistBackup = shellQuote("\(daemonPlistPath).bak-\(backupToken)")
        let qDaemonDir = shellQuote(URL(fileURLWithPath: daemonPlistPath).deletingLastPathComponent().path)
        let qNewFaberd = shellQuote("\(targetAppPath)/Contents/Helpers/faberd")
        let qNewFaber = shellQuote("\(targetAppPath)/Contents/Helpers/faber")
        let qResourcesDir = shellQuote("\(targetAppPath)/Contents/Resources")
        let qCLIDir = cliInstallDir.map(shellQuote) ?? ""
        let qCLIShareDir = cliInstallDir.map {
            shellQuote(URL(fileURLWithPath: $0).deletingLastPathComponent().appendingPathComponent("share/faber").path)
        } ?? ""
        let qStagingRoot = stagingRootPath.map(shellQuote) ?? ""
        let resolvedFailureLog = failureLogPath ?? URL(fileURLWithPath: daemonPlistPath)
            .deletingLastPathComponent()
            .appendingPathComponent(lastUpdateErrorFilename).path
        let qFailureLog = shellQuote(resolvedFailureLog)
        let qLaunchctl = shellQuote(launchctlPath)
        let qOpen = shellQuote(openPath)
        let maxIterations = max(1, parentWaitMaxIterations)
        let maxReadiness = max(1, readinessMaxIterations)

        let plistContent = buildDaemonLaunchAgentPlistXML(
            executablePath: "\(targetAppPath)/Contents/Helpers/faberd",
            label: daemonLabel
        )
        let qPlistContent = shellQuote(plistContent)
        let assetList = cliAssetDirectories.joined(separator: " ")

        // The swap runs after the app exits. Embed every Rust decision for the
        // filesystem facts the native installer can observe at that point.
        func cases(_ width: Int, plan: ([Bool]) -> UInt8) -> String {
            (0..<(1 << width)).map { bits -> String in
                let flags = (0..<width).reversed().map { (bits & (1 << $0)) != 0 }
                let pattern = flags.map { $0 ? "1" : "0" }.joined()
                return "\(pattern)) action=\(plan(flags)) ;;"
            }.joined(separator: "\n")
        }
        let targetCases = cases(3) { faber_flow_swap_target_v1($0[0], $0[1], $0[2]) }
        let plistCases = cases(2) { faber_flow_swap_plist_v1($0[0], $0[1]) }
        let agentCases = cases(2) { faber_flow_swap_agent_v1($0[0], $0[1]) ? 1 : 0 }
        let cleanupCases = cases(2) { faber_flow_swap_cleanup_v1($0[0], $0[1]) ? 1 : 0 }
        let cliSyncBlock: String
        let cliRollbackBlock: String
        if !qCLIDir.isEmpty {
            let assetCases = cases(3) { faber_flow_swap_assets_v1($0[0], $0[1], $0[2]) }
            let helperCases = cases(5) { UInt8(faber_helper_plan_v1($0[0], $0[1], $0[2], $0[3], $0[4])) }
            cliSyncBlock = """
            if [ -d \(qCLIDir) ]; then
              DID_SYNC_CLI=0
              for helper_name in faber faberd faber-conformance; do
                helper_dst=\(qCLIDir)"/${helper_name}"
                if [ "$helper_name" = "faber-conformance" ]; then
                  helper_src="${TARGET}/Contents/Helpers/faber-conformance"
                  old_helper_src="${BACKUP}/Contents/Helpers/faber-conformance"
                  needed=0; executable=0; exists=0; owned=0
                  [ -f "${TARGET}/Contents/Resources/conformance/core_adapter.py" ] && needed=1
                  [ -x "$helper_src" ] && executable=1
                  if [ -e "$helper_dst" ] || [ -L "$helper_dst" ]; then exists=1; fi
                  if [ -f "$helper_dst" ] && [ ! -L "$helper_dst" ] && [ -f "$old_helper_src" ] && cmp -s "$helper_dst" "$old_helper_src"; then
                    owned=1
                  fi
                  case "${DID_SYNC_CLI}${needed}${executable}${exists}${owned}" in
                    \(helperCases)
                    *) action=3 ;;
                  esac
                  case "$action" in
                    0) continue ;;
                    1)
                      tmp_dst=$(mktemp \(qCLIDir)"/.faber-conformance.XXXXXX") || { fail_and_rollback "Could not stage conformance helper."; exit 1; }
                      if ! (cp "$helper_src" "$tmp_dst" && chmod 755 "$tmp_dst" && ln "$tmp_dst" "$helper_dst"); then
                        rm -f "$tmp_dst"
                        fail_and_rollback "Failed to install standalone conformance helper."
                        exit 1
                      fi
                      ADDED_CONFORMANCE="$tmp_dst"
                      continue ;;
                    2) : ;;
                    *) fail_and_rollback "Missing conformance helper or user-owned destination."; exit 1 ;;
                  esac
                elif [ "$helper_name" = "faber" ]; then
                  helper_src=\(qNewFaber)
                  old_helper_src="${BACKUP}/Contents/Helpers/faber"
                else
                  helper_src=\(qNewFaberd)
                  old_helper_src="${BACKUP}/Contents/Helpers/faberd"
                fi
                # Only replace standalone copies proven to match the previous bundle's helper.
                if [ -x "$helper_src" ] && [ -f "$helper_dst" ] && [ ! -L "$helper_dst" ] && [ -f "$old_helper_src" ] && cmp -s "$helper_dst" "$old_helper_src"; then
                  mkdir -p "${CLI_BACKUP_DIR}/bin" || { fail_and_rollback "Failed to create CLI backup directory."; exit 1; }
                  bak_tmp="${CLI_BACKUP_DIR}/bin/.${helper_name}.bak.$$"
                  if ! (cp -p "$helper_dst" "$bak_tmp" && mv -f "$bak_tmp" "${CLI_BACKUP_DIR}/bin/${helper_name}"); then
                    rm -f "$bak_tmp" 2>/dev/null || true
                    fail_and_rollback "Failed to back up ${helper_name}."
                    exit 1
                  fi
                  CLI_MODIFIED=1
                  tmp_dst=\(qCLIDir)"/.${helper_name}.update.$$"
                  if ! (cp "$helper_src" "$tmp_dst" && chmod 755 "$tmp_dst" && mv -f "$tmp_dst" "$helper_dst"); then
                    rm -f "$tmp_dst" 2>/dev/null || true
                    fail_and_rollback "Failed to update standalone ${helper_name}."
                    exit 1
                  fi
                  DID_SYNC_CLI=1
                fi
              done
              if [ "$DID_SYNC_CLI" -eq 1 ]; then
                mkdir -p \(qCLIShareDir) "${CLI_BACKUP_DIR}/share" || { fail_and_rollback "Failed to prepare CLI share directory."; exit 1; }
                for asset_dir in \(assetList); do
                  src_asset=\(qResourcesDir)"/${asset_dir}"
                  old_asset="${BACKUP}/Contents/Resources/${asset_dir}"
                  dst_asset=\(qCLIShareDir)"/${asset_dir}"
                  available=0; exists=0; owned=0
                  if [ -d "$src_asset" ]; then available=1; fi
                  if [ -e "$dst_asset" ] || [ -L "$dst_asset" ]; then
                    exists=1
                    if [ ! -L "$dst_asset" ] && [ -d "$old_asset" ] && diff -rq "$dst_asset" "$old_asset" >/dev/null 2>&1; then owned=1; fi
                  fi
                  case "$available$exists$owned" in
                    \(assetCases)
                  esac
                  if [ "$action" -ne 0 ]; then
                    tmp_asset=\(qCLIShareDir)"/.${asset_dir}.update.$$"
                    rm -rf "$tmp_asset" 2>/dev/null || true
                    if ! cp -R "$src_asset" "$tmp_asset"; then
                      rm -rf "$tmp_asset" 2>/dev/null || true
                      fail_and_rollback "Failed to stage CLI resource ${asset_dir}."
                      exit 1
                    fi
                    if [ "$action" -eq 2 ]; then
                      if ! mv "$dst_asset" "${CLI_BACKUP_DIR}/share/${asset_dir}"; then
                        rm -rf "$tmp_asset" 2>/dev/null || true
                        fail_and_rollback "Failed to back up CLI resource ${asset_dir}."
                        exit 1
                      fi
                      if ! mv "$tmp_asset" "$dst_asset"; then
                        rm -rf "$tmp_asset" 2>/dev/null || true
                        fail_and_rollback "Failed to install CLI resource ${asset_dir}."
                        exit 1
                      fi
                    else
                      if ! mv "$tmp_asset" "$dst_asset"; then
                        rm -rf "$tmp_asset" 2>/dev/null || true
                        fail_and_rollback "Failed to install CLI resource ${asset_dir}."
                        exit 1
                      fi
                      ADDED_ASSET_DIRS="${ADDED_ASSET_DIRS} ${asset_dir}"
                    fi
                  fi
                done
              fi
            fi
            """

            cliRollbackBlock = """
            if [ "$CLI_MODIFIED" -eq 1 ]; then
              if [ -n "$ADDED_CONFORMANCE" ]; then
                added=\(qCLIDir)"/faber-conformance"
                if [ ! -L "$added" ] && [ "$added" -ef "$ADDED_CONFORMANCE" ]; then
                  rm -f "$added" || RB_FAILED=1
                else
                  RB_FAILED=1
                fi
              fi
              for helper_name in faber faberd faber-conformance; do
                if [ -f "${CLI_BACKUP_DIR}/bin/${helper_name}" ]; then
                  if ! mv -f "${CLI_BACKUP_DIR}/bin/${helper_name}" \(qCLIDir)"/${helper_name}"; then
                    RB_FAILED=1
                  fi
                fi
              done
              for asset_dir in \(assetList); do
                dst_asset=\(qCLIShareDir)"/${asset_dir}"
                if [ -e "${CLI_BACKUP_DIR}/share/${asset_dir}" ] || [ -L "${CLI_BACKUP_DIR}/share/${asset_dir}" ]; then
                  if [ -e "$dst_asset" ] || [ -L "$dst_asset" ]; then
                    if ! rm -rf "$dst_asset"; then
                      RB_FAILED=1
                    fi
                  fi
                  if [ ! -e "$dst_asset" ] && [ ! -L "$dst_asset" ]; then
                    if ! mv "${CLI_BACKUP_DIR}/share/${asset_dir}" "$dst_asset"; then
                      RB_FAILED=1
                    fi
                  fi
                fi
              done
              for added_dir in $ADDED_ASSET_DIRS; do
                if ! rm -rf \(qCLIShareDir)"/${added_dir}"; then
                  RB_FAILED=1
                fi
              done
            fi
            """
        } else {
            cliSyncBlock = ""
            cliRollbackBlock = ""
        }

        let stagingCleanupLine = qStagingRoot.isEmpty ? ":" : "rm -rf \(qStagingRoot) 2>/dev/null || true"

        return """
        #!/bin/sh
        set -u
        UID_NUM="$(id -u)"
        DOMAIN="gui/${UID_NUM}"
        SERVICE="${DOMAIN}/"\(qDaemonLabel)
        LAUNCHCTL=\(qLaunchctl)
        OPEN_BIN=\(qOpen)
        STAGED=\(qStaged)
        TARGET=\(qTarget)
        BACKUP=\(qBackup)
        FAILED_TARGET=\(qFailedTarget)
        CLI_BACKUP_DIR=\(qCLIBackupDir)
        DAEMON_PLIST=\(qDaemonPlist)
        DAEMON_PLIST_BACKUP=\(qDaemonPlistBackup)
        DAEMON_DIR=\(qDaemonDir)
        FAILURE_LOG=\(qFailureLog)
        NEW_FABER=\(qNewFaber)
        NEW_FABERD=\(qNewFaberd)
        BOOTED_OUT=0
        SWAPPED=0
        CLI_MODIFIED=0
        ADDED_CONFORMANCE=""
        PLIST_MODIFIED=0
        ADDED_ASSET_DIRS=""
        UPDATE_COMMITTED=0
        ROLLBACK_OK=0

        record_failure() {
          mkdir -p "$DAEMON_DIR" 2>/dev/null || true
          printf '%s\\n' "$1" > "$FAILURE_LOG" 2>/dev/null || true
        }

        append_failure() {
          mkdir -p "$DAEMON_DIR" 2>/dev/null || true
          printf '%s\\n' "$1" >> "$FAILURE_LOG" 2>/dev/null || true
        }

        cleanup_staging() {
          # Preserve recovery copies if rollback failed so user files are never destroyed.
          case "$UPDATE_COMMITTED$ROLLBACK_OK" in
            \(cleanupCases)
          esac
          if [ "$action" -eq 1 ]; then
            rm -rf "$CLI_BACKUP_DIR" 2>/dev/null || true
            rm -f "$DAEMON_PLIST_BACKUP" 2>/dev/null || true
          fi
          if [ -n "$ADDED_CONFORMANCE" ]; then rm -f "$ADDED_CONFORMANCE"; fi
          \(stagingCleanupLine)
          rm -f "$0" 2>/dev/null || true
        }
        trap cleanup_staging EXIT

        rollback() {
          RB_FAILED=0
          backup=0; present=0
          if [ -e "$BACKUP" ]; then backup=1; fi
          if [ -e "$TARGET" ]; then present=1; fi
          case "$SWAPPED$backup$present" in
            \(targetCases)
          esac
          if [ "$action" -eq 3 ]; then
            RB_FAILED=1
            append_failure "Rollback cannot restore the previous app because the backup is missing."
          elif [ "$action" -ne 0 ]; then
            if [ "$action" -eq 2 ]; then
              rm -rf "$FAILED_TARGET" 2>/dev/null || true
              if ! mv "$TARGET" "$FAILED_TARGET"; then
                RB_FAILED=1
              fi
            fi
            if [ ! -e "$TARGET" ]; then
              if mv "$BACKUP" "$TARGET"; then
                rm -rf "$FAILED_TARGET" 2>/dev/null || true
              else
                RB_FAILED=1
              fi
            fi
          fi
          \(cliRollbackBlock)
          backup=0
          if [ -e "$DAEMON_PLIST_BACKUP" ]; then backup=1; fi
          case "$PLIST_MODIFIED$backup" in
            \(plistCases)
          esac
          if [ "$action" -ne 0 ]; then
            "$LAUNCHCTL" bootout "$SERVICE" 2>/dev/null || true
            if [ "$action" -eq 1 ]; then
              if ! mv -f "$DAEMON_PLIST_BACKUP" "$DAEMON_PLIST"; then
                RB_FAILED=1
              fi
            else
              rm -f "$DAEMON_PLIST" 2>/dev/null || true
            fi
          fi
          present=0
          if [ -e "$DAEMON_PLIST" ]; then present=1; fi
          case "$BOOTED_OUT$present" in
            \(agentCases)
          esac
          if [ "$action" -eq 1 ]; then
            if ! "$LAUNCHCTL" bootstrap "$DOMAIN" "$DAEMON_PLIST" 2>/dev/null; then
              RB_FAILED=1
              append_failure "Rollback failed to re-bootstrap previous faberd LaunchAgent."
            fi
            if ! "$LAUNCHCTL" kickstart -k "$SERVICE" 2>/dev/null; then
              RB_FAILED=1
              append_failure "Rollback failed to restart previous faberd LaunchAgent."
            fi
          fi
          if [ -e "$TARGET" ]; then
            "$OPEN_BIN" -n "$TARGET" 2>/dev/null || true
          fi
          if [ "$RB_FAILED" -eq 0 ]; then
            ROLLBACK_OK=1
          fi
        }

        fail_and_rollback() {
          record_failure "$1"
          rollback
        }

        # 1. Wait for parent Faber.app to terminate cleanly; abort if still running at timeout.
        WAITED=0
        while kill -0 \(parentPID) 2>/dev/null; do
          sleep 0.2
          WAITED=$((WAITED + 1))
          if [ "$WAITED" -ge \(maxIterations) ]; then
            record_failure "Update timed out waiting for Faber.app to quit."
            exit 1
          fi
        done

        # 2. Re-verify no active design jobs or runtime sessions started before bootout, failing closed on inconclusive checks.
        STATE_DB="$(dirname "$DAEMON_DIR")/state/faber.db"
        RES_DB="$(dirname "$DAEMON_DIR")/state/guest-reservations.sqlite"
        verify_idle() {
          [ ! -L "$1" ] || return 1
          [ -e "$1" ] || return 0
          [ -f "$1" ] || return 1
          PRESENT="$(/usr/bin/sqlite3 -batch -init /dev/null -readonly "$1" "$2" 2>/dev/null)" || return 1
          [ "$PRESENT" = "0" ] && return 0
          [ "$PRESENT" = "1" ] || return 1
          ACTIVE="$(/usr/bin/sqlite3 -batch -init /dev/null -readonly "$1" "$3" 2>/dev/null)" || return 1
          [ "$ACTIVE" = "0" ]
        }
        abort_busy() {
          record_failure "Aborted update before daemon restart. Active or unverifiable $1."
          "$OPEN_BIN" -n "$TARGET" 2>/dev/null || true
          exit 1
        }
        verify_idle "$STATE_DB" \(shellQuote(UpdateSafety.Check.jobs.schema)) \(shellQuote(UpdateSafety.Check.jobs.active)) || abort_busy "design jobs"
        verify_idle "$STATE_DB" \(shellQuote(UpdateSafety.Check.sessions.schema)) \(shellQuote(UpdateSafety.Check.sessions.active)) || abort_busy "sessions"
        verify_idle "$RES_DB" \(shellQuote(UpdateSafety.Check.guests.schema)) \(shellQuote(UpdateSafety.Check.guests.active)) || abort_busy "guest reservations"
        if "$LAUNCHCTL" print "$SERVICE" >/dev/null 2>&1; then
          PRE_LA_PID="$("$LAUNCHCTL" print "$SERVICE" 2>/dev/null | sed -n 's/^[[:space:]]*pid = \\([0-9][0-9]*\\).*/\\1/p' | head -n 1)"
          OLD_FABER="${TARGET}/Contents/Helpers/faber"
          if [ -n "$PRE_LA_PID" ]; then
            [ -x "$OLD_FABER" ] || abort_busy "daemon client"
            PRE_HEALTH_TMP="${DAEMON_DIR}/.pre-bootout-probe.$$"
            rm -f "$PRE_HEALTH_TMP" 2>/dev/null || true
            /usr/bin/env -u FABER_HOME -u FABER_DAEMON_DIR -u FABER_CONTROL_SOCK FABER_CONTROL_MODE=daemon "$OLD_FABER" status --json > "$PRE_HEALTH_TMP" 2>/dev/null &
            PRE_PID=$!
            PRE_WAIT=0
            PRE_TIMEOUT=0
            while kill -0 "$PRE_PID" 2>/dev/null; do
              if [ "$PRE_WAIT" -ge 15 ]; then
                kill -9 "$PRE_PID" 2>/dev/null || true
                PRE_TIMEOUT=1
                break
              fi
              sleep 0.2
              PRE_WAIT=$((PRE_WAIT + 1))
            done
            PRE_STATUS_OK=0
            if wait "$PRE_PID" 2>/dev/null && [ "$PRE_TIMEOUT" -eq 0 ]; then
              if [ "$(/usr/bin/plutil -extract sessions raw -expect array "$PRE_HEALTH_TMP" 2>/dev/null)" = "0" ] &&
                 [ "$(/usr/bin/plutil -extract daemon.sessionsCount raw -expect integer "$PRE_HEALTH_TMP" 2>/dev/null)" = "0" ] &&
                 [ "$(/usr/bin/plutil -extract sessionListAvailable raw -expect bool "$PRE_HEALTH_TMP" 2>/dev/null)" = "true" ]; then
                PRE_STATUS_OK=1
              fi
            fi
            rm -f "$PRE_HEALTH_TMP" 2>/dev/null || true
            if [ "$PRE_STATUS_OK" -ne 1 ]; then
              record_failure "Aborted update before daemon restart because active faberd sessions were detected or daemon state was inconclusive."
              "$OPEN_BIN" -n "$TARGET" 2>/dev/null || true
              exit 1
            fi
          fi
          if "$LAUNCHCTL" bootout "$SERVICE" 2>/dev/null; then
            BOOTED_OUT=1
          elif "$LAUNCHCTL" print "$SERVICE" >/dev/null 2>&1; then
            record_failure "Failed to unload existing faberd LaunchAgent before updating."
            "$OPEN_BIN" -n "$TARGET" 2>/dev/null || true
            exit 1
          else
            BOOTED_OUT=1
          fi
        fi

        # 3. Atomic same-volume bundle swap preserving a unique backup until ALL steps succeed.
        if [ -e "$BACKUP" ]; then
          fail_and_rollback "Unexpected existing backup at $BACKUP."
          exit 1
        fi
        if [ -e "$TARGET" ]; then
          if ! mv "$TARGET" "$BACKUP"; then
            fail_and_rollback "Failed to move current Faber.app to backup."
            exit 1
          fi
        fi
        if ! mv "$STAGED" "$TARGET"; then
          if [ -e "$TARGET" ]; then
            rm -rf "$FAILED_TARGET" 2>/dev/null || true
            mv "$TARGET" "$FAILED_TARGET" 2>/dev/null || true
          fi
          if [ -e "$BACKUP" ] && [ ! -e "$TARGET" ]; then
            mv "$BACKUP" "$TARGET" 2>/dev/null || true
          fi
          rm -rf "$FAILED_TARGET" 2>/dev/null || true
          fail_and_rollback "Failed to move staged Faber.app into place."
          exit 1
        fi
        SWAPPED=1

        # 4. Transactionally refresh verified standalone ~/.local/bin helper copies and ~/.local/share/faber resources.
        \(cliSyncBlock)

        # 5. Sync, bootstrap, kickstart, and verify bounded daemon.health readiness via `faber daemon status --json`.
        if [ ! -x "$NEW_FABERD" ] || [ ! -x "$NEW_FABER" ]; then
          fail_and_rollback "Updated bundle is missing executable faber or faberd helpers."
          exit 1
        fi
        mkdir -p "$DAEMON_DIR" || { fail_and_rollback "Failed to create daemon directory."; exit 1; }
        chmod 700 "$DAEMON_DIR" 2>/dev/null || true
        # One-time cleanup of legacy LaunchAgents so migrated machines never run duplicate daemons or radar jobs.
        for legacy_label in \(shellQuote(legacyDaemonLaunchAgentLabel)) \(shellQuote(legacyRadarLaunchAgentLabel)); do
          "$LAUNCHCTL" bootout "${DOMAIN}/${legacy_label}" 2>/dev/null || true
          rm -f "${DAEMON_DIR}/${legacy_label}.plist" "${HOME}/Library/LaunchAgents/${legacy_label}.plist" 2>/dev/null || true
        done
        if [ -e "$DAEMON_PLIST" ]; then
          cp "$DAEMON_PLIST" "$DAEMON_PLIST_BACKUP" || { fail_and_rollback "Failed to back up daemon LaunchAgent plist."; exit 1; }
        fi
        if ! printf '%s\\n' \(qPlistContent) > "${DAEMON_PLIST}.tmp.$$"; then
          rm -f "${DAEMON_PLIST}.tmp.$$" 2>/dev/null || true
          fail_and_rollback "Failed to write updated daemon LaunchAgent plist."
          exit 1
        fi
        if ! mv -f "${DAEMON_PLIST}.tmp.$$" "$DAEMON_PLIST"; then
          rm -f "${DAEMON_PLIST}.tmp.$$" 2>/dev/null || true
          fail_and_rollback "Failed to replace daemon LaunchAgent plist."
          exit 1
        fi
        PLIST_MODIFIED=1

        if ! "$LAUNCHCTL" bootstrap "$DOMAIN" "$DAEMON_PLIST"; then
          fail_and_rollback "launchctl bootstrap failed for updated faberd."
          exit 1
        fi
        if ! "$LAUNCHCTL" kickstart -k "$SERVICE"; then
          fail_and_rollback "launchctl kickstart failed for updated faberd."
          exit 1
        fi

        READY=0
        READY_TRY=0
        READY_START="$(date +%s)"
        HEALTH_TMP="${DAEMON_DIR}/.health-probe.$$"
        while [ "$READY_TRY" -lt \(maxReadiness) ]; do
          NOW_SEC="$(date +%s)"
          if [ $((NOW_SEC - READY_START)) -ge 8 ]; then
            break
          fi
          LA_PID="$("$LAUNCHCTL" print "$SERVICE" 2>/dev/null | sed -n 's/^[[:space:]]*pid = \\([0-9][0-9]*\\).*/\\1/p' | head -n 1)"
          rm -f "$HEALTH_TMP" 2>/dev/null || true
          /usr/bin/env -u FABER_HOME -u FABER_DAEMON_DIR -u FABER_CONTROL_SOCK FABER_CONTROL_MODE=daemon "$NEW_FABER" status --json > "$HEALTH_TMP" 2>/dev/null &
          PROBE_PID=$!
          PROBE_WAIT=0
          PROBE_TIMED_OUT=0
          while kill -0 "$PROBE_PID" 2>/dev/null; do
            if [ "$PROBE_WAIT" -ge 15 ]; then
              kill -9 "$PROBE_PID" 2>/dev/null || true
              PROBE_TIMED_OUT=1
              break
            fi
            sleep 0.2
            PROBE_WAIT=$((PROBE_WAIT + 1))
          done
          if wait "$PROBE_PID" 2>/dev/null && [ "$PROBE_TIMED_OUT" -eq 0 ]; then
            HEALTH_OUT="$(cat "$HEALTH_TMP" 2>/dev/null || true)"
            PID_OK=0
            if [ -n "$LA_PID" ]; then
              case "$HEALTH_OUT" in
                *"\\"pid\\":${LA_PID},"*|*"\\"pid\\":${LA_PID}}"*|*"\\"pid\\":${LA_PID} "*|*"\\"pid\\": ${LA_PID},"*|*"\\"pid\\": ${LA_PID}}"*|*"\\"pid\\": ${LA_PID} "*)
                  PID_OK=1
                  ;;
              esac
            fi
            if [ "$PID_OK" -eq 1 ]; then
              case "$HEALTH_OUT" in
                *'"daemonVersionMismatch":true'*|*'"daemonVersionMismatch": true'*)
                  ;;
                *'"mode":"daemon"'*|*'"mode": "daemon"'*)
                  READY=1
                  rm -f "$HEALTH_TMP" 2>/dev/null || true
                  break
                  ;;
              esac
            fi
          fi
          rm -f "$HEALTH_TMP" 2>/dev/null || true
          sleep 0.25
          READY_TRY=$((READY_TRY + 1))
        done
        if [ "$READY" -ne 1 ]; then
          fail_and_rollback "Updated faberd failed daemon.health readiness check after kickstart."
          exit 1
        fi

        # 6. Relaunch Faber.app; rollback if relaunch fails.
        if ! "$OPEN_BIN" -n "$TARGET"; then
          fail_and_rollback "Failed to relaunch updated Faber.app."
          exit 1
        fi

        # 7. All steps succeeded — commit, clear previous error log, and delete unique app backup.
        UPDATE_COMMITTED=1
        rm -f "$FAILURE_LOG" 2>/dev/null || true
        rm -rf "$BACKUP" 2>/dev/null || true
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
/// validate target -> same-volume staging -> download -> SHA-256 -> background extract DMG/ZIP -> bundle ID, version/build, non-downgrade, helpers & publisher codesign verify -> bootout faberd -> transactional swap with rollback -> sync, kickstart & daemon.health verify -> relaunch.
@MainActor
public final class FaberMacUpdateInstaller {
    public typealias ToolRunner = @Sendable (String, [String]) throws -> (exitCode: Int32, stderr: String)

    private let session: URLSession
    private let toolRunner: ToolRunner

    public init(
        session: URLSession = .shared,
        toolRunner: @escaping ToolRunner = FaberMacUpdateInstaller.runTool
    ) {
        self.session = session
        self.toolRunner = toolRunner
    }

    /// Returns `true` when `appURL` carries a verifiable Apple Developer TeamIdentifier suitable for
    /// in-place signed self-updates (ad-hoc dev builds return `false` and should fall back to the release page).
    public nonisolated static func hasVerifiablePublisherSignature(
        at appURL: URL,
        runTool: ToolRunner = FaberMacUpdateInstaller.runTool
    ) -> Bool {
        guard appURL.pathExtension.lowercased() == "app",
              FileManager.default.fileExists(atPath: appURL.path),
              let info = try? runTool("/usr/bin/codesign", ["-dvv", appURL.path]),
              info.exitCode == 0 else {
            return false
        }
        return FaberUpdateVerifier.parseTeamIdentifier(fromCodesignInfo: info.stderr) != nil
    }

    public func downloadVerifyAndStage(
        update: FaberAvailableUpdate,
        targetAppURL: URL = Bundle.main.bundleURL,
        allowInsecureHTTP: Bool = false,
        onState: @escaping @MainActor (FaberUpdateState) -> Void
    ) async throws -> (stagedAppURL: URL, stagingRootURL: URL) {
        try FaberUpdateVerifier.validateTargetBundleWritable(targetAppURL)

        guard let downloadURL = update.downloadURL else {
            throw FaberUpdateError.missingDownloadURL
        }
        let scheme = downloadURL.scheme?.lowercased()
        if !faber_flow_update_url_v1(scheme == "https", allowInsecureHTTP, scheme == "http") {
            throw FaberUpdateError.insecureDownloadURL(downloadURL.absoluteString)
        }

        onState(.downloading(progress: nil))
        let (data, response) = try await session.data(from: downloadURL)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard faber_flow_update_response_v1(status != nil, (200...299).contains(status ?? 0)) else {
            throw FaberUpdateError.invalidResponse
        }

        onState(.verifying)
        // Stage on the same volume as targetAppURL so the final mv is a true atomic rename(2).
        let stagingRoot = targetAppURL.deletingLastPathComponent()
            .appendingPathComponent(".faber-update-stage-\(UUID().uuidString)", isDirectory: true)
        var committed = false
        defer {
            if faber_flow_update_cleanup_v1(FileManager.default.fileExists(atPath: stagingRoot.path), !committed) {
                try? FileManager.default.removeItem(at: stagingRoot)
            }
        }

        let installedIdentity = Self.readInstalledVersion(of: targetAppURL)
        let runner = toolRunner

        // A malformed Info.plist value is an invalid key, never an opt-out.
        let sparkleKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey").map { $0 as? String ?? "" }
        let stagedAppURL = try await Task.detached(priority: .userInitiated) {
            try FaberUpdateVerifier.verifySparkleArchive(data: data, update: update, publicKey: sparkleKey)
            if let expectedSHA = update.sha256, !expectedSHA.isEmpty {
                try FaberUpdateVerifier.verifySHA256(data: data, expectedHex: expectedSHA)
            }

            try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

            let rawExt = downloadURL.pathExtension.lowercased()
            let archive = faber_update_archive_v1(rawExt == "dmg", rawExt == "zip",
                                                   data.count >= 4 && data.starts(with: [0x50, 0x4B]))
            let effectiveExt = archive == 2 ? "zip" : "dmg"
            let downloadedFile = stagingRoot.appendingPathComponent("update.\(effectiveExt)")
            try data.write(to: downloadedFile, options: .atomic)

            let extractedAppURL: URL
            if effectiveExt == "dmg" {
                extractedAppURL = try Self.extractAppFromDMG(downloadedFile, into: stagingRoot, runTool: runner)
            } else {
                extractedAppURL = try Self.extractAppFromZip(downloadedFile, into: stagingRoot, runTool: runner)
            }

            try FaberUpdateVerifier.verifyStagedBundleMetadata(
                stagedAppURL: extractedAppURL,
                expectedUpdate: update,
                installedVersion: installedIdentity
            )
            try Self.verifyPublisherAndCodeSignature(
                stagedAppURL: extractedAppURL,
                installedTargetURL: targetAppURL,
                runTool: runner
            )
            return extractedAppURL
        }.value

        committed = true
        onState(.readyToRestart(update))
        return (stagedAppURL, stagingRoot)
    }

    @discardableResult
    public func syncDaemonAndLaunchSwap(
        stagedAppURL: URL,
        stagingRootURL: URL? = nil,
        targetAppURL: URL = Bundle.main.bundleURL,
        daemonPlistURL: URL? = nil,
        failureLogURL: URL? = nil,
        requestAppTermination: @escaping @MainActor () -> Void
    ) throws -> Process {
        try FaberUpdateVerifier.validateTargetBundleWritable(targetAppURL)

        let resolvedDaemonPlist = daemonPlistURL
            ?? FaberRuntimeProfile.current.dataDir
                .appendingPathComponent("daemon/\(FaberUpdateVerifier.daemonLaunchAgentLabel).plist")
        let cliInstallDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin").path

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: ProcessInfo.processInfo.processIdentifier,
            stagedAppPath: stagedAppURL.path,
            targetAppPath: targetAppURL.path,
            daemonPlistPath: resolvedDaemonPlist.path,
            cliInstallDir: cliInstallDir,
            stagingRootPath: stagingRootURL?.path,
            failureLogPath: failureLogURL?.path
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
        do {
            try helper.run()
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            throw error
        }

        requestAppTermination()
        return helper
    }

    private nonisolated static func readInstalledVersion(of targetAppURL: URL) -> FaberVersionIdentity? {
        guard let bundle = Bundle(url: targetAppURL),
              let shortVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
              !shortVersion.isEmpty else {
            return nil
        }
        let build = (bundle.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init) ?? 0
        return FaberVersionIdentity(version: shortVersion, build: build)
    }

    private nonisolated static func extractAppFromZip(
        _ zipURL: URL,
        into stagingRoot: URL,
        runTool: ToolRunner
    ) throws -> URL {
        let unpackDir = stagingRoot.appendingPathComponent("unpacked", isDirectory: true)
        try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        let status = try runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, unpackDir.path])
        guard status.exitCode == 0 else {
            throw FaberUpdateError.extractionFailed(status.stderr)
        }
        guard let appURL = findAppBundle(in: unpackDir) else {
            throw FaberUpdateError.extractionFailed("No .app bundle found in archive.")
        }
        return appURL
    }

    private nonisolated static func extractAppFromDMG(
        _ dmgURL: URL,
        into stagingRoot: URL,
        runTool: ToolRunner
    ) throws -> URL {
        let mountDir = stagingRoot.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
        let attach = try runTool("/usr/bin/hdiutil", ["attach", dmgURL.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path])
        guard attach.exitCode == 0 else {
            throw FaberUpdateError.extractionFailed(attach.stderr)
        }
        let extracted = Result<URL, Error> {
            guard let mountedApp = findAppBundle(in: mountDir) else {
                throw FaberUpdateError.extractionFailed("No .app bundle found in DMG.")
            }
            let copiedApp = stagingRoot.appendingPathComponent(mountedApp.lastPathComponent, isDirectory: true)
            try FileManager.default.copyItem(at: mountedApp, to: copiedApp)
            return copiedApp
        }
        // Indexing can briefly hold the mounted volume. Never force-detach it
        // or declare the update staged while cleanup is still outstanding.
        var failure = ""
        for attempt in 0..<3 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.2 * Double(attempt)) }
            let status = try runTool("/usr/bin/hdiutil", ["detach", mountDir.path])
            let action = faber_flow_update_retry_v1(status.exitCode == 0, attempt < 2)
            if action == 1 { return try extracted.get() }
            failure = status.stderr
            if action == 0 { break }
        }
        throw FaberUpdateError.extractionFailed("Cannot detach update image. " + failure)
    }

    private nonisolated static func verifyPublisherAndCodeSignature(
        stagedAppURL: URL,
        installedTargetURL: URL,
        runTool: ToolRunner
    ) throws {
        // 1. Extract expected publisher TeamIdentifier from the currently installed Faber.app.
        let installedInfo = try runTool("/usr/bin/codesign", ["-dvv", installedTargetURL.path])
        guard installedInfo.exitCode == 0,
              let expectedTeamID = FaberUpdateVerifier.parseTeamIdentifier(fromCodesignInfo: installedInfo.stderr) else {
            throw FaberUpdateError.codeSignatureInvalid("Installed Faber.app does not carry a verifiable Apple TeamIdentifier.")
        }

        // 2. Verify deep strict signature + designated Apple Developer ID requirement matching our bundle ID & TeamIdentifier.
        let requirement = "=anchor apple generic and identifier \"\(FaberUpdateVerifier.expectedBundleIdentifier)\" and certificate leaf[subject.OU] = \"\(expectedTeamID)\""
        let verifyResult = try runTool(
            "/usr/bin/codesign",
            ["--verify", "--deep", "--strict", "-R", requirement, stagedAppURL.path]
        )
        guard verifyResult.exitCode == 0 else {
            if let stagedInfo = try? runTool("/usr/bin/codesign", ["-dvv", stagedAppURL.path]),
               let actualTeamID = FaberUpdateVerifier.parseTeamIdentifier(fromCodesignInfo: stagedInfo.stderr),
               actualTeamID != expectedTeamID {
                throw FaberUpdateError.publisherIdentityMismatch(expected: expectedTeamID, actual: actualTeamID)
            }
            throw FaberUpdateError.codeSignatureInvalid(verifyResult.stderr)
        }
    }

    private nonisolated static func findAppBundle(in directory: URL) -> URL? {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        return items.first(where: { $0.pathExtension.lowercased() == "app" })
    }

    public nonisolated static func runTool(_ executable: String, arguments: [String]) throws -> (exitCode: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        defer {
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
        }
        try process.run()
        try? stderrPipe.fileHandleForWriting.close()
        // Drain stderr BEFORE waitUntilExit so a verbose child never deadlocks on a full pipe buffer.
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, errText)
    }
}
#endif
