import Foundation
import Testing
@testable import FaberCLI

@Suite("Agentic-Friendliness P0 & P1 Hardening (#2099)")
struct AgenticHardeningTests {

    private func callMCP(_ name: String, _ arguments: [String: Any]) throws -> (isError: Bool, text: String, json: [String: Any]?) {
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": ["name": name, "arguments": arguments],
        ]
        let reqData = try JSONSerialization.data(withJSONObject: request)
        let respData = try #require(MCPServer.handleMessageData(reqData))
        let respObj = try #require(JSONSerialization.jsonObject(with: respData) as? [String: Any])
        let result = try #require(respObj["result"] as? [String: Any])
        let isError = (result["isError"] as? Bool) ?? false
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        let parsed = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        return (isError, text, parsed)
    }

    @Test("P0-1: faber_audit({}) fails fast with structured error instead of hanging")
    func faberAuditEmptyFailsFast() throws {
        let start = Date()
        let res = try callMCP("faber_audit", [:])
        let elapsed = Date().timeIntervalSince(start)
        #expect(elapsed < 2.0, "faber_audit({}) took \(elapsed)s — must fail fast")
        #expect(res.isError == true)
        let json = try #require(res.json)
        #expect(json["ok"] as? Bool == false)
        let err = try #require(json["error"] as? [String: Any])
        #expect(err["code"] as? String == "USAGE_ERROR")
        #expect((err["hint"] as? String)?.isEmpty == false)
        #expect(err["retryable"] as? Bool == false)
    }

    @Test("P0-2: faber_hig exposes and forwards all learn/promote flywheel flags")
    func faberHigFlywheelFlagParity() throws {
        let listData = try #require(MCPServer.handleMessageData(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)))
        let listObj = try #require(JSONSerialization.jsonObject(with: listData) as? [String: Any])
        let tools = try #require((listObj["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let hig = try #require(tools.first { $0["name"] as? String == "faber_hig" })
        let schema = try #require(hig["inputSchema"] as? [String: Any])
        let props = try #require(schema["properties"] as? [String: Any])
        let requiredFlywheelProps = [
            "note", "tier", "ruleId", "bad", "good", "clean", "title",
            "citation", "citationSha256", "observedSha256", "threshold",
            "since", "nativeFix", "golden", "detect", "confidence", "apply", "rules",
        ]
        for key in requiredFlywheelProps {
            #expect(props[key] != nil, "Missing faber_hig schema property '\(key)'")
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-hig-learn-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let res = try callMCP("faber_hig", [
            "op": "learn",
            "id": "scar-2099",
            "inbox": tmp.path,
            "platform": "macos",
            "note": "Toolbar button clipped on compact width",
            "tier": "static",
            "ruleId": "macos.toolbar.clip",
            "title": "Avoid clipped toolbar buttons",
            "confidence": "measured",
        ])
        #expect(res.isError == false, "faber_hig learn failed: \(res.text)")
        let scarPath = tmp.appendingPathComponent("scar-2099/scar.json")
        if FileManager.default.fileExists(atPath: scarPath.path) {
            let scarText = try String(contentsOf: scarPath, encoding: .utf8)
            #expect(scarText.contains("Toolbar button clipped on compact width"))
            #expect(scarText.contains("macos.toolbar.clip"))
        }
    }

    @Test("P0-5: Exit-3 stubs removed from advertised help, CLI, and MCP schema")
    func exit3StubsRemoved() throws {
        let daemonHelp = CLIRunner.run(arguments: ["daemon", "--help"])
        #expect(!daemonHelp.stdout.contains("daemon start"))
        #expect(!daemonHelp.stdout.contains("daemon stop"))

        let daemonStart = CLIRunner.run(arguments: ["daemon", "start", "--json"])
        #expect(daemonStart.exitCode == 2)
        let dsJSON = try #require(JSONSerialization.jsonObject(with: Data(daemonStart.stdout.utf8)) as? [String: Any])
        #expect(dsJSON["ok"] as? Bool == false)
        let dsErr = try #require(dsJSON["error"] as? [String: Any])
        #expect(dsErr["code"] as? String == "USAGE_ERROR")

        let appHelp = CLIRunner.run(arguments: ["app", "--help"])
        #expect(!appHelp.stdout.contains("app build|install|seed"))

        let appBuild = try callMCP("faber_app", ["op": "build"])
        #expect(appBuild.isError == true)
        let abJSON = try #require(appBuild.json)
        let abErr = try #require(abJSON["error"] as? [String: Any])
        #expect(abErr["code"] as? String == "UNSUPPORTED_OPERATION")
    }

    @Test("P1-1: Bounded compact outputs on hig list and spec refresh")
    func boundedCompactOutputs() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-radar-compact-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try TestFaberEnvironment.withIsolated(root: tmp, controlMode: "local") { _ in
            let higList = CLIRunner.run(arguments: ["hig", "list", "--json"])
            #expect(higList.exitCode == 0)
            #expect(higList.stdout.utf8.count < 20_000, "hig list --json should be compact by default, got \(higList.stdout.utf8.count) bytes")
            let hlJSON = try #require(JSONSerialization.jsonObject(with: Data(higList.stdout.utf8)) as? [String: Any])
            #expect(hlJSON["ok"] as? Bool == true)
            #expect(hlJSON["compact"] as? Bool == true)
            #expect((hlJSON["limit"] as? Int) == 50)
            #expect((hlJSON["count"] as? Int ?? 0) <= 50)

            let paged = CLIRunner.run(arguments: ["hig", "list", "--platform", "web", "--limit", "3", "--offset", "1", "--json"])
            #expect(paged.exitCode == 0)
            let pagedJSON = try #require(JSONSerialization.jsonObject(with: Data(paged.stdout.utf8)) as? [String: Any])
            #expect((pagedJSON["count"] as? Int ?? 99) <= 3)
            #expect((pagedJSON["offset"] as? Int) == 1)

            let refresh = CLIRunner.run(arguments: [
                "spec", "refresh", "--due", "--json",
                "--state", tmp.appendingPathComponent("state.json").path,
            ])
            #expect(refresh.exitCode == 0)
            #expect(refresh.stdout.utf8.count < 12_000, "spec refresh --due --json should be compact by default, got \(refresh.stdout.utf8.count) bytes")
            let refJSON = try #require(JSONSerialization.jsonObject(with: Data(refresh.stdout.utf8)) as? [String: Any])
            #expect(refJSON["compact"] as? Bool == true)
        }
    }

    @Test("P1-2: Strict MCP JSON schemas with enums, bounds, additionalProperties: false, and annotations")
    func strictMCPSchemasAndAnnotations() throws {
        let listData = try #require(MCPServer.handleMessageData(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)))
        let listObj = try #require(JSONSerialization.jsonObject(with: listData) as? [String: Any])
        let tools = try #require((listObj["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == 19)

        for tool in tools {
            let name = try #require(tool["name"] as? String)
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            #expect(schema["additionalProperties"] as? Bool == false, "Tool \(name) missing additionalProperties: false")
            let ann = try #require(tool["annotations"] as? [String: Any], "Tool \(name) missing annotations")
            #expect(ann["readOnlyHint"] is Bool)
            #expect(ann["idempotentHint"] is Bool)
            #expect(ann["destructiveHint"] is Bool)
            #expect(ann["openWorldHint"] is Bool)
        }

        let appTool = try #require(tools.first { $0["name"] as? String == "faber_app" })
        let appProps = try #require((appTool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        let appOpEnum = try #require((appProps["op"] as? [String: Any])?["enum"] as? [String])
        #expect(appOpEnum == ["launch", "kill", "route", "open"])

        let inspectTool = try #require(tools.first { $0["name"] as? String == "faber_inspect" })
        let inspectProps = try #require((inspectTool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        let limitSchema = try #require(inspectProps["limit"] as? [String: Any])
        #expect(limitSchema["minimum"] as? Int == 1)
        #expect(limitSchema["maximum"] as? Int == 200)
    }

    @Test("P1-3 & P1-4: Unified error envelope, unified status/target schemas, and fail-closed platform")
    func unifiedErrorAndStatusParity() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-unified-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try TestFaberEnvironment.withIsolated(root: tmp, controlMode: "local", webTransport: "memory") { _ in
            // Unknown MCP tool returns structured JSON envelope, never plain text
            let unknown = try callMCP("faber_nonexistent", [:])
            #expect(unknown.isError == true)
            let uJSON = try #require(unknown.json)
            #expect(uJSON["ok"] as? Bool == false)
            let uErr = try #require(uJSON["error"] as? [String: Any])
            #expect(uErr["code"] as? String == "UNKNOWN_TOOL")
            #expect((uErr["hint"] as? String)?.isEmpty == false)

            // faber status --json & faber_status share one unified schema
            let cliStatus = CLIRunner.run(arguments: ["status", "--json"])
            #expect(cliStatus.exitCode == 0)
            let csJSON = try #require(JSONSerialization.jsonObject(with: Data(cliStatus.stdout.utf8)) as? [String: Any])
            #expect(csJSON["inventoryAvailable"] as? Bool == true)
            #expect((csJSON["workbench"] as? [String: Any])?["verification"] as? String == "notRun")
            if (csJSON["sessions"] as? [Any])?.isEmpty == true {
                #expect(csJSON["ok"] as? Bool == false)
            }
            #expect(csJSON["mode"] as? String == "local")
            #expect(csJSON["sessions"] != nil && csJSON["targets"] != nil)

            let mcpStatus = try callMCP("faber_status", [:])
            let msJSON = try #require(mcpStatus.json)
            let inventoryOK = try #require(msJSON["ok"] as? Bool)
            #expect(mcpStatus.isError == !inventoryOK)
            #expect(msJSON["verified"] as? Bool == false)
            #expect(msJSON["mode"] as? String == "local")
            #expect(msJSON["inventoryAvailable"] as? Bool == true)
            if (msJSON["sessions"] as? [Any])?.isEmpty == true {
                #expect(msJSON["ok"] as? Bool == false)
            }
            #expect((msJSON["workbench"] as? [String: Any])?["verification"] as? String == "notRun")
            #expect(msJSON["sessions"] != nil && msJSON["targets"] != nil)

            // target list includes mode, sessions, targets
            let targetList = CLIRunner.run(arguments: ["target", "list", "--json"])
            #expect(targetList.exitCode == 0)
            let tlJSON = try #require(JSONSerialization.jsonObject(with: Data(targetList.stdout.utf8)) as? [String: Any])
            #expect(tlJSON["ok"] as? Bool == true)
            #expect(tlJSON["mode"] as? String == "local")
            #expect(tlJSON["sessions"] != nil && tlJSON["targets"] != nil)

            // Unknown platform fails closed instead of falling back to web
            let badPlatform = CLIRunner.run(arguments: ["hig", "list", "--platform", "bogusos", "--json"])
            #expect(badPlatform.exitCode == 2)
        }
    }

    @Test("P1-5: New faber_icon and faber_spec MCP tools work end-to-end")
    func iconAndSpecMCPTools() throws {
        let targets = try callMCP("faber_icon", ["op": "targets"])
        #expect(targets.isError == false)
        #expect(targets.text.contains("apple"))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-mcp-icon-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let initialized = try callMCP("faber_icon", ["op": "init", "dir": tmp.path, "name": "MCPDemo"])
        #expect(initialized.isError == false)
        #expect(initialized.text.contains("MCPDemo"))

        let validated = try callMCP("faber_icon", ["op": "validate", "input": tmp.appendingPathComponent("faber.json").path])
        #expect(validated.isError == false)
        #expect(validated.text.contains("\"valid\" : true"))

        let specList = try callMCP("faber_spec", ["op": "list"])
        #expect(specList.isError == false)
        #expect(specList.text.contains("macos"))

        let specInspect = try callMCP("faber_spec", ["op": "inspect", "platform": "macos"])
        #expect(specInspect.isError == false)
        #expect(specInspect.text.contains("macos"))
    }
}
