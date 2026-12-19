#if !FABER_APP_STORE
import FaberRuntime
import Foundation
import Testing

@Suite("Faber v3 CLI Integration Tests (routes & live)")
struct FaberV3CLIIntegrationTests {
    private struct CLIResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static var packageRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func cliExecutableURL() throws -> URL {
        try currentBuildCLI()
    }

    private func runCLI(
        _ arguments: [String],
        extraEnvironment: [String: String] = [:],
        currentDirectoryURL: URL? = nil
    ) throws -> CLIResult {
        let executable = try cliExecutableURL()
        let autoTmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-v3cli-iso-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: autoTmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: autoTmp) }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectoryURL ?? Self.packageRootURL

        var env = ProcessInfo.processInfo.environment
        env["FABER_LIVE_SESSIONS_PATH"] = extraEnvironment["FABER_LIVE_SESSIONS_PATH"] ?? autoTmp.appendingPathComponent("sessions.json").path
        env["FABER_LIVE_WALL_STATE_PATH"] = extraEnvironment["FABER_LIVE_WALL_STATE_PATH"] ?? autoTmp.appendingPathComponent("live-wall-state.json").path
        env["FABER_RUNNERS_CONFIG_PATH"] = extraEnvironment["FABER_RUNNERS_CONFIG_PATH"] ?? autoTmp.appendingPathComponent("runners.json").path
        env["FABER_VM_ROOT"] = extraEnvironment["FABER_VM_ROOT"] ?? autoTmp.appendingPathComponent("vms", isDirectory: true).path
        for (k, v) in extraEnvironment {
            env[k] = v
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return CLIResult(
            exitCode: process.terminationStatus,
            stdout: String(data: stdoutBox.data, encoding: .utf8) ?? "",
            stderr: String(data: stderrBox.data, encoding: .utf8) ?? ""
        )
    }

    @Test("faber routes init, list, and validate --json end-to-end")
    func routesInitListValidate() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-routes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // 1. init
        let initRes = try runCLI(["routes", "init", "--repo", tmp.path, "--app", "Gravitas", "--json"])
        #expect(initRes.exitCode == 0, "stderr: \(initRes.stderr)")
        let initObj = try JSONSerialization.jsonObject(with: Data(initRes.stdout.utf8)) as? [String: Any]
        #expect(initObj?["app"] as? String == "Gravitas")
        #expect(initObj?["deepLinkScheme"] as? String == "gravitas")

        // 2. list
        let listRes = try runCLI(["routes", "list", "--repo", tmp.path, "--json"])
        #expect(listRes.exitCode == 0)
        let listObj = try JSONSerialization.jsonObject(with: Data(listRes.stdout.utf8)) as? [String: Any]
        #expect(listObj?["routeCount"] as? Int == 3)

        // 3. validate (PASS)
        let valPass = try runCLI(["routes", "validate", "--repo", tmp.path, "--json"])
        #expect(valPass.exitCode == 0)
        let decodedPass = try JSONDecoder().decode(RouteValidationResult.self, from: Data(valPass.stdout.utf8))
        #expect(decodedPass.valid)

        // 4. Corrupt manifest -> validate (FAIL, exit 1, valid JSON)
        let badManifest = RouteManifest(
            version: "1.0",
            app: "Gravitas",
            deepLinkScheme: "gravitas",
            routes: [
                RouteDefinition(id: "dup", title: "A", group: "G", deepLink: "gravitas://a", fixtures: [], platforms: [.web]),
                RouteDefinition(id: "dup", title: "B", group: "G", deepLink: "gravitas://b", fixtures: [], platforms: [.web]),
            ],
            flows: []
        )
        try badManifest.save(to: RouteManifest.manifestURL(inRepo: tmp))

        let valFail = try runCLI(["routes", "validate", "--repo", tmp.path, "--json"])
        #expect(valFail.exitCode == 1)
        let decodedFail = try JSONDecoder().decode(RouteValidationResult.self, from: Data(valFail.stdout.utf8))
        #expect(!decodedFail.valid)
        #expect(decodedFail.errorCount >= 3)
    }

    @Test("faber live status --json reports all 7 platforms deterministically")
    func liveStatusJSON() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-status-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let res = try runCLI(
            ["live", "status", "--json"],
            extraEnvironment: [
                "FABER_LIVE_SESSIONS_PATH": tmp.appendingPathComponent("sessions.json").path,
                "FABER_LIVE_WALL_STATE_PATH": tmp.appendingPathComponent("live-wall-state.json").path,
            ]
        )
        #expect(res.exitCode == 0, "stderr: \(res.stderr)")
        let report = try JSONDecoder().decode(LiveStatusReport.self, from: Data(res.stdout.utf8))
        #expect(report.host == "local")
        #expect(report.scope == "capabilityInventory")
        #expect(report.verified == false)
        #expect(report.capabilities.count == 7)
        let platforms = Set(report.capabilities.map(\.platform))
        #expect(platforms == Set(LivePlatform.allCases))
        let implemented = Set(report.capabilities.filter(\.implemented).map(\.platform))
        #expect(implemented == Set(LivePlatform.allCases))
    }

    @Test("faber routes validate passes 100% on examples/gravitas.routes.json")
    func routesValidateGravitasExample() throws {
        let examplePath = Self.packageRootURL.appendingPathComponent("examples/gravitas.routes.json").path
        let res = try runCLI(["routes", "validate", "--repo", examplePath, "--json"])
        #expect(res.exitCode == 0, "stderr: \(res.stderr)")
        let decoded = try JSONDecoder().decode(RouteValidationResult.self, from: Data(res.stdout.utf8))
        #expect(decoded.valid)
        #expect(decoded.routeCount == 12)
        #expect(decoded.flowCount == 4)
        #expect(decoded.errorCount == 0)
    }

    @Test("faber live status rejects malicious --host with non-zero exit and JSON error")
    func liveStatusRejectsMaliciousHost() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-badhost-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let res = try runCLI(
            ["live", "status", "--host", ";rm -rf /", "--json"],
            extraEnvironment: [
                "FABER_LIVE_SESSIONS_PATH": tmp.appendingPathComponent("sessions.json").path,
                "FABER_LIVE_WALL_STATE_PATH": tmp.appendingPathComponent("live-wall-state.json").path,
            ]
        )
        #expect(res.exitCode != 0)
        let obj = try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any]
        #expect(obj?["ok"] as? Bool == false)
    }

    @Test("faber live start on Tier 3 platform without local emulator returns structured JSON error")
    func liveStartMissingBinaryError() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-winerr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let res = try runCLI(
            ["live", "start", "--platform", "windows", "--host", "nonexistent.invalid", "--json"],
            extraEnvironment: [
                "FABER_LIVE_SESSIONS_PATH": tmp.appendingPathComponent("sessions.json").path,
                "FABER_LIVE_WALL_STATE_PATH": tmp.appendingPathComponent("live-wall-state.json").path,
            ]
        )
        #expect(res.exitCode != 0)
        let obj = try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any]
        #expect(obj?["ok"] as? Bool == false)
    }

    @Test("faber live open writes shared Live Wall workspace state cleanly without touching ~/.faber")
    func liveOpenWritesSharedWorkspaceState() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-open-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let repoDir = tmp.appendingPathComponent("demo-app", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let manifest = RouteManifest.starter(app: "DemoApp", deepLinkScheme: "demoapp")
        try manifest.save(to: RouteManifest.manifestURL(inRepo: repoDir))

        let sessionsPath = tmp.appendingPathComponent("sessions.json").path
        let wallStatePath = tmp.appendingPathComponent("live-wall-state.json").path

        let res = try runCLI(
            [
                "live", "open",
                "--repo", repoDir.path,
                "--web-base-url", "https://app.mochie.cn",
                "--bundle-id", "im.mochie.app",
                "--route", "home",
                "--platforms", "web,windows",
                "--json",
            ],
            extraEnvironment: [
                "FABER_LIVE_SESSIONS_PATH": sessionsPath,
                "FABER_LIVE_WALL_STATE_PATH": wallStatePath,
            ]
        )
        #expect(res.exitCode == 0, "stderr: \(res.stderr)")
        let receipt = try JSONDecoder().decode(LiveOpenWorkspaceReceipt.self, from: Data(res.stdout.utf8))
        #expect(receipt.ok == true)
        #expect(receipt.app == "DemoApp")
        #expect(receipt.webBaseURL == "https://app.mochie.cn")
        #expect(receipt.targetBundleId == "im.mochie.app")
        #expect(receipt.platforms == [.web, .windows])

        let savedData = try Data(contentsOf: URL(fileURLWithPath: wallStatePath))
        let savedState = try JSONDecoder().decode(LiveWallState.self, from: savedData)
        #expect(savedState.repoPath == repoDir.standardizedFileURL.path)
        #expect(savedState.webBaseURL == "https://app.mochie.cn")
        #expect(savedState.targetBundleId == "im.mochie.app")
        #expect(savedState.selectedRouteId == "home")
        #expect(savedState.activePlatforms == [.web, .windows])
    }

    @Test("Direct JSON manifests survive CLI reopen and same-folder switching")
    func liveOpenPreservesDirectManifest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let env = ["FABER_LIVE_SESSIONS_PATH": root.appendingPathComponent("sessions.json").path,
                   "FABER_LIVE_WALL_STATE_PATH": root.appendingPathComponent("wall.json").path]
        let direct = root.appendingPathComponent("custom.routes.json")
        try RouteManifest.starter(app: "Custom", deepLinkScheme: "custom").save(to: direct)
        try RouteManifest.starter(app: "Default", deepLinkScheme: "ordinary").save(to: RouteManifest.manifestURL(inRepo: root))
        for (args, title) in [(["--repo", direct.path], "Custom"), ([], "Custom"),
                              (["--repo", root.path], "Default"), ([], "Default")] {
            let result = try runCLI(["live", "open"] + args + ["--json"], extraEnvironment: env)
            #expect(result.exitCode == 0, "stderr: \(result.stderr)")
            let receipt = try JSONDecoder().decode(LiveOpenWorkspaceReceipt.self, from: Data(result.stdout.utf8))
            #expect(receipt.app == title)
            #expect(receipt.repoPath == root.standardizedFileURL.path)
            #expect(receipt.manifestPath == (title == "Custom" ? direct.path : RouteManifest.manifestURL(inRepo: root).path))
        }
    }

    @Test("Corrupt Live Wall state fails CLI reads and survives every attempted edit")
    func corruptLiveWallState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("wall.json")
        let export = root.appendingPathComponent("pins.json")
        let env = ["FABER_LIVE_WALL_STATE_PATH": file.path,
                   "FABER_LIVE_SESSIONS_PATH": root.appendingPathComponent("sessions.json").path]
        let bytes = Data("{".utf8)
        try bytes.write(to: file)
        for command in [["state"], ["status", "--no-probe"], ["errors"], ["errors", "--clear"],
                        ["pins", "list"], ["pins", "export", "--out", export.path]] {
            let result = try runCLI(["live"] + command + ["--json"], extraEnvironment: env)
            #expect(result.exitCode != 0)
            let envelope = try #require(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
            let report = envelope["liveErrors"] as? [String: Any] ?? envelope
            #expect(report["ok"] as? Bool == false)
            #expect((report["readError"] as? String)?.contains("preserved") == true)
            #expect(try Data(contentsOf: file) == bytes)
        }
        #expect(!FileManager.default.fileExists(atPath: export.path))
        let clear = try runCLI(["live", "pins", "clear", "--json"], extraEnvironment: env)
        #expect(clear.exitCode != 0)
        #expect(try Data(contentsOf: file) == bytes)
        let store = LiveWallStateStore(fileURL: file)
        let future = try JSONEncoder().encode(LiveWallState(schemaVersion: "999.0"))
        try future.write(to: file)
        #expect(throws: (any Error).self) { try store.update { $0.repoPath = nil } }
        #expect(throws: (any Error).self) { try store.save(LiveWallState()) }
        #expect(try Data(contentsOf: file) == future)
    }

    @Test("faber live state and live errors inspect legacy/current error state locally and embed liveErrors in live status --json")
    func liveStateAndErrorsCLI() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-errors-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let sessionsPath = tmp.appendingPathComponent("sessions.json").path
        let wallStatePath = tmp.appendingPathComponent("live-wall-state.json").path
        let env = [
            "FABER_LIVE_SESSIONS_PATH": sessionsPath,
            "FABER_LIVE_WALL_STATE_PATH": wallStatePath,
        ]

        // 1. Missing state file still succeeds cleanly with empty error report.
        let emptyStateRes = try runCLI(["live", "state", "--json"], extraEnvironment: env)
        #expect(emptyStateRes.exitCode == 0, "stderr: \(emptyStateRes.stderr)")
        let emptyStateReport = try JSONDecoder().decode(LiveWallStateReport.self, from: Data(emptyStateRes.stdout.utf8))
        #expect(emptyStateReport.ok == true)
        #expect(emptyStateReport.exists == false)
        #expect(emptyStateReport.activeErrorCount == 0)

        let emptyErrorsRes = try runCLI(["live", "errors", "--json"], extraEnvironment: env)
        #expect(emptyErrorsRes.exitCode == 0, "stderr: \(emptyErrorsRes.stderr)")
        let emptyErrorsReport = try JSONDecoder().decode(LiveWallErrorsReport.self, from: Data(emptyErrorsRes.stdout.utf8))
        #expect(emptyErrorsReport.ok == true)
        #expect(emptyErrorsReport.activeErrorCount == 0)
        #expect(emptyErrorsReport.platformErrors.isEmpty)

        // 2. Write a legacy-schema live-wall-state.json (without lastBannerError / errorHistory keys) matching real failure shape.
        let legacyJSON: [String: Any] = [
            "schemaVersion": "1.0",
            "updatedAt": "2026-12-16T08:41:45Z",
            "repoPath": tmp.path,
            "selectedRouteId": "auth",
            "activePlatforms": ["linux", "macos", "web"],
            "lastErrorMessage": "[linux] sh: 1: exec: grim: not found",
            "capturedFrames": [
                "linux": [
                    "platform": "linux",
                    "path": "",
                    "routeId": "auth",
                    "bytes": 0,
                    "capturedAt": "2026-12-16T08:41:45Z",
                    "source": "studio",
                    "error": "sh: 1: exec: grim: not found",
                ],
                "macos": [
                    "platform": "macos",
                    "path": "/tmp/mac.png",
                    "routeId": "auth",
                    "bytes": 1024,
                    "capturedAt": "2026-12-16T08:41:46Z",
                    "source": "cli",
                ],
            ],
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyJSON, options: [.prettyPrinted, .sortedKeys])
        try legacyData.write(to: URL(fileURLWithPath: wallStatePath))

        let stateRes = try runCLI(["live", "state", "--json"], extraEnvironment: env)
        #expect(stateRes.exitCode == 0, "stderr: \(stateRes.stderr)")
        let stateReport = try JSONDecoder().decode(LiveWallStateReport.self, from: Data(stateRes.stdout.utf8))
        #expect(stateReport.exists == true)
        #expect(stateReport.activeErrorCount == 1)
        #expect(stateReport.state.frame(for: .linux)?.error == "sh: 1: exec: grim: not found")

        let errorsRes = try runCLI(["live", "errors", "--json"], extraEnvironment: env)
        #expect(errorsRes.exitCode == 0, "stderr: \(errorsRes.stderr)")
        let errorsReport = try JSONDecoder().decode(LiveWallErrorsReport.self, from: Data(errorsRes.stdout.utf8))
        #expect(errorsReport.ok == false)
        #expect(errorsReport.activeErrorCount == 1)
        #expect(errorsReport.platformErrors.count == 1)
        #expect(errorsReport.platformErrors.first?.platform == .linux)

        // 3. `faber live status --json` must embed `liveErrors` from live-wall-state.json.
        let statusRes = try runCLI(["live", "status", "--json"], extraEnvironment: env)
        #expect(statusRes.exitCode == 0, "stderr: \(statusRes.stderr)")
        let statusReport = try JSONDecoder().decode(LiveStatusReport.self, from: Data(statusRes.stdout.utf8))
        #expect(statusReport.inventoryStatus == "errorsReported")
        #expect(statusReport.verified == false)
        #expect(statusReport.liveErrors.ok == false)
        #expect(statusReport.liveErrors.activeErrorCount == 1)
        #expect(statusReport.liveErrors.platformErrors.first?.platform == .linux)

        // 4. `faber live errors --platform linux --clear --json` clears active linux error cleanly.
        let clearRes = try runCLI(["live", "errors", "--platform", "linux", "--clear", "--json"], extraEnvironment: env)
        #expect(clearRes.exitCode == 0, "stderr: \(clearRes.stderr)")
        let clearedReport = try JSONDecoder().decode(LiveWallErrorsReport.self, from: Data(clearRes.stdout.utf8))
        #expect(clearedReport.ok == true)
        #expect(clearedReport.cleared == true)
        #expect(clearedReport.activeErrorCount == 0)
        #expect(clearedReport.platformErrors.isEmpty)
    }

    @Test("LiveWallStateStore caps errorHistory at 20 entries, preserves lastBannerError, supports filtering/limiting, and clears matching platform errors on success")
    func boundedErrorHistoryAndCLIOptions() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let sessionsPath = tmp.appendingPathComponent("sessions.json").path
        let wallStatePath = tmp.appendingPathComponent("live-wall-state.json").path
        let env = [
            "FABER_LIVE_SESSIONS_PATH": sessionsPath,
            "FABER_LIVE_WALL_STATE_PATH": wallStatePath,
        ]
        let store = LiveWallStateStore(fileURL: URL(fileURLWithPath: wallStatePath))

        for i in 1...25 {
            let platform: LivePlatform? = switch i % 3 {
            case 0: .linux
            case 1: .macos
            default: nil
            }
            try store.update { state in
                state.recordError(
                    platform: platform,
                    source: i.isMultiple(of: 2) ? "studio" : "cli",
                    action: platform == nil ? "open-repo" : "capture",
                    message: "err-\(i)",
                    updateFrameError: platform != nil
                )
            }
        }

        let fullErrorsRes = try runCLI(["live", "errors", "--json"], extraEnvironment: env)
        #expect(fullErrorsRes.exitCode == 0, "stderr: \(fullErrorsRes.stderr)")
        let fullErrors = try JSONDecoder().decode(LiveWallErrorsReport.self, from: Data(fullErrorsRes.stdout.utf8))
        #expect(fullErrors.ok == false)
        #expect(fullErrors.errorHistory.count == 20)
        #expect(fullErrors.errorHistory.first?.message == "err-25")
        #expect(fullErrors.errorHistory.last?.message == "err-6")
        #expect(fullErrors.lastBannerError?.message == "err-25")
        #expect(fullErrors.platformErrors.map(\.platform).sorted(by: { $0.rawValue < $1.rawValue }) == [.linux, .macos])

        let limitedRes = try runCLI(["live", "errors", "--platform", "linux", "--limit", "3", "--json"], extraEnvironment: env)
        #expect(limitedRes.exitCode == 0, "stderr: \(limitedRes.stderr)")
        let limited = try JSONDecoder().decode(LiveWallErrorsReport.self, from: Data(limitedRes.stdout.utf8))
        #expect(limited.platformErrors.map(\.platform) == [.linux])
        #expect(limited.errorHistory.count == 3)
        #expect(limited.errorHistory.allSatisfy { $0.platform == .linux })

        // Clearing linux via a successful capture clears linux frame & linux banner error while keeping macos error intact.
        try store.update { state in
            state.recordCapturedFrame(
                LiveWallCapturedFrame(
                    platform: .linux,
                    path: "/tmp/linux-ok.png",
                    bytes: 4096,
                    source: "cli",
                    error: nil
                ),
                actionMessage: "Captured linux frame"
            )
        }
        let afterLinuxOKRes = try runCLI(["live", "errors", "--json"], extraEnvironment: env)
        #expect(afterLinuxOKRes.exitCode == 0)
        let afterLinuxOK = try JSONDecoder().decode(LiveWallErrorsReport.self, from: Data(afterLinuxOKRes.stdout.utf8))
        #expect(afterLinuxOK.platformErrors.map(\.platform) == [.macos])

        // Invalid --limit fails with usage error (exit 2).
        let badLimitRes = try runCLI(["live", "errors", "--limit", "999"], extraEnvironment: env)
        #expect(badLimitRes.exitCode == 2)
    }

    @Test("CLI end-to-end: faber vm status/list --json and macOS host-desktop refusal persisted into live errors --json")
    func vmCLIAuditAndMacOSIsolation() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-vm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let env = [
            "FABER_VM_ROOT": tmp.appendingPathComponent("vms", isDirectory: true).path,
            "FABER_LIVE_SESSIONS_PATH": tmp.appendingPathComponent("sessions.json").path,
            "FABER_LIVE_WALL_STATE_PATH": tmp.appendingPathComponent("live-wall-state.json").path,
        ]

        // 1. faber vm status --json
        let vmStatusRes = try runCLI(["vm", "status", "--json"], extraEnvironment: env)
        #expect(vmStatusRes.exitCode == 0, "stderr: \(vmStatusRes.stderr)")
        let vmStatus = try JSONDecoder().decode(LocalVMStatusReport.self, from: Data(vmStatusRes.stdout.utf8))
        #expect(vmStatus.ok == true)
        #expect(vmStatus.vms.map(\.platform) == [.macos, .linux, .windows])
        #expect(vmStatus.vms.allSatisfy { $0.hostIsolation == "isolated-vm" })

        // 2. faber vm list --json
        let vmListRes = try runCLI(["vm", "list", "--json"], extraEnvironment: env)
        #expect(vmListRes.exitCode == 0, "stderr: \(vmListRes.stderr)")
        let vmList = try JSONDecoder().decode(LocalVMListReport.self, from: Data(vmListRes.stdout.utf8))
        #expect(vmList.ok == true)
        #expect(vmList.vms.count >= 3)

        // 3. Running macOS snapshot without local VM or --allow-host-window refuses cleanly and logs to live errors --json
        let outPNG = tmp.appendingPathComponent("mac-out.png").path
        let macSnapRes = try runCLI(
            ["live", "snapshot", "--platform", "macos", "--bundle-id", "im.mochie.app", "--out", outPNG, "--json"],
            extraEnvironment: env
        )
        // Unless this host happens to have a pre-provisioned `faber-macos` tart VM, macOS must refuse host hijack.
        if macSnapRes.exitCode != 0 {
            let errJSON = try JSONSerialization.jsonObject(with: Data(macSnapRes.stdout.utf8)) as? [String: Any]
            let errText = (errJSON?["error"] as? [String: Any])?["message"] as? String ?? (errJSON?["error"] as? String ?? "")
            #expect(errText.contains("faber vm setup macos") || errText.contains("tart"))

            let errorsRes = try runCLI(["live", "errors", "--platform", "macos", "--json"], extraEnvironment: env)
            #expect(errorsRes.exitCode == 0)
            let errorsReport = try JSONDecoder().decode(LiveWallErrorsReport.self, from: Data(errorsRes.stdout.utf8))
            #expect(errorsReport.ok == false)
            #expect(errorsReport.platformErrors.first?.platform == .macos)
        }
    }

    @Test("Wave 1 CLI isolation & portability: explicit FABER_LIVE_WALL_STATE_PATH respected alongside FABER_LIVE_SESSIONS_PATH and faber gate runs out-of-repo")
    func stateIsolationAndOutOfRepoConformanceCLI() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-wave1-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // 1. Custom FABER_LIVE_WALL_STATE_PATH filename must NOT be clobbered by FABER_LIVE_SESSIONS_PATH directory.
        let sessionsPath = tmp.appendingPathComponent("sess-dir/custom-sessions.json").path
        let wallStatePath = tmp.appendingPathComponent("wall-dir/custom-wall-state.json").path
        let stateRes = try runCLI(
            ["live", "state", "--json"],
            extraEnvironment: [
                "FABER_LIVE_SESSIONS_PATH": sessionsPath,
                "FABER_LIVE_WALL_STATE_PATH": wallStatePath,
            ]
        )
        #expect(stateRes.exitCode == 0)
        let stateReport = try JSONDecoder().decode(LiveWallStateReport.self, from: Data(stateRes.stdout.utf8))
        #expect(stateReport.stateFilePath == URL(fileURLWithPath: wallStatePath).standardizedFileURL.path)

        // 2. Out-of-repo execution from /tmp works using FABER_CONFORMANCE_DIR (independent of #filePath or cwd).
        let outDir = tmp.appendingPathComponent("clean-swift", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        try """
        import SwiftUI
        struct CleanView: View { var body: some View { Text("Hello") } }
        """.write(to: outDir.appendingPathComponent("CleanView.swift"), atomically: true, encoding: .utf8)

        let portableDir = tmp.appendingPathComponent("portable-share", isDirectory: true)
        try FileManager.default.createDirectory(at: portableDir, withIntermediateDirectories: true)
        // A portable Python adapter must run from the same Rust binary shipped with the app.
        let helperBuild = Process()
        helperBuild.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        helperBuild.currentDirectoryURL = Self.packageRootURL
        helperBuild.arguments = ["cargo", "build", "--frozen", "--manifest-path", "core/Cargo.toml",
                                 "--target-dir", "core/target", "--release", "-p", "faber-conformance"]
        try helperBuild.run()
        helperBuild.waitUntilExit()
        try #require(helperBuild.terminationStatus == 0)
        try FileManager.default.copyItem(
            at: Self.packageRootURL.appendingPathComponent("core/target/release/faber-conformance"),
            to: portableDir.appendingPathComponent("faber-conformance")
        )
        try FileManager.default.copyItem(
            at: Self.packageRootURL.appendingPathComponent("conformance"),
            to: portableDir.appendingPathComponent("conformance")
        )
        try FileManager.default.copyItem(
            at: Self.packageRootURL.appendingPathComponent("stacks"),
            to: portableDir.appendingPathComponent("stacks")
        )

        let gateRes = try runCLI(
            ["gate", outDir.path, "--strict", "--json"],
            extraEnvironment: ["FABER_CONFORMANCE_DIR": portableDir.appendingPathComponent("conformance").path],
            currentDirectoryURL: tmp
        )
        #expect(gateRes.exitCode == 0, "stdout: \(gateRes.stdout)\nstderr: \(gateRes.stderr)")
        let gateObj = try JSONSerialization.jsonObject(with: Data(gateRes.stdout.utf8)) as? [String: Any]
        #expect(gateObj?["verdict"] as? String == "PASS")
    }

    @Test("Wave 2 CLI live parity: --no-probe/--platform status, pins CRUD/export, runners init/set/check, wait, and macos mailbox install")
    func wave2LiveCLIParityEndToEnd() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-cli-wave2-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let vmRoot = tmp.appendingPathComponent("vms", isDirectory: true)
        let env = [
            "FABER_VM_ROOT": vmRoot.path,
            "FABER_LIVE_SESSIONS_PATH": tmp.appendingPathComponent("sessions.json").path,
            "FABER_LIVE_WALL_STATE_PATH": tmp.appendingPathComponent("live-wall-state.json").path,
            "FABER_RUNNERS_CONFIG_PATH": tmp.appendingPathComponent("runners.json").path,
        ]

        // 1. live status --no-probe --platform web,ios --json (instant, filtered)
        let statusRes = try runCLI(["live", "status", "--no-probe", "--platform", "web,ios", "--json"], extraEnvironment: env)
        #expect(statusRes.exitCode == 0, "stderr: \(statusRes.stderr)")
        let statusReport = try JSONDecoder().decode(LiveStatusReport.self, from: Data(statusRes.stdout.utf8))
        #expect(statusReport.capabilities.map(\.platform) == [.web, .ios])
        #expect(statusReport.capabilities.allSatisfy { $0.notes == "Probe skipped (--no-probe)." })

        // 2. live pins add / list / export / clear --json
        let pinAddRes = try runCLI([
            "live", "pins", "add",
            "--platform", "android",
            "--x", "0.25",
            "--y", "0.75",
            "--note", "Clipped title",
            "--route", "settings",
            "--theme", "dark",
            "--posture", "phone",
            "--json",
        ], extraEnvironment: env)
        #expect(pinAddRes.exitCode == 0, "stderr: \(pinAddRes.stderr)")
        let pinsAfterAdd = try JSONDecoder().decode(LivePinsReport.self, from: Data(pinAddRes.stdout.utf8))
        #expect(pinsAfterAdd.issueCount == 1)
        #expect(pinsAfterAdd.issues.first?.note == "Clipped title")

        let pinListRes = try runCLI(["live", "pins", "list", "--platform", "android", "--json"], extraEnvironment: env)
        #expect(pinListRes.exitCode == 0)
        let pinsList = try JSONDecoder().decode(LivePinsReport.self, from: Data(pinListRes.stdout.utf8))
        #expect(pinsList.issueCount == 1)

        let exportOut = tmp.appendingPathComponent("pins.md")
        let pinExportRes = try runCLI([
            "live", "pins", "export", "--platform", "android", "--format", "markdown", "--out", exportOut.path, "--json",
        ], extraEnvironment: env)
        #expect(pinExportRes.exitCode == 0)
        let exportedText = try String(contentsOf: exportOut, encoding: .utf8)
        #expect(exportedText.contains("Clipped title"))

        let pinClearRes = try runCLI(["live", "pins", "clear", "--platform", "android", "--json"], extraEnvironment: env)
        #expect(pinClearRes.exitCode == 0)
        let pinsAfterClear = try JSONDecoder().decode(LivePinsReport.self, from: Data(pinClearRes.stdout.utf8))
        #expect(pinsAfterClear.issueCount == 0)

        // 3. live runners init / set / show / check
        let runnersInitRes = try runCLI(["live", "runners", "init", "--json"], extraEnvironment: env)
        #expect(runnersInitRes.exitCode == 0, "stderr: \(runnersInitRes.stderr)")
        let runnersInit = try JSONDecoder().decode(LiveRunnersReport.self, from: Data(runnersInitRes.stdout.utf8))
        #expect(runnersInit.configExists == true)

        let runnersSetRes = try runCLI([
            "live", "runners", "set", "windows",
            "--transport", "ssh",
            "--host", "win-runner-lab",
            "--device", "win11",
            "--enabled", "true",
            "--json",
        ], extraEnvironment: env)
        #expect(runnersSetRes.exitCode == 0, "stderr: \(runnersSetRes.stderr)")
        let runnersSet = try JSONDecoder().decode(LiveRunnersReport.self, from: Data(runnersSetRes.stdout.utf8))
        let winRunner = try #require(runnersSet.runners.first { $0.platform == .windows })
        #expect(winRunner.transport == .ssh)
        #expect(winRunner.host == "win-runner-lab")

        let runnersShowRes = try runCLI(["live", "runners", "--no-probe", "--platform", "windows", "--json"], extraEnvironment: env)
        #expect(runnersShowRes.exitCode == 0)

        // 4. live wait --platform web --ms 1 --json succeeds offline
        let waitRes = try runCLI(["live", "wait", "--platform", "web", "--ms", "1", "--json"], extraEnvironment: env)
        #expect(waitRes.exitCode == 0, "stderr: \(waitRes.stderr)")
        let waitReceipt = try JSONDecoder().decode(LiveActionReceipt.self, from: Data(waitRes.stdout.utf8))
        #expect(waitReceipt.ok == true)
        #expect(waitReceipt.action == "wait")

        // 5. live install --platform macos enqueues into isolated VirtioFS mailbox inside FABER_VM_ROOT
        let installRes = try runCLI(["live", "install", "/tmp/Demo.app", "--platform", "macos", "--json"], extraEnvironment: env)
        #expect(installRes.exitCode == 0, "stderr: \(installRes.stderr)")
        let installReceipt = try JSONDecoder().decode(LiveActionReceipt.self, from: Data(installRes.stdout.utf8))
        #expect(installReceipt.ok == true)
        let queuedPath = try #require(installReceipt.artifactPath)
        let canonicalVMRoot = try vmRoot.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath ?? vmRoot.resolvingSymlinksInPath().path
        #expect(queuedPath.hasPrefix(canonicalVMRoot))
        #expect(FileManager.default.fileExists(atPath: queuedPath))
    }

    @Test("Wave 3 CLI integration: live ax-tree validation and Decision #254 macOS isolation")
    func wave3LiveAXTreeCLI() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-w3-cli-ax-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let vmRoot = tmp.appendingPathComponent("vms", isDirectory: true)
        try FileManager.default.createDirectory(at: vmRoot, withIntermediateDirectories: true)
        let env = [
            "FABER_LIVE_SESSIONS_PATH": tmp.appendingPathComponent("sessions.json").path,
            "FABER_LIVE_WALL_STATE_PATH": tmp.appendingPathComponent("live-wall-state.json").path,
            "FABER_RUNNERS_CONFIG_PATH": tmp.appendingPathComponent("runners.json").path,
            "FABER_VM_ROOT": vmRoot.path,
            "PATH": "/usr/bin:/bin",
        ]

        // 1. Missing --platform fails cleanly with usage error
        let missingPlat = try runCLI(["live", "ax-tree", "--json"], extraEnvironment: env)
        #expect(missingPlat.exitCode != 0)
        #expect(missingPlat.stderr.contains("--platform") || missingPlat.stdout.contains("--platform"))

        // 2. macOS ax-tree refuses host desktop cleanly when no Tart VM or mailbox is configured (Decision #254)
        let macRefusal = try runCLI(["live", "ax-tree", "--platform", "macos", "--json"], extraEnvironment: env)
        #expect(macRefusal.exitCode != 0)
        let combined = macRefusal.stdout + "\n" + macRefusal.stderr
        #expect(combined.contains("faber vm setup macos") || combined.contains("--allow-host-window"))
    }
}
#endif
