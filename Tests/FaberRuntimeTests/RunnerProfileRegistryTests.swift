import CoreGraphics
import FaberRuntime
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Fleet Runner Profile Registry & CLI Diff/Runners Tests (G-05 & G-09)")
struct RunnerProfileRegistryTests {
    private final class StubAdapter: LiveSurfaceAdapter, @unchecked Sendable {
        let platform: LivePlatform
        let isImplemented: Bool = true
        var lastStartOptions: LiveStartOptions?

        init(platform: LivePlatform) {
            self.platform = platform
        }

        func probe(host: String?) -> LiveCapabilityStatus {
            LiveCapabilityStatus(
                platform: platform,
                tier: platform.tier,
                available: true,
                implemented: true,
                host: host ?? "local",
                tools: []
            )
        }

        func start(options: LiveStartOptions) throws -> LiveSession {
            lastStartOptions = options
            return LiveSession(
                sessionId: "\(platform.rawValue)-stub-1",
                platform: platform,
                device: options.device,
                posture: options.posture,
                host: options.host ?? "local",
                status: "running",
                startedAt: "2026-01-01T00:00:00Z",
                metadata: [:]
            )
        }

        func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
            LiveActionReceipt(
                ok: true,
                platform: platform,
                action: "stop",
                detail: "stopped on \(host ?? "local")"
            )
        }

        func navigate(
            route: RouteDefinition,
            deepLink: String,
            fixture: String?,
            theme: LiveTheme?,
            session: LiveSession?
        ) throws -> LiveActionReceipt {
            LiveActionReceipt(
                ok: true,
                platform: platform,
                action: "navigate",
                detail: "navigated to \(deepLink)"
            )
        }

