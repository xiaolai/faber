import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

@Suite("Wave 2A Live Runtime P0 & Lifecycle Regressions (#3409)")
struct Wave2ARegressionTests {
    @Test("HarmonyOS inputText single-quotes shell metacharacters and rejects CR/LF/NUL")
    func harmonyInputTextQuotingAndControlRejection() throws {
        let layoutJSON = #"{"attributes":{"id":"root","type":"Root","bounds":"[0,0][720,1280]"},"children":[{"attributes":{"id":"search_box","type":"TextInput","bounds":"[100,100][620,240]"},"children":[]}]}"#
        let mock = MockCommandExecutor { spec in
            if spec.arguments == ["list", "targets"] { return .init(exitCode: 0, stdoutString: "127.0.0.1:14800\n") }
            if spec.arguments.contains(where: { $0.contains("uitest dumpLayout") }) { return .init(exitCode: 0, stdoutString: layoutJSON) }
            return .init(exitCode: 0)
        }
        let adapter = HarmonyOSLiveAdapter(executor: mock)
        let session = LiveSession(
            sessionId: "harmony-sec-1", platform: .harmony, device: "127.0.0.1:14800",
            posture: .phone, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z",
            metadata: ["emulatorName": "TestFold"]
        )
        let payloads: [(String, String)] = [
            (";", "';'"), ("a;id", "'a;id'"), ("a|id", "'a|id'"), ("$(id)", "'$(id)'"),
            ("`id`", "'`id`'"), ("it's;whoami", "'it'\\''s;whoami'"), ("{a,b}", "'{a,b}'"), ("a\tb", "'a\tb'"),
        ]
        for (payload, expected) in payloads {
            let built = try adapter.buildInputCommand(target: "127.0.0.1:14800", action: .type(text: payload, target: nil), host: nil)
            #expect(built.arguments == ["-t", "127.0.0.1:14800", "shell", "uitest", "uiInput", "inputText", "0", "0", expected])
            let remote = try adapter.buildInputCommand(target: "127.0.0.1:14800", action: .type(text: payload, target: nil), host: "build-mini")
            #expect(remote.executable == "/usr/bin/ssh")
            #expect(remote.arguments.last?.contains(SSHCommandBuilder.shellQuote(expected)) == true)
            let before = mock.executedSpecs.count
            _ = try adapter.input(action: .type(text: payload, target: "search_box"), session: session)
            let typeSpec = try #require(mock.executedSpecs.dropFirst(before).first { $0.arguments.contains("inputText") })
            #expect(typeSpec.arguments.suffix(4) == ["inputText", "360", "170", expected])
        }
        for rejected in ["a\nb", "a\rb", "a\r\nb", "a\0b"] {
            #expect(throws: LiveRuntimeError.self) { _ = try adapter.buildInputCommand(target: "127.0.0.1:14800", action: .type(text: rejected, target: nil), host: nil) }
            #expect(throws: LiveRuntimeError.self) { _ = try adapter.input(action: .type(text: rejected, target: "search_box"), session: session) }
        }
    }

    @Test("ADB escapeForADBInputText rejects CR/LF/TAB/control chars and escapes shell metacharacters including braces")
    func adbInputTextEscapingAndControlRejection() throws {
        #expect(try RuntimeInputSanitizer.escapeForADBInputText(";") == "\\;")
        #expect(try RuntimeInputSanitizer.escapeForADBInputText("|") == "\\|")
        #expect(try RuntimeInputSanitizer.escapeForADBInputText("$(id)") == "\\$\\(id\\)")
        #expect(try RuntimeInputSanitizer.escapeForADBInputText("`id`") == "\\`id\\`")
        #expect(try RuntimeInputSanitizer.escapeForADBInputText("{a,b}") == "\\{a,b\\}")
        #expect(try RuntimeInputSanitizer.escapeForADBInputText("a b;c|d&{e}") == "a%sb\\;c\\|d\\&\\{e\\}")
        for rejected in ["\n", "\r", "\r\n", "\t", "a\nb", "a\rb", "a\r\nb", "a\tb", "a\0b", "a\u{1B}b", "a\u{7F}b"] {
            #expect(throws: LiveRuntimeError.self) { _ = try RuntimeInputSanitizer.escapeForADBInputText(rejected) }
        }
        let android = AndroidLiveAdapter(executor: MockCommandExecutor { _ in .init(exitCode: 0) })
        let escapedCmd = try android.buildInputCommand(device: "emulator-5554", action: .type(text: "a;b|$(id)`id`{x,y}", target: nil), host: nil)
        #expect(escapedCmd.arguments == ["-s", "emulator-5554", "shell", "input", "text", "a\\;b\\|\\$\\(id\\)\\`id\\`\\{x,y\\}"])
        for rejected in ["hi\nid", "hi\rid", "hi\r\nid", "hi\tid"] {
            #expect(throws: LiveRuntimeError.self) { _ = try android.buildInputCommand(device: "emulator-5554", action: .type(text: rejected, target: nil), host: nil) }
        }
    }

