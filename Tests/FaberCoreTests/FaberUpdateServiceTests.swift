#if !FABER_APP_STORE
import Foundation
import FaberProtocol
import SQLite3
import Synchronization
@testable import FaberCore
import Testing
#if canImport(CryptoKit)
import CryptoKit
#endif

private actor MockFaberUpdateTransport: FaberUpdateTransport {
    private var responses: [Result<FaberUpdateHTTPResponse, Error>]
    private let delayNanoseconds: UInt64
    private(set) var recordedETags: [String?] = []

    init(responses: [Result<FaberUpdateHTTPResponse, Error>], delayNanoseconds: UInt64 = 0) {
        self.responses = responses
        self.delayNanoseconds = delayNanoseconds
    }

    func fetch(url: URL, etag: String?) async throws -> FaberUpdateHTTPResponse {
        recordedETags.append(etag)
        if delayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: delayNanoseconds)
        }
        guard !responses.isEmpty else {
            throw FaberUpdateError.invalidResponse
        }
        let next = responses.removeFirst()
        return try next.get()
    }

    func capturedETags() -> [String?] {
        recordedETags
    }
}

private final class MockInstallerURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var routes: [URL: Data] = [:]

    static func register(url: URL, data: Data) {
        lock.lock()
        routes[url] = data
        lock.unlock()
    }

    static func unregister(url: URL) {
        lock.lock()
        routes.removeValue(forKey: url)
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.lock.lock()
        let data = Self.routes[url]
        Self.lock.unlock()
        guard let data else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("FaberUpdateService — Semver, GitHub Releases, ETag, Publisher Identity & Transactional Rollback (Decision #272)")
struct FaberUpdateServiceTests {
    @Test("Semver parses standard, v-prefixed, 2-part, and prerelease strings and orders numerically")
    func semverParsingAndOrdering() {
        #expect(FaberSemver(parsing: "0.3.4") == FaberSemver(major: 0, minor: 3, patch: 4))
        #expect(FaberSemver(parsing: "v0.10.2") == FaberSemver(major: 0, minor: 10, patch: 2))
        #expect(FaberSemver(parsing: "1.2") == FaberSemver(major: 1, minor: 2, patch: 0))
        #expect(FaberSemver(parsing: "1.2.0-beta.1+42") == FaberSemver(major: 1, minor: 2, patch: 0))
        #expect(FaberSemver(parsing: "invalid") == nil)
        #expect(FaberSemver(parsing: "1") == nil)
        #expect(FaberSemver(parsing: "1..2") == nil)
        #expect(FaberSemver(parsing: "1.2.") == nil)
        #expect(FaberSemver(parsing: ".1.2") == nil)
        #expect(FaberSemver(parsing: "1.2.3.4") == nil)

        let v034 = FaberSemver(parsing: "0.3.4")!
        let v0100 = FaberSemver(parsing: "0.10.0")!
        #expect(v0100 > v034)
    }

    @Test("Version identity compares semver first then monotonic build number")
    func versionIdentityComparison() {
        let current = FaberVersionIdentity(version: "0.3.4", build: 8)
        let sameBuild = FaberVersionIdentity(version: "0.3.4", build: 8)
        let newerBuild = FaberVersionIdentity(version: "0.3.4", build: 9)
        let olderBuild = FaberVersionIdentity(version: "0.3.4", build: 7)
        let newerSemver = FaberVersionIdentity(version: "0.3.5", build: 0)
        let olderSemver = FaberVersionIdentity(version: "0.3.3", build: 99)

        #expect(sameBuild.isNewer(than: current) == false)
        #expect(newerBuild.isNewer(than: current) == true)
        #expect(olderBuild.isNewer(than: current) == false)
        #expect(newerSemver.isNewer(than: current) == true)
        #expect(olderSemver.isNewer(than: current) == false)
    }

    @Test("Feed parser parses xiaolai/faber GitHub Releases API JSON, ignores draft/prerelease, and supports manifest JSON")
    func feedParserFormats() throws {
        let ghReleaseJSON = """
        {
          "tag_name": "v0.3.5",
          "body": "Red-dot update badges and 1-click Update & Restart",
          "html_url": "https://github.com/xiaolai/faber/releases/tag/v0.3.5",
          "published_at": "2026-12-18T12:00:00Z",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://github.com/xiaolai/faber/releases/download/v0.3.5/SHA256SUMS.txt"
            },
            {
              "name": "Faber-0.3.5-linux-arm64.zip",
              "browser_download_url": "https://github.com/xiaolai/faber/releases/download/v0.3.5/Faber-0.3.5-linux-arm64.zip"
            },
            {
              "name": "Faber-0.3.5-macos-x86-64.dmg",
              "browser_download_url": "https://github.com/xiaolai/faber/releases/download/v0.3.5/Faber-0.3.5-macos-x86-64.dmg"
            },
            {
              "name": "Faber-0.3.5-arm64.dmg",
              "browser_download_url": "https://github.com/xiaolai/faber/releases/download/v0.3.5/Faber-0.3.5-arm64.dmg",
              "digest": "sha256:0123456789ABCDEF"
            }
          ]
        }
        """
        let parsedGH = try FaberUpdateFeedParser.parse(data: Data(ghReleaseJSON.utf8))
        #expect(parsedGH.version == "0.3.5")
        #expect(parsedGH.displayVersion == "v0.3.5")
        #expect(parsedGH.trayMenuTitle == "Update to v0.3.5 & Restart…")
        #expect(parsedGH.downloadURL?.lastPathComponent == "Faber-0.3.5-arm64.dmg")
        #expect(parsedGH.sha256 == "0123456789abcdef")
        #expect(parsedGH.releasePageURL?.absoluteString == "https://github.com/xiaolai/faber/releases/tag/v0.3.5")

        let prereleaseJSON = """
        {
          "tag_name": "v0.4.0-rc.1",
          "prerelease": true,
          "assets": []
        }
        """
        #expect(throws: FaberUpdateError.invalidManifest) {
            _ = try FaberUpdateFeedParser.parse(data: Data(prereleaseJSON.utf8))
        }

        let manifestJSON = """
        {
          "version": "0.3.6",
          "build": 10,
          "notes": "Manifest test",
          "platforms": {
            "macos": {
              "url": "https://github.com/xiaolai/faber/releases/download/v0.3.6/Faber-0.3.6-arm64.dmg",
              "sha256": "sha256:AABBCCDD"
            }
          }
        }
        """
        let parsedManifest = try FaberUpdateFeedParser.parse(data: Data(manifestJSON.utf8))
        #expect(parsedManifest.version == "0.3.6")
        #expect(parsedManifest.build == 10)
        #expect(parsedManifest.sha256 == "aabbccdd")
    }

    @Test("UpdateChecker commits ETag only after valid parse, clears ETag when omitted, and derives Dock/Tray badge state")
    @MainActor
    func checkerLifecycleETagAndOverlapGuards() async {
        let malformedPayload = Data(#"{"not_a_release":true}"#.utf8)
        let newerPayload = Data(#"{"tag_name":"v0.3.5","html_url":"https://github.com/xiaolai/faber/releases/tag/v0.3.5","assets":[{"name":"Faber-0.3.5-arm64.dmg","browser_download_url":"https://github.com/xiaolai/faber/releases/download/v0.3.5/Faber-0.3.5-arm64.dmg"}]}"#.utf8)
        let currentPayload = Data(#"{"tag_name":"v0.3.4","assets":[]}"#.utf8)

        let transport = MockFaberUpdateTransport(responses: [
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: malformedPayload, etag: "\"bad-etag\"")),
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: newerPayload, etag: "\"etag-35\"")),
            .success(FaberUpdateHTTPResponse(statusCode: 304, data: Data(), etag: "\"etag-35\"")),
            // 200 without ETag must clear the stale ETag validator.
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: currentPayload, etag: nil)),
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: currentPayload, etag: "\"etag-34\""))
        ])

        let checker = FaberUpdateChecker(
            feedURL: FaberUpdateChecker.defaultFeedURL,
            currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8),
            transport: transport
        )

        let badResult = await checker.checkForUpdates(manual: false)
        if case .failed = badResult {
            #expect(checker.cachedETag == nil)
        } else {
            Issue.record("Expected .failed on malformed payload")
        }

        let first = await checker.checkForUpdates(manual: false)
        #expect(first.availableUpdate?.version == "0.3.5")
        #expect(checker.cachedETag == "\"etag-35\"")
        #expect(checker.badgeState.showsBadge == true)
        #expect(checker.badgeState.dockBadgeLabel == "●")
        #expect(checker.badgeState.trayMenuTitle == "Update to v0.3.5 & Restart…")
        #expect(checker.badgeState.isTemplateTrayIcon == false)

        let second = await checker.checkForUpdates(manual: false)
        #expect(second.availableUpdate?.version == "0.3.5")

        // Manual check returns 200 with no ETag -> clears cachedETag and badge.
        let third = await checker.checkForUpdates(manual: true)
        #expect(third == .upToDate)
        #expect(checker.cachedETag == nil)
        #expect(checker.badgeState.showsBadge == false)
        #expect(checker.badgeState.dockBadgeLabel == nil)
        #expect(checker.badgeState.isTemplateTrayIcon == true)

        // Subsequent background check sends nil ETag (not stale "etag-35").
        let fourth = await checker.checkForUpdates(manual: false)
        #expect(fourth == .upToDate)

        let etags = await transport.capturedETags()
        #expect(etags == [nil, nil, "\"etag-35\"", nil, nil])
    }

    @Test("Background and manual discovery use the same state machine without falling back to JSON")
    @MainActor
    func injectedDiscovery() async {
        let transport = MockFaberUpdateTransport(responses: [])
        let update = FaberAvailableUpdate(version: "0.4.1", build: 11, edSignature: "signature", archiveLength: 42)
        var calls = 0
        let checker = FaberUpdateChecker(
            currentVersion: FaberVersionIdentity(version: "0.4.0", build: 10),
            transport: transport,
            discovery: {
                calls += 1
                switch calls {
                case 1: return update
                case 2: throw FaberUpdateError.invalidManifest
                case 3: return nil
                default: return FaberAvailableUpdate(version: "0.4.0", build: 9)
                }
            }
        )
        let background = await checker.checkForUpdates(manual: false)
        #expect(background == .available(update))
        #expect(checker.badgeState.showsBadge)
        #expect(checker.lastCheckedAt != nil)
        let failed = await checker.checkForUpdates(manual: true)
        #expect(failed == .failed(FaberUpdateError.invalidManifest.localizedDescription))
        #expect(checker.availableUpdate == update)
        let noUpdate = await checker.checkForUpdates(manual: true)
        #expect(noUpdate == .upToDate)
        #expect(!checker.badgeState.showsBadge)
        let older = await checker.checkForUpdates(manual: false)
        #expect(older == .upToDate)
        #expect(calls == 4)
        #expect(checker.cachedETag == nil)
        let requests = await transport.capturedETags()
        #expect(requests.isEmpty)
    }

    #if canImport(CryptoKit)
    @Test("Sparkle requires an exact archive length and valid Ed25519 signature from the configured key")
    func verifiesSparkleArchive() throws {
        let archive = Data("archive".utf8)
        let length = Int64(archive.count)
        let signer = Curve25519.Signing.PrivateKey()
        let key = signer.publicKey.rawRepresentation.base64EncodedString()
        let signature = try signer.signature(for: archive).base64EncodedString()
        func verify(_ data: Data, _ publicKey: String?, _ signed: String?, _ size: Int64?) throws {
            let update = FaberAvailableUpdate(version: "0.4.1", edSignature: signed, archiveLength: size)
            try FaberUpdateVerifier.verifySparkleArchive(data: data, update: update, publicKey: publicKey)
        }
        try verify(archive, key, signature, length)
        try verify(archive, nil, nil, nil) // Legacy builds without Sparkle metadata.
        #expect(throws: FaberUpdateError.self) { try verify(archive, key, nil, nil) }
        #expect(throws: FaberUpdateError.self) { try verify(archive, key, nil, length) }
        #expect(throws: FaberUpdateError.self) { try verify(archive, nil, signature, length) }
        #expect(throws: FaberUpdateError.self) { try verify(archive, "", signature, length) }
        #expect(throws: FaberUpdateError.self) { try verify(archive, key, "invalid!", length) }
        #expect(throws: FaberUpdateError.self) { try verify(archive, key, signature, nil) }
        #expect(throws: FaberUpdateError.self) { try verify(archive, key, signature, 0) }
        #expect(throws: FaberUpdateError.self) { try verify(archive, key, signature, length + 1) }
        #expect(throws: FaberUpdateError.self) { try verify(Data("changed".utf8), key, signature, length) }
    }
    #endif

    @Test("A signed enclosure cannot reach archive extraction with an invalid signature even if SHA-256 matches")
    @MainActor
    func rejectsInvalidSignatureBeforeExtraction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let target = root.appendingPathComponent("Faber.app")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(string: "https://updates.example.invalid/\(UUID().uuidString)/Faber.zip")!
        let data = Data("archive".utf8)
        MockInstallerURLProtocol.register(url: url, data: data)
        defer { MockInstallerURLProtocol.unregister(url: url) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockInstallerURLProtocol.self]
        let installer = FaberMacUpdateInstaller(session: URLSession(configuration: config)) { _, _ in
            Issue.record("Extraction tool called before signature validation")
            return (1, "")
        }
        let update = FaberAvailableUpdate(
            version: "0.4.1", downloadURL: url, sha256: FaberUpdateVerifier.sha256Hex(of: data),
            edSignature: "invalid!", archiveLength: Int64(data.count)
        )
        do {
            _ = try await installer.downloadVerifyAndStage(update: update, targetAppURL: target) { _ in }
            Issue.record("Expected signature verification failure")
        } catch FaberUpdateError.codeSignatureInvalid {
            let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(entries == ["Faber.app"])
        }
    }

    @Test("In-flight check does not overwrite downloading state when installation starts concurrently")
    @MainActor
    func inFlightCheckDoesNotOverwriteDownloadingState() async {
        let payload = Data(#"{"tag_name":"v0.3.4","assets":[]}"#.utf8)
        let transport = MockFaberUpdateTransport(
            responses: [.success(FaberUpdateHTTPResponse(statusCode: 200, data: payload, etag: "\"etag\""))],
            delayNanoseconds: 120_000_000
        )
        let checker = FaberUpdateChecker(
            feedURL: FaberUpdateChecker.defaultFeedURL,
            currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8),
            transport: transport
        )
        let checkTask = Task { @MainActor in
            await checker.checkForUpdates(manual: false)
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
        let overlapped = await checker.checkForUpdates(manual: true)
        #expect(overlapped == .checking)

        checker.markState(.downloading(progress: nil))
        _ = await checkTask.value
        #expect(checker.state == .downloading(progress: nil))
    }

    @Test("Staged bundle metadata validation rejects build downgrades and missing faber or faberd helpers")
    func stagedBundleMetadataRejectsDowngradesAndMissingHelpers() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-meta-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        func makeBundle(name: String, version: String, build: String, helpers: [String]) throws -> URL {
            let app = root.appendingPathComponent(name, isDirectory: true)
            let contents = app.appendingPathComponent("Contents", isDirectory: true)
            let helpersDir = contents.appendingPathComponent("Helpers", isDirectory: true)
            try fm.createDirectory(at: helpersDir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": FaberUpdateVerifier.expectedBundleIdentifier,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": build,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            for h in helpers {
                let url = helpersDir.appendingPathComponent(h)
                try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
            return app
        }

        let installed = FaberVersionIdentity(version: "0.3.4", build: 8)
        let downgradeApp = try makeBundle(name: "Downgrade.app", version: "0.3.4", build: "7", helpers: ["faber", "faberd"])
        #expect(throws: FaberUpdateError.bundleVersionMismatch(expected: "0.3.4 (build 10)", actual: "0.3.4 (build 7)")) {
            try FaberUpdateVerifier.verifyStagedBundleMetadata(
                stagedAppURL: downgradeApp,
                expectedUpdate: FaberAvailableUpdate(version: "0.3.4", build: 10),
                installedVersion: installed
            )
        }
        #expect(throws: FaberUpdateError.bundleNotNewer(installed: "0.3.4 (build 8)", staged: "0.3.4 (build 7)")) {
            try FaberUpdateVerifier.verifyStagedBundleMetadata(
                stagedAppURL: downgradeApp,
                expectedUpdate: FaberAvailableUpdate(version: "0.3.4", build: 0),
                installedVersion: installed
            )
        }

        let missingFaberApp = try makeBundle(name: "MissingFaber.app", version: "0.3.5", build: "9", helpers: ["faberd"])
        #expect(throws: FaberUpdateError.missingDirectHelpers("Contents/Helpers/faber")) {
            try FaberUpdateVerifier.verifyStagedBundleMetadata(
                stagedAppURL: missingFaberApp,
                expectedUpdate: FaberAvailableUpdate(version: "0.3.5", build: 9),
                installedVersion: installed
            )
        }

        let validApp = try makeBundle(name: "Valid.app", version: "0.3.5", build: "9", helpers: ["faber", "faberd"])
        try FaberUpdateVerifier.verifyStagedBundleMetadata(
            stagedAppURL: validApp,
            expectedUpdate: FaberAvailableUpdate(version: "0.3.5", build: 9),
            installedVersion: installed
        )
    }

    @Test("downloadVerifyAndStage extracts real ZIP archive on destination volume, rejects unsigned bundle, and cleans up staging")
    @MainActor
    func installerDownloadExtractRejectsUnsignedAndCleansStaging() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-stage-e2e-\(UUID().uuidString)", isDirectory: true)
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let installedApp = appsDir.appendingPathComponent("Faber.app", isDirectory: true)
        let zipSourceDir = root.appendingPathComponent("ZipSource", isDirectory: true)
        let stagedApp = zipSourceDir.appendingPathComponent("Faber.app", isDirectory: true)
        let zipFile = root.appendingPathComponent("Faber-0.3.5-arm64.zip")
        defer { try? fm.removeItem(at: root) }

        func buildApp(at appURL: URL, version: String, build: String) throws {
            let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
            let helpers = contents.appendingPathComponent("Helpers", isDirectory: true)
            try fm.createDirectory(at: helpers, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": FaberUpdateVerifier.expectedBundleIdentifier,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": build,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            for helper in ["faber", "faberd"] {
                let h = helpers.appendingPathComponent(helper)
                try "#!/bin/sh\nexit 0\n".write(to: h, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.path)
            }
        }

        try buildApp(at: installedApp, version: "0.3.4", build: "8")
        try buildApp(at: stagedApp, version: "0.3.5", build: "9")

        // Create a real ZIP archive via ditto.
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", stagedApp.path, zipFile.path]
        try ditto.run()
        ditto.waitUntilExit()
        #expect(ditto.terminationStatus == 0)

        let zipData = try Data(contentsOf: zipFile)
        let zipSHA = FaberUpdateVerifier.sha256Hex(of: zipData)
        let downloadURL = URL(string: "https://updates.example.invalid/\(UUID().uuidString)/Faber-0.3.5-arm64.zip")!

        MockInstallerURLProtocol.register(url: downloadURL, data: zipData)
        defer { MockInstallerURLProtocol.unregister(url: downloadURL) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockInstallerURLProtocol.self]
        let session = URLSession(configuration: config)
        let update = FaberAvailableUpdate(
            version: "0.3.5",
            build: 9,
            downloadURL: downloadURL,
            sha256: zipSHA
        )

        // 1. Rejection path: installed bundle has TEAM_FABER1, staged bundle signed by EVIL_TEAM9.
        let rejectingInstaller = FaberMacUpdateInstaller(session: session) { exe, args in
            if exe == "/usr/bin/codesign" {
                if args.first == "-dvv", let path = args.last {
                    if path == installedApp.path {
                        return (0, "TeamIdentifier=TEAM_FABER1\n")
                    }
                    return (0, "TeamIdentifier=EVIL_TEAM9\n")
                }
                if args.first == "--verify" {
                    return (1, "code failed to satisfy specified code requirement(s)")
                }
            }
            return try FaberMacUpdateInstaller.runTool(exe, arguments: args)
        }

        var observedStates: [FaberUpdateState] = []
        do {
            _ = try await rejectingInstaller.downloadVerifyAndStage(
                update: update,
                targetAppURL: installedApp
            ) { state in
                observedStates.append(state)
            }
            Issue.record("Expected mismatched publisher team to fail verification")
        } catch let error as FaberUpdateError {
            #expect(error == .publisherIdentityMismatch(expected: "TEAM_FABER1", actual: "EVIL_TEAM9"))
        }

        #expect(observedStates == [.downloading(progress: nil), .verifying])
        let leftoversAfterReject = try fm.contentsOfDirectory(atPath: appsDir.path)
            .filter { $0.hasPrefix(".faber-update-stage-") }
        #expect(leftoversAfterReject.isEmpty)

        // 2. Acceptance path: staged bundle satisfies exact Developer ID + TeamIdentifier requirement.
        let expectedRequirement = "=anchor apple generic and identifier \"review.faber.app\" and certificate leaf[subject.OU] = \"TEAM_FABER1\""
        let acceptingInstaller = FaberMacUpdateInstaller(session: session) { exe, args in
            if exe == "/usr/bin/codesign" {
                if args.first == "-dvv" {
                    return (0, "TeamIdentifier=TEAM_FABER1\n")
                }
                if args.first == "--verify" {
                    #expect(args.contains("--deep"))
                    #expect(args.contains("--strict"))
                    #expect(args.contains(expectedRequirement))
                    return (0, "")
                }
            }
            return try FaberMacUpdateInstaller.runTool(exe, arguments: args)
        }

        var acceptedStates: [FaberUpdateState] = []
        let staged = try await acceptingInstaller.downloadVerifyAndStage(
            update: update,
            targetAppURL: installedApp
        ) { state in
            acceptedStates.append(state)
        }
        defer { try? fm.removeItem(at: staged.stagingRootURL) }
        #expect(acceptedStates == [.downloading(progress: nil), .verifying, .readyToRestart(update)])
        #expect(staged.stagingRootURL.deletingLastPathComponent().standardizedFileURL == appsDir.standardizedFileURL)
        #expect(fm.fileExists(atPath: staged.stagedAppURL.path))
    }

    @Test("downloadVerifyAndStage extracts real UDZO DMG via hdiutil attach/copy/detach and verifies publisher")
    @MainActor
    func installerDownloadExtractRealDMG() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-dmg-e2e-\(UUID().uuidString)", isDirectory: true)
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let installedApp = appsDir.appendingPathComponent("Faber.app", isDirectory: true)
        let dmgSourceDir = root.appendingPathComponent("DMGSource", isDirectory: true)
        let stagedApp = dmgSourceDir.appendingPathComponent("Faber.app", isDirectory: true)
        let dmgFile = root.appendingPathComponent("Faber-0.3.5-arm64.dmg")
        defer { try? fm.removeItem(at: root) }

        func buildApp(at appURL: URL, version: String, build: String) throws {
            let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
            let helpers = contents.appendingPathComponent("Helpers", isDirectory: true)
            try fm.createDirectory(at: helpers, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": FaberUpdateVerifier.expectedBundleIdentifier,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": build,
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            for helper in ["faber", "faberd"] {
                let h = helpers.appendingPathComponent(helper)
                try "#!/bin/sh\nexit 0\n".write(to: h, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: h.path)
            }
        }

        try buildApp(at: installedApp, version: "0.3.4", build: "8")
        try buildApp(at: stagedApp, version: "0.3.5", build: "9")

        // Create a real compressed DMG via hdiutil.
        let create = Process()
        create.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        create.arguments = ["create", "-volname", "Faber 0.3.5", "-srcfolder", dmgSourceDir.path, "-ov", "-format", "UDZO", dmgFile.path]
        create.standardOutput = FileHandle.nullDevice
        create.standardError = FileHandle.nullDevice
        try create.run()
        create.waitUntilExit()
        #expect(create.terminationStatus == 0)

        let dmgData = try Data(contentsOf: dmgFile)
        let dmgSHA = FaberUpdateVerifier.sha256Hex(of: dmgData)
        let downloadURL = URL(string: "https://updates.example.invalid/\(UUID().uuidString)/Faber-0.3.5-arm64.dmg")!

        MockInstallerURLProtocol.register(url: downloadURL, data: dmgData)
        defer { MockInstallerURLProtocol.unregister(url: downloadURL) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockInstallerURLProtocol.self]
        let session = URLSession(configuration: config)
        let update = FaberAvailableUpdate(
            version: "0.3.5",
            build: 9,
            downloadURL: downloadURL,
            sha256: dmgSHA
        )

        func hdiutilInfoContains(_ needle: String) throws -> Bool {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            proc.arguments = ["info"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            proc.waitUntilExit()
            try #require(proc.terminationStatus == 0 && !out.isEmpty)
            return out.contains(needle)
        }

        // hdiutil info may lag a successful detach. Require disappearance
        // within a bounded interval on both the success and rejection paths.
        func requireDetached(_ path: String) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while try hdiutilInfoContains(path) {
                try #require(ContinuousClock.now < deadline, "Image still listed after detach")
                try await Task.sleep(for: .milliseconds(100))
            }
        }

        // 1. Success path: real hdiutil attach -> copy -> detach; mount point must be detached afterwards.
        let detachAttempts = Mutex(0)
        let acceptingInstaller = FaberMacUpdateInstaller(session: session) { exe, args in
            if exe == "/usr/bin/hdiutil", args.first == "detach" {
                let first = detachAttempts.withLock { count in count += 1; return count == 1 }
                if first { return (1, "device busy") }
            }
            if exe == "/usr/bin/codesign" {
                if args.first == "-dvv" { return (0, "TeamIdentifier=TEAM_FABER1\n") }
                if args.first == "--verify" { return (0, "") }
            }
            return try FaberMacUpdateInstaller.runTool(exe, arguments: args)
        }
        let staged = try await acceptingInstaller.downloadVerifyAndStage(
            update: update,
            targetAppURL: installedApp
        ) { _ in }
        defer { try? fm.removeItem(at: staged.stagingRootURL) }
        #expect(fm.fileExists(atPath: staged.stagedAppURL.appendingPathComponent("Contents/Helpers/faberd").path))
        #expect(detachAttempts.withLock { $0 } >= 2)
        try await requireDetached(staged.stagingRootURL.path)

        // 2. Failure after DMG mount: mismatched publisher must still detach DMG and remove staging directory.
        let rejectingInstaller = FaberMacUpdateInstaller(session: session) { exe, args in
            if exe == "/usr/bin/codesign" {
                if args.first == "-dvv", let path = args.last {
                    return (0, path == installedApp.path ? "TeamIdentifier=TEAM_FABER1\n" : "TeamIdentifier=EVIL_TEAM9\n")
                }
                if args.first == "--verify" { return (1, "code requirement mismatch") }
            }
            return try FaberMacUpdateInstaller.runTool(exe, arguments: args)
        }
        do {
            _ = try await rejectingInstaller.downloadVerifyAndStage(
                update: update,
                targetAppURL: installedApp
            ) { _ in }
            Issue.record("Expected DMG update with wrong publisher to fail")
        } catch let error as FaberUpdateError {
            #expect(error == .publisherIdentityMismatch(expected: "TEAM_FABER1", actual: "EVIL_TEAM9"))
        }
        let leftovers = try fm.contentsOfDirectory(atPath: appsDir.path)
            .filter { $0.hasPrefix(".faber-update-stage-") && $0 != staged.stagingRootURL.lastPathComponent }
        #expect(leftovers.isEmpty)
        try await requireDetached(appsDir.path)
    }

    @Test("SHA-256 verifier, TeamIdentifier parser, LaunchAgent plist XML, and read-only bundle validation work accurately")
    func verifierTeamIDPlistAndWritableValidation() throws {
        let sample = Data("faber-update-payload".utf8)
        let hash = FaberUpdateVerifier.sha256Hex(of: sample)
        #expect(hash.count == 64)
        try FaberUpdateVerifier.verifySHA256(data: sample, expectedHex: hash)
        #expect(throws: FaberUpdateError.self) {
            try FaberUpdateVerifier.verifySHA256(data: sample, expectedHex: "deadbeef")
        }

        let validCodesign = """
        Executable=/Applications/Faber.app/Contents/MacOS/FaberApp
        Identifier=review.faber.app
        TeamIdentifier=ABC123XYZ9
        """
        #expect(FaberUpdateVerifier.parseTeamIdentifier(fromCodesignInfo: validCodesign) == "ABC123XYZ9")
        #expect(FaberUpdateVerifier.parseTeamIdentifier(fromCodesignInfo: "TeamIdentifier=not set\n") == nil)

        let plistXML = FaberUpdateVerifier.buildDaemonLaunchAgentPlistXML(
            executablePath: "/Applications/Faber & Studio.app/Contents/Helpers/faberd"
        )
        let parsed = try PropertyListSerialization.propertyList(
            from: Data(plistXML.utf8),
            options: [],
            format: nil
        ) as? [String: Any]
        #expect(parsed?["Label"] as? String == "review.faber.daemon")
        #expect((parsed?["ProgramArguments"] as? [String]) == ["/Applications/Faber & Studio.app/Contents/Helpers/faberd"])

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("faber-ro-test-\(UUID().uuidString)", isDirectory: true)
        let roDir = tempRoot.appendingPathComponent("readonly", isDirectory: true)
        let appDir = roDir.appendingPathComponent("Faber.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: roDir.path)
            try? fm.removeItem(at: tempRoot)
        }
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: roDir.path)
        #expect(throws: FaberUpdateError.readOnlyTargetBundle(appDir.path)) {
            try FaberUpdateVerifier.validateTargetBundleWritable(appDir)
        }
    }

    private func execute(_ sql: String, at url: URL) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    @Test func updateSafetyRequiresConclusiveIdleState() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let ledger = root.appendingPathComponent("ledger")
        let guest = root.appendingPathComponent("guests")
        func blocked(_ list: () throws -> JSONValue = { throw POSIXError(.ENOENT) }) -> Bool {
            UpdateSafety.blocker(ledger: ledger, reservations: guest, list: list) != nil
        }
        #expect(!blocked())
        #expect(!fm.fileExists(atPath: ledger.path))
        #expect(!fm.fileExists(atPath: guest.path))
        #expect(!blocked { .object(["sessions": .array([])]) })
        #expect(blocked { .object([:]) })
        #expect(blocked { .object(["sessions": .null]) })
        #expect(blocked { .object(["sessions": .array([.object([:])])]) })
        #expect(blocked { throw POSIXError(.ETIMEDOUT) })
        try execute("CREATE TABLE guest_reservations(state TEXT); INSERT INTO guest_reservations VALUES('reserving')", at: guest)
        #expect(blocked())
        try execute("UPDATE guest_reservations SET state='cancelled'", at: guest)
        #expect(!blocked())
        try execute("CREATE TABLE sessions(status TEXT); INSERT INTO sessions VALUES('suspended')", at: ledger)
        #expect(blocked { throw POSIXError(.ECONNREFUSED) })
        try execute("UPDATE sessions SET status='stopped'", at: ledger)
        #expect(!blocked())
        try execute("CREATE TABLE design_jobs(state TEXT); INSERT INTO design_jobs VALUES('reconciling')", at: ledger)
        #expect(blocked())
        try execute("UPDATE design_jobs SET state='succeeded'", at: ledger)
        #expect(!blocked())
        try execute("ALTER TABLE design_jobs RENAME COLUMN state TO invalid", at: ledger)
        #expect(blocked())
        try fm.removeItem(at: ledger)
        try fm.createSymbolicLink(at: ledger, withDestinationURL: guest)
        #expect(blocked())
        try fm.removeItem(at: ledger)
        try Data("corrupt".utf8).write(to: ledger)
        #expect(blocked())
    }

    @Test(arguments: ["guest", "sessions", "unavailable"])
    func updateSafetyRechecksBeforeDaemonBootout(_ reason: String) throws {
        let env = try SwapScriptTestFixture.create()
        defer { env.cleanup() }
        let state = env.rootURL.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        switch reason {
        case "guest":
            try execute("CREATE TABLE guest_reservations(state TEXT); INSERT INTO guest_reservations VALUES('running')",
                        at: state.appendingPathComponent("guest-reservations.sqlite"))
        case "sessions":
            try execute("CREATE TABLE sessions(status TEXT); INSERT INTO sessions VALUES('unverified')",
                        at: state.appendingPathComponent("faber.db"))
        default:
            let helper = env.targetAppURL.appendingPathComponent("Contents/Helpers/faber")
            let code = try String(contentsOf: helper, encoding: .utf8)
            try code.replacingOccurrences(of: "true", with: "false").write(to: helper, atomically: false, encoding: .utf8)
        }
        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999, stagedAppPath: env.stagedAppURL.path, targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path, cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path, failureLogPath: env.failureLogURL.path,
            launchctlPath: env.fakeLaunchctlURL.path, openPath: env.fakeOpenURL.path
        )
        let result = try env.runScript(script)
        #expect(result.exitCode != 0)
        let failure = try String(contentsOf: env.failureLogURL, encoding: .utf8)
        #expect(failure.contains(reason == "guest" ? "guest reservations" : "sessions"))
        let calls = try? String(contentsOf: env.launchctlLogURL, encoding: .utf8)
        #expect(calls?.contains("bootout") != true)
    }

    @Test("Conformance helper upgrades protect unmanaged copies and roll back managed ones",
          arguments: ["replace", "rollback", "wrapper"])
    func conformanceHelperUpgrade(mode: String) throws {
        let env = try SwapScriptTestFixture.create(failDaemonHealth: mode == "rollback")
        defer { env.cleanup() }
        let installed = env.cliBinDir.appendingPathComponent("faber-conformance")
        let bundled = env.targetAppURL.appendingPathComponent("Contents/Helpers/faber-conformance")
        try Data("OLD".utf8).write(to: bundled)
        let original = mode == "wrapper" ? "CUSTOM" : "OLD"
        try Data(original.utf8).write(to: installed)
        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999, stagedAppPath: env.stagedAppURL.path, targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path, cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path, failureLogPath: env.failureLogURL.path,
            backupToken: "test-conformance", parentWaitMaxIterations: 2, readinessMaxIterations: 2,
            launchctlPath: env.fakeLaunchctlURL.path, openPath: env.fakeOpenURL.path)
        let result = try env.runScript(script)
        #expect((result.exitCode == 0) == (mode == "replace"))
        let content = try String(contentsOf: installed, encoding: .utf8)
        #expect(content.contains(mode == "replace" ? "NEW_CONFORMANCE" : original))
    }

    @Test("Executable swap script updates bundle-matched CLI copies, preserves custom user wrappers, verifies daemon.health, and cleans staging")
    func executableSwapScriptHappyPathAndCLIOwnership() throws {
        let env = try SwapScriptTestFixture.create(customUserFaberWrapper: true)
        defer { env.cleanup() }

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999,
            stagedAppPath: env.stagedAppURL.path,
            targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path,
            cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path,
            failureLogPath: env.failureLogURL.path,
            backupToken: "test-happy",
            parentWaitMaxIterations: 3,
            readinessMaxIterations: 2,
            launchctlPath: env.fakeLaunchctlURL.path,
            openPath: env.fakeOpenURL.path
        )
        let result = try env.runScript(script)
        #expect(result.exitCode == 0)

        let installedMarker = try String(contentsOf: env.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8)
        #expect(installedMarker == "0.3.5")
        #expect(FileManager.default.fileExists(atPath: env.preexistingBackupURL.path))

        // User-owned custom wrapper at ~/.local/bin/faber MUST NOT be overwritten!
        let faberCLI = try String(contentsOf: env.cliBinDir.appendingPathComponent("faber"), encoding: .utf8)
        #expect(faberCLI.contains("CUSTOM_USER_WRAPPER"))

        // Bundle-matched ~/.local/bin/faberd WAS refreshed along with share/faber resources.
        let faberdCLI = try String(contentsOf: env.cliBinDir.appendingPathComponent("faberd"), encoding: .utf8)
        #expect(faberdCLI.contains("NEW_FABERD_0.3.5"))
        let helper = env.cliBinDir.appendingPathComponent("faber-conformance")
        #expect(FileManager.default.isExecutableFile(atPath: helper.path))
        #expect(try String(contentsOf: helper, encoding: .utf8).contains("NEW_CONFORMANCE"))
        let updatedSchema = try String(contentsOf: env.cliShareDir.appendingPathComponent("schemas/marker.json"), encoding: .utf8)
        #expect(updatedSchema == #"{"version":"0.3.5"}"#)

        let plistText = try String(contentsOf: env.daemonPlistURL, encoding: .utf8)
        #expect(plistText.contains("\(env.targetAppURL.path)/Contents/Helpers/faberd"))
        let launchctlLog = try String(contentsOf: env.launchctlLogURL, encoding: .utf8)
        #expect(launchctlLog.contains("bootout"))
        #expect(launchctlLog.contains("bootstrap"))
        #expect(launchctlLog.contains("kickstart -k"))
        let openLog = try String(contentsOf: env.openLogURL, encoding: .utf8)
        #expect(openLog.contains("-n \(env.targetAppURL.path)"))
        #expect(!FileManager.default.fileExists(atPath: env.failureLogURL.path))
        #expect(!FileManager.default.fileExists(atPath: env.stagingRootURL.path))
        #expect(!FileManager.default.fileExists(atPath: result.scriptURL.path))
    }

    @Test("Executable swap script aborts without modifying target bundle and logs failure when parent PID stays alive")
    func executableSwapScriptAbortsOnParentTimeout() throws {
        let env = try SwapScriptTestFixture.create()
        defer { env.cleanup() }

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: ProcessInfo.processInfo.processIdentifier,
            stagedAppPath: env.stagedAppURL.path,
            targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path,
            cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path,
            failureLogPath: env.failureLogURL.path,
            backupToken: "test-timeout",
            parentWaitMaxIterations: 2,
            readinessMaxIterations: 2,
            launchctlPath: env.fakeLaunchctlURL.path,
            openPath: env.fakeOpenURL.path
        )
        let result = try env.runScript(script)
        #expect(result.exitCode != 0)

        #expect(try String(contentsOf: env.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8) == "0.3.4")
        #expect(!FileManager.default.fileExists(atPath: env.launchctlLogURL.path))
        #expect(try String(contentsOf: env.failureLogURL, encoding: .utf8).contains("timed out"))
        #expect(!FileManager.default.fileExists(atPath: env.stagingRootURL.path))
        #expect(!FileManager.default.fileExists(atPath: result.scriptURL.path))
    }

    @Test("Rollback reports a missing app backup even when daemon and CLI recovery succeed")
    func missingBackupDuringRollback() throws {
        let env = try SwapScriptTestFixture.create(failDaemonHealth: true)
        defer { env.cleanup() }

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999,
            stagedAppPath: env.stagedAppURL.path,
            targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path,
            cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path,
            failureLogPath: env.failureLogURL.path,
            backupToken: "test-rollback-health",
            parentWaitMaxIterations: 2,
            readinessMaxIterations: 2,
            launchctlPath: env.fakeLaunchctlURL.path,
            openPath: env.fakeOpenURL.path
        )
        let interrupted = script.replacingOccurrences(of: "SWAPPED=1", with: #"SWAPPED=1; mv "$BACKUP" "$BACKUP.hidden""#)
        let result = try env.runScript(interrupted)
        #expect(result.exitCode != 0)
        #expect(try String(contentsOf: env.failureLogURL, encoding: .utf8).contains("backup is missing"))
    }

    @Test("Executable swap script rolls back bundle, CLI, newly added resource dirs, and daemon on daemon.health failure")
    func executableSwapScriptRollsBackOnDaemonHealthFailure() throws {
        let env = try SwapScriptTestFixture.create(failDaemonHealth: true)
        defer { env.cleanup() }

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999,
            stagedAppPath: env.stagedAppURL.path,
            targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path,
            cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path,
            failureLogPath: env.failureLogURL.path,
            backupToken: "test-rollback-health",
            parentWaitMaxIterations: 2,
            readinessMaxIterations: 2,
            launchctlPath: env.fakeLaunchctlURL.path,
            openPath: env.fakeOpenURL.path
        )
        let result = try env.runScript(script)
        #expect(result.exitCode != 0)

        // Bundle, CLI binaries, existing resources, and plist were ALL rolled back to 0.3.4.
        #expect(try String(contentsOf: env.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8) == "0.3.4")
        #expect(try String(contentsOf: env.cliBinDir.appendingPathComponent("faber"), encoding: .utf8).contains("OLD_FABER"))
        #expect(try String(contentsOf: env.cliBinDir.appendingPathComponent("faberd"), encoding: .utf8).contains("OLD_FABERD"))
        #expect(try String(contentsOf: env.cliShareDir.appendingPathComponent("schemas/marker.json"), encoding: .utf8) == #"{"version":"0.3.4"}"#)
        #expect(!FileManager.default.fileExists(atPath: env.cliBinDir.appendingPathComponent("faber-conformance").path))
        // Newly added `guidelines/` directory introduced by 0.3.5 MUST be removed on rollback!
        #expect(!FileManager.default.fileExists(atPath: env.cliShareDir.appendingPathComponent("guidelines").path))
        #expect(try String(contentsOf: env.daemonPlistURL, encoding: .utf8).contains("OLD_PLIST_MARKER"))
        #expect(try String(contentsOf: env.failureLogURL, encoding: .utf8).contains("daemon.health"))
        #expect(try String(contentsOf: env.openLogURL, encoding: .utf8).contains("-n \(env.targetAppURL.path)"))
        #expect(!FileManager.default.fileExists(atPath: env.stagingRootURL.path))
        #expect(!FileManager.default.fileExists(atPath: result.scriptURL.path))
    }

    @Test("Executable swap script rolls back completely on failed staged move or failed relaunch")
    func executableSwapScriptRollsBackOnFailedMoveAndFailedRelaunch() throws {
        let moveEnv = try SwapScriptTestFixture.create()
        defer { moveEnv.cleanup() }
        try FileManager.default.removeItem(at: moveEnv.stagedAppURL)

        let moveScript = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999,
            stagedAppPath: moveEnv.stagedAppURL.path,
            targetAppPath: moveEnv.targetAppURL.path,
            daemonPlistPath: moveEnv.daemonPlistURL.path,
            cliInstallDir: moveEnv.cliBinDir.path,
            stagingRootPath: moveEnv.stagingRootURL.path,
            failureLogPath: moveEnv.failureLogURL.path,
            backupToken: "test-move-fail",
            parentWaitMaxIterations: 2,
            readinessMaxIterations: 2,
            launchctlPath: moveEnv.fakeLaunchctlURL.path,
            openPath: moveEnv.fakeOpenURL.path
        )
        let moveResult = try moveEnv.runScript(moveScript)
        #expect(moveResult.exitCode != 0)
        #expect(try String(contentsOf: moveEnv.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8) == "0.3.4")
        let moveLaunchctlLog = try String(contentsOf: moveEnv.launchctlLogURL, encoding: .utf8)
        #expect(moveLaunchctlLog.contains("bootout"))
        #expect(moveLaunchctlLog.contains("bootstrap"))
        #expect(moveLaunchctlLog.contains("kickstart -k"))
        #expect(!FileManager.default.fileExists(atPath: moveEnv.stagingRootURL.path))

        let openEnv = try SwapScriptTestFixture.create(failFirstOpen: true)
        defer { openEnv.cleanup() }

        let openScript = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999,
            stagedAppPath: openEnv.stagedAppURL.path,
            targetAppPath: openEnv.targetAppURL.path,
            daemonPlistPath: openEnv.daemonPlistURL.path,
            cliInstallDir: openEnv.cliBinDir.path,
            stagingRootPath: openEnv.stagingRootURL.path,
            failureLogPath: openEnv.failureLogURL.path,
            backupToken: "test-open-fail",
            parentWaitMaxIterations: 2,
            readinessMaxIterations: 2,
            launchctlPath: openEnv.fakeLaunchctlURL.path,
            openPath: openEnv.fakeOpenURL.path
        )
        let openResult = try openEnv.runScript(openScript)
        #expect(openResult.exitCode != 0)
        #expect(try String(contentsOf: openEnv.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8) == "0.3.4")
        #expect(try String(contentsOf: openEnv.cliBinDir.appendingPathComponent("faber"), encoding: .utf8).contains("OLD_FABER"))
        #expect(try String(contentsOf: openEnv.cliShareDir.appendingPathComponent("schemas/marker.json"), encoding: .utf8) == #"{"version":"0.3.4"}"#)
        #expect(!FileManager.default.fileExists(atPath: openEnv.cliShareDir.appendingPathComponent("guidelines").path))
        #expect(try String(contentsOf: openEnv.daemonPlistURL, encoding: .utf8).contains("OLD_PLIST_MARKER"))
        #expect(!FileManager.default.fileExists(atPath: openEnv.stagingRootURL.path))
    }
}

