#if !FABER_APP_STORE
import Foundation
import FaberCore
import Testing

private actor MockFaberUpdateTransport: FaberUpdateTransport {
    private var responses: [Result<FaberUpdateHTTPResponse, Error>]
    private(set) var recordedETags: [String?] = []

    init(responses: [Result<FaberUpdateHTTPResponse, Error>]) {
        self.responses = responses
    }

    func fetch(url: URL, etag: String?) async throws -> FaberUpdateHTTPResponse {
        recordedETags.append(etag)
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

@Suite("FaberUpdateService — Semver, GitHub Releases, ETag, Badge & Daemon Sync (Decision #272)")
struct FaberUpdateServiceTests {
    @Test("Semver parses standard, v-prefixed, 2-part, and prerelease strings and orders numerically")
    func semverParsingAndOrdering() {
        #expect(FaberSemver(parsing: "0.3.4") == FaberSemver(major: 0, minor: 3, patch: 4))
        #expect(FaberSemver(parsing: "v0.10.2") == FaberSemver(major: 0, minor: 10, patch: 2))
        #expect(FaberSemver(parsing: "1.2") == FaberSemver(major: 1, minor: 2, patch: 0))
        #expect(FaberSemver(parsing: "1.2.0-beta.1+42") == FaberSemver(major: 1, minor: 2, patch: 0))
        #expect(FaberSemver(parsing: "invalid") == nil)
        #expect(FaberSemver(parsing: "1") == nil)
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

    @Test("UpdateChecker transitions idle -> available, caches ETag on 304, clears on upToDate, and handles HTTP errors")
    @MainActor
    func checkerLifecycleAndBadgeState() async {
        let newerPayload = Data(#"{"tag_name":"v0.3.5","html_url":"https://github.com/xiaolai/faber/releases/tag/v0.3.5","assets":[{"name":"Faber-0.3.5-arm64.dmg","browser_download_url":"https://github.com/xiaolai/faber/releases/download/v0.3.5/Faber-0.3.5-arm64.dmg"}]}"#.utf8)
        let currentPayload = Data(#"{"tag_name":"v0.3.4","assets":[]}"#.utf8)

        let transport = MockFaberUpdateTransport(responses: [
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: newerPayload, etag: "\"etag-35\"")),
            .success(FaberUpdateHTTPResponse(statusCode: 304, data: Data(), etag: "\"etag-35\"")),
            .success(FaberUpdateHTTPResponse(statusCode: 503, data: Data(), etag: nil)),
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: currentPayload, etag: "\"etag-34\""))
        ])

        let checker = FaberUpdateChecker(
            feedURL: FaberUpdateChecker.defaultFeedURL,
            currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8),
            transport: transport
        )

        #expect(checker.badgeState.showsBadge == false)
        #expect(checker.badgeState.dockBadgeLabel == nil)
        #expect(checker.badgeState.isTemplateTrayIcon == true)

        let first = await checker.checkForUpdates(manual: false)
        #expect(first.availableUpdate?.version == "0.3.5")
        #expect(checker.cachedETag == "\"etag-35\"")
        #expect(checker.badgeState.showsBadge == true)
        #expect(checker.badgeState.dockBadgeLabel == "●")
        #expect(checker.badgeState.trayMenuTitle == "Update to v0.3.5 & Restart…")
        #expect(checker.badgeState.isTemplateTrayIcon == false)

        // 304 Not Modified preserves available update and sends cached ETag.
        let second = await checker.checkForUpdates(manual: false)
        #expect(second.availableUpdate?.version == "0.3.5")

        // Transient 503 enters .failed while preserving previously discovered available update.
        let third = await checker.checkForUpdates(manual: false)
        if case .failed(let msg) = third {
            #expect(msg.contains("503"))
        } else {
            Issue.record("Expected .failed state on HTTP 503")
        }
        #expect(checker.badgeState.showsBadge == true)

        // Manual check bypasses ETag and clears badge when up-to-date.
        let fourth = await checker.checkForUpdates(manual: true)
        #expect(fourth == .upToDate)
        #expect(checker.badgeState.showsBadge == false)
        #expect(checker.badgeState.dockBadgeLabel == nil)
        #expect(checker.badgeState.isTemplateTrayIcon == true)

        let etags = await transport.capturedETags()
        #expect(etags == [nil, "\"etag-35\"", "\"etag-35\"", nil])
    }

    @Test("SHA-256 verifier, LaunchAgent plist XML, and atomic swap script sync faberd LaunchAgent safely")
    func verifierDaemonPlistAndSwapScript() throws {
        let sample = Data("faber-update-payload".utf8)
        let hash = FaberUpdateVerifier.sha256Hex(of: sample)
        #expect(hash.count == 64)
        try FaberUpdateVerifier.verifySHA256(data: sample, expectedHex: hash)
        #expect(throws: FaberUpdateError.self) {
            try FaberUpdateVerifier.verifySHA256(data: sample, expectedHex: "deadbeef")
        }

        let plistXML = FaberUpdateVerifier.buildDaemonLaunchAgentPlistXML(
            executablePath: "/Applications/Faber & Studio.app/Contents/Helpers/faberd"
        )
        #expect(plistXML.contains("<string>com.lixiaolai.faber.daemon</string>"))
        #expect(plistXML.contains("/Applications/Faber &amp; Studio.app/Contents/Helpers/faberd"))
        // Validate XML parses cleanly as a PropertyList.
        let parsed = try PropertyListSerialization.propertyList(
            from: Data(plistXML.utf8),
            options: [],
            format: nil
        ) as? [String: Any]
        #expect(parsed?["Label"] as? String == "com.lixiaolai.faber.daemon")
        #expect((parsed?["ProgramArguments"] as? [String]) == ["/Applications/Faber & Studio.app/Contents/Helpers/faberd"])

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 4242,
            stagedAppPath: "/tmp/staged/Faber.app",
            targetAppPath: "/Applications/Faber.app",
            daemonPlistPath: "/var/tmp/faber-test/.faber/daemon/com.lixiaolai.faber.daemon.plist",
            cliInstallDir: "/var/tmp/faber-test/.local/bin",
            stagingRootPath: "/tmp/staged"
        )
        #expect(script.contains("kill -0 4242"))
        #expect(script.contains("/bin/launchctl bootout \"$SERVICE\""))
        #expect(script.contains("'/Applications/Faber.app'"))
        #expect(script.contains("'/Applications/Faber.app/Contents/Helpers/faberd'"))
        #expect(script.contains("/bin/launchctl bootstrap \"$DOMAIN\" '/var/tmp/faber-test/.faber/daemon/com.lixiaolai.faber.daemon.plist'"))
        #expect(script.contains("/bin/launchctl kickstart -k \"$SERVICE\""))
        #expect(script.contains("/usr/bin/open -n '/Applications/Faber.app'"))
        #expect(script.contains("rm -rf '/tmp/staged'"))
    }
}
#endif
