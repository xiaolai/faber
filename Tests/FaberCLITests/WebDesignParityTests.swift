import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI
@testable import FaberDaemonCore

@Suite("Web Design CLI <-> MCP Parity for web-desktop Suite (WI-007 + WI-008)")
struct WebDesignParityTests {
    private func decodeJSON(_ text: String) throws -> [String: Any] {
        let data = try #require(text.data(using: .utf8))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("CLI and MCP describe --suite web-desktop return identical 3-browser targets, exit codes (0/1/2/3/5), and recovery hints")
    func cliAndMCPWebDesktopSuiteParity() throws {
        let cliOut = CLIRunner.run(arguments: ["design", "describe", "--suite", "web-desktop", "--json"])
        #expect(cliOut.exitCode == 0)
        let cliJSON = try decodeJSON(cliOut.stdout)

        let mcpReply = MCPServer.callTool(
            name: "faber_design_read",
            arguments: [
                "version": 1,
                "op": "describe",
                "suite": "web-desktop",
            ],
            includeStructuredContent: true
        )
        #expect(mcpReply["isError"] as? Bool == false)
        let mcpStruct = try #require(mcpReply["structuredContent"] as? [String: Any])
        let content = try #require(mcpReply["content"] as? [[String: Any]])
        let mcpTextJSON = try decodeJSON(try #require(content.first?["text"] as? String))

        let cliSuite = try #require(cliJSON["webSuite"] as? [String: Any])
        let mcpSuite = try #require(mcpStruct["webSuite"] as? [String: Any])
        let mcpTextSuite = try #require(mcpTextJSON["webSuite"] as? [String: Any])

        // 1. Target list parity: exact 3 real desktop browser products
        let cliTargets = try #require(cliSuite["targets"] as? [[String: Any]])
        let mcpTargets = try #require(mcpSuite["targets"] as? [[String: Any]])
        let mcpTextTargets = try #require(mcpTextSuite["targets"] as? [[String: Any]])

        let cliTargetIds = cliTargets.compactMap { $0["targetId"] as? String }
        let mcpTargetIds = mcpTargets.compactMap { $0["targetId"] as? String }
        let mcpTextTargetIds = mcpTextTargets.compactMap { $0["targetId"] as? String }
        #expect(cliTargetIds == ["web-safari", "web-chrome", "web-firefox"])
        #expect(mcpTargetIds == cliTargetIds)
        #expect(mcpTextTargetIds == cliTargetIds)

        let cliDrivers = cliTargets.compactMap { $0["driver"] as? String }
        let mcpDrivers = mcpTargets.compactMap { $0["driver"] as? String }
        #expect(cliDrivers == ["safaridriver", "chromedriver", "geckodriver"])
        #expect(mcpDrivers == cliDrivers)

        // 2. Scenes, viewport, and 6-cell / 12-capture denominator parity
        #expect(cliSuite["scenes"] as? [String] == ["list", "filter-dialog"])
        #expect(mcpSuite["scenes"] as? [String] == cliSuite["scenes"] as? [String])
        #expect(cliSuite["viewportCSS"] as? [Int] == [1024, 720])
        #expect(mcpSuite["viewportCSS"] as? [Int] == [1024, 720])
        #expect(cliSuite["requiredCellCount"] as? Int == 6)
        #expect(mcpSuite["requiredCellCount"] as? Int == 6)
        #expect(cliSuite["requiredCaptureCount"] as? Int == 12)
        #expect(mcpSuite["requiredCaptureCount"] as? Int == 12)

        // 3. Exit codes (0/1/2/3/5) parity
        let cliExitCodes = try #require(cliSuite["exitCodes"] as? [String: Int])
        let mcpExitCodes = try #require(mcpSuite["exitCodes"] as? [String: Int])
        #expect(cliExitCodes == mcpExitCodes)
        #expect(Set(cliExitCodes.values) == Set([0, 1, 2, 3, 5]))

        // 4. Recovery hints parity
        let cliHints = try #require(cliSuite["recoveryHints"] as? [String: String])
        let mcpHints = try #require(mcpSuite["recoveryHints"] as? [String: String])
        #expect(cliHints == mcpHints)
        #expect(cliHints["safariPermission"]?.contains("safaridriver --enable") == true)
        #expect(cliHints["outcomeUnknown"]?.contains("faber design result") == true)
    }

    @Test("Unknown suite returns identical exitCode=2 INVALID_INPUT and recovery hint in CLI and MCP")
    func unknownSuiteErrorParity() throws {
        let cliOut = CLIRunner.run(arguments: ["design", "describe", "--suite", "web-ie6", "--json"])
        #expect(cliOut.exitCode == 2)
        let cliJSON = try decodeJSON(cliOut.stdout)

        let mcpReply = MCPServer.callTool(
            name: "faber_design_read",
            arguments: [
                "version": 1,
                "op": "describe",
                "suite": "web-ie6",
            ],
            includeStructuredContent: true
        )
        #expect(mcpReply["isError"] as? Bool == true)
        let mcpStruct = try #require(mcpReply["structuredContent"] as? [String: Any])

        #expect(cliJSON["exitCode"] as? Int == 2)
        #expect(mcpStruct["exitCode"] as? Int == 2)
        #expect(cliJSON["code"] as? String == "INVALID_INPUT")
        #expect(mcpStruct["code"] as? String == "INVALID_INPUT")
        #expect(cliJSON["hint"] as? String == mcpStruct["hint"] as? String)
        #expect((cliJSON["hint"] as? String)?.contains("web-desktop") == true)
    }

    @Test("matrix.run separates captureStatus (OBSERVED/SKIPPED) from verificationVerdict (INCOMPARABLE) and surfaces browser product & missing reason")
    func matrixRunSeparatesCaptureFromFormalVerdict() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-web-parity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = root.appendingPathComponent("faber.yaml")
        try """
        version: 1
        project: {id: web-parity, name: WebParity}
        targets:
          web-safari: {platform: web, viewport: [1024, 720]}
          web-chrome: {platform: web, viewport: [1024, 720]}
        routes:
          list:
            title: List
            web-safari: {open: /list}
            web-chrome: {open: /list}
        matrix:
          safari-list: {target: web-safari, route: list, theme: light}
          chrome-list: {target: web-chrome, route: list, theme: light}
        """.write(to: manifest, atomically: true, encoding: .utf8)

        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let reply = try router.handle("matrix.run", .object(["manifestPath": .string(manifest.path)]))
        guard case .object(let receipt) = reply else {
            Issue.record("Expected matrix.run object receipt")
            return
        }
        // Capture-only run MUST NOT claim formal PASS
        #expect(receipt["captureOnly"] == .bool(true))
        #expect(receipt["verificationVerdict"] == .string("INCOMPARABLE"))

        guard case .array(let cells) = receipt["cells"] else {
            Issue.record("Expected cells array")
            return
        }
        #expect(cells.count == 2)
        for item in cells {
            guard case .object(let cell) = item else { continue }
            #expect(cell["captureStatus"] == .string("SKIPPED"))
            #expect(cell["verificationVerdict"] == .string("INCOMPARABLE"))
            #expect(cell["missingProductReason"] == .string("TARGET_OFFLINE"))
            #expect(cell["browserProduct"] != nil)
        }
    }
}
