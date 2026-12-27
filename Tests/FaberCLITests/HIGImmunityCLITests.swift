import Foundation
import Testing
@testable import FaberCLI

@Suite("HIG immunity CLI and MCP")
struct HIGImmunityCLITests {
    @Test("asset, brief, and refresh parse without taking the older audit or hig verbs")
    func parsesImmunityVerbs() throws {
        let assets = try CLIParser.parse(["audit", "--assets", "--path", "/tmp/icons", "--platform", "macos", "--json"])
        guard case .assetAudit(let asset) = assets else {
            Issue.record("asset audit was not dispatched")
            return
        }
        #expect(asset.path == "/tmp/icons")
        #expect(asset.platform == "macos")
        #expect(asset.json)

        let listed = try CLIParser.parse(["hig", "list", "--platform", "web", "--json"])
        guard case .hig = listed else {
            Issue.record("hig list was captured by the immunity parser")
            return
        }

        let brief = try CLIParser.parse(["hig", "brief", "--platform", "harmony", "--surface", "dock-icon,window-shell", "--json"])
        guard case .higImmunity(.brief(let card)) = brief else {
            Issue.record("hig brief was not dispatched")
            return
        }
        #expect(card.platform == "harmony")
        #expect(card.surfaces == "dock-icon,window-shell")

        let harvest = try CLIParser.parse([
            "spec", "harvest", "--winmd", "/tmp/app.winmd", "--harmony-sdk", "/tmp/sdk-pkg.json", "--check", "--json",
        ])
        guard case .spec(.harvest(let options, true)) = harvest else {
            Issue.record("winmd harvest flags were dropped")
            return
        }
        #expect(options.winmdURLs.count == 1)
        #expect(options.harmonySDKURLs.count == 1)
        #expect(options.check)

        let refresh = try CLIParser.parse(["spec", "refresh", "--due", "--auto-promote-safe", "--state", "/tmp/radar.json", "--json"])
        guard case .specRefresh(let command) = refresh else {
            Issue.record("spec refresh was not dispatched")
            return
        }
        #expect(command.due && command.autoPromoteSafe && command.state == "/tmp/radar.json")

        let help = CLIRunner.run(arguments: ["hig", "brief", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("faber hig brief"))
        #expect(help.stdout.contains("40 lines"))
        let missing = CLIRunner.run(arguments: ["hig", "learn", "--json"])
        #expect(missing.exitCode == 2)
    }

    @Test("brief stays within 40 lines, asset gate fails an empty tree, and radar stays report-only")
    func runsImmunityTools() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-hig-immunity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try TestFaberEnvironment.withIsolated(root: tmp, controlMode: "local") { _ in
            let briefArgs = ["hig", "brief", "--platform", "macos", "--surface", "dock-icon,tray-icon", "--json"]
            let brief = CLIRunner.run(arguments: briefArgs)
            #expect(brief.exitCode == 0, "stderr: \(brief.stderr)")
            let card = try #require(JSONSerialization.jsonObject(with: Data(brief.stdout.utf8)) as? [String: Any])
            let lineCount = try #require(card["lineCount"] as? Int)
            #expect(lineCount <= 40)
            #expect(lineCount > 0)
            #expect((card["text"] as? String)?.contains("72-86%") == true)

            let empty = tmp.appendingPathComponent("empty-assets", isDirectory: true)
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            let audit = CLIRunner.run(arguments: ["audit", "--assets", "--path", empty.path, "--json"])
            #expect(audit.exitCode == 1)
            #expect(audit.stdout.contains("ASSETS-NONE"))

            let assetTool = try call("faber_audit", ["assets": true, "path": empty.path])
            #expect(assetTool.contains("ASSETS-NONE"))
            #expect(!assetTool.contains("\"platform\": \"web\""))

            let higTool = try call("faber_hig", ["op": "brief", "platform": "windows", "surface": "tray-icon"])
            #expect(higTool.contains("lineCount"))
            #expect(!higTool.contains("Unknown hig verb"))

            let radar = tmp.appendingPathComponent("radar", isDirectory: true)
            try FileManager.default.createDirectory(at: radar, withIntermediateDirectories: true)
            let refresh = CLIRunner.run(arguments: [
                "spec", "refresh", "--due", "--auto-promote-safe", "--json",
                "--state", radar.appendingPathComponent("state.json").path,
            ])
            #expect(refresh.exitCode == 0, "stderr: \(refresh.stderr) stdout: \(refresh.stdout)")
            #expect(refresh.stdout.contains("report-only"))
            #expect(refresh.stdout.contains("\"autoPromoted\": []"))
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
}