        func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
            LiveActionReceipt(
                ok: true,
                platform: platform,
                action: "input",
                detail: "input ok"
            )
        }

        func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
            LiveCaptureReceipt(
                ok: true,
                platform: platform,
                outputPath: outputPath,
                bytes: 0
            )
        }
    }

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-runners-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Fallback defaults cover all 7 platforms when runners.json is missing")
    func fallbackDefaultsWhenMissing() throws {
        let dir = try makeTempDir("missing")
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingURL = dir.appendingPathComponent("runners.json")
        let registry = try RunnerProfileRegistry.load(from: missingURL)

        #expect(registry.configExists == false)
        #expect(registry.source == "default")
        #expect(registry.profiles.count == LivePlatform.allCases.count)
        #expect(registry.profile(for: .macos).transport == .vm)
        #expect(registry.profile(for: .macos).vmName == "faber-macos")
        #expect(registry.profile(for: .linux).transport == .vm)
        #expect(registry.profile(for: .windows).transport == .vm)
        #expect(registry.profile(for: .windows).vmName == "faber-windows")
        #expect(registry.profile(for: .windows).enabled == true)
        #expect(try registry.resolvedHost(for: .macos, explicitHost: nil) == nil)
        #expect(try registry.resolvedHost(for: .windows, explicitHost: nil) == nil)
    }

    @Test("Loads custom runners.json, merges defaults, and resolves SSH host & explicit overrides")
    func loadsCustomJSONAndResolvesHosts() throws {
        let dir = try makeTempDir("custom")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("runners.json")
        let json = """
        {
          "schemaVersion": "1.0",
          "runners": {
            "macos": {
              "transport": "ssh",
              "host": "mini-lab-01",
              "notes": "Remote macOS build/visual runner"
            },
            "windows": {
              "transport": "ssh",
              "host": "win11-vm",
              "enabled": true
            },
            "android": {
              "transport": "local",
              "device": "emulator-5554"
            }
          }
        }
        """
        try Data(json.utf8).write(to: configURL)

        let registry = try RunnerProfileRegistry.load(from: configURL)
        #expect(registry.configExists == true)
        #expect(registry.source == "file")
        #expect(registry.configuredPlatforms.contains(.macos))
        #expect(registry.configuredPlatforms.contains(.windows))
        #expect(registry.configuredPlatforms.contains(.android))

        // Auto-resolves configured SSH host when --host is omitted or empty/whitespace.
        #expect(try registry.resolvedHost(for: .macos, explicitHost: nil) == "mini-lab-01")
        #expect(try registry.resolvedHost(for: .windows, explicitHost: nil) == "win11-vm")
        #expect(try registry.resolvedHost(for: .windows, explicitHost: "") == "win11-vm")
        #expect(try registry.resolvedHost(for: .windows, explicitHost: "   ") == "win11-vm")
        // Unconfigured platforms fall back cleanly to defaults.
        #expect(try registry.resolvedHost(for: .web, explicitHost: nil) == nil)
        #expect(registry.profile(for: .linux).transport == .vm)

        // Explicit --host overrides profile; explicit "local" forces local execution.
        #expect(try registry.resolvedHost(for: .macos, explicitHost: "other-host") == "other-host")
        #expect(try registry.resolvedHost(for: .macos, explicitHost: "local") == nil)

        // Device resolution falls back to configured default device.
        #expect(try registry.resolvedDevice(for: .android, explicitDevice: nil) == "emulator-5554")
        #expect(try registry.resolvedDevice(for: .android, explicitDevice: "pixel-9") == "pixel-9")
    }

    @Test("LiveSessionManager auto-resolves runner host and inspects fleet runners")
    func liveSessionManagerAutoResolvesRunnerHost() throws {
        let dir = try makeTempDir("manager")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("runners.json")
        let sessionsURL = dir.appendingPathComponent("sessions.json")
        let json = """
        {
          "schemaVersion": "1.0",
          "runners": {
            "macos": { "transport": "ssh", "host": "build-mini", "enabled": true }
          }
        }
        """
        try Data(json.utf8).write(to: configURL)

        let registry = try RunnerProfileRegistry.load(from: configURL)
        let macStub = StubAdapter(platform: .macos)
        let webStub = StubAdapter(platform: .web)
        let manager = LiveSessionManager(
            sessionsFileURL: sessionsURL,
            customAdapters: [.macos: macStub, .web: webStub],
            runnerRegistry: registry
        )

        // Omitting host on start auto-resolves to "build-mini" from runners.json.
        let session = try manager.start(platform: .macos, options: LiveStartOptions())
        #expect(session.host == "build-mini")
        #expect(macStub.lastStartOptions?.host == "build-mini")

        // inspectRunners reports configured vs available cleanly.
        let report = manager.inspectRunners(probeAvailability: true)
        #expect(report.configExists == true)
        #expect(report.source == "file")
        #expect(report.runners.count == LivePlatform.allCases.count)
        let macEntry = try #require(report.runners.first { $0.platform == .macos })
        #expect(macEntry.transport == .ssh)
        #expect(macEntry.host == "build-mini")
        #expect(macEntry.configured == true)
        #expect(macEntry.available == true)
        let winEntry = try #require(report.runners.first { $0.platform == .windows })
        #expect(winEntry.transport == .vm)
        #expect(winEntry.vmName == "faber-windows")
        #expect(winEntry.enabled == true)
        #expect(winEntry.host == "local")
    }

    @Test("LiveSessionManager.status resolves per-platform hosts from runners.json and honors explicit overrides")
    func liveSessionManagerStatusResolvesRunnerHosts() throws {
        let dir = try makeTempDir("status-runners")
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("runners.json")
        let sessionsURL = dir.appendingPathComponent("sessions.json")
        let json = """
        {
          "schemaVersion": "1.0",
          "runners": {
            "windows": { "transport": "ssh", "host": "win-runner-lab", "enabled": true }
          }
        }
        """
        try Data(json.utf8).write(to: configURL)

        let registry = try RunnerProfileRegistry.load(from: configURL)
        let winStub = StubAdapter(platform: .windows)
        let webStub = StubAdapter(platform: .web)
        let manager = LiveSessionManager(
            sessionsFileURL: sessionsURL,
            customAdapters: [.windows: winStub, .web: webStub],
            runnerRegistry: registry
        )

        // 1. Omitting host falls back to per-platform runners.json profile (windows -> win-runner-lab, web -> local).
        let autoStatus = try manager.status(host: nil)
        let winAuto = try #require(autoStatus.capabilities.first { $0.platform == .windows })
        let webAuto = try #require(autoStatus.capabilities.first { $0.platform == .web })
        #expect(winAuto.host == "win-runner-lab")
        #expect(winAuto.available == true)
        #expect(webAuto.host == "local")

        // 2. Non-empty explicit host overrides all platforms.
        let overrideStatus = try manager.status(host: "override-runner")
        #expect(overrideStatus.host == "override-runner")
        #expect(overrideStatus.capabilities.allSatisfy { $0.host == "override-runner" })

        // 3. Explicit "local" forces local probe even when runners.json configures SSH.
        let localStatus = try manager.status(host: "local")
        #expect(localStatus.host == "local")
        #expect(localStatus.capabilities.allSatisfy { $0.host == "local" })

        // 4. Empty string "" or whitespace host in start/status/stop falls back to runners.json (never local).
        let blankStatus = try manager.status(host: "   ")
        let winBlank = try #require(blankStatus.capabilities.first { $0.platform == .windows })
        #expect(winBlank.host == "win-runner-lab")

        let winSession = try manager.start(platform: .windows, options: LiveStartOptions(host: ""))
        #expect(winSession.host == "win-runner-lab")
        let stopReceipt = try manager.stop(platform: .windows, sessionId: winSession.sessionId, host: "  ")
        #expect(stopReceipt.detail.contains("win-runner-lab"))
    }

    @Test("CLI end-to-end: faber live diff, faber audit diff, and faber live runners --json")
    func cliEndToEndDiffAndRunners() throws {
        let dir = try makeTempDir("cli-e2e")
        defer { try? FileManager.default.removeItem(at: dir) }

        let executable = try Self.cliExecutableURL()

        // Create two PNGs (one identical pair, one modified).
        let imgA = try Self.makeTestPNG(red: 0.1, green: 0.2, blue: 0.3)
        let imgB = try Self.makeTestPNG(red: 0.9, green: 0.2, blue: 0.3)
        let aURL = dir.appendingPathComponent("a.png")
        let aCopyURL = dir.appendingPathComponent("a-copy.png")
        let bURL = dir.appendingPathComponent("b.png")
        let sheetURL = dir.appendingPathComponent("sheet.png")
        try imgA.write(to: aURL)
        try imgA.write(to: aCopyURL)
        try imgB.write(to: bURL)

        // 1. faber live diff (identical -> exit 0, pixelDiffRatio == 0)
        let sameRes = try Self.runCLI(executable: executable, args: ["live", "diff", aURL.path, aCopyURL.path, "--json"], faberHome: dir)
        #expect(sameRes.exitCode == 0)
        let sameJSON = try #require(try JSONSerialization.jsonObject(with: Data(sameRes.stdout.utf8)) as? [String: Any])
        #expect(sameJSON["passed"] as? Bool == true)
        #expect(sameJSON["pixelDiffRatio"] as? Double == 0.0)
        #expect(sameJSON["dhashDistance"] as? Int == 0)
        #expect(sameJSON["before"] as? String == aURL.standardizedFileURL.path)
        #expect(sameJSON["after"] as? String == aCopyURL.standardizedFileURL.path)

        // 2. faber live diff (modified -> exit 1, contact sheet written)
        let diffRes = try Self.runCLI(executable: executable, args: [
            "live", "diff", aURL.path, bURL.path,
            "--out", sheetURL.path,
            "--threshold", "0.01",
            "--json",
        ], faberHome: dir)
        #expect(diffRes.exitCode == 1)
        let diffJSON = try #require(try JSONSerialization.jsonObject(with: Data(diffRes.stdout.utf8)) as? [String: Any])
        #expect(diffJSON["passed"] as? Bool == false)
        #expect(diffJSON["pixelDiffRatio"] as? Double == 1.0)
        #expect(diffJSON["contactSheetPath"] as? String == sheetURL.standardizedFileURL.path)
        #expect(FileManager.default.fileExists(atPath: sheetURL.path))

        // 3. faber audit diff (direct files -> JSON receipt)
        let auditRes = try Self.runCLI(executable: executable, args: ["audit", "diff", aURL.path, aCopyURL.path, "--json"], faberHome: dir)
        #expect(auditRes.exitCode == 0)
        let auditJSON = try #require(try JSONSerialization.jsonObject(with: Data(auditRes.stdout.utf8)) as? [String: Any])
        #expect(auditJSON["passed"] as? Bool == true)
        #expect(auditJSON["pixelDiffRatio"] as? Double == 0.0)

        // 4. faber live runners --json (isolated via FABER_RUNNERS_CONFIG_PATH)
        let customRunnersURL = dir.appendingPathComponent("custom-runners.json")
        let customDoc = RunnerProfilesDocument(
            schemaVersion: "1.0",
            runners: [
                "windows": RunnerProfileEntry(
                    transport: .ssh,
                    host: "custom-win-box.local",
                    enabled: true,
                    notes: "Custom override"
                ),
            ]
        )
        let encodedDoc = try JSONEncoder().encode(customDoc)
        try encodedDoc.write(to: customRunnersURL, options: .atomic)

        let runnersEnv = [
            "FABER_RUNNERS_CONFIG_PATH": customRunnersURL.path,
            "FABER_LIVE_SESSIONS_PATH": dir.appendingPathComponent("sessions.json").path,
            "FABER_LIVE_WALL_STATE_PATH": dir.appendingPathComponent("wall-state.json").path,
        ]
        let runnersRes = try Self.runCLI(executable: executable, args: ["live", "runners", "--json"], faberHome: dir, extraEnvironment: runnersEnv)
        #expect(runnersRes.exitCode == 0)
        let runnersReport = try JSONDecoder().decode(LiveRunnersReport.self, from: Data(runnersRes.stdout.utf8))
        #expect(runnersReport.runners.count == LivePlatform.allCases.count)
        #expect(runnersReport.source == "file")
        #expect(runnersReport.runners.first(where: { $0.platform == .windows })?.host == "custom-win-box.local")
    }

    // MARK: - Helpers

    private static var packageRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func cliExecutableURL() throws -> URL {
        let fm = FileManager.default
        // Resolve the executable from this test build, including custom SwiftPM scratch paths.
        final class BundleToken {}
        let products = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        let candidates = [products, products.deletingLastPathComponent()].map {
            $0.appendingPathComponent("faber")
        }
        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        struct MissingBinaryError: Error {}
        throw MissingBinaryError()
    }

    private static func runCLI(
        executable: URL,
        args: [String],
        faberHome: URL,
        extraEnvironment: [String: String] = [:]
    ) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.currentDirectoryURL = packageRootURL
        var env = ProcessInfo.processInfo.environment
        for key in [
            "FABER_HOME", "FABER_CONFIG_HOME", "XDG_CONFIG_HOME", "FABER_DAEMON_DIR",
            "FABER_CONTROL_SOCK", "FABER_PINS_PATH", "FABER_MACHINES_CONFIG_PATH",
            "FABER_RUNNERS_CONFIG_PATH", "FABER_AI_PROVIDERS_CONFIG_PATH",
            "FABER_ARTIFACTS_DIR", "FABER_WEB_DAEMON_DIR", "FABER_STUDIO_SESSION_DIR",
            "FABER_ICON_CACHE_DIR", "FABER_LIVE_SESSIONS_PATH", "FABER_LIVE_WALL_STATE_PATH",
            "FABER_VM_ROOT", "FABER_BASELINES_DIR",
        ] {
            env.removeValue(forKey: key)
        }
        env["FABER_HOME"] = faberHome.path
        for (k, v) in extraEnvironment {
            env[k] = v
        }
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private static func makeTestPNG(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> Data {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 32 * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let img = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