    @Test("HarmonyOS posture shell commands require __FABER_RC__=0 before verifyPosture polling")
    func harmonyPostureExitStatusMarkerFailClosed() throws {
        #expect(HarmonyOSLiveAdapter.parseShellExitStatusMarker("ok\n__FABER_RC__=0\n") == 0)
        #expect(HarmonyOSLiveAdapter.parseShellExitStatusMarker("line\r\n__FABER_RC__=42\r\n") == 42)
        for bad in ["no marker", "__FABER_RC__=\n", "__FABER_RC__=abc\n", "__FABER_RC__=-1\n", "__FABER_RC__=0\n__FABER_RC__=1\n"] {
            #expect(HarmonyOSLiveAdapter.parseShellExitStatusMarker(bad) == nil)
        }
        let builtPosture = try HarmonyOSLiveAdapter(executor: MockCommandExecutor { _ in .init(exitCode: 0) })
            .buildInputCommand(target: "127.0.0.1:14800", action: .posture(.folded), host: nil)
        #expect(builtPosture.arguments == [
            "-t", "127.0.0.1:14800", "shell",
            "hidumper -s DisplayManagerService -a -foldmode 2; printf '\\n__FABER_RC__=%s\\n' $?",
        ])
        let session = LiveSession(
            sessionId: "harmony-posture-1", platform: .harmony, device: "127.0.0.1:14800",
            posture: .phone, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z",
            metadata: ["emulatorName": "TestFold"]
        )
        let failCases: [(String, String, Int32?)] = [
            ("nonzero", "switch requested\n__FABER_RC__=7\n", 7),
            ("missing", "switch requested\n", nil),
            ("conflicting", "__FABER_RC__=0\n__FABER_RC__=2\n", nil),
            ("malformed", "__FABER_RC__=oops\n", nil),
        ]
        for (label, stdout, expectedRC) in failCases {
            let verifyCount = Mutex(0)
            let mock = MockCommandExecutor { spec in
                if spec.arguments.last == "DisplayManagerService" { return .init(exitCode: 0, stdoutString: " -p |switch to fold status\n") }
                if spec.arguments.contains(where: { $0.contains(HarmonyOSLiveAdapter.postureExitStatusMarker) }) {
                    return .init(exitCode: 0, stdoutString: stdout)
                }
                if spec.arguments.suffix(2) == ["-a", "-a"] {
                    verifyCount.withLock { $0 += 1 }
                    return .init(exitCode: 0, stdoutString: "DisplayFoldStatus: FOLDED\n")
                }
                return .init(exitCode: 0)
            }
            do {
                _ = try HarmonyOSLiveAdapter(executor: mock).input(action: .posture(.folded), session: session)
                Issue.record("Expected posture failure for '\(label)'")
            } catch let err as LiveRuntimeError {
                if let expectedRC {
                    guard case .commandFailed(_, let rc, _) = err else { Issue.record("Expected commandFailed, got \(err)"); return }
                    #expect(rc == expectedRC)
                } else if case .ioFailed = err {
                } else { Issue.record("Expected ioFailed for '\(label)', got \(err)") }
            }
            #expect(verifyCount.withLock { $0 } == 0)
        }
        let emuMock = MockCommandExecutor { spec in
            .init(exitCode: 0, stdoutString: spec.arguments.suffix(2) == ["-a", "-a"] ? "DisplayFoldStatus: FOLDED\n" : "")
        }
        let emuSession = LiveSession(
            sessionId: "harmony-posture-emu", platform: .harmony, device: "127.0.0.1:14800",
            posture: .phone, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z",
            metadata: ["emulatorName": "TestFold", "foldControl": "emulator"]
        )
        #expect(try HarmonyOSLiveAdapter(executor: emuMock).input(action: .posture(.folded), session: emuSession).ok)
        #expect(emuMock.executedSpecs.first?.arguments == ["-instance", "TestFold", "-foldedState", "close"])
    }

    @Test("ProcessCommandExecutor.launchTartHandle validates spec and terminates/reaps spawned child")
    func launchTartHandleTerminatesAndReaps() throws {
        #expect(throws: LiveRuntimeError.self) { _ = try ProcessCommandExecutor.launchTartHandle(.init(executable: "sleep", arguments: ["10"])) }
        #expect(throws: LiveRuntimeError.self) { _ = try ProcessCommandExecutor.launchTartHandle(.init(executable: "tart", arguments: ["run", "faber-macos"])) }
        let tmpBin = FileManager.default.temporaryDirectory.appendingPathComponent("faber-fake-tart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpBin) }
        let shim = tmpBin.appendingPathComponent("tart")
        try "#!/bin/sh\nexec /bin/sleep 30\n".write(to: shim, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shim.path)
        let handle = try ProcessCommandExecutor.launchTartHandle(
            .init(executable: "tart", arguments: ["run", "--no-graphics", "faber-macos"], environment: ["PATH": "\(tmpBin.path):/usr/bin:/bin"])
        )
        defer { _ = handle.stop() }
        #expect(handle.pid != nil && handle.isRunning())
        #expect(handle.stop() && !handle.isRunning() && !handle.stop())
    }

    @Test("MacOSLiveAdapter.start terminates and reaps launched Tart child on timeout or early exit")
    func macOSStartCleansUpTartChildOnFailure() throws {
        func mock(running: Bool) -> MockCommandExecutor {
            MockCommandExecutor { spec in
                let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
                if bin == "which" { return .init(exitCode: 0, stdoutString: "/opt/homebrew/bin/tart\n") }
                if bin == "tart", spec.arguments == ["--version"] { return .init(exitCode: 0, stdoutString: "2.22.0\n") }
                if bin == "tart", spec.arguments == ["list", "--format", "name"] { return .init(exitCode: 0, stdoutString: "custom-macos\n") }
                if bin == "tart", spec.arguments == ["list"] { return .init(exitCode: 0, stdoutString: "local\tcustom-macos\t50\t20\t\(running ? "running" : "stopped")\n") }
                return .init(exitCode: 0)
            }
        }
        let timeoutStopped = Mutex(0)
        let timeoutAdapter = MacOSLiveAdapter(
            executor: mock(running: false), activationSettleMilliseconds: 0,
            tartLauncher: { _ in .init(pid: 4242, isRunning: { true }, stop: { timeoutStopped.withLock { $0 += 1 }; return true }) },
            tartLaunchTimeout: 0.02, tartLaunchPollInterval: 0.005
        )
        #expect(throws: LiveRuntimeError.self) { _ = try timeoutAdapter.start(options: .init(device: "custom-macos")) }
        #expect(timeoutStopped.withLock { $0 } == 1)

        let exitStopped = Mutex(0)
        let exitAdapter = MacOSLiveAdapter(
            executor: mock(running: false), activationSettleMilliseconds: 0,
            tartLauncher: { _ in .init(pid: 4243, isRunning: { false }, stop: { exitStopped.withLock { $0 += 1 }; return false }) },
            tartLaunchTimeout: 0.05, tartLaunchPollInterval: 0.005
        )
        #expect(throws: LiveRuntimeError.self) { _ = try exitAdapter.start(options: .init(device: "custom-macos")) }
        #expect(exitStopped.withLock { $0 } == 1)

        let okStopped = Mutex(0)
        let polls = Mutex(0)
        let okMock = MockCommandExecutor { spec in
            let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
            if bin == "which" { return .init(exitCode: 0, stdoutString: "/opt/homebrew/bin/tart\n") }
            if bin == "tart", spec.arguments == ["--version"] { return .init(exitCode: 0, stdoutString: "2.22.0\n") }
            if bin == "tart", spec.arguments == ["list", "--format", "name"] { return .init(exitCode: 0, stdoutString: "custom-macos\n") }
            if bin == "tart", spec.arguments == ["list"] {
                let n = polls.withLock { $0 += 1; return $0 }
                return .init(exitCode: 0, stdoutString: "local\tcustom-macos\t50\t20\t\(n >= 3 ? "running" : "stopped")\n")
            }
            return .init(exitCode: 0)
        }
        let okAdapter = MacOSLiveAdapter(
            executor: okMock, activationSettleMilliseconds: 0,
            tartLauncher: { _ in .init(pid: 4244, isRunning: { true }, stop: { okStopped.withLock { $0 += 1 }; return true }) },
            tartLaunchTimeout: 0.2, tartLaunchPollInterval: 0.005
        )
        let session = try okAdapter.start(options: .init(device: "custom-macos"))
        #expect(session.device == "custom-macos" && session.metadata["mode"] == "vz-vm" && session.metadata["vmName"] == "custom-macos")
        #expect(okStopped.withLock { $0 } == 0)
    }

    @Test("MacOSLiveAdapter.stop scopes tart stop strictly to vz-vm actual vmName and never hardcodes default")
    func macOSStopScopesTargetVMNameAndSkipsLocalWindow() throws {
        let mock = MockCommandExecutor { spec in
            let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
            if bin == "which" { return .init(exitCode: 0, stdoutString: "/opt/homebrew/bin/tart\n") }
            if bin == "tart", spec.arguments == ["--version"] { return .init(exitCode: 0, stdoutString: "2.22.0\n") }
            return .init(exitCode: 0)
        }
        let adapter = MacOSLiveAdapter(executor: mock)
        let lw = LiveSession(sessionId: "lw", platform: .macos, device: "im.mochie.app", posture: .desktop, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z", metadata: ["mode": "local-window", "vmName": "im.mochie.app"])
        #expect(try adapter.stop(session: lw).commands.isEmpty)
        let mb = LiveSession(sessionId: "mb", platform: .macos, device: "faber-macos", posture: .desktop, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z", metadata: ["mode": "mailbox"])
        #expect(try adapter.stop(session: mb).commands.isEmpty)
        #expect(try adapter.stop(sessionId: "macos-legacy", host: nil).commands.isEmpty)
        let missing = LiveSession(sessionId: "mv", platform: .macos, device: nil, posture: .desktop, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z", metadata: ["mode": "vz-vm"])
        #expect(throws: LiveRuntimeError.self) { _ = try adapter.stop(session: missing) }
        // vz-vm targets its actual vmName, never defaultVMName.
        let custom = LiveSession(sessionId: "cv", platform: .macos, device: "fallback", posture: .desktop, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z", metadata: ["mode": "vz-vm", "vmName": "custom-macos-26"])
        #expect(try adapter.stop(session: custom).commands == ["tart stop custom-macos-26"])
        #expect(mock.executedSpecs.filter { $0.executable == "tart" && $0.arguments.first == "stop" }.map(\.arguments) == [["stop", "custom-macos-26"]])

        // vz-vm fails closed with missingTool when tart is unavailable (never falsely returns ok: true).
        let noTartAdapter = MacOSLiveAdapter(executor: MockCommandExecutor { _ in .init(exitCode: 127) })
        do {
            _ = try noTartAdapter.stop(session: custom)
            Issue.record("Expected missingTool when stopping vz-vm without tart")
        } catch LiveRuntimeError.missingTool(let platform, let tool, _) {
            #expect(platform == .macos && tool == "tart")
        }
    }

    @Test("MacOSLiveAdapter and production callers enforce non-sticky per-request allowHostWindow consent")
    func macOSNonStickyAndExplicitConsentEndToEnd() throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let mock = MockCommandExecutor { spec in
            let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
            if bin == "which" || bin == "tart" { return .init(exitCode: 127) }
            if bin == "screencapture", let out = spec.arguments.last {
                try? fakePNG.write(to: URL(fileURLWithPath: out))
                return .init(exitCode: 0)
            }
            return .init(exitCode: 0)
        }
        let adapter = MacOSLiveAdapter(executor: mock, activationSettleMilliseconds: 0)
        let sticky = LiveSession(
            sessionId: "macos-sticky-2a", platform: .macos, device: "im.mochie.app",
            posture: .desktop, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z",
            metadata: ["mode": "local-window", "allowHostWindow": "1", "bundleId": "im.mochie.app"]
        )
        let route = RouteDefinition(id: "home", title: "Home", group: "Primary", deepLink: "mochie://home", fixtures: [], platforms: [.macos])
        let manifest = RouteManifest(version: "1.0", app: "Mochie", deepLinkScheme: "mochie", routes: [route], flows: [])
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-w2a-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let outPNG = tmpDir.appendingPathComponent("cap.png").path

        #expect(throws: LiveRuntimeError.self) { _ = try adapter.resolveIsolatedTargetHost(session: sticky, allowHostWindow: false) }
        #expect(throws: LiveRuntimeError.self) { _ = try adapter.navigate(route: route, deepLink: "mochie://home", fixture: nil, theme: .dark, session: sticky) }
        #expect(throws: LiveRuntimeError.self) { _ = try adapter.input(action: .tap(x: 10, y: 10, target: nil), session: sticky) }
        #expect(throws: LiveRuntimeError.self) { _ = try adapter.axTree(bundleId: "im.mochie.app", maxDepth: 4, session: sticky) }
        #expect(throws: LiveRuntimeError.self) { _ = try adapter.capture(outputPath: outPNG, session: sticky) }
        #expect(mock.executedSpecs.allSatisfy { let b = URL(fileURLWithPath: $0.executable).lastPathComponent; return b == "which" || b == "tart" })

        let clean = LiveSession(sessionId: "clean", platform: .macos, device: "faber-macos", posture: .desktop, host: "local", status: "running", startedAt: "2026-12-28T00:00:00Z", metadata: [:])
        #expect(try adapter.resolveIsolatedTargetHost(session: clean, allowHostWindow: true) == nil)
        let remote = LiveSession(sessionId: "rem", platform: .macos, device: "mini-01", posture: .desktop, host: "mini-01", status: "running", startedAt: "2026-12-28T00:00:00Z", metadata: ["mode": "remote-host"])
        #expect(try adapter.resolveIsolatedTargetHost(session: remote, allowHostWindow: false) == "mini-01")
        #expect(try adapter.resolveIsolatedTargetHost(session: remote, allowHostWindow: true) == "mini-01")

        // Production callers (LiveSessionManager.navigate, input, snapshot) must thread explicit allowHostWindow: true.
        let mgr = LiveSessionManager(
            executor: mock,
            sessionsFileURL: tmpDir.appendingPathComponent("sessions.json"),
            runnerRegistry: RunnerProfileRegistry.loadOrDefault(from: tmpDir.appendingPathComponent("runners.json")),
            liveWallStateURL: tmpDir.appendingPathComponent("wall.json")
        )
        let navReceipt = try mgr.navigate(manifest: manifest, routeId: route.id, platform: .macos, allowHostWindow: true)
        #expect(navReceipt.ok && navReceipt.commands.contains { $0.contains("/usr/bin/open") })
        let tapReceipt = try mgr.input(platform: .macos, action: .tap(x: 12, y: 34, target: nil), allowHostWindow: true)
        #expect(tapReceipt.ok && tapReceipt.commands.contains { $0.contains("cliclick") })
        let snapReceipt = try mgr.snapshot(platform: .macos, outputPath: outPNG, allowHostWindow: true)
        #expect(snapReceipt.ok && snapReceipt.bytes == fakePNG.count)
        let stickyStart = try mgr.start(platform: .macos, options: .init(allowHostWindow: true))
        #expect(throws: LiveRuntimeError.self) {
            _ = try mgr.snapshot(platform: .macos, outputPath: outPNG, allowHostWindow: false, sessionId: stickyStart.sessionId)
        }
    }
}
