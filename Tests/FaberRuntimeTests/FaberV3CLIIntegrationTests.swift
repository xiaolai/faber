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
        let fm = FileManager.default
        var candidates: [URL] = []

        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            let dir = bundle.bundleURL.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("faber"))
        }

        let root = Self.packageRootURL
        candidates.append(root.appendingPathComponent(".build/debug/faber"))
        candidates.append(root.appendingPathComponent(".build/arm64-apple-macosx/debug/faber"))
        candidates.append(root.appendingPathComponent(".build/x86_64-apple-macosx/debug/faber"))
        candidates.append(root.appendingPathComponent(".build/release/faber"))

        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }

        struct MissingBinaryError: Error {}
        throw MissingBinaryError()
    }

    private func runCLI(_ arguments: [String], extraEnvironment: [String: String] = [:]) throws -> CLIResult {
        let executable = try cliExecutableURL()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = Self.packageRootURL
        if !extraEnvironment.isEmpty {
            var env = ProcessInfo.processInfo.environment
            for (k, v) in extraEnvironment {
                env[k] = v
            }
            process.environment = env
        }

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
        let res = try runCLI(["live", "status", "--json"])
        #expect(res.exitCode == 0, "stderr: \(res.stderr)")
        let report = try JSONDecoder().decode(LiveStatusReport.self, from: Data(res.stdout.utf8))
        #expect(report.host == "local")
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
        let res = try runCLI(["live", "status", "--host", ";rm -rf /", "--json"])
        #expect(res.exitCode != 0)
        let obj = try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any]
        #expect(obj?["ok"] as? Bool == false)
    }

    @Test("faber live start on Tier 3 platform without local emulator returns structured JSON error")
    func liveStartMissingBinaryError() throws {
        let res = try runCLI(["live", "start", "--platform", "windows", "--host", "nonexistent.invalid", "--json"])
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
}
