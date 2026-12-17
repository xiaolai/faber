import Darwin
import Foundation
import Testing
@testable import FaberCLI

@Suite("Orthogonal CLI and 12-tool MCP parity")
struct MCPParityTests {
    @Test("tools/list exposes the twelve orthogonal tools")
    func listsTwelveTools() throws {
        let data = try #require(MCPServer.handleMessageData(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tools = try #require((object["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let names = tools.compactMap { $0["name"] as? String }
        #expect(names == MCPServer.orthogonalToolNames)
    }

    @Test("doctor, target, inspect, act, matrix, hig, and pins match across CLI and MCP")
    func cliAndMCPMatch() throws {
        setenv("FABER_WEB_TRANSPORT", "memory", 1)
        setenv("FABER_CONTROL_MODE", "local", 1)
        let pins = FileManager.default.temporaryDirectory.appendingPathComponent("pins-\(UUID().uuidString).json")
        setenv("FABER_PINS_PATH", pins.path, 1)
        defer { unsetenv("FABER_PINS_PATH") }

        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        setenv("FABER_HOME", home.path, 1)
        defer {
            unsetenv("FABER_HOME")
            try? FileManager.default.removeItem(at: home)
        }
        let doctor = CLIRunner.run(arguments: ["doctor", "--platform", "web", "--deep", "--json"])
        #expect(doctor.exitCode == 3)
        let doctorTool = try call("faber_doctor", ["platform": "web", "deep": true])
        #if FABER_APP_STORE
        #expect(doctorTool.contains("direct build"))
        #else
        #expect(doctorTool.contains("UNKNOWN") && doctorTool.contains("transport"))
        #expect(doctor.stdout.contains("fingerprint") && doctor.stdout.contains("cache"))
        #endif
        #expect(CLIRunner.run(arguments: ["doctor", "--platform", "wrong", "--json"]).exitCode == 2)

        let up = CLIRunner.run(arguments: ["target", "up", "--id", "webDesktop", "--url", "http://fixture.test/desktop", "--width", "200", "--height", "120", "--json"])
        #expect(up.exitCode == 0)
        let inspected = CLIRunner.run(arguments: ["inspect", "--target", "webDesktop", "--logs", "--som", "--json"])
        #expect(inspected.exitCode == 0)
        #expect(inspected.stdout.contains("@e1"))
        #expect(inspected.stdout.contains("[REDACTED]"))
        let stale = CLIRunner.run(arguments: ["act", "--target", "webDesktop", "--snapshot", "p999", "tap", "--ref", "@e1", "--action-id", "stale-cli", "--json"])
        #expect(stale.exitCode == 1)
        #expect(stale.stdout.contains("STALE_REF"))
        #expect(stale.stdout.contains("inspect"))

        let manifest = FileManager.default.temporaryDirectory.appendingPathComponent("faber-\(UUID().uuidString).yaml")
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
        #expect(appSeed.exitCode == 3)
        #expect(appSeed.stdout.contains("\"executed\" : false"))
    }

    @Test("control.sock frames a JSON-RPC body and returns it without a local replay")
    func controlSocketRoundTrip() throws {
        let path = "/tmp/faber-sock-\(UUID().uuidString).sock"
        defer { unlink(path) }
        let fd = try bindSocket(path)
        defer { _ = Darwin.close(fd) }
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
        let data = try ControlRouter.roundTrip(
            method: "daemon.health",
            params: [:],
            environment: ["FABER_CONTROL_SOCK": path, "FABER_CONTROL_MODE": "daemon"]
        )
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("faberd"))
        #expect(!text.contains("OUTCOME_UNKNOWN"))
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
        var env = ProcessInfo.processInfo.environment
        env["FABER_CONTROL_MODE"] = "daemon"
        env["FABER_CONTROL_SOCK"] = sock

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
        mcpProc.standardInput = inPipe
        mcpProc.standardOutput = outPipe
        mcpProc.standardError = Pipe()
        try mcpProc.run()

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
        var reqData = try JSONSerialization.data(withJSONObject: mcpReq)
        reqData.append(0x0A)
        inPipe.fileHandleForWriting.write(reqData)
        inPipe.fileHandleForWriting.closeFile()
        let mcpOut = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        mcpProc.waitUntilExit()
        #expect(mcpOut.contains("web.target.hit-area"))

        let snapshot = server.snapshot()
        #expect(snapshot.methods.contains("inspect"))
        #expect(snapshot.methods.contains("act"))
        #expect(snapshot.methods.contains("audit.run"))
        #expect(snapshot.auditSession == "s-web-1")
        #expect(snapshot.auditTargetPath == auditDir.path)
    }

    private static func locateFaberBinary() throws -> URL {
        let productsDir = Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent()
        let candidates = [
            productsDir.appendingPathComponent("faber"),
            productsDir.deletingLastPathComponent().appendingPathComponent("faber"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/debug/faber"),
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw TestError(message: "Unable to locate faber executable for CLI daemon parity test.")
    }

    private final class BundleToken {}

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
                guard params["device"] as? String == "faber-linux-qemu" else { return }
                result = ["exitCode": 3, "capacity": ["reason": "Managed RAM ceiling exceeded"]]
            case "session.list":
                result = ["sessions": [["session": "s-web-1", "targetId": "webDesktop", "platform": "web", "epoch": 2, "captureKind": "continuousVideo", "status": "running"],
                                       ["session": "s-linux", "targetId": "linuxDesktop", "platform": "linux", "epoch": 1]]]
            case "inspect":
                result = [
                    "session": "s-web-1", "epoch": 2, "snapshot": "p7", "revision": 1, "platform": "web",
                    "frame": ["clean": ["image": "/tmp/clean.png", "px": [1280, 800]], "unit": "csspx", "toPx": [1, 0, 0, 1, 0, 0], "captureKind": "continuousVideo"],
                    "nodes": [], "consistency": "instrumented", "settle": "stable",
                ]
            case "act":
                result = ["session": "s-web-1", "epoch": 2, "snapshot": "p7", "actionId": params["actionId"] ?? "a1", "dispatch": "sent", "effect": "verified", "settle": "stable"]
            case "audit.run":
                result = ["platform": "web", "status": "fail", "verdict": "FAIL", "exitCode": 1, "findings": [["ruleId": "web.target.hit-area", "tier": "runtime", "severity": "error", "confidence": "measured", "message": "small"]]]
            default:
                result = ["ok": true]
            }
            var response: [String: Any] = ["jsonrpc": "2.0", "id": req["id"] ?? 1]
            if method == "session.start" {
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
