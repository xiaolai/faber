import FaberConformance
import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Wave 0: faber check, MCP parity, honesty receipt decoding, and routes deprecation")
struct Wave0CheckHonestyTests {
    @Test("CLIParser parses faber check flags and validates --max-suppressions")
    func parseCheckFlags() throws {
        let parsed = try CLIParser.parse([
            "check", "/tmp/demo",
            "--platform", "macos",
            "--changed-only",
            "--no-assets",
            "--native",
            "--update-snapshots",
            "--max-suppressions", "5",
            "--strict",
            "--json",
        ])
        guard case .check(let cmd) = parsed else {
            Issue.record("Expected .check command, got \(parsed)")
            return
        }
        #expect(cmd.directory == "/tmp/demo")
        #expect(cmd.platform == "macos")
        #expect(cmd.changedOnly == true)
        #expect(cmd.noAssets == true)
        #expect(cmd.native == true)
        #expect(cmd.updateSnapshots == true)
        #expect(cmd.maxSuppressions == 5)
        #expect(cmd.strict == true)
        #expect(cmd.json == true)

        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["check", "--max-suppressions", "-1"])
        }
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["check", "--platform", "beos"])
        }
    }

    @Test("faber_check MCP tool maps 1:1 to CheckCommand and rejects negative maxSuppressions")
    func mcpCheckParity() throws {
        let names = MCPToolRegistry.orthogonalToolNames
        #expect(names.contains("faber_check"))
        #expect(MCPToolRegistry.cliToMCPToolMap["check"] == "faber_check")

        let built = try MCPServer.buildCheckCommand([
            "dir": "/tmp/demo",
            "platform": "harmonyos",
            "changedOnly": true,
            "noAssets": true,
            "native": true,
            "updateSnapshots": true,
            "maxSuppressions": 3,
            "strict": true,
        ])
        guard case .check(let cmd) = built else {
            Issue.record("Expected .check from buildCheckCommand, got \(built)")
            return
        }
        #expect(cmd.directory == "/tmp/demo")
        #expect(cmd.platform == "harmony")
        #expect(cmd.changedOnly == true)
        #expect(cmd.noAssets == true)
        #expect(cmd.native == true)
        #expect(cmd.updateSnapshots == true)
        #expect(cmd.maxSuppressions == 3)
        #expect(cmd.strict == true)

        #expect(throws: Error.self) {
            _ = try MCPServer.buildCheckCommand(["maxSuppressions": -2])
        }
    }

    @Test("UnifiedAuditReceipt decodes new honesty and suppressionBudget fields and stays backward-compatible")
    func decodeUnifiedAuditReceiptHonestyFields() throws {
        let fullJSON = """
        {
          "schemaVersion": "1.0",
          "verdict": "FAIL",
          "exitCode": 1,
          "platform": "macos",
          "strict": true,
          "modes": { "static": true, "live": false, "rubric": false },
          "coverageStatus": "STATIC_ONLY_PARTIAL",
          "unmeasuredTiers": ["assets", "runtime"],
          "coverage": {
            "checkedRuleCount": 11,
            "totalPlatformRules": 25,
            "skippedRuntimeRuleCount": 12
          },
          "suppressionBudget": {
            "inlineCount": 60,
            "allowlistCount": 2,
            "totalSuppressed": 62,
            "maxAllowed": 10,
            "exceeded": true,
            "byRule": { "semantic-separator": 62 }
          },
          "summary": {
            "totalFindings": 1,
            "measuredCount": 1,
            "inferredCount": 0,
            "advisoryCount": 0,
            "suppressedCount": 62,
            "filesScanned": 139,
            "elementsInspected": 0
          },
          "findings": [],
          "suppressed": []
        }
        """
        let decoded = try JSONDecoder().decode(UnifiedAuditReceipt.self, from: Data(fullJSON.utf8))
        #expect(decoded.coverageStatus == "STATIC_ONLY_PARTIAL")
        #expect(decoded.unmeasuredTiers == ["assets", "runtime"])
        #expect(decoded.coverage?.checkedRuleCount == 11)
        #expect(decoded.coverage?.totalPlatformRules == 25)
        #expect(decoded.coverage?.skippedRuntimeRuleCount == 12)
        #expect(decoded.suppressionBudget?.inlineCount == 60)
        #expect(decoded.suppressionBudget?.allowlistCount == 2)
        #expect(decoded.suppressionBudget?.totalSuppressed == 62)
        #expect(decoded.suppressionBudget?.maxAllowed == 10)
        #expect(decoded.suppressionBudget?.exceeded == true)
        #expect(decoded.suppressionBudget?.byRule["semantic-separator"] == 62)

        // Legacy payload without Wave 0 fields still decodes cleanly.
        let legacyJSON = """
        {
          "schemaVersion": "1.0",
          "verdict": "PASS",
          "exitCode": 0,
          "platform": "web",
          "strict": true,
          "modes": { "static": true, "live": false, "rubric": false },
          "summary": {
            "totalFindings": 0,
            "measuredCount": 0,
            "inferredCount": 0,
            "advisoryCount": 0,
            "suppressedCount": 0,
            "filesScanned": 1,
            "elementsInspected": 0
          },
          "findings": [],
          "suppressed": []
        }
        """
        let legacy = try JSONDecoder().decode(UnifiedAuditReceipt.self, from: Data(legacyJSON.utf8))
        #expect(legacy.coverageStatus == nil)
        #expect(legacy.unmeasuredTiers == nil)
        #expect(legacy.coverage == nil)
        #expect(legacy.suppressionBudget == nil)
    }

    @Test("faber routes emits deprecation notice on stderr and help marks it DEPRECATED")
    func routesDeprecationNotice() throws {
        let help = CLIRunner.run(arguments: ["routes", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("[DEPRECATED — use faber.yaml]"))

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave0-routes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let initOut = CLIRunner.run(arguments: ["routes", "init", "--repo", tmp.path, "--app", "Demo", "--json"])
        #expect(initOut.exitCode == 0)
        #expect(initOut.stderr.contains("[DEPRECATED — use faber.yaml]"))
    }

    @Test("faber check --native reports UNMEASURED honestly and respects --no-assets")
    func checkNativeIsHonestlyUnmeasured() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave0-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("import SwiftUI\nstruct Clean: View { var body: some View { Text(\"Hi\") } }\n".utf8)
            .write(to: tmp.appendingPathComponent("Clean.swift"))

        let output = CLIRunner.run(arguments: ["check", tmp.path, "--platform", "macos", "--no-assets", "--native", "--json"])
        #expect(output.exitCode == 0, "stderr: \(output.stderr) stdout: \(output.stdout)")
        let receipt = try JSONDecoder().decode(FaberCheckReceipt.self, from: Data(output.stdout.utf8))
        #expect(receipt.overallVerdict == "PASS")
        #expect(receipt.coverageStatus == "STATIC_ONLY_PARTIAL")
        #expect(receipt.unmeasuredTiers == ["assets", "native", "runtime"])
        #expect(receipt.assetResult == nil)
        #expect(receipt.nativeResults.count == 1)
        #expect(receipt.nativeResults[0].status == "UNMEASURED")
        #expect(receipt.nativeResults[0].reason == "NOT_CONFIGURED")
    }

    @Test("CLIParser parses faber audit --max-suppressions and --require-full")
    func parseAuditHonestyFlags() throws {
        let parsed = try CLIParser.parse([
            "audit", "/tmp/demo", "--platform", "macos", "--max-suppressions", "12", "--require-full", "--json",
        ])
        guard case .higAudit(let cmd) = parsed else {
            Issue.record("Expected .higAudit command, got \(parsed)")
            return
        }
        #expect(cmd.maxSuppressions == 12)
        #expect(cmd.requireFull == true)
    }

    @Test("faber.yaml audit.max_suppressions decodes strictly through FaberManifest")
    func manifestDecodesAuditMaxSuppressions() throws {
        let yaml = """
        version: 1
        project: { id: demo, name: Demo }
        platforms:
          macos: { minOS: "26.0", targetOS: "26.0" }
        audit:
          max_suppressions: 0
        targets:
          macos:
            platform: macos
            sourcePaths: ["Sources"]
        """
        let manifest = try FaberManifest.parse(yaml: yaml)
        #expect(manifest.audit?.maxSuppressions == 0)

        let negative = """
        version: 1
        project: { id: demo, name: Demo }
        audit:
          max_suppressions: -1
        targets:
          web: { platform: web }
        """
        #expect(throws: Error.self) {
            _ = try FaberManifest.parse(yaml: negative)
        }
    }

    @Test("Two source directories with colliding View.swift:21 suppressions count as 2 in faber check and multi-dir audit")
    func collidingSuppressionsAcrossSubdirsNeverCollapse() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave0-collide-\(UUID().uuidString)", isDirectory: true)
        let dirA = tmp.appendingPathComponent("A", isDirectory: true)
        let dirB = tmp.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try Data("""
        version: 1
        project: { id: collide, name: Collide }
        platforms:
          macos: { minOS: "26.0", targetOS: "26.0" }
        audit:
          max_suppressions: 1
        targets:
          macos:
            platform: macos
            sourcePaths: ["A", "B"]
        """.utf8).write(to: tmp.appendingPathComponent("faber.yaml"))

        let swift = "import SwiftUI\nstruct V: View {\n    var body: some View {\n        Divider() // faber-allow: semantic-separator\n    }\n}\n"
        try Data(swift.utf8).write(to: dirA.appendingPathComponent("View.swift"))
        try Data(swift.utf8).write(to: dirB.appendingPathComponent("View.swift"))

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            let lockOut = CLIRunner.run(arguments: ["spec", "lock", "--project", tmp.path, "--json"])
            #expect(lockOut.exitCode == 0, "lock stdout: \(lockOut.stdout) stderr: \(lockOut.stderr)")

            let output = CLIRunner.run(arguments: ["check", tmp.path, "--no-assets", "--json"])
            #expect(output.exitCode == 1, "stdout: \(output.stdout) stderr: \(output.stderr)")
            let receipt = try JSONDecoder().decode(FaberCheckReceipt.self, from: Data(output.stdout.utf8))
            #expect(receipt.overallVerdict == "FAIL")
            #expect(receipt.suppressionSummary.totalSuppressed == 2)
            #expect(receipt.suppressionSummary.exceeded == true)

            let multiOut = CLIRunner.run(arguments: ["audit", "--static", "--path", tmp.path, "--max-suppressions", "1", "--json"])
            #expect(multiOut.exitCode == 1, "stdout: \(multiOut.stdout) stderr: \(multiOut.stderr)")
            let multiObj = try #require(JSONSerialization.jsonObject(with: Data(multiOut.stdout.utf8)) as? [String: Any])
            let budget = try #require(multiObj["suppressionBudget"] as? [String: Any])
            #expect(budget["totalSuppressed"] as? Int == 2)
            #expect(budget["exceeded"] as? Bool == true)
        }
    }

    @Test("MCP tools/call dispatches faber_check with parity to CLI")
    func mcpToolsCallDispatchesFaberCheck() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave0-mcp-check-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("import SwiftUI\nstruct Clean: View { var body: some View { Text(\"Hi\") } }\n".utf8)
            .write(to: tmp.appendingPathComponent("Clean.swift"))

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            let cli = CLIRunner.run(arguments: ["check", tmp.path, "--platform", "macos", "--no-assets", "--native", "--json"])
            #expect(cli.exitCode == 0)
            let req: [String: Any] = [
                "jsonrpc": "2.0", "id": 77, "method": "tools/call",
                "params": [
                    "name": "faber_check",
                    "arguments": ["dir": tmp.path, "platform": "macos", "noAssets": true, "native": true],
                ],
            ]
            let response = try #require(MCPServer.handleMessageData(try JSONSerialization.data(withJSONObject: req)))
            let doc = try #require(JSONSerialization.jsonObject(with: response) as? [String: Any])
            let result = try #require(doc["result"] as? [String: Any])
            #expect(result["isError"] as? Bool == false)
            let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String)
            let viaMCP = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
            let viaCLI = try #require(JSONSerialization.jsonObject(with: Data(cli.stdout.utf8)) as? [String: Any])
            #expect(viaMCP.isEqual(to: viaCLI))
        }
    }

    @Test("faber audit --mode fast --require-full fails honestly on unmeasured runtime")
    func fastModeHonorsRequireFull() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave0-fast-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("import SwiftUI\nstruct Clean: View { var body: some View { Text(\"Hi\") } }\n".utf8)
            .write(to: tmp.appendingPathComponent("Clean.swift"))

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            let output = CLIRunner.run(arguments: [
                "audit", "--static", "--mode", "fast", "--platform", "macos", "--path", tmp.path, "--require-full", "--json",
            ])
            #expect(output.exitCode == 1, "stdout: \(output.stdout) stderr: \(output.stderr)")
            let decoded = try JSONDecoder().decode(UnifiedAuditReceipt.self, from: Data(output.stdout.utf8))
            #expect(decoded.verdict == .fail)
            #expect(decoded.coverageStatus == "STATIC_ONLY_PARTIAL")
            #expect(decoded.unmeasuredTiers == ["assets", "runtime"])
            #expect(decoded.findings.contains { $0.ruleId == "AUD-INCOMPLETE-COVERAGE" })
        }
    }
}
