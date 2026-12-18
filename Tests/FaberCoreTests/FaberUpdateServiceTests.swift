#if !FABER_APP_STORE
import Foundation
import FaberCore
import Testing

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

@Suite("FaberUpdateService — Semver, GitHub Releases, ETag, Publisher Identity & Rollback Swap (Decision #272)")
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

    @Test("UpdateChecker commits ETag only after valid parse, guards overlapping checks, and derives Dock/Tray badge state")
    @MainActor
    func checkerLifecycleETagAndOverlapGuards() async {
        let malformedPayload = Data(#"{"not_a_release":true}"#.utf8)
        let newerPayload = Data(#"{"tag_name":"v0.3.5","html_url":"https://github.com/xiaolai/faber/releases/tag/v0.3.5","assets":[{"name":"Faber-0.3.5-arm64.dmg","browser_download_url":"https://github.com/xiaolai/faber/releases/download/v0.3.5/Faber-0.3.5-arm64.dmg"}]}"#.utf8)
        let currentPayload = Data(#"{"tag_name":"v0.3.4","assets":[]}"#.utf8)

        let transport = MockFaberUpdateTransport(responses: [
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: malformedPayload, etag: "\"bad-etag\"")),
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: newerPayload, etag: "\"etag-35\"")),
            .success(FaberUpdateHTTPResponse(statusCode: 304, data: Data(), etag: "\"etag-35\"")),
            .success(FaberUpdateHTTPResponse(statusCode: 200, data: currentPayload, etag: "\"etag-34\""))
        ])

        let checker = FaberUpdateChecker(
            feedURL: FaberUpdateChecker.defaultFeedURL,
            currentVersion: FaberVersionIdentity(version: "0.3.4", build: 8),
            transport: transport
        )

        // Malformed payload must NOT commit cachedETag.
        let badResult = await checker.checkForUpdates(manual: false)
        if case .failed = badResult {
            #expect(checker.cachedETag == nil)
        } else {
            Issue.record("Expected .failed on malformed payload")
        }

        // Next check sends nil ETag (not "bad-etag") and discovers v0.3.5.
        let first = await checker.checkForUpdates(manual: false)
        #expect(first.availableUpdate?.version == "0.3.5")
        #expect(checker.cachedETag == "\"etag-35\"")
        #expect(checker.badgeState.showsBadge == true)
        #expect(checker.badgeState.dockBadgeLabel == "●")
        #expect(checker.badgeState.trayMenuTitle == "Update to v0.3.5 & Restart…")
        #expect(checker.badgeState.isTemplateTrayIcon == false)

        // 304 preserves available update and sends cached ETag.
        let second = await checker.checkForUpdates(manual: false)
        #expect(second.availableUpdate?.version == "0.3.5")

        // Manual check bypasses ETag and clears badge when up-to-date.
        let third = await checker.checkForUpdates(manual: true)
        #expect(third == .upToDate)
        #expect(checker.badgeState.showsBadge == false)
        #expect(checker.badgeState.dockBadgeLabel == nil)
        #expect(checker.badgeState.isTemplateTrayIcon == true)

        let etags = await transport.capturedETags()
        #expect(etags == [nil, nil, "\"etag-35\"", nil])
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
        // Overlapping check while already .checking is ignored.
        let overlapped = await checker.checkForUpdates(manual: true)
        #expect(overlapped == .checking)

        // Installation transitions state to .downloading; the late check response must not overwrite it.
        checker.markState(.downloading(progress: nil))
        _ = await checkTask.value
        #expect(checker.state == .downloading(progress: nil))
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
        Identifier=com.lixiaolai.faber.macOS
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
        #expect(parsed?["Label"] as? String == "com.lixiaolai.faber.daemon")
        #expect((parsed?["ProgramArguments"] as? [String]) == ["/Applications/Faber & Studio.app/Contents/Helpers/faberd"])

        // Read-only parent directory must fail validation BEFORE app termination.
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

    @Test("Executable swap script performs atomic swap, CLI/resource sync, LaunchAgent sync, and preserves pre-existing backups")
    func executableSwapScriptHappyPath() throws {
        let env = try SwapScriptTestFixture.create()
        defer { env.cleanup() }

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999, // Non-existent PID exits wait loop immediately.
            stagedAppPath: env.stagedAppURL.path,
            targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path,
            cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path,
            backupToken: "test-happy",
            parentWaitMaxIterations: 3,
            launchctlPath: env.fakeLaunchctlURL.path,
            openPath: env.fakeOpenURL.path
        )
        let result = try env.runScript(script)
        #expect(result.exitCode == 0)

        // New bundle is in place.
        let installedMarker = try String(contentsOf: env.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8)
        #expect(installedMarker == "0.3.5")

        // Pre-existing .faber-update-backup directory was NOT deleted.
        #expect(FileManager.default.fileExists(atPath: env.preexistingBackupURL.path))

        // Standalone CLI binaries and share/faber resources were both refreshed.
        let updatedCLI = try String(contentsOf: env.cliBinDir.appendingPathComponent("faber"), encoding: .utf8)
        #expect(updatedCLI.contains("NEW_FABER_0.3.5"))
        let updatedSchema = try String(contentsOf: env.cliShareDir.appendingPathComponent("schemas/marker.json"), encoding: .utf8)
        #expect(updatedSchema == #"{"version":"0.3.5"}"#)

        // LaunchAgent plist points to the new bundled faberd and launchctl sequence ran cleanly.
        let plistText = try String(contentsOf: env.daemonPlistURL, encoding: .utf8)
        #expect(plistText.contains("\(env.targetAppURL.path)/Contents/Helpers/faberd"))
        let launchctlLog = try String(contentsOf: env.launchctlLogURL, encoding: .utf8)
        #expect(launchctlLog.contains("bootout"))
        #expect(launchctlLog.contains("bootstrap"))
        #expect(launchctlLog.contains("kickstart -k"))
        let openLog = try String(contentsOf: env.openLogURL, encoding: .utf8)
        #expect(openLog.contains("-n \(env.targetAppURL.path)"))
        #expect(!FileManager.default.fileExists(atPath: env.stagingRootURL.path))
    }

    @Test("Executable swap script aborts without modifying target bundle when parent PID does not exit")
    func executableSwapScriptAbortsOnParentTimeout() throws {
        let env = try SwapScriptTestFixture.create()
        defer { env.cleanup() }

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: ProcessInfo.processInfo.processIdentifier, // Still running!
            stagedAppPath: env.stagedAppURL.path,
            targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path,
            cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path,
            backupToken: "test-timeout",
            parentWaitMaxIterations: 2,
            launchctlPath: env.fakeLaunchctlURL.path,
            openPath: env.fakeOpenURL.path
        )
        let result = try env.runScript(script)
        #expect(result.exitCode != 0)

        // Original bundle and plist are completely untouched.
        let installedMarker = try String(contentsOf: env.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8)
        #expect(installedMarker == "0.3.4")
        #expect(!FileManager.default.fileExists(atPath: env.launchctlLogURL.path))
    }

    @Test("Executable swap script rolls back target bundle and daemon plist when launchctl kickstart fails")
    func executableSwapScriptRollsBackOnKickstartFailure() throws {
        let env = try SwapScriptTestFixture.create(failKickstart: true)
        defer { env.cleanup() }

        let script = FaberUpdateVerifier.buildAtomicSwapScript(
            parentPID: 999_999,
            stagedAppPath: env.stagedAppURL.path,
            targetAppPath: env.targetAppURL.path,
            daemonPlistPath: env.daemonPlistURL.path,
            cliInstallDir: env.cliBinDir.path,
            stagingRootPath: env.stagingRootURL.path,
            backupToken: "test-rollback",
            parentWaitMaxIterations: 2,
            launchctlPath: env.fakeLaunchctlURL.path,
            openPath: env.fakeOpenURL.path
        )
        let result = try env.runScript(script)
        #expect(result.exitCode != 0)

        // Bundle and plist were rolled back to v0.3.4 and original app was relaunched.
        let installedMarker = try String(contentsOf: env.targetAppURL.appendingPathComponent("VERSION_MARKER"), encoding: .utf8)
        #expect(installedMarker == "0.3.4")
        let plistText = try String(contentsOf: env.daemonPlistURL, encoding: .utf8)
        #expect(plistText.contains("OLD_PLIST_MARKER"))
        let openLog = try String(contentsOf: env.openLogURL, encoding: .utf8)
        #expect(openLog.contains("-n \(env.targetAppURL.path)"))
    }
}

