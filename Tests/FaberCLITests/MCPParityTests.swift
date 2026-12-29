import Darwin
import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Orthogonal CLI and 20-tool MCP parity")
struct MCPParityTests {
    @Test("A malformed or rejected daemon list is never a successful empty list")
    func daemonInventoryEnvelope() throws {
        for json in [
            "{}", #"{"sessions":null}"#, #"{"sessions":[{}]}"#,
            #"{"ok":false,"sessions":[]}"#, #"{"ok":"false","sessions":[]}"#,
            #"{"sessions":[{"session":"s","platform":"web","targetId":" ","epoch":1}]}"#
        ] {
            #expect(throws: (any Error).self) { try decodeSessionInventory(Data(json.utf8)) }
        }
        let empty = try decodeSessionInventory(Data(#"{"sessions":[]}"#.utf8))
        #expect(empty.sessions.isEmpty)
        let full = #"{"sessions":[{"session":"s","platform":"web","targetId":"id","epoch":1,"extra":42}]}"#
        let inventory = try decodeSessionInventory(Data(full.utf8))
        #expect(inventory.raw.first?["extra"] as? Int == 42)
        #expect(inventory.sessions.first?.session == "s")
    }

    @Test("An empty local inventory never certifies Workbench health on CLI or MCP")
    func emptyLocalInventory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for mcp in [false, true] {
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = try Self.locateFaberBinary()
            process.arguments = mcp ? ["mcp"] : ["status", "--json"]
            process.environment = [
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "FABER_CONTROL_MODE": "local",
                "FABER_HOME": root.path,
                "FABER_WEB_TRANSPORT": "memory",
            ]
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            if mcp {
                let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"faber_status","arguments":{}}}"#
                try input.fileHandleForWriting.write(contentsOf: Data(request.utf8))
            }
            try input.fileHandleForWriting.close()
            var bytes = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            if mcp {
                let envelope = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
                let result = try #require(envelope?["result"] as? [String: Any])
                #expect(result["isError"] as? Bool == true)
                let content = try #require(result["content"] as? [[String: String]])
                bytes = Data(try #require(content.first?["text"]).utf8)
            }
            let report = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            #expect(report["ok"] as? Bool == false)
            #expect(report["verified"] as? Bool == false)
            #expect(report["status"] as? String == "SKIPPED")
            #expect((report["sessions"] as? [Any])?.isEmpty == true)
            #expect((report["workbench"] as? [String: Any])?["verification"] as? String == "notRun")
        }
    }

    @Test("A nonempty daemon inventory can contain no active session")
    func sessionStateEvidence() {
        func state(_ status: String?, error: String? = nil) -> UInt8 {
            OrthogonalCommands.sessionInventoryState(DaemonSessionSummary(
                session: "session", targetId: "linux-kde", platform: "linux", status: status,
                epoch: 1, linuxRefreshError: error
            ))
        }
        #expect(state("running") == 1)
        #expect(state("paused") == 0)
        #expect(state("suspended") == 0)
        #expect(state("unverified") == 2)
        #expect(state(nil) == 2)
        #expect(state("running", error: "refresh failed") == 2)
    }

