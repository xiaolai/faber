import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Browser parity matrix CLI and MCP")
struct BrowserParityCLITests {
    @Test("Discovery needs no daemon and agrees across literal JSON, stdin and MCP")
    func discovery() throws {
        let client = FaberDaemonClient(paths: .init(rootURL: temporaryRoot()))
        try ParityCommands.$daemonClientOverride.withValue(client) {
            let request = #"{"op":"describe"}"#
            let literal = cli(request)
            #expect(literal.exitCode == 0)
            let literalReceipt = try receipt(literal)
            let stdinReceipt = try receipt(withStdin(Data(request.utf8)) { cli("-") })
            let mcpReceipt = try toolReceipt(mcp(["parity": ["op": "describe"]]))
            #expect(literalReceipt == .discovery)
            #expect(stdinReceipt == .discovery)
            #expect(mcpReceipt == .discovery)
            let unavailable = cli(#"{"op":"list"}"#)
            #expect(unavailable.exitCode == 3)
            let gap = try receipt(unavailable)
            let mcpGap = try toolReceipt(mcp(["parity": ["op": "list"]]))
            #expect(gap.code == "gap")
            #expect(mcpGap == gap)
        }
    }

    @Test("The parity object is closed and exposes typed request fields")
    func schema() throws {
        let tools = MCPServer.toolDefinitions()
        let tool = try #require(tools.first { $0["name"] as? String == "faber_matrix" })
        let schema = try #require(tool["inputSchema"] as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: [String: Any]])
        let parity = try #require(properties["parity"])
        let fields = try #require(parity["properties"] as? [String: [String: Any]])
        let shapes = ParityOp.allCases.map(\.shape)
        let expected = Set(["op"] + shapes.flatMap { $0.required + $0.optional })
        #expect(parity["type"] as? String == "object")
        #expect(parity["additionalProperties"] as? Bool == false)
        #expect(parity["required"] as? [String] == ["op"])
        #expect(Set(fields.keys) == expected)
        #expect(Set(fields["op"]?["enum"] as? [String] ?? []) == Set(ParityOp.allCases.map(\.rawValue)))
        #expect(fields["width"]?["type"] as? String == "integer")
        #expect(fields["width"]?["minimum"] as? Int == ParityRequest.viewportWidths.lowerBound)
        #expect(fields["width"]?["maximum"] as? Int == ParityRequest.viewportWidths.upperBound)
        #expect(fields["height"]?["minimum"] as? Int == ParityRequest.viewportHeights.lowerBound)
        #expect(fields["height"]?["maximum"] as? Int == ParityRequest.viewportHeights.upperBound)
        #expect(fields["theme"]?["enum"] as? [String] == ParityRequest.themes)
        #expect(fields["scroll"]?["type"] as? String == "number")

        for arguments in [["--help"], ["matrix", "--help"]] {
            let help = CLIRunner.run(arguments: arguments)
            #expect(help.exitCode == 0)
            #expect(help.stdout.contains("faber matrix --parity"))
        }
    }

    @Test("MCP JSON-RPC preserves nested objects and rejects invalid nested fields")
    func mcpWireDispatch() throws {
        let valid = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"faber_matrix","arguments":{"parity":{"op":"describe"}}}}"#
        let invalid = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"faber_matrix","arguments":{"parity":{"op":"describe","url":null}}}}"#
        let session = MCPServerSession(protocolVersion: "2025-06-18")
        for (body, code) in [(valid, "ok"), (invalid, "invalidRequest")] {
            let response = try #require(MCPServer.handleMessageData(Data(body.utf8), session: session))
            let message = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            let result = try #require(message["result"] as? [String: Any])
            let receipt = try toolReceipt(result)
            #expect(receipt.code == code)
            #expect(result["isError"] as? Bool == (code != "ok"))
        }
    }

    @Test("Malformed, oversized, untyped and mixed requests are rejected")
    func invalidRequests() throws {
        for argument in [
            "[]",
            "{}",
            #"{"op":"describe"} {"op":"describe"}"#,
            #"{"op":"describe","path":"/tmp/page.html"}"#,
            #"{"op":"describe","url":null}"#,
            #"{"op":"open","url":"file:///tmp/page.html","operationId":"open-1"}"#,
            #"{"op":"open","url":"https://example.invalid","width":true,"operationId":"open-1"}"#,
        ] {
            let output = cli(argument)
            #expect(output.exitCode == 2)
            let result = try receipt(output)
            #expect(result.code == "invalidRequest")
        }
        let object = #"{"op":"describe"}"#
        let boundary = object + String(repeating: " ", count: 64 * 1024 - object.utf8.count)
        let atLimit = try withStdin(Data(boundary.utf8)) { cli("-") }
        let overLimit = try withStdin(Data((boundary + " ").utf8)) { cli("-") }
        let twoObjects = try withStdin(Data((object + "\n" + object).utf8)) { cli("-") }
        #expect(atLimit.exitCode == 0)
        #expect(overLimit.exitCode == 2)
        let literalOverLimit = cli(boundary + " ")
        #expect(try receipt(literalOverLimit).message == "Parity request exceeds 64 KiB.")
        let mcpOverLimit = mcp(["parity": ["op": "describe", "note": String(repeating: "x", count: 64 * 1024)]])
        #expect(try toolReceipt(mcpOverLimit).message == "Parity request exceeds 64 KiB.")
        #expect(twoObjects.exitCode == 2)
        #expect(cli(object, extra: ["--scenarios", ","]).exitCode == 2)
        #expect(cli(object, extra: ["--web-observe", "/tmp/unused"]).exitCode == 2)
        #expect(cli(object, extra: ["--parity", object]).exitCode == 2)
        let malformed: [[String: Any]] = [
            ["parity": object],
            ["parity": NSNull()],
            ["parity": ["op": "describe", "path": "/tmp/page.html"]],
            ["parity": ["op": "describe"], "targets": [String]()],
            ["parity": ["op": "describe"], "webRun": NSNull()],
        ]
        for arguments in malformed {
            let result = mcp(arguments)
            #expect(result["isError"] as? Bool == true)
            let receipt = try toolReceipt(result)
            #expect(receipt.code == "invalidRequest")
        }
    }

    #if !FABER_APP_STORE
    @Test("The URL shortcut sends a typed open request and keeps partial daemon evidence")
    func fakeDaemon() throws {
        let root = temporaryRoot()
        let paths = DaemonPaths(rootURL: root)
        let url = "https://example.invalid/?view=preview"
        let partial = ParityReceipt(ok: false, code: "conflict", id: "board-1",
                                    columns: [.init(browser: .webkit, title: "WebKit", url: url)])
        let server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL) { method, params in
            #expect(method == "parity.run")
            let request = try #require(params).decode(ParityRequest.self)
            #expect(request.op == .open)
            #expect(request.url == url)
            #expect(request.operationId?.isEmpty == false)
            return try JSONValue(encoding: partial)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        try server.start()
        defer { server.stop() }

        try ParityCommands.$daemonClientOverride.withValue(.init(paths: paths)) {
            let output = cli(url)
            #expect(output.exitCode == 4)
            let cliReceipt = try receipt(output)
            #expect(cliReceipt == partial)
            let result = mcp(["parity": ["op": "open", "url": url, "operationId": "open-1"]])
            #expect(result["isError"] as? Bool == true)
            let mcpReceipt = try toolReceipt(result)
            #expect(mcpReceipt == partial)
        }
    }
    #endif

    private func cli(_ argument: String, extra: [String] = []) -> CLIOutput {
        CLIRunner.run(arguments: ["matrix", "--parity", argument, "--json"] + extra)
    }

    private func mcp(_ arguments: [String: Any]) -> [String: Any] {
        MCPServer.callTool(name: "faber_matrix", arguments: arguments, includeStructuredContent: true)
    }

    private func receipt(_ output: CLIOutput) throws -> ParityReceipt {
        try JSONDecoder().decode(ParityReceipt.self, from: Data(output.stdout.utf8))
    }

    private func toolReceipt(_ result: [String: Any]) throws -> ParityReceipt {
        let fields = try #require(result["structuredContent"] as? [String: Any])
        return try JSONDecoder().decode(ParityReceipt.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func temporaryRoot() -> URL {
        URL(fileURLWithPath: "/tmp").appendingPathComponent("faber-parity-\(UUID().uuidString)")
    }

    private func withStdin(_ data: Data, body: () -> CLIOutput) throws -> CLIOutput {
        let file = temporaryRoot()
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return ParityCommands.$stdin.withValue(handle, operation: body)
    }
}