private struct SwapScriptTestFixture {
    let rootURL: URL
    let targetAppURL: URL
    let preexistingBackupURL: URL
    let stagingRootURL: URL
    let stagedAppURL: URL
    let daemonPlistURL: URL
    let cliBinDir: URL
    let cliShareDir: URL
    let fakeLaunchctlURL: URL
    let fakeOpenURL: URL
    let launchctlLogURL: URL
    let openLogURL: URL

    static func create(failKickstart: Bool = false) throws -> SwapScriptTestFixture {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("faber-swap-fixture-\(UUID().uuidString)", isDirectory: true)
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let targetApp = appsDir.appendingPathComponent("Faber.app", isDirectory: true)
        let preexistingBackup = appsDir.appendingPathComponent("Faber.app.faber-update-backup", isDirectory: true)
        let stagingRoot = root.appendingPathComponent("staging", isDirectory: true)
        let stagedApp = stagingRoot.appendingPathComponent("Faber.app", isDirectory: true)
        let daemonDir = root.appendingPathComponent("daemon", isDirectory: true)
        let daemonPlist = daemonDir.appendingPathComponent("com.lixiaolai.faber.daemon.plist")
        let localRoot = root.appendingPathComponent("local", isDirectory: true)
        let cliBinDir = localRoot.appendingPathComponent("bin", isDirectory: true)
        let cliShareDir = localRoot.appendingPathComponent("share/faber", isDirectory: true)
        let toolsDir = root.appendingPathComponent("tools", isDirectory: true)

        for dir in [
            targetApp.appendingPathComponent("Contents/Helpers", isDirectory: true),
            preexistingBackup,
            stagedApp.appendingPathComponent("Contents/Helpers", isDirectory: true),
            stagedApp.appendingPathComponent("Contents/Resources/schemas", isDirectory: true),
            daemonDir,
            cliBinDir,
            cliShareDir.appendingPathComponent("schemas", isDirectory: true),
            toolsDir,
        ] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        try "0.3.4".write(to: targetApp.appendingPathComponent("VERSION_MARKER"), atomically: true, encoding: .utf8)
        try "0.3.5".write(to: stagedApp.appendingPathComponent("VERSION_MARKER"), atomically: true, encoding: .utf8)

        let stagedFaber = stagedApp.appendingPathComponent("Contents/Helpers/faber")
        let stagedFaberd = stagedApp.appendingPathComponent("Contents/Helpers/faberd")
        try "#!/bin/sh\necho NEW_FABER_0.3.5\n".write(to: stagedFaber, atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho NEW_FABERD_0.3.5\n".write(to: stagedFaberd, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedFaber.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stagedFaberd.path)
        try #"{"version":"0.3.5"}"#.write(
            to: stagedApp.appendingPathComponent("Contents/Resources/schemas/marker.json"),
            atomically: true,
            encoding: .utf8
        )

        try "#!/bin/sh\necho OLD_FABER\n".write(to: cliBinDir.appendingPathComponent("faber"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\necho OLD_FABERD\n".write(to: cliBinDir.appendingPathComponent("faberd"), atomically: true, encoding: .utf8)
        try #"{"version":"0.3.4"}"#.write(
            to: cliShareDir.appendingPathComponent("schemas/marker.json"),
            atomically: true,
            encoding: .utf8
        )
        try "OLD_PLIST_MARKER\n".write(to: daemonPlist, atomically: true, encoding: .utf8)

        let launchctlLog = root.appendingPathComponent("launchctl.log")
        let openLog = root.appendingPathComponent("open.log")
        let fakeLaunchctl = toolsDir.appendingPathComponent("launchctl")
        let fakeOpen = toolsDir.appendingPathComponent("open")

        let launchctlScript = """
        #!/bin/sh
        echo "$@" >> '\(launchctlLog.path)'
        if [ "$1" = "print" ]; then
          exit 0
        fi
        if [ "$1" = "kickstart" ] && [ "\(failKickstart ? "1" : "0")" = "1" ]; then
          exit 1
        fi
        exit 0
        """
        let openScript = """
        #!/bin/sh
        echo "$@" >> '\(openLog.path)'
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
            cliBinDir: cliBinDir,
            cliShareDir: cliShareDir,
            fakeLaunchctlURL: fakeLaunchctl,
            fakeOpenURL: fakeOpen,
            launchctlLogURL: launchctlLog,
            openLogURL: openLog
        )
    }

    func runScript(_ script: String) throws -> (exitCode: Int32, stderr: String) {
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
        return (process.terminationStatus, String(data: errData, encoding: .utf8) ?? "")
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: rootURL)
    }
}
#endif