private struct SwapScriptTestFixture {
    let rootURL: URL
    let targetAppURL: URL
    let preexistingBackupURL: URL
    let stagingRootURL: URL
    let stagedAppURL: URL
    let daemonPlistURL: URL
    let failureLogURL: URL
    let cliBinDir: URL
    let cliShareDir: URL
    let fakeLaunchctlURL: URL
    let fakeOpenURL: URL
    let launchctlLogURL: URL
    let openLogURL: URL

    static func create(
        failFirstKickstart: Bool = false,
        failFirstOpen: Bool = false,
        failDaemonHealth: Bool = false,
        customUserFaberWrapper: Bool = false
    ) throws -> SwapScriptTestFixture {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-swap-fixture-\(UUID().uuidString)", isDirectory: true)
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let targetApp = appsDir.appendingPathComponent("Faber.app", isDirectory: true)
        let preexistingBackup = appsDir.appendingPathComponent("Faber.app.faber-update-backup", isDirectory: true)
        let stagingRoot = appsDir.appendingPathComponent(".faber-update-stage-test", isDirectory: true)
        let stagedApp = stagingRoot.appendingPathComponent("Faber.app", isDirectory: true)
        let daemonDir = root.appendingPathComponent("daemon", isDirectory: true)
        let daemonPlist = daemonDir.appendingPathComponent("review.faber.daemon.plist")
        let failureLog = daemonDir.appendingPathComponent(FaberUpdateVerifier.lastUpdateErrorFilename)
        let localRoot = root.appendingPathComponent("local", isDirectory: true)
        let cliBinDir = localRoot.appendingPathComponent("bin", isDirectory: true)
        let cliShareDir = localRoot.appendingPathComponent("share/faber", isDirectory: true)
        let toolsDir = root.appendingPathComponent("tools", isDirectory: true)

        for dir in [
            targetApp.appendingPathComponent("Contents/Helpers", isDirectory: true),
            targetApp.appendingPathComponent("Contents/Resources/schemas", isDirectory: true),
            preexistingBackup,
            stagedApp.appendingPathComponent("Contents/Helpers", isDirectory: true),
            stagedApp.appendingPathComponent("Contents/Resources/schemas", isDirectory: true),
            stagedApp.appendingPathComponent("Contents/Resources/guidelines", isDirectory: true),
            daemonDir,
            cliBinDir,
            cliShareDir.appendingPathComponent("schemas", isDirectory: true),
            toolsDir,
        ] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try "0.3.4".write(to: targetApp.appendingPathComponent("VERSION_MARKER"), atomically: true, encoding: .utf8)
        try #"{"version":"0.3.4"}"#.write(
            to: targetApp.appendingPathComponent("Contents/Resources/schemas/marker.json"),
            atomically: true,
            encoding: .utf8
        )
        try "0.3.5".write(to: stagedApp.appendingPathComponent("VERSION_MARKER"), atomically: true, encoding: .utf8)

