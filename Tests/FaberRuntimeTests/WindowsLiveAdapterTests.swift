import FaberProtocol
import FaberRuntime
import Foundation
import Testing

func windowsLifecycleAck(_ invocation: String) -> RuntimeCommandOutput? {
    for action in ["start", "stop"] {
        let marker = "'\(action)' '--session' '"
        if let range = invocation.range(of: marker), let end = invocation[range.upperBound...].firstIndex(of: "'") {
            let session = invocation[range.upperBound..<end]
            return RuntimeCommandOutput(exitCode: 0, stdoutString:
                #"{"ok":true,"action":"\#(action)","session":"\#(session)"}"#)
        }
    }
    return nil
}

@Suite("WindowsLiveAdapter & faber-win-agent.ps1 Tests")
struct WindowsLiveAdapterTests {
    @Test("Windows inspection failures expose a safe command label and exit status only")
    func privateInspectionFailure() throws {
        let executor = MockCommandExecutor { spec in
            RuntimeCommandOutput(exitCode: 255, stdoutString: "private body",
                                 stderrString: "private stderr " + spec.displayString)
        }
        let adapter = WindowsLiveAdapter(executor: executor)
        func expectSafeFailure(_ operation: () throws -> Void) {
            do {
                try operation()
                Issue.record("Expected a guest error")
            } catch LiveRuntimeError.commandFailed(let label, let status, let detail) {
                let safeLabel = label == "Windows guest agent"
                let safeDetail = detail == "Check the guest connection and agent."
                #expect(safeLabel && safeDetail && status == 255)
            } catch {
                Issue.record("Unexpected error type")
            }
        }
        expectSafeFailure { _ = try adapter.axTree(title: "private title", host: "guest.example", proxyJump: "hop.example") }
        expectSafeFailure { _ = try adapter.health(host: "guest.example") }
        let install = try adapter.buildInstallAgentCommand(scriptContent: "private script", host: "guest.example")
        expectSafeFailure { _ = try executor.executeChecked(install) }
        #expect(executor.executedSpecs.count == 3)
        #expect(executor.executedSpecs.allSatisfy { $0.arguments.contains("guest.example") &&
            $0.arguments.last?.contains("-EncodedCommand") == true })
    }

    @Test("Only private guest commands mask underlying launch errors")
    func privateLaunchFailure() throws {
        struct FailedLaunch: RuntimeCommandExecutor {
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                throw LiveRuntimeError.ioFailed(spec.displayString)
            }
        }
        let executor = FailedLaunch()
        let adapter = WindowsLiveAdapter(executor: executor, agentScriptPath: "agent.exe")
        do {
            _ = try adapter.health(host: "guest.example")
            Issue.record("Expected a launch failure")
        } catch LiveRuntimeError.ioFailed(let detail) {
            let safe = detail == "Could not execute Windows guest agent. Check the guest connection and agent."
            #expect(safe)
        }
        let plain = RuntimeCommandSpec(executable: "example", arguments: ["status"])
        do {
            try executor.executeChecked(plain)
            Issue.record("Expected a launch failure")
        } catch LiveRuntimeError.ioFailed(let detail) {
            #expect(detail == plain.displayString)
        }
    }

    @Test func rejectedWindowsStopKeepsRegisteredSession() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = LiveSessionManager(executor: MockCommandExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"ok":true,"action":"stop","session":"other"}"#)
        }, sessionsFileURL: root.appending(path: "sessions.json"))
        let live = LiveSession(sessionId: "s", platform: .windows, device: "desktop", posture: .desktop,
                               host: "desktop.example.invalid", status: "running", startedAt: "")
        try manager.sessionStore.mutateSessions { _ in [live] }
        #expect(throws: LiveRuntimeError.self) {
            try manager.stop(platform: .windows, sessionId: "s", source: "studio")
        }
        #expect(manager.activeSession(for: .windows, sessionId: "s")?.host == live.host)
    }

    @Test(arguments: ["success", "action"])
    func rejectsMismatchedStartEvenWithExactSession(_ field: String) throws {
        let executor = MockCommandExecutor { spec in
            let encoded = spec.arguments.last?.components(separatedBy: "-EncodedCommand ").last ?? ""
            let decoded = WindowsLiveAdapter.decodePowerShellCommand(encoded) ?? ""
            guard let valid = windowsLifecycleAck(decoded)?.stdoutString else {
                Issue.record("Expected a session-bound lifecycle request")
                return RuntimeCommandOutput(exitCode: 1)
            }
            let invalid = field == "success" ? valid.replacingOccurrences(of: "true", with: "false")
                : valid.replacingOccurrences(of: "start", with: "stop")
            return RuntimeCommandOutput(exitCode: 0, stdoutString: invalid)
        }
        let adapter = WindowsLiveAdapter(executor: executor)
        #expect(throws: LiveRuntimeError.self) {
            try adapter.start(options: .init(host: "desktop.example.invalid"))
        }
        #expect(executor.executedSpecs.count == 1)
    }

    @Test func rejectsUnboundLifecycleReplies() throws {
        for body in ["", "not-json", #"{"ok":true}"#,
                     #"{"ok":false,"session":"s","action":"stop"}"#,
                     #"{"ok":true,"session":"other","action":"stop"}"#,
                     #"{"ok":true,"session":"s","action":"start"}"#] {
            let adapter = WindowsLiveAdapter(executor: MockCommandExecutor { _ in
                RuntimeCommandOutput(exitCode: 0, stdoutString: body)
            })
            #expect(throws: LiveRuntimeError.self) {
                try adapter.stop(sessionId: "s", host: "desktop.example.invalid")
            }
            #expect(throws: LiveRuntimeError.self) {
                try adapter.start(options: .init(host: "desktop.example.invalid"))
            }
        }
    }

    @Test("P1-10: stop(session:) routes managed Windows VM through windowsToolHost sshUser")
    func stopSessionUsesManagedWindowsToolHost() throws {
        let executor = MockCommandExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"ok":true,"session":"win-managed","action":"stop"}"#)
        }
        let adapter = WindowsLiveAdapter(executor: executor)
        let session = LiveSession(
            sessionId: "win-managed",
            platform: .windows,
            device: "faber-windows",
            posture: .desktop,
            host: "127.0.0.1:2222",
            status: "running",
            startedAt: "2026-12-21T00:00:00Z",
            metadata: [
                "transport": "ssh-win-agent",
                "vmName": "faber-windows",
                "vmPID": "4242",
                "sshUser": "faber",
                "port": "2222",
            ]
        )
        let receipt = try adapter.stop(session: session)
        #expect(receipt.ok)
        let spec = try #require(executor.executedSpecs.first)
        #expect(spec.executable.hasSuffix("/ssh"))
        #expect(spec.arguments.contains("faber@127.0.0.1"))
        #expect(spec.arguments.contains("2222"))
    }

    // MARK: - SSH Connection Parsing & Security

    @Test("SSHConnectionSpec parses standard host, user@host:port, ssh:// URI, explicit port, and ProxyJump")
    func sshConnectionSpecParsing() throws {
        let simple = try SSHConnectionSpec.parse("win11-vm")
        #expect(simple.host == "win11-vm")
        #expect(simple.port == nil)
        #expect(simple.proxyJump == nil)
        #expect(simple.canonicalHostString == "win11-vm")

        let hostPort = try SSHConnectionSpec.parse("faber@127.0.0.1:2222")
        #expect(hostPort.host == "faber@127.0.0.1")
        #expect(hostPort.port == 2222)
        #expect(hostPort.canonicalHostString == "faber@127.0.0.1:2222")

        let sshURI = try SSHConnectionSpec.parse("ssh://faber@127.0.0.1:2222", explicitProxyJump: "m4-mini")
        #expect(sshURI.host == "faber@127.0.0.1")
        #expect(sshURI.port == 2222)
        #expect(sshURI.proxyJump == "m4-mini")

        let explicitOverride = try SSHConnectionSpec.parse("faber@127.0.0.1:2222", explicitPort: 2200)
        #expect(explicitOverride.port == 2200)
    }

    @Test("SSHConnectionSpec rejects malicious hosts, invalid ports, and bad ProxyJump values")
    func sshConnectionSpecRejectsInvalid() {
        let badInputs = [
            "-oProxyCommand=id",
            "faber@127.0.0.1:0",
            "faber@127.0.0.1:70000",
            "faber@127.0.0.1:abc",
            "host;whoami",
            "host && id",
            "",
        ]
        for bad in badInputs {
            #expect(throws: LiveRuntimeError.self) {
                _ = try SSHConnectionSpec.parse(bad)
            }
        }

        #expect(throws: LiveRuntimeError.self) {
            _ = try SSHConnectionSpec(host: "faber@127.0.0.1", port: 2222, proxyJump: "-oEvil=1")
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try SSHConnectionSpec(host: "faber@127.0.0.1", port: -1)
        }
    }

    // MARK: - PowerShell Quoting & UTF-16LE Encoding

    @Test("PowerShell single quoting and UTF-16LE EncodedCommand round-trip safely")
    func powerShellQuotingAndEncoding() throws {
        let tricky = "O'Brien $(rm -rf /) `calc` ; | & 中文"
        let quoted = WindowsLiveAdapter.powerShellQuote(tricky)
        #expect(quoted == "'O''Brien $(rm -rf /) `calc` ; | & 中文'")

        let encoded = WindowsLiveAdapter.encodePowerShellCommand(quoted)
        // Base64 contains strictly [A-Za-z0-9+/=] — zero cmd.exe or sh metacharacters
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        #expect(encoded.unicodeScalars.allSatisfy { allowed.contains($0) })

        let decoded = try #require(WindowsLiveAdapter.decodePowerShellCommand(encoded))
        #expect(decoded == quoted)
    }

    // MARK: - SSH Port & ProxyJump Command Generation

    @Test("WindowsLiveAdapter emits ssh -o BatchMode=yes -p 2222 -J <jump> with PowerShell EncodedCommand")
    func sshPortAndProxyJumpCommandGeneration() throws {
        let adapter = WindowsLiveAdapter(executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) })

        let cmd = try adapter.buildCaptureCommand(
            process: "Mochie",
            title: "Settings",
            host: "faber@127.0.0.1",
            port: 2222,
            proxyJump: "m4-runner"
        )
        #expect(cmd.executable == "/usr/bin/ssh")
        #expect(cmd.arguments.prefix(16) == [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=2m",
            "-o", "ControlPath=\(SSHCommandBuilder.controlPathTemplate)",
            "-p", "2222",
            "-J", "m4-runner",
            "--", "faber@127.0.0.1",
        ])

        let remote = try #require(cmd.arguments.last)
        #expect(remote.hasPrefix("powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand "))
        let b64 = String(remote.dropFirst("powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ".count))
        let decoded = try #require(WindowsLiveAdapter.decodePowerShellCommand(b64))
        #expect(decoded.contains("faber-win-agent.ps1"))
        #expect(decoded.contains("'capture' '--base64' '--process' 'Mochie' '--title' 'Settings'"))
    }

    @Test("WindowsLiveAdapter command builders cover health, theme, open, tap, type, key, swipe, posture, ax-tree, install")
    func allCommandBuilders() throws {
        let adapter = WindowsLiveAdapter(
            executor: MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0) },
            agentScriptPath: "C:\\Users\\faber\\.faber\\faber-win-agent.ps1"
        )

        func decode(_ spec: RuntimeCommandSpec) throws -> String {
            let remote = try #require(spec.arguments.last)
            let b64 = remote.components(separatedBy: "-EncodedCommand ").last ?? remote
            return try #require(WindowsLiveAdapter.decodePowerShellCommand(b64))
        }

        let health = try decode(adapter.buildHealthCommand(host: "faber@127.0.0.1:2222"))
        #expect(health.contains("'C:\\Users\\faber\\.faber\\faber-win-agent.ps1' 'health'"))

        let theme = try decode(adapter.buildThemeCommand(theme: .dark, host: "faber@127.0.0.1:2222"))
        #expect(theme.contains("'theme' 'dark'"))

        let nav = try decode(adapter.buildNavigateCommand(url: "mochie://settings?tab=audio", fixture: nil, host: "faber@127.0.0.1:2222"))
        #expect(nav.contains("'open' 'mochie://settings?tab=audio'"))

        let tapCoords = try decode(adapter.buildInputCommand(action: .tap(x: 120.4, y: 240.6, target: nil), process: "Mochie", host: "faber@127.0.0.1:2222"))
        #expect(tapCoords.contains("'tap' '--target' '120,241' '--process' 'Mochie'"))

        let typeCmd = try decode(adapter.buildInputCommand(action: .type(text: "Hello 'Win11'", target: "SearchBox"), process: "Mochie", host: "faber@127.0.0.1:2222"))
        #expect(typeCmd.contains("'type' '--text' 'Hello ''Win11''' '--target' 'SearchBox' '--process' 'Mochie'"))

        let keyCmd = try decode(adapter.buildInputCommand(action: .key(name: "Enter"), host: "faber@127.0.0.1:2222"))
        #expect(keyCmd.contains("'key' '--name' 'Enter'"))

        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.buildInputCommand(action: .key(name: "Enter; calc.exe"), host: "faber@127.0.0.1:2222")
        }

        let dragCmd = try decode(adapter.buildInputCommand(action: .swipe(x1: 10, y1: 20, x2: 300, y2: 20, durationMs: 300), host: "faber@127.0.0.1:2222"))
        #expect(dragCmd.contains("'input' 'drag' '--x1' '10' '--y1' '20' '--x2' '300' '--y2' '20' '--duration-ms' '300'"))

        let postureCmd = try decode(adapter.buildInputCommand(action: .posture(.desktop), process: "Mochie", host: "faber@127.0.0.1:2222"))
        #expect(postureCmd.contains("'input' 'resize' '--width' '1920' '--height' '1080' '--process' 'Mochie'"))

        let axCmd = try decode(adapter.buildAXTreeCommand(process: "Mochie", title: nil, maxDepth: 6, host: "faber@127.0.0.1:2222"))
        #expect(axCmd.contains("'ax-tree' '--process' 'Mochie' '--max-depth' '6'"))

        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.buildAXTreeCommand(maxDepth: 99, host: "faber@127.0.0.1:2222")
        }

        let installSpec = try adapter.buildInstallAgentCommand(
            scriptContent: "# test agent\nWrite-Output 'ok'\n",
            host: "faber@127.0.0.1",
            port: 2222,
            proxyJump: "m4-runner"
        )
        #expect(installSpec.executable == "/usr/bin/ssh")
        #expect(installSpec.arguments.contains("-p"))
        #expect(installSpec.arguments.contains("2222"))
        #expect(installSpec.arguments.contains("-J"))
        #expect(installSpec.arguments.contains("m4-runner"))
        let installDecoded = try decode(installSpec)
        #expect(installDecoded.contains("faber-win-agent.ps1"))
        #expect(installDecoded.contains("FromBase64String"))
    }

    // MARK: - JSON & PNG Protocol Round-Trips

    @Test("Health JSON, AX tree JSON, and raw/base64 PNG decoding handle valid payloads and reject malformed output")
    func protocolParsingAndErrors() throws {
        // UTF-8 BOM + health JSON
        let bomHealth = "\u{FEFF}{\"ok\":true,\"agentVersion\":\"1.0.0\",\"osVersion\":\"Windows 11\",\"arch\":\"ARM64\",\"dpiScale\":2.0,\"theme\":\"light\",\"dotnetVersion\":\"9.0.0\",\"hostname\":\"WIN-VM\"}\r\n"
        let health = try WindowsLiveAdapter.parseHealthJSON(Data(bomHealth.utf8))
        #expect(health.ok)
        #expect(health.arch == "ARM64")
        #expect(health.dpiScale == 2.0)
        #expect(health.theme == "light")
        #expect(health.hostname == "WIN-VM")

        #expect(throws: LiveRuntimeError.self) {
            _ = try WindowsLiveAdapter.parseHealthJSON(Data("not json".utf8))
        }

        // Nested AX tree JSON
        let axJSON = """
        {
          "automationId": "MainWindow",
          "name": "Mochie",
          "controlType": "Window",
          "bounds": { "x": 100, "y": 50, "width": 1200, "height": 800 },
          "isEnabled": true,
          "hasKeyboardFocus": false,
          "children": [
            {
              "automationId": "RecordButton",
              "name": "Start Recording",
              "controlType": "Button",
              "bounds": { "x": 140, "y": 120, "width": 120, "height": 36 },
              "isEnabled": true,
              "hasKeyboardFocus": true,
              "children": []
            }
          ]
        }
        """
        let tree = try WindowsLiveAdapter.parseAXTreeJSON(Data(axJSON.utf8))
        #expect(tree.automationId == "MainWindow")
        #expect(tree.bounds == WindowsAXBounds(x: 100, y: 50, width: 1200, height: 800))
        #expect(tree.children.count == 1)
        #expect(tree.children[0].automationId == "RecordButton")
        #expect(tree.children[0].hasKeyboardFocus)

        #expect(throws: LiveRuntimeError.self) {
            _ = try WindowsLiveAdapter.parseAXTreeJSON(Data("{}".utf8))
        }

        // PNG decoding: both raw and base64 with CRLF
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])
        #expect(try WindowsLiveAdapter.decodeCapturedPNG(png) == png)
        let b64WithCRLF = Data((png.base64EncodedString() + "\r\n").utf8)
        #expect(try WindowsLiveAdapter.decodeCapturedPNG(b64WithCRLF) == png)

        // Reject invalid PNG / non-PNG base64
        #expect(throws: LiveRuntimeError.self) {
            _ = try WindowsLiveAdapter.decodeCapturedPNG(Data("hello world".utf8))
        }
        #expect(throws: LiveRuntimeError.self) {
            _ = try WindowsLiveAdapter.decodeCapturedPNG(Data(Data("not a png".utf8).base64EncodedString().utf8))
        }
    }

    @Test("LiveSessionManager orchestrates Windows axTree, start with port/proxyJump, captureMatrix, and error propagation")
    func sessionManagerWindowsIntegration() throws {
        let fakePNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let axJSON = """
        {"automationId":"Root","name":"Mochie","controlType":"Window","bounds":{"x":0,"y":0,"width":1440,"height":900},"isEnabled":true,"hasKeyboardFocus":true,"children":[]}
        """

        let mock = MockCommandExecutor { spec in
            if let remote = spec.arguments.last,
               let range = remote.range(of: "-EncodedCommand ") {
                let decoded = WindowsLiveAdapter.decodePowerShellCommand(String(remote[range.upperBound...])) ?? ""
                if let ack = windowsLifecycleAck(decoded) { return ack }
                if decoded.contains("'ax-tree'") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: axJSON)
                }
                if decoded.contains("'capture'") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: fakePNG.base64EncodedString())
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "{\"ok\":true}\n")
            }
            return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "unexpected non-SSH command")
        }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-win-mgr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let manager = LiveSessionManager(
            executor: mock,
            sessionsFileURL: tmp.appendingPathComponent("sessions.json")
        )

        let session = try manager.start(
            platform: .windows,
            options: LiveStartOptions(
                posture: .desktop,
                host: "faber@127.0.0.1",
                port: 2222,
                proxyJump: "m4-runner",
                bundleId: "Mochie"
            )
        )
        #expect(session.host == "faber@127.0.0.1:2222")
        #expect(session.metadata["port"] == "2222")
        #expect(session.metadata["proxyJump"] == "m4-runner")
        #expect(session.metadata["bundleId"] == "Mochie")

        let axReceipt = try manager.axTree(platform: .windows)
        #expect(axReceipt.ok)
        #expect(axReceipt.tree.name == "Mochie")
        #expect(axReceipt.process == "Mochie")
        #expect(axReceipt.commands.first?.contains("-p 2222") == true)
        #expect(axReceipt.commands.first?.contains("-J m4-runner") == true)

        let manifest = RouteManifest(
            app: "Mochie",
            deepLinkScheme: "mochie",
            routes: [
                RouteDefinition(id: "home", title: "Home", group: "Main", deepLink: "mochie://home", fixtures: [], platforms: [.windows]),
            ]
        )
        let matrix = try manager.captureMatrix(
            manifest: manifest,
            routeSelector: "home",
            platforms: [LivePlatform.windows],
            themes: [LiveTheme.light, LiveTheme.dark],
            outputDirectory: tmp.appendingPathComponent("out", isDirectory: true)
        )
        #expect(matrix.ok)
        #expect(matrix.captures.count == 2)
        #expect(matrix.captures.allSatisfy { $0.bytes == fakePNG.count })
    }

    private func bundledScript() throws -> String {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let scriptURL = packageRoot.appendingPathComponent("tools/faber-win-agent-ps/faber-win-agent.ps1")
        return try String(contentsOf: scriptURL, encoding: .utf8)
    }

    @Test("Bundled tools/faber-win-agent-ps/faber-win-agent.ps1 exists and implements all required subcommands")
    func bundledAgentScriptIntegrity() throws {
        let content = try bundledScript()

        for required in [
            "'health'",
            "'logs'",
            "'theme'",
            "ImmersiveColorSet",
            "AppsUseLightTheme",
            "SystemUsesLightTheme",
            "DWMWA_EXTENDED_FRAME_BOUNDS",
            "PrintWindow",
            "CopyFromScreen",
            "'ax-tree'",
            "UIAutomationClient",
            "'tap'",
            "'type'",
            "InvokePattern",
            "ValuePattern",
            "SendInput",
        ] {
            #expect(content.contains(required), "faber-win-agent.ps1 missing required token: \(required)")
        }
    }

    @Test("Win32 partial input batches cannot be acknowledged or retried")
    func windowsInputAcknowledgement() throws {
        let source = try bundledScript()
        // One P/Invoke declaration and one checked call for every input kind.
        #expect(source.components(separatedBy: "SendInput(").count == 3)
        #expect(source.contains("uint sent = SendInput(requested, events,"))
        #expect(source.contains("if (sent != requested)"))
        #expect(source.contains("SendChecked(list.ToArray());"))
        #expect(source.contains("SendChecked(move);"))
        #expect(source.components(separatedBy: "SendChecked(inputs);").count == 3)
        let drag = try #require(source.range(of: "public static void Drag("))
        let release = try #require(source.range(of: "SendChecked(up);"))
        #expect(source[drag.upperBound..<release.lowerBound].contains("finally"))

        let guest = MockCommandExecutor { _ in
            RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "partial input batch")
        }
        let live = LiveSession(sessionId: "sample", platform: .windows, device: nil, posture: .desktop,
            host: "127.0.0.1:2222", status: "running", startedAt: "")
        #expect(throws: LiveRuntimeError.self) {
            try DesktopObservationDriver(executor: guest).send(.key(name: "Enter"), session: live)
        }
        #expect(guest.executedSpecs.count == 1)
    }

    @Test("UIA leaves at depth 16 keep their measured bounds and event bursts span multiple cursor pages")
    func windowsTreeAndLogCapacity() throws {
        let source = try bundledScript()
        #expect(source.contains("ConvertTo-Json -Depth 64 -Compress"))
        #expect(source.contains("Get-WinEvent -LogName Application -MaxEvents 2000"))
        #expect(source.contains("[array]::Reverse($events)"))
        var node = LiveAXNode(automationId: "action", name: "Open", controlType: "Button",
                              bounds: .init(x: 9, y: 10, width: 44, height: 32),
                              isEnabled: true, hasKeyboardFocus: false)
        for level in 1...16 {
            node = LiveAXNode(automationId: "group-\(level)", name: "", controlType: "Group",
                              bounds: .init(x: 0, y: 0, width: 500, height: 400),
                              isEnabled: true, hasKeyboardFocus: false, children: [node])
        }
        var decoded = try WindowsLiveAdapter.parseAXTreeJSON(JSONEncoder().encode(node))
        for _ in 1...16 { decoded = try #require(decoded.children.first) }
        #expect(decoded.automationId == "action")
        #expect(decoded.bounds == LiveAXBounds(x: 9, y: 10, width: 44, height: 32))

        let events = (1...2000).map { "event \($0)" }.joined(separator: "\r\n")
        let guest = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 0, stdoutString: events) }
        let live = LiveSession(sessionId: "sample", platform: .windows, device: nil, posture: .desktop,
            host: "127.0.0.1:2222", status: "running", startedAt: "")
        let lines = try DesktopObservationDriver(executor: guest).logs(live)
        #expect(lines.count == 2000)
        var ring = LogRingBuffer()
        for line in lines { ring.append(level: line.level, message: line.message) }
        let first = try ring.page(after: 0, limit: 200)
        #expect(first.lines.first?.message == "event 1" && first.next == 200 && first.lost == 0)
        let last = try ring.page(after: 1800, limit: 200)
        #expect(last.lines.last?.message == "event 2000" && last.next == 2000 && last.lost == 0)
    }

    @Test("WindowsLiveAdapter infers process from custom deep-link scheme and auto-launches on missing window")
    func windowsCaptureInfersProcessAndRetriesViaDeepLink() throws {
        #expect(WindowsLiveAdapter.inferredProcessName(fromDeepLink: "mochie://route/auth?fixture=Populated") == "mochie")
        #expect(WindowsLiveAdapter.inferredProcessName(fromDeepLink: "https://app.mochie.cn/auth") == nil)
        #expect(WindowsLiveAdapter.inferredProcessName(fromDeepLink: nil) == nil)

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        var captureAttempts = 0
        var openCount = 0
        let mock = MockCommandExecutor { spec in
            let remote = spec.arguments.last ?? ""
            let b64 = remote.components(separatedBy: "-EncodedCommand ").last ?? ""
            let decoded = WindowsLiveAdapter.decodePowerShellCommand(b64) ?? ""
            if decoded.contains("'capture'") {
                #expect(decoded.contains("'--process' 'mochie'"))
                captureAttempts += 1
                if captureAttempts == 1 {
                    return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "No visible window matched process='mochie'")
                }
                return RuntimeCommandOutput(exitCode: 0, stdoutString: fakePNG.base64EncodedString(), stderrString: "")
            }
            if decoded.contains("'open'") {
                #expect(decoded.contains("mochie://route/auth"))
                openCount += 1
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "{\"ok\":true}", stderrString: "")
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let adapter = WindowsLiveAdapter(executor: mock, activationSettleMilliseconds: 0)
        let session = LiveSession(
            sessionId: "windows-retry-test",
            platform: .windows,
            device: "win-vm",
            posture: .desktop,
            host: "win-runner",
            status: "running",
            startedAt: "2026-12-16T00:00:00Z",
            metadata: ["currentURL": "mochie://route/auth?fixture=Populated&theme=light"]
        )
        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-win-retry-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }

        let receipt = try adapter.capture(outputPath: tmpOut.path, session: session)
        #expect(receipt.ok)
        #expect(receipt.bytes == fakePNG.count)
        #expect(captureAttempts == 2)
        #expect(openCount == 1)
    }

    @Test("Bug #4: WindowsLiveAdapter.axTree(session:) infers process name from deep link and respects explicit hints")
    func windowsAXTreeInfersSessionProcessAndTitle() throws {
        var decodedCommands: [String] = []
        let mock = MockCommandExecutor { spec in
            if let encoded = spec.arguments.last?.components(separatedBy: "-EncodedCommand ").last,
               let decoded = WindowsLiveAdapter.decodePowerShellCommand(encoded) {
                decodedCommands.append(decoded)
            }
            return RuntimeCommandOutput(
                exitCode: 0,
                stdoutString: #"{"automationId":"root","name":"Mochie","controlType":"Window","bounds":{"x":0,"y":0,"width":800,"height":600},"isEnabled":true,"hasKeyboardFocus":false,"children":[]}"#
            )
        }
        let adapter = WindowsLiveAdapter(executor: mock)
        let inferredSession = LiveSession(
            sessionId: "win-ax-1",
            platform: .windows,
            device: "win-vm",
            posture: .desktop,
            host: "win-runner.example.test",
            status: "running",
            startedAt: "2026-12-25T00:00:00Z",
            metadata: ["currentURL": "mochie://route/home", "windowTitle": "Mochie"]
        )
        let receipt = try adapter.axTree(maxDepth: 6, session: inferredSession)
        #expect(receipt.ok)
        #expect(receipt.process == "mochie")
        #expect(receipt.title == "Mochie")
        #expect(decodedCommands.last?.contains("'--process' 'mochie'") == true)
        #expect(decodedCommands.last?.contains("'--title' 'Mochie'") == true)

        let explicitSession = LiveSession(
            sessionId: "win-ax-2",
            platform: .windows,
            device: "win-vm",
            posture: .desktop,
            host: "win-runner.example.test",
            status: "running",
            startedAt: "2026-12-25T00:00:00Z",
            metadata: ["bundleId": "CustomApp.exe", "currentURL": "mochie://route/home"]
        )
        let explicitReceipt = try adapter.axTree(maxDepth: 4, session: explicitSession)
        #expect(explicitReceipt.process == "CustomApp.exe")
        #expect(decodedCommands.last?.contains("'--process' 'CustomApp.exe'") == true)

        // Explicit --title without explicit process must NOT inject an inferred URL-scheme --process.
        let titleOnlySession = LiveSession(
            sessionId: "win-ax-3",
            platform: .windows,
            device: "win-vm",
            posture: .desktop,
            host: "win-runner.example.test",
            status: "running",
            startedAt: "2026-12-25T00:00:00Z",
            metadata: ["currentURL": "demo://home"]
        )
        _ = try adapter.axTree(title: "File Explorer", maxDepth: 4, session: titleOnlySession)
        #expect(decodedCommands.last?.contains("'--title' 'File Explorer'") == true)
        #expect(decodedCommands.last?.contains("'--process'") == false)
    }

    @Test("Bug #4: faber-win-agent.ps1 script contract skips console windows, allows File Explorer title lookups, and verifies Session 1+ task launch")
    func windowsAgentScriptStructureAndSessionBridge() throws {
        // Note: validates PowerShell script contract on macOS; live Windows Session 1+ execution requires a Windows host.
        let scriptURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("tools/faber-win-agent-ps/faber-win-agent.ps1")
        let script = try String(contentsOf: scriptURL, encoding: .utf8)

        // Non-console AX enumeration guards + File Explorer explicit title carve-out
        #expect(script.contains("IsConsoleOrShellWindow"))
        #expect(script.contains("allowFileExplorer"))
        #expect(script.contains("CabinetWClass"))
        #expect(script.contains("ExploreWClass"))
        #expect(script.contains("ConsoleWindowClass"))
        #expect(script.contains("CASCADIA_HOSTING_WINDOW_CLASS"))
        #expect(script.contains("windowsterminal"))
        #expect(script.contains("AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition)"))
        #expect(script.contains("$parsed.Options.ContainsKey('app')"))

        // Session 0 -> Session 1+ interactive launch bridge sets $registered AFTER Start-ScheduledTask and verifies execution.
        #expect(script.contains("Start-ProcessInInteractiveSession"))
        let startIdx = script.range(of: "Start-ScheduledTask -TaskName $taskName -ErrorAction Stop")
        let regIdx = script.range(of: "$registered = $true")
        #expect(startIdx != nil && regIdx != nil && startIdx!.lowerBound < regIdx!.lowerBound)
        #expect(script.contains("Get-ScheduledTaskInfo -TaskName $taskName"))
        #expect(script.contains("LastTaskResult"))
        #expect(script.contains("schtasks /Create /TN \"$taskName\""))
        #expect(script.contains("schtasks /Query /TN \"$taskName\" /V /FO LIST"))
        #expect(script.contains("0xc000027b"))
        #expect(script.contains("@('capture', 'ax-tree', 'open', 'launch', 'navigate'"))

        var braceDepth = 0
        for ch in script {
            if ch == "{" { braceDepth += 1 }
            else if ch == "}" { braceDepth -= 1 }
        }
        #expect(braceDepth == 0)
        #expect(script.contains("GetForegroundWindowInfo"))
        #expect(script.contains("'foreground'"))
    }

    @Test("Wave 1: Windows/macOS/Linux foreground metadata helpers stay backward-compatible and accurate")
    func wave1ForegroundMetadataParsing() throws {
        // Legacy health JSON without foreground fields decodes cleanly as nil.
        let legacyHealth = try WindowsLiveAdapter.parseHealthJSON(Data(
            #"{"ok":true,"osVersion":"Windows 11","arch":"ARM64","dpiScale":1.0,"theme":"dark","dotnetVersion":"8.0"}"#.utf8
        ))
        #expect(legacyHealth.foregroundApp == nil)
        #expect(legacyHealth.foregroundWindowTitle == nil)

        // Enriched health & foreground JSON preserve values.
        let enrichedHealth = try WindowsLiveAdapter.parseHealthJSON(Data(
            #"{"ok":true,"osVersion":"Windows 11","arch":"ARM64","dpiScale":1.0,"theme":"dark","dotnetVersion":"8.0","foregroundApp":"Mochie","foregroundWindowTitle":"Mochie Studio"}"#.utf8
        ))
        #expect(enrichedHealth.foregroundApp == "Mochie")
        #expect(enrichedHealth.foregroundWindowTitle == "Mochie Studio")

        let fg = try WindowsLiveAdapter.parseForegroundJSON(Data(
            #"{"ok":true,"foregroundApp":"Claviger","foregroundWindowTitle":"Claviger — Vault"}"#.utf8
        ))
        #expect(fg.foregroundApp == "Claviger")
        #expect(fg.foregroundWindowTitle == "Claviger — Vault")

        // start() records optional foreground metadata when returned by agent, while accepting legacy replies.
        let startExec = MockCommandExecutor { spec in
            let encoded = spec.arguments.last?.components(separatedBy: "-EncodedCommand ").last ?? ""
            let decoded = WindowsLiveAdapter.decodePowerShellCommand(encoded) ?? ""
            let marker = "'start' '--session' '"
            let range = decoded.range(of: marker)!
            let end = decoded[range.upperBound...].firstIndex(of: "'")!
            let sid = decoded[range.upperBound..<end]
            return RuntimeCommandOutput(
                exitCode: 0,
                stdoutString: #"{"ok":true,"action":"start","session":"\#(sid)","foregroundApp":"Mochie","foregroundWindowTitle":"Mochie Window"}"#
            )
        }
        let session = try WindowsLiveAdapter(executor: startExec).start(options: .init(host: "desktop.example.invalid"))
        #expect(session.metadata["foregroundApp"] == "Mochie")
        #expect(session.metadata["foregroundWindowTitle"] == "Mochie Window")

        // MacOSLiveAdapter never falsely claims target bundleId is foreground when another app owns focus.
        let occludedID = GuestProcessIdentity(
            bundleIdentifier: "com.lixiaolai.claviger",
            pid: 100,
            launchGeneration: "gen-1",
            executablePath: "/Applications/Claviger.app/Contents/MacOS/Claviger",
            binarySHA256: String(repeating: "a", count: 64),
            isFrontmost: false,
            foregroundWindowTitle: "Mochie",
            foregroundWindowOwnerPID: 200,
            foregroundWindowID: 42
        )
        let occludedMeta = MacOSLiveAdapter.foregroundMetadata(from: occludedID)
        #expect(occludedMeta.app == nil)
        #expect(occludedMeta.windowTitle == "Mochie")

        let frontID = GuestProcessIdentity(
            bundleIdentifier: "com.lixiaolai.claviger",
            pid: 100,
            launchGeneration: "gen-1",
            executablePath: "/Applications/Claviger.app/Contents/MacOS/Claviger",
            binarySHA256: String(repeating: "a", count: 64),
            isFrontmost: true,
            foregroundWindowTitle: "Claviger — Vault",
            foregroundWindowOwnerPID: 100,
            foregroundWindowID: 42
        )
        let frontMeta = MacOSLiveAdapter.foregroundMetadata(from: frontID)
        #expect(frontMeta.app == "com.lixiaolai.claviger")
        #expect(frontMeta.windowTitle == "Claviger — Vault")

        // Linux bare-metal foreground JSON parser (including inverted-brace guard).
        let linuxFG = try LinuxLiveAdapter.parseForegroundJSON(Data(
            #"{"ok":true,"foregroundApp":"claviger-gtk","foregroundWindowTitle":"Claviger"}"#.utf8
        ))
        #expect(linuxFG.foregroundApp == "claviger-gtk")
        #expect(linuxFG.foregroundWindowTitle == "Claviger")
        #expect(throws: LiveRuntimeError.self) {
            _ = try LinuxLiveAdapter.parseForegroundJSON(Data("}{".utf8))
        }
    }
}