    @Test("MCP tool outcome honors explicit failure evidence independently of process exit")
    func toolResultEvidence() throws {
        let rows: [(String, Int32, Bool)] = [
            (#"{"ok":false,"scope":"localInventory"}"#, 0, true),
            (#"{"ok":true,"verified":false,"status":"INVENTORY"}"#, 0, false),
            (#"{"ok":true,"verdict":"FAIL"}"#, 0, true),
            (#"{"status":"SKIPPED","verified":false}"#, 0, true),
            (#"{"overallVerdict":"SKIPPED"}"#, 0, true),
            (#"{"exitCode":3}"#, 0, true),
            (#"{"ok":true}"#, 1, true),
            (#"{"ok":true}"#, 0, false),
        ]
        for (json, exit, expected) in rows {
            let output = CLIOutput(stdout: json, stderr: "", exitCode: exit)
            let result = MCPTransport.toolResult(output, includeStructuredContent: true)
            #expect(result["isError"] as? Bool == expected)
            #expect(result["structuredContent"] != nil)
            #expect((result["content"] as? [[String: String]])?.first?["text"] == json)
        }
    }

    @Test("Persistent MCP clients receive each reply before writing the next request or closing stdin")
    func persistentPipe() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-mcp-pipe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = try Self.locateFaberBinary()
        process.arguments = ["mcp"]
        process.environment = try TestFaberEnvironment.isolated(root: root)
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        for id in 1...2 {
            let request = #"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"# + "\n"
            try input.fileHandleForWriting.write(contentsOf: Data(request.utf8))
            var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            try #require(poll(&descriptor, 1, 5000) == 1)
            let response = try JSONSerialization.jsonObject(with: output.fileHandleForReading.availableData)
            #expect((response as? [String: Any])?["id"] as? Int == id)
        }
    }

    @Test("tools/list exposes the twenty orthogonal tools")
    func listsTwentyTools() throws {
        let data = try #require(MCPServer.handleMessageData(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tools = try #require((object["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = tools.compactMap { $0["name"] as? String }
        #expect(names == MCPServer.orthogonalToolNames)
        let target = try #require(tools.first { $0["name"] as? String == "faber_target" })
        let schema = try #require(target["inputSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        #expect(["device", "posture", "bundleId", "manifest", "route", "path", "name", "dryRun", "sha256"].allSatisfy(properties.keys.contains))
        for (tool, option) in [("faber_inspect", "limit"), ("faber_act", "timeoutMs"), ("faber_matrix", "webObserve"), ("faber_matrix", "webRun")] {
            let declaration = try #require(tools.first { $0["name"] as? String == tool })
            let input = try #require(declaration["inputSchema"] as? [String: Any])
            #expect((input["properties"] as? [String: Any])?[option] != nil)
        }
    }

    @Test("Browser observations and frozen queries reject mixed capture parameters before dispatch")
    func webMatrixOptions() {
        for args in [["--web-observe", "plan.json", "--web-run", "id"],
                     ["--web-run", "id", "--targets", "test"],
                     ["--web-observe", "plan.json", "--manifest", "other.yaml"]] {
            #expect(CLIRunner.run(arguments: ["matrix"] + args + ["--json"]).exitCode == 2)
        }
    }

    @Test("MCP plans mobile provisioning and local HarmonyOS discovery with no side effects")
    func mobilePlans() throws {
        // Run the planner in a separate process. A live developer daemon and
        // concurrent tests may both change the caller's default control mode.
        func plan(_ arguments: [String: Any]) throws -> String {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-mcp-plan-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let task = Process(), input = Pipe(), output = Pipe()
            task.executableURL = try Self.locateFaberBinary()
            task.arguments = ["mcp"]
            task.environment = try TestFaberEnvironment.isolated(
                root: root,
                base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
                overrides: ["FABER_CONTROL_MODE": "local"]
            )
            task.standardInput = input
            task.standardOutput = output
            try task.run()
            let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "faber_target", "arguments": arguments]]
            input.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject: request) + Data([10]))
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            #expect(task.terminationStatus == 0)
            let response = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let result = try #require(response["result"] as? [String: Any])
            return try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        }
        for platform in ["ios", "android", "harmony"] {
            let result = try plan(["op": "provision", "platform": platform, "name": "Proof", "dryRun": true])
            #expect(result.contains("planned") && result.contains("Proof"))
        }
        let result = try plan(["op": "import", "platform": "harmony", "dryRun": true])
        #expect(result.contains("planned") && result.contains("scan"))
    }

    @Test("Desktop target provisioning and set agree across CLI and MCP", arguments: LinuxDesktop.allCases)
    func desktopParity(_ desktop: LinuxDesktop) throws {
        let manifest = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".yaml")
        defer { try? FileManager.default.removeItem(at: manifest) }
        let id = "linux-\(desktop.rawValue)"
        try """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          \(id): {platform: linux, desktop: \(desktop.rawValue), posture: desktop}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        let up = try CLIParser.parseTarget(["up", "--id", id, "--manifest", manifest.path, "--json"])
        let mcp = try MCPServer.buildTargetCommand(["op": "up", "id": id, "manifest": manifest.path])
        #expect(up == mcp)
        #expect(up == .target(.up(id: id, url: "", width: 1120, height: 740, platform: "linux",
                                  manifest: manifest.path, device: desktop.defaultDevice, posture: "desktop", json: true)))
        #expect(throws: (any Error).self) {
            try CLIParser.parseTarget(["up", "--id", id, "--manifest", manifest.path, "--device", "other"])
        }
        let change = try CLIParser.parseTarget(["set", "--id", id, "--route", "prefs", "--theme", "dark",
                                                 "--width", "950", "--height", "700", "--json"])
        let action = try MCPServer.buildTargetCommand(["op": "set", "id": id, "route": "prefs", "theme": "dark",
                                                       "width": 950, "height": 700])
        #expect(change == action)
        #expect(throws: (any Error).self) { try CLIParser.parseTarget(["set", "--id", id, "--width", "900"]) }
        #expect(throws: (any Error).self) { try MCPServer.buildTargetCommand(["op": "set", "priority": 1, "route": "prefs"]) }
        #expect(throws: (any Error).self) { try MCPServer.buildTargetCommand(["op": "set", "width": "bad", "height": "bad"]) }
        #expect(throws: (any Error).self) { try MCPServer.buildTargetCommand(["op": "set", "id": id, "height": 660]) }
    }

    @Test("Mobile target arguments reject invalid posture and bundle values before contacting the daemon")
    func mobileOptions() {
        for args in [
            ["up", "--platform", "android", "--posture", "missing"],
            ["up", "--platform", "ios", "--bundle-id", "bad app"],
            ["set", "--bundle-id", "org.example.app"],
            ["set", "--posture", "invalid"],
            ["down", "--posture", "phone"],
        ] {
            let response = CLIRunner.run(arguments: ["target"] + args + ["--id", "mobile", "--json"])
            #expect(response.exitCode == 2)
        }
        let help = CLIRunner.run(arguments: ["target", "--help"])
        #expect(help.stdout.contains("--bundle-id") && help.stdout.contains("half-open"))
    }

    @Test("doctor, target, inspect, act, matrix, hig, and pins match across CLI and MCP")
    func cliAndMCPMatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-mcp-parity-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pins = root.appendingPathComponent("pins.json")
        try TestFaberEnvironment.withIsolated(root: root, controlMode: "local", webTransport: "memory", pinsURL: pins) { _ in
            let doctor = CLIRunner.run(arguments: ["doctor", "--platform", "web", "--deep", "--json"])
            #expect(doctor.exitCode == 3)
            let doctorTool = try call("faber_doctor", ["platform": "web", "deep": true])
            #expect(doctorTool.contains("UNKNOWN") && doctorTool.contains("transport"))
            #expect(doctor.stdout.contains("fingerprint") && doctor.stdout.contains("cache"))
            #expect(CLIRunner.run(arguments: ["doctor", "--platform", "wrong", "--json"]).exitCode == 2)

            let up = CLIRunner.run(arguments: ["target", "up", "--id", "webDesktop", "--url", "http://fixture.test/desktop", "--width", "200", "--height", "120", "--json"])
            #expect(up.exitCode == 0)
            let edit = ["target", "set", "--id", "webDesktop", "--json"]
            for options in [[], ["--route", "prefs"], ["--posture", "desktop"],
                            ["--theme", "dark", "--route", "prefs"], ["--theme", " "],
                            ["--width", "600", "--height", "400"], ["--url", "ignored"]] {
                #expect(CLIRunner.run(arguments: edit + options).exitCode == 2)
            }
            #expect(CLIRunner.run(arguments: edit + ["--theme", "light"]).exitCode == 0)
            let inspected = CLIRunner.run(arguments: ["inspect", "--target", "webDesktop", "--logs", "--som", "--json"])
            #expect(inspected.exitCode == 0)
            #expect(inspected.stdout.contains("@e1"))
            #expect(inspected.stdout.contains("[REDACTED]"))
            let stale = CLIRunner.run(arguments: ["act", "--target", "webDesktop", "--snapshot", "p999", "tap", "--ref", "@e1", "--action-id", "stale-cli", "--json"])
            #expect(stale.exitCode == 1)
            #expect(stale.stdout.contains("STALE_REF"))
            #expect(stale.stdout.contains("inspect"))

            let manifest = root.appendingPathComponent("faber.yaml")
            try Data(Self.manifest.utf8).write(to: manifest)
            let matrix = CLIRunner.run(arguments: ["matrix", "--manifest", manifest.path, "--json"])
            #expect(matrix.exitCode == 0)
            #expect(matrix.stdout.contains("deskLight"))
            #expect(matrix.stdout.contains("phoneDark"))
            let matrixTool = try call("faber_matrix", ["manifest": manifest.path, "scenarios": ["deskLight"]])
            #expect(matrixTool.contains("deskLight"))
            #expect(!matrixTool.contains("phoneDark"))

            let hig = CLIRunner.run(arguments: ["hig", "list", "--platform", "web", "--json"])
            #expect(hig.exitCode == 0)
            let higTool = try call("faber_hig", ["op": "list", "platform": "web"])
            #expect(higTool.contains("web."))

            let added = CLIRunner.run(arguments: ["pins", "add", "--project", "demo", "--session", "s1", "--target", "webDesktop", "--screen", "inbox", "--nx", "0.2", "--ny", "0.4", "--note", "tight", "--json"])
            #expect(added.exitCode == 0)
            let pinObject = try #require(JSONSerialization.jsonObject(with: Data(added.stdout.utf8)) as? [String: Any])
            let pinID = try #require(pinObject["pinId"] as? String)
            let verified = CLIRunner.run(arguments: ["pins", "verify", "--id", pinID, "--state", "still-failing", "--json"])
            #expect(verified.exitCode == 0)
            #expect(verified.stdout.contains("stillFailing"))
            let brief = CLIRunner.run(arguments: ["pins", "export", "--format", "agent-brief"])
            #expect(brief.exitCode == 0)
            #expect(brief.stdout.contains("do not restyle unpinned elements"))
            #expect(brief.stdout.contains("faber inspect --target webDesktop"))

            let deferred = CLIRunner.run(arguments: ["target", "suspend", "--id", "webDesktop", "--json"])
            #expect(deferred.exitCode == 3)
            let appSeed = CLIRunner.run(arguments: ["app", "seed", "--manifest", manifest.path, "--target", "webDesktop", "--json"])
            #expect(appSeed.exitCode == 2)
            #expect(appSeed.stdout.contains("\"code\" : \"USAGE_ERROR\""))
        }
    }

    @Test("control.sock frames a JSON-RPC body and returns it without a local replay")
    func controlSocketRoundTrip() throws {
        let path = "/tmp/faber-sock-\(UUID().uuidString).sock"
        defer { unlink(path) }
        let fd = try bindSocket(path)
        defer { _ = Darwin.close(fd) }
        #expect(FaberDaemonClient.controlMode(environment: ["FABER_CONTROL_SOCK": path]) == "daemon")
        #expect(FaberDaemonClient.controlMode(environment: ["FABER_CONTROL_SOCK": path, "FABER_CONTROL_MODE": "local"]) == "local")
        let ready = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            ready.signal()
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { _ = Darwin.close(client) }
            var prefix = [UInt8](repeating: 0, count: 4)
            _ = prefix.withUnsafeMutableBytes { Darwin.read(client, $0.baseAddress, 4) }
            let size = prefix.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            var body = [UInt8](repeating: 0, count: Int(size))
            _ = body.withUnsafeMutableBytes { Darwin.read(client, $0.baseAddress, Int(size)) }
            let response = #"{"jsonrpc":"2.0","id":1,"result":{"ok":true,"via":"faberd"}}"#
            var frame = Data()
            var length = UInt32(response.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
            frame.append(contentsOf: response.utf8)
            frame.withUnsafeBytes { _ = Darwin.write(client, $0.baseAddress, frame.count) }
        }
        ready.wait()
        let data = try FaberDaemonClient.forEnvironment(
            ["FABER_CONTROL_SOCK": path, "FABER_CONTROL_MODE": "daemon"]
        ).rawExchange(
            method: "daemon.health",
            params: [:]
        )
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("faberd"))
        #expect(!text.contains("OUTCOME_UNKNOWN"))
    }

    @Test("A dropped control reply after act reports OUTCOME_UNKNOWN and forbids replay")
    func droppedActReply() throws {
        let path = "/tmp/faber-sock-\(UUID().uuidString).sock"
        defer { unlink(path) }
        let fd = try bindSocket(path)
        defer { _ = Darwin.close(fd) }
        DispatchQueue.global().async {
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            defer { _ = Darwin.close(client) }
            var body = [UInt8](repeating: 0, count: 4096)
            _ = body.withUnsafeMutableBytes { Darwin.read(client, $0.baseAddress, $0.count) }
        }
        do {
            _ = try FaberDaemonClient.forEnvironment(["FABER_CONTROL_SOCK": path], timeout: 1.0)
                .callResult(method: "act", params: ["actionId": "one-tap"])
            Issue.record("An unacknowledged action cannot succeed")
        } catch let failure as AgentFailure {
            #expect(failure.code == .outcomeUnknown && failure.retry == .never)
            #expect(failure.actionId == "one-tap" && failure.dispatch == .unknown)
        }
    }

    @Test("Daemon mode CLI and MCP align with DaemonRouter schemas for target, inspect, act, and audit")
    func daemonForwardingParity() throws {
        let dir = URL(fileURLWithPath: "/tmp/fb-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sock = dir.appendingPathComponent("c.sock").path
        let server = try MockDaemonControlServer(socketPath: sock)
        defer { server.stop() }

        let faberBinary = try Self.locateFaberBinary()
        let env = try TestFaberEnvironment.isolated(
            root: dir,
            overrides: [
                "FABER_CONTROL_MODE": "daemon",
                "FABER_CONTROL_SOCK": sock,
            ]
        )

        func runFaber(_ args: [String]) throws -> (exitCode: Int32, stdout: String) {
            let proc = Process()
            proc.executableURL = faberBinary
            proc.arguments = args
            proc.environment = env
            let out = Pipe()
            proc.standardOutput = out
            proc.standardError = Pipe()
            try proc.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        let doctor = try runFaber(["doctor", "--platform", "linux", "--deep", "--json"])
        #expect(doctor.exitCode == 5 && doctor.stdout.contains("INCOMPATIBLE"))
        let health = try runFaber(["daemon", "status", "--json"])
        #expect(health.exitCode == 0 && health.stdout.contains("memoryCeilingBytes"))
        for op in ["snapshot", "restore", "suspend", "resume"] {
            let receipt = try runFaber(["target", op, "--id", "linuxDesktop", "--json"])
            #expect(receipt.exitCode == 0 && receipt.stdout.contains("target." + op))
        }
        let rejected = try runFaber(["target", "up", "--id", "linuxDesktop", "--platform", "linux",
                                     "--device", "faber-linux-qemu", "--json"])
        #expect(rejected.exitCode == 3 && rejected.stdout.contains("capacity"))
        let up = try runFaber(["target", "up", "--id", "mobile", "--platform", "android",
                              "--device", "avd:Fold", "--posture", "half_open", "--bundle-id", "org.example.app", "--json"])
        #expect(up.exitCode == 0)
        let start = try #require(JSONSerialization.jsonObject(with: Data(up.stdout.utf8)) as? [String: Any])
        #expect(start["posture"] as? String == "half-open" && start["device"] as? String == "avd:Fold")
        #expect(start["bundleId"] as? String == "org.example.app" && start["platform"] as? String == "android")
        #expect(start["baseURL"] == nil)
        let set = try runFaber(["target", "set", "--id", "mobile", "--posture", "unfolded", "--json"])
        #expect(set.exitCode == 0 && set.stdout.contains("unfolded") && set.stdout.contains("s-mobile"))
        let before = server.snapshot().methods.count
        let bound = try runFaber(["act", "--target", "mobile", "tap", "--ref", "@e2", "--json"])
        #expect(bound.exitCode == 0 && bound.stdout.contains("\"snapshot\":\"p-mobile\""))
        let missing = try runFaber(["act", "--target", "linuxDesktop", "tap", "--ref", "@e2", "--json"])
        #expect(missing.exitCode == 1 && missing.stdout.contains("STALE_REF") && missing.stdout.contains("inspect"))
        let expiredEpoch = try runFaber(["act", "--target", "mobile", "tap", "--ref", "@e2", "--epoch", "1", "--json"])
        #expect(expiredEpoch.exitCode == 1 && expiredEpoch.stdout.contains("STALE_REF"))
        #expect(Array(server.snapshot().methods.dropFirst(before)) == ["session.list", "act", "session.list", "session.list"])
        let activity = try runFaber(["target", "set", "--id", "linuxDesktop", "--background", "--priority", "-5", "--json"])
        #expect(activity.exitCode == 0 && activity.stdout.contains("background"))
        let inspectOut = try runFaber(["inspect", "--target", "webDesktop", "--json"])
        #expect(inspectOut.exitCode == 0)
        #expect(inspectOut.stdout.contains("\"snapshot\":\"p7\""))

        let actOut = try runFaber(["act", "--target", "webDesktop", "tap", "--ref", "@e1", "--snapshot", "p7", "--epoch", "2", "--json"])
        #expect(actOut.exitCode == 0)
        #expect(actOut.stdout.contains("\"effect\":\"verified\""))

        let auditDir = dir.appendingPathComponent("web", isDirectory: true)
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        let cliAudit = try runFaber(["audit", auditDir.path, "--static", "--live", "--target", "webDesktop", "--platform", "web", "--json"])
        #expect(cliAudit.exitCode == 1)
        #expect(cliAudit.stdout.contains("web.target.hit-area"))

        let mcpProc = Process()
        mcpProc.executableURL = faberBinary
        mcpProc.arguments = ["mcp"]
        mcpProc.environment = env
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        mcpProc.standardInput = inPipe
        mcpProc.standardOutput = outPipe
        mcpProc.standardError = errPipe
        defer {
            try? inPipe.fileHandleForReading.close()
            try? inPipe.fileHandleForWriting.close()
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
        }
        try mcpProc.run()
        try? inPipe.fileHandleForReading.close()
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()

        let mcpReq: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 99,
            "method": "tools/call",
            "params": [
                "name": "faber_audit",
                "arguments": [
                    "path": auditDir.path,
                    "target": "webDesktop",
                    "platform": "web",
                    "static": true,
                    "live": true,
                ],
            ],
        ]
        let mobileRequest: [String: Any] = [
            "jsonrpc": "2.0", "id": 98, "method": "tools/call",
            "params": ["name": "faber_target", "arguments": [
                "op": "up", "id": "mobile", "platform": "harmony", "bundleId": "org.example.harmony", "posture": "folded"
            ]] as [String: Any],
        ]
        var reqData = try JSONSerialization.data(withJSONObject: mobileRequest)
        reqData.append(0x0A)
        for (name, args) in [("faber_inspect", ["target": "mobile", "logs": true, "after": 9, "limit": 7] as [String: Any]),
                             ("faber_act", ["target": "mobile", "op": "tap", "ref": "@e2", "timeoutMs": 8173])] {
            let request: [String: Any] = ["jsonrpc": "2.0", "id": name, "method": "tools/call",
                "params": ["name": name, "arguments": args] as [String: Any]]
            reqData.append(try JSONSerialization.data(withJSONObject: request))
            reqData.append(0x0A)
        }
        reqData.append(try JSONSerialization.data(withJSONObject: mcpReq))
        reqData.append(0x0A)
        let batchData = reqData
        final class MCPIOBox: @unchecked Sendable {
            var stdout = Data()
            var stderr = Data()
            var writeError: (any Error)?
        }
        let mcpIO = MCPIOBox()
        let mcpGroup = DispatchGroup()
        mcpGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? inPipe.fileHandleForWriting.close()
                mcpGroup.leave()
            }
            do {
                try inPipe.fileHandleForWriting.write(contentsOf: batchData)
            } catch {
                mcpIO.writeError = error
            }
        }
        mcpGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            mcpIO.stdout = outPipe.fileHandleForReading.readDataToEndOfFile()
            mcpGroup.leave()
        }
        mcpGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            mcpIO.stderr = errPipe.fileHandleForReading.readDataToEndOfFile()
            mcpGroup.leave()
        }
        mcpGroup.wait()
        mcpProc.waitUntilExit()
        if let writeError = mcpIO.writeError { throw writeError }
        let mcpOut = String(decoding: mcpIO.stdout, as: UTF8.self)
        #expect(mcpOut.contains("web.target.hit-area"))
        #expect(mcpOut.contains("org.example.harmony") && mcpOut.contains("folded"))
        #expect(mcpOut.contains("cursor-forwarded") && mcpOut.contains("timeout-forwarded"))

        let snapshot = server.snapshot()
        #expect(snapshot.methods.contains("inspect"))
        #expect(snapshot.methods.contains("act"))
        #expect(snapshot.methods.contains("audit.run"))
        #expect(snapshot.auditSession == "s-web-1")
        #expect(snapshot.auditTargetPath == auditDir.path)
    }

    private static func locateFaberBinary() throws -> URL {
        try currentBuildCLI()
    }

    private final class MockDaemonControlServer: @unchecked Sendable {
        private let fd: Int32
        private let lock = NSLock()
        private var stopped = false
        private var methods: [String] = []
        private var auditSession: String?
        private var auditTargetPath: String?

        init(socketPath: String) throws {
            let sfd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard sfd >= 0 else { throw TestError(message: "socket") }
            unlink(socketPath)
            var addr = sockaddr_un()
            memset(&addr, 0, MemoryLayout<sockaddr_un>.size)
            addr.sun_family = sa_family_t(AF_UNIX)
            addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutablePointer(to: &addr.sun_path.0) { dest in
                socketPath.withCString { _ = strncpy(dest, $0, 103) }
            }
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sfd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0, Darwin.listen(sfd, 16) == 0 else {
                _ = Darwin.close(sfd)
                throw TestError(message: "bind/listen")
            }
            self.fd = sfd
            let ready = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                ready.signal()
                while let self, !self.lock.withLock({ self.stopped }) {
                    let client = accept(self.fd, nil, nil)
                    if client < 0 { break }
                    self.handle(client: client)
                }
            }
            ready.wait()
        }

        func stop() {
            lock.withLock { stopped = true }
            _ = Darwin.close(fd)
        }

        func snapshot() -> (methods: [String], auditSession: String?, auditTargetPath: String?) {
            lock.withLock { (methods, auditSession, auditTargetPath) }
        }

        private func handle(client: Int32) {
            defer { _ = Darwin.close(client) }
            var prefix = [UInt8](repeating: 0, count: 4)
            guard prefix.withUnsafeMutableBytes({ Darwin.read(client, $0.baseAddress, 4) }) == 4 else { return }
            let size = prefix.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            var body = [UInt8](repeating: 0, count: Int(size))
            var offset = 0
            while offset < Int(size) {
                let n = body.withUnsafeMutableBytes { Darwin.read(client, $0.baseAddress!.advanced(by: offset), Int(size) - offset) }
                if n <= 0 { return }
                offset += n
            }
            guard let req = try? JSONSerialization.jsonObject(with: Data(body)) as? [String: Any],
                  let method = req["method"] as? String else { return }
            let params = req["params"] as? [String: Any] ?? [:]
            lock.withLock {
                methods.append(method)
                if method == "audit.run" {
                    auditSession = params["session"] as? String
                    auditTargetPath = params["targetPath"] as? String
                }
            }
            let result: [String: Any]
            switch method {
            case "daemon.health":
                result = ["memoryCeilingBytes": 1_000_000, "activeHeavyVMs": 1]
            case "target.activity":
                result = params["session"] as? String == "s-linux" && params["background"] as? Bool == true &&
                    params["priority"] as? Int == -5 ? ["background": true] : ["ok": false]
            case "doctor":
                result = ["status": params["platform"] as? String == "linux" && params["deep"] as? Bool == true
                          ? "INCOMPATIBLE" : "INVALID", "exitCode": 5]
            case "target.snapshot", "target.restore", "target.suspend", "target.resume":
                result = ["ok": params["session"] as? String == "s-linux", "operation": method]
            case "session.start":
                if params["platform"] as? String == "linux" {
                    guard params["device"] as? String == "faber-linux-qemu" else { return }
                    result = ["exitCode": 3, "capacity": ["reason": "Managed RAM ceiling exceeded"]]
                } else { result = params }
            case "target.set":
                result = params
            case "session.list":
                result = ["sessions": [["session": "s-web-1", "targetId": "webDesktop", "platform": "web", "epoch": 2, "captureKind": "continuousVideo", "status": "running"],
                                       ["session": "s-mobile", "targetId": "mobile", "platform": "android", "epoch": 3, "snapshot": "p-mobile"],
                                       ["session": "s-linux", "targetId": "linuxDesktop", "platform": "linux", "epoch": 1]]]
            case "inspect":
                if let cursor = params["logs"] as? [String: Int], cursor == ["after": 9, "limit": 7] {
                    result = ["snapshot": "cursor-forwarded"]
                    break
                }
                result = [
                    "session": "s-web-1", "epoch": 2, "snapshot": "p7", "revision": 1, "platform": "web",
                    "frame": ["clean": ["image": "/tmp/clean.png", "px": [1280, 800]], "unit": "csspx", "toPx": [1, 0, 0, 1, 0, 0], "captureKind": "continuousVideo"],
                    "nodes": [], "consistency": "instrumented", "settle": "stable",
                ]
            case "act":
                result = ["session": params["session"] ?? "", "epoch": params["epoch"] ?? 0, "snapshot": params["snapshot"] ?? "",
                          "actionId": params["actionId"] ?? "a1", "dispatch": "sent", "effect": "verified", "settle": "stable",
                          "routeObserved": params["timeoutMs"] as? Int == 8173 ? "timeout-forwarded" : "default"]
            case "audit.run":
                result = ["platform": "web", "status": "fail", "verdict": "FAIL", "exitCode": 1, "findings": [["ruleId": "web.target.hit-area", "tier": "runtime", "severity": "error", "confidence": "measured", "message": "small"]]]
            default:
                result = ["ok": true]
            }
            var response: [String: Any] = ["jsonrpc": "2.0", "id": req["id"] ?? 1]
            if method == "session.start", params["platform"] as? String == "linux" {
                response["error"] = ["code": -32003, "message": "Not enough RAM", "data": result] as [String: Any]
            } else { response["result"] = result }
            let reply = (try? JSONSerialization.data(withJSONObject: response)) ?? Data()
            var frame = Data()
            var len = UInt32(reply.count).bigEndian
            withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
            frame.append(reply)
            frame.withUnsafeBytes { _ = Darwin.write(client, $0.baseAddress, frame.count) }
        }
    }

    private func call(_ name: String, _ arguments: [String: Any]) throws -> String {
        let params: [String: Any] = ["name": name, "arguments": arguments]
        let request: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": params]
        let data = try JSONSerialization.data(withJSONObject: request)
        let response = try #require(MCPServer.handleMessageData(data))
        let object = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any])
        return try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
    }

    private func bindSocket(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TestError(message: "socket") }
        unlink(path)
        var addr = sockaddr_un()
        memset(&addr, 0, MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutablePointer(to: &addr.sun_path.0) { dest in
            path.withCString { _ = strncpy(dest, $0, 103) }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(fd, 1) == 0 else { throw TestError(message: "bind") }
        return fd
    }

    private struct TestError: Error { var message: String }

    private static let manifest = """
    version: 1
    project:
      id: demo
      name: Demo
    targets:
      webDesktop:
        platform: web
        app: "http://fixture.test/desktop"
        posture: desktop
        viewport: [200, 120]
        build:
          on: build
          argv: ["npm", "run", "build"]
          timeoutMs: 1000
      webPhone:
        platform: web
        app: "http://fixture.test/phone"
        posture: phone
        viewport: [120, 200]
    routes:
      home:
        title: Home
        webDesktop:
          open: /desktop
        webPhone:
          open: /phone
    matrix:
      deskLight:
        target: webDesktop
        route: home
        theme: light
      phoneDark:
        target: webPhone
        route: home
        theme: dark
    """
}