        let oldFaberScript = "#!/bin/sh\nif [ \"$1\" = \"status\" ] && [ \"$2\" = \"--json\" ]; then\n  echo '{\"mode\":\"daemon\",\"sessionListAvailable\":true,\"sessions\":[],\"daemon\":{\"sessionsCount\":0}}'\n  exit 0\nfi\necho OLD_FABER\nexit 0\n"
        let oldFaberdScript = "#!/bin/sh\necho OLD_FABERD\nexit 0\n"
        let oldTargetFaber = targetApp.appendingPathComponent("Contents/Helpers/faber")
        let oldTargetFaberd = targetApp.appendingPathComponent("Contents/Helpers/faberd")
        try oldFaberScript.write(to: oldTargetFaber, atomically: true, encoding: .utf8)
        try oldFaberdScript.write(to: oldTargetFaberd, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldTargetFaber.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldTargetFaberd.path)

        let adapter = stagedApp.appendingPathComponent("Contents/Resources/conformance/core_adapter.py")
        try fm.createDirectory(at: adapter.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: adapter)
        let conformance = stagedApp.appendingPathComponent("Contents/Helpers/faber-conformance")
        try "#!/bin/sh\necho NEW_CONFORMANCE\n".write(to: conformance, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: conformance.path)

        let stagedFaberBody = failDaemonHealth
            ? "#!/bin/sh\necho '{\"mode\":\"local\",\"daemon\":null}'\nexit 0\n"
            : "#!/bin/sh\nif [ \"$1\" = \"status\" ] && [ \"$2\" = \"--json\" ] && [ \"$FABER_CONTROL_MODE\" = \"daemon\" ]; then\n  echo '{\"mode\":\"daemon\",\"daemon\":{\"pid\":42424},\"ok\":true}'\n  exit 0\nfi\nexit 1\n"
        let stagedFaber = stagedApp.appendingPathComponent("Contents/Helpers/faber")
        let stagedFaberd = stagedApp.appendingPathComponent("Contents/Helpers/faberd")
        try stagedFaberBody.write(to: stagedFaber, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho NEW_FABERD_0.3.5\nexit 0\n".write(to: stagedFaberd, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedFaber.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedFaberd.path)
        try #"{"version":"0.3.5"}"#.write(
            to: stagedApp.appendingPathComponent("Contents/Resources/schemas/marker.json"),
            atomically: true,
            encoding: .utf8
        )
        try "NEW_GUIDELINE_0.3.5\n".write(
            to: stagedApp.appendingPathComponent("Contents/Resources/guidelines/new.yaml"),
            atomically: true,
            encoding: .utf8
        )

