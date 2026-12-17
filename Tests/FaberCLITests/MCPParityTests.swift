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

        let doctor = CLIRunner.run(arguments: ["doctor", "--json"])
        #expect(doctor.exitCode == 0)
        let doctorTool = try call("faber_doctor", [:])
        #expect(doctorTool.contains("\"transport\""))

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