        let cliFaberContent = customUserFaberWrapper ? "#!/bin/sh\necho CUSTOM_USER_WRAPPER\n" : oldFaberScript
        try cliFaberContent.write(to: cliBinDir.appendingPathComponent("faber"), atomically: true, encoding: .utf8)
        try oldFaberdScript.write(to: cliBinDir.appendingPathComponent("faberd"), atomically: true, encoding: .utf8)
        try #"{"version":"0.3.4"}"#.write(
            to: cliShareDir.appendingPathComponent("schemas/marker.json"),
            atomically: true,
            encoding: .utf8
        )
        try "OLD_PLIST_MARKER\n".write(to: daemonPlist, atomically: true, encoding: .utf8)

        let launchctlLog = root.appendingPathComponent("launchctl.log")
        let openLog = root.appendingPathComponent("open.log")
        let kickstartFailFlag = root.appendingPathComponent("fail-kickstart.once")
        let openFailFlag = root.appendingPathComponent("fail-open.once")
        if failFirstKickstart {
            try "1".write(to: kickstartFailFlag, atomically: true, encoding: .utf8)
        }
        if failFirstOpen {
            try "1".write(to: openFailFlag, atomically: true, encoding: .utf8)
        }

        let fakeLaunchctl = toolsDir.appendingPathComponent("launchctl")
        let fakeOpen = toolsDir.appendingPathComponent("open")

        let launchctlScript = """
        #!/bin/sh
        echo "$@" >> '\(launchctlLog.path)'
        if [ "$1" = "print" ]; then
          echo "    pid = 42424"
          exit 0
        fi
        if [ "$1" = "kickstart" ] && [ -f '\(kickstartFailFlag.path)' ]; then
          rm -f '\(kickstartFailFlag.path)'
          exit 1
        fi
        exit 0
        """
        let openScript = """
        #!/bin/sh
        echo "$@" >> '\(openLog.path)'
        if [ -f '\(openFailFlag.path)' ]; then
          rm -f '\(openFailFlag.path)'
          exit 1
        fi
        exit 0
        """
        try launchctlScript.write(to: fakeLaunchctl, atomically: true, encoding: .utf8)
        try openScript.write(to: fakeOpen, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeLaunchctl.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeOpen.path)

        return SwapScriptTestFixture(
            rootURL: root,
            targetAppURL: targetApp,
            preexistingBackupURL: preexistingBackup,
            stagingRootURL: stagingRoot,
            stagedAppURL: stagedApp,
            daemonPlistURL: daemonPlist,
            failureLogURL: failureLog,
            cliBinDir: cliBinDir,
            cliShareDir: cliShareDir,
            fakeLaunchctlURL: fakeLaunchctl,
            fakeOpenURL: fakeOpen,
            launchctlLogURL: launchctlLog,
            openLogURL: openLog
        )
    }

    func runScript(_ script: String) throws -> (exitCode: Int32, stderr: String, scriptURL: URL) {
        let scriptURL = rootURL.appendingPathComponent("swap-\(UUID().uuidString).sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [scriptURL.path]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: errData, encoding: .utf8) ?? "", scriptURL)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
#endif
