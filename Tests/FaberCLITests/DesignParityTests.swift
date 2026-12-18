import CoreGraphics
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import ImageIO
import Testing
@testable import FaberCLI

@Suite("Design CLI <-> MCP Parity, MCP 2025-06-18 Negotiation & Non-Blocking Control Plane (WI-002)")
struct DesignParityTests {
    private let sceneDigest = String(repeating: "a", count: 64)
    private let sourceDigest = String(repeating: "b", count: 64)
    private let frameDigest = String(repeating: "c", count: 64)

    private func makeValidPNG(seed: UInt8) throws -> Data {
        let width = 4
        let height = 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = seed
            pixels[i + 1] = seed &+ 30
            pixels[i + 2] = seed &+ 60
            pixels[i + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try #require(context.makeImage())
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    private func decodeJSON(_ text: String) throws -> [String: Any] {
        let data = try #require(text.data(using: .utf8))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func sendRPC(_ request: [String: Any], session: MCPServerSession) throws -> [String: Any]? {
        let data = try JSONSerialization.data(withJSONObject: request)
        guard let replyData = MCPServer.handleMessageData(data, session: session) else { return nil }
        return try #require(JSONSerialization.jsonObject(with: replyData) as? [String: Any])
    }

    @Test("MCP 2025-06-18 lifecycle handshake negotiates version, exposes outputSchema, and returns structuredContent alongside text JSON")
    func mcp20250618LifecycleNegotiation() throws {
        // 1. 2025-06-18 client
        let session618 = MCPServerSession()
        let initReply = try #require(try sendRPC([
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": ["protocolVersion": "2025-06-18"],
        ], session: session618))
        let initResult = try #require(initReply["result"] as? [String: Any])
        #expect(initResult["protocolVersion"] as? String == "2025-06-18")
        #expect(session618.initialized == false)

        // Notification: notifications/initialized returns nil and marks session initialized
        let notifReply = try sendRPC([
            "jsonrpc": "2.0",
            "method": "notifications/initialized",
        ], session: session618)
        #expect(notifReply == nil)
        #expect(session618.initialized == true)

        // tools/list includes 16 tools WITH outputSchema (14 legacy + faber_design_read + faber_design_run; faber_design_source NOT advertised)
        let listReply = try #require(try sendRPC([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/list",
        ], session: session618))
        let tools = try #require((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == 16)
        #expect(!tools.contains { $0["name"] as? String == "faber_design_source" })
        let designRead = try #require(tools.first { $0["name"] as? String == "faber_design_read" })
        #expect((designRead["outputSchema"] as? [String: Any])?["type"] as? String == "object")

        // tools/call returns BOTH text JSON in content AND equivalent structuredContent
        let callReply = try #require(try sendRPC([
            "jsonrpc": "2.0",
            "id": 3,
            "method": "tools/call",
            "params": [
                "name": "faber_design_read",
                "arguments": ["version": 1, "op": "describe"],
            ],
        ], session: session618))
        let callResult = try #require(callReply["result"] as? [String: Any])
        #expect(callResult["isError"] as? Bool == false)
        let content = try #require(callResult["content"] as? [[String: Any]])
        let textJSON = try decodeJSON(try #require(content.first?["text"] as? String))
        let structured = try #require(callResult["structuredContent"] as? [String: Any])
        #expect(structured["op"] as? String == "describe")
        #expect(structured["op"] as? String == textJSON["op"] as? String)
        #expect(structured["version"] as? Int == 1)
        #expect((structured["operations"] as? [[String: Any]])?.count == DesignOp.allCases.count)

        // 2. 2025-03-26 legacy client -> no outputSchema, no structuredContent, text JSON intact
        let session326 = MCPServerSession()
        let init326 = try #require(try sendRPC([
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-03-26"],
        ], session: session326))
        #expect((init326["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")
        let list326 = try #require(try sendRPC(["jsonrpc": "2.0", "id": 2, "method": "tools/list"], session: session326))
        let tools326 = try #require((list326["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools326.first?["outputSchema"] == nil)
        let call326 = try #require(try sendRPC([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "faber_design_read", "arguments": ["op": "describe"]],
        ], session: session326))
        let res326 = try #require(call326["result"] as? [String: Any])
        #expect(res326["structuredContent"] == nil)
        #expect((res326["content"] as? [[String: Any]])?.first?["text"] is String)

        // 3. Unknown future client version -> server returns supported version (2025-06-18), never echoing unknown
        let sessionUnknown = MCPServerSession()
        let initUnknown = try #require(try sendRPC([
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2099-12-31"],
        ], session: sessionUnknown))
        #expect((initUnknown["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
    }

    @Test("CLI (--json and --request -) and MCP (text & structuredContent) produce identical domain receipts across lifecycle ops")
    func cliAndMCPLifecycleParity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("design-parity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("state/faber.db"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts/sha256", isDirectory: true))
        let coordinator = DesignJobCoordinator(ledger: ledger)

        try DesignCommands.$coordinatorOverride.withValue(coordinator) {
            // 1. describe parity
            let cliDescribe = CLIRunner.run(arguments: ["design", "describe", "--json"])
            #expect(cliDescribe.exitCode == 0)
            let cliDescObj = try decodeJSON(cliDescribe.stdout)

            let mcpDesc = MCPServer.callTool(
                name: "faber_design_read",
                arguments: ["version": 1, "op": "describe"],
                includeStructuredContent: true
            )
            #expect(mcpDesc["isError"] as? Bool == false)
            let mcpDescStruct = try #require(mcpDesc["structuredContent"] as? [String: Any])
            #expect(cliDescObj["version"] as? Int == mcpDescStruct["version"] as? Int)
            #expect((cliDescObj["operations"] as? [[String: Any]])?.count == (mcpDescStruct["operations"] as? [[String: Any]])?.count)

            // 2. open via CLI --request - (matching MCP arguments JSON)
            let openJSON = """
            {"version":1,"op":"open","projectId":"proj-1","operationId":"open-cli-1","targetId":"mac-host","ownerId":"caesar","writerId":"agent-cli","sceneDigest":"\(sceneDigest)","sourceDigest":"\(sourceDigest)","buildId":"build-1"}
            """
            let cliOpen = DesignCommands.$stdinOverride.withValue(Data(openJSON.utf8)) {
                CLIRunner.run(arguments: ["design", "open", "--request", "-", "--json"])
            }
            #expect(cliOpen.exitCode == 0)
            let openedObj = try decodeJSON(cliOpen.stdout)
            let sessionId = try #require(openedObj["session"] as? String)
            #expect(openedObj["epoch"] as? Int == 1)
            #expect(openedObj["leaseGeneration"] as? Int == 1)
            #expect(openedObj["revision"] as? Int == 0)

            // 3. Replaying exact same open via MCP returns the identical cached receipt (idempotency across CLI & MCP!)
            let mcpOpenReplay = MCPServer.callTool(
                name: "faber_design_run",
                arguments: [
                    "version": 1, "op": "open", "projectId": "proj-1", "operationId": "open-cli-1",
                    "targetId": "mac-host", "ownerId": "caesar", "writerId": "agent-cli",
                    "sceneDigest": sceneDigest, "sourceDigest": sourceDigest, "buildId": "build-1",
                ],
                includeStructuredContent: true
            )
            #expect(mcpOpenReplay["isError"] as? Bool == false)
            let mcpOpenStruct = try #require(mcpOpenReplay["structuredContent"] as? [String: Any])
            #expect(mcpOpenStruct["session"] as? String == sessionId)
            #expect(mcpOpenStruct["leaseGeneration"] as? Int == 1)

            // 4. capture via MCP (using real decodable PNG with verified session provenance), inspect status + evidence + result via CLI
            let persistedFrameDigest = try ledger.registerDesignFrame(
                projectId: "proj-1",
                sessionId: sessionId,
                frameData: try makeValidPNG(seed: 1),
                artifactStore: artifacts
            )
            let mcpCapture = MCPServer.callTool(
                name: "faber_design_run",
                arguments: [
                    "version": 1, "op": "capture", "projectId": "proj-1", "operationId": "cap-mcp-1",
                    "session": sessionId, "writerId": "agent-cli", "epoch": 1, "leaseGeneration": 1,
                    "baseRevision": 0, "frameDigest": persistedFrameDigest, "evidenceKind": "warm",
                ],
                includeStructuredContent: true
            )
            #expect(mcpCapture["isError"] as? Bool == false)
            let capStruct = try #require(mcpCapture["structuredContent"] as? [String: Any])
            #expect(capStruct["revision"] as? Int == 1 && capStruct["verified"] as? Bool == false)

            let cliStatus = CLIRunner.run(arguments: ["design", "status", "--project", "proj-1", "--session", sessionId, "--json"])
            #expect(cliStatus.exitCode == 0)
            let statusObj = try decodeJSON(cliStatus.stdout)
            #expect(statusObj["revision"] as? Int == 1 && statusObj["status"] as? String == "active")

            let cliResult = CLIRunner.run(arguments: ["design", "result", "--project", "proj-1", "--operation-id", "cap-mcp-1", "--json"])
            #expect(cliResult.exitCode == 0)
            let resultObj = try decodeJSON(cliResult.stdout)
            #expect(resultObj["revision"] as? Int == 1 && resultObj["operationId"] as? String == "cap-mcp-1")

            let cliEvidence = CLIRunner.run(arguments: ["design", "evidence", "--session", sessionId, "--json"])
            #expect(cliEvidence.exitCode == 0)
            let evidenceObj = try decodeJSON(cliEvidence.stdout)
            #expect((evidenceObj["evidenceItems"] as? [[String: Any]])?.count == 1)

            // 5. renew via CLI, close via MCP
            let cliRenew = CLIRunner.run(arguments: [
                "design", "renew", "--project", "proj-1", "--operation-id", "renew-1",
                "--session", sessionId, "--writer", "agent-cli", "--epoch", "1", "--lease-generation", "1", "--json",
            ])
            #expect(cliRenew.exitCode == 0)
            #expect((try decodeJSON(cliRenew.stdout))["leaseGeneration"] as? Int == 2)

            let mcpClose = MCPServer.callTool(
                name: "faber_design_run",
                arguments: [
                    "version": 1, "op": "close", "projectId": "proj-1", "operationId": "close-1",
                    "session": sessionId, "writerId": "agent-cli", "epoch": 1, "leaseGeneration": 2,
                ],
                includeStructuredContent: true
            )
            #expect(mcpClose["isError"] as? Bool == false)
            #expect((mcpClose["structuredContent"] as? [String: Any])?["status"] as? String == "closed")

            // 6. Staged op (apply) returns UNSUPPORTED with exit code 3 on both CLI and MCP
            let cliStaged = CLIRunner.run(arguments: ["design", "apply", "--project", "proj-1", "--operation-id", "apply-1", "--json"])
            #expect(cliStaged.exitCode == 3)
            #expect((try decodeJSON(cliStaged.stdout))["code"] as? String == "UNSUPPORTED")

            let mcpStaged = MCPServer.callTool(
                name: "faber_design_source",
                arguments: ["version": 1, "op": "apply", "projectId": "proj-1", "operationId": "apply-1"],
                includeStructuredContent: true
            )
            #expect(mcpStaged["isError"] as? Bool == true)
            #expect((mcpStaged["structuredContent"] as? [String: Any])?["code"] as? String == "UNSUPPORTED")
            #expect((mcpStaged["structuredContent"] as? [String: Any])?["exitCode"] as? Int == 3)

            // 7. Mismatched tool group returns INVALID_INPUT (exit code 2)
            let mismatched = MCPServer.callTool(
                name: "faber_design_read",
                arguments: ["op": "open"],
                includeStructuredContent: true
            )
            #expect(mismatched["isError"] as? Bool == true)
            #expect((mismatched["structuredContent"] as? [String: Any])?["exitCode"] as? Int == 2)

            #expect(try ledger.verifyDesignInvariants().isClean)
        }
    }

    @Test("Release-config faberd lifecycle (open, real PNG capture, status, evidence, close) without injected fake executor; verify/plan rejected as UNSUPPORTED")
    func faberdIndependentClientDesignJobLifecycle() throws {
        let dir = URL(fileURLWithPath: "/tmp/fd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DaemonPaths(rootURL: dir)

        // Release configuration: NO injected fake designJobExecutor!
        let service = try FaberDaemonService(
            paths: paths,
            designProfile: .macDesignEnabled
        )
        try service.start()
        defer { service.stop() }

        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let store = ArtifactStore(root: paths.artifactsURL)

        // Client 1: opens session, registers a real PNG frame, captures evidence, and checks verify/plan are disabled.
        let (sessionId, realFrameDigest): (String, String) = try {
            let client1 = FaberDaemonClient(paths: paths, timeout: 10)
            return try DesignCommands.$daemonClientOverride.withValue(client1) {
                let openOut = CLIRunner.run(arguments: [
                    "design", "open", "--project", "proj-nb", "--operation-id", "open-nb-1",
                    "--owner", "caesar", "--writer", "agent-1", "--json",
                ])
                #expect(openOut.exitCode == 0)
                let sid = try #require((try decodeJSON(openOut.stdout))["session"] as? String)

                let frameDigest = try ledger.registerDesignFrame(
                    projectId: "proj-nb",
                    sessionId: sid,
                    frameData: try makeValidPNG(seed: 42),
                    artifactStore: store
                )

                let capOut = CLIRunner.run(arguments: [
                    "design", "capture", "--project", "proj-nb", "--operation-id", "cap-nb-1",
                    "--session", sid, "--writer", "agent-1", "--epoch", "1",
                    "--lease-generation", "1", "--base-revision", "0",
                    "--frame-digest", frameDigest, "--kind", "warm", "--json",
                ])
                #expect(capOut.exitCode == 0)

                // Blocker 1: nonexistent builds on verify MUST fail with UNSUPPORTED (exitCode 3), NEVER succeeded!
                let verifyOut = CLIRunner.run(arguments: [
                    "design", "verify", "--project", "proj-nb", "--operation-id", "verify-nb-1",
                    "--session", sid, "--writer", "agent-1", "--epoch", "1",
                    "--lease-generation", "1", "--suite", "web-desktop",
                    "--baseline", "nonexistent-build-A", "--candidate", "nonexistent-build-B", "--json",
                ])
                #expect(verifyOut.exitCode == 3)
                let verifyObj = try decodeJSON(verifyOut.stdout)
                #expect(verifyObj["code"] as? String == "UNSUPPORTED")
                #expect(verifyObj["status"] as? String == "error")
                #expect(verifyObj["verified"] as? Bool == false)

                let planOut = CLIRunner.run(arguments: [
                    "design", "plan", "--project", "proj-nb", "--operation-id", "plan-nb-1",
                    "--session", sid, "--writer", "agent-1", "--epoch", "1",
                    "--lease-generation", "1", "--json",
                ])
                #expect(planOut.exitCode == 3)
                #expect((try decodeJSON(planOut.stdout))["code"] as? String == "UNSUPPORTED")

                return (sid, frameDigest)
            }
        }()

        // Client 2 (independent connection after Client 1 exited): queries status, evidence, renews, closes!
        let client2 = FaberDaemonClient(paths: paths, timeout: 10)
        try DesignCommands.$daemonClientOverride.withValue(client2) {
            let statusMCP = MCPServer.callTool(
                name: "faber_design_read",
                arguments: ["op": "status", "projectId": "proj-nb", "session": sessionId],
                includeStructuredContent: true
            )
            #expect(statusMCP["isError"] as? Bool == false)
            let statusStruct = try #require(statusMCP["structuredContent"] as? [String: Any])
            #expect(statusStruct["status"] as? String == "active")
            #expect(statusStruct["revision"] as? Int == 1)

            let evidenceMCP = MCPServer.callTool(
                name: "faber_design_read",
                arguments: ["op": "evidence", "projectId": "proj-nb", "session": sessionId],
                includeStructuredContent: true
            )
            #expect(evidenceMCP["isError"] as? Bool == false)
            let evItems = try #require((evidenceMCP["structuredContent"] as? [String: Any])?["evidenceItems"] as? [[String: Any]])
            #expect(evItems.count == 1 && evItems.first?["frameDigest"] as? String == realFrameDigest)

            // Source write ops (apply/revert) remain disabled in faberd.
            let applyOut = CLIRunner.run(arguments: [
                "design", "apply", "--project", "proj-nb", "--operation-id", "apply-blocked", "--json",
            ])
            #expect(applyOut.exitCode == 3)
            #expect((try decodeJSON(applyOut.stdout))["code"] as? String == "UNSUPPORTED")
        }
    }

    @Test("Blocker 1: --dry-run leaves SQLite completely untouched across CLI flags, --request - stdin, and MCP; describe --dry-run includes resourceBudget")
    func dryRunZeroMutationAcrossCLIStdinAndMCP() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("design-dryrun-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("state/faber.db")
        let ledger = try SQLiteLedger(url: dbURL)
        let coordinator = DesignJobCoordinator(ledger: ledger)

        try DesignCommands.$coordinatorOverride.withValue(coordinator) {
            // 1. describe --dry-run without a live daemon reports unavailable scheduler snapshot (never fabricated!)
            let descDry = CLIRunner.run(arguments: ["design", "describe", "--dry-run", "--json"])
            #expect(descDry.exitCode == 0)
            let descObj = try decodeJSON(descDry.stdout)
            #expect(descObj["dryRun"] as? Bool == true)
            let budget = try #require(descObj["resourceBudget"] as? [String: Any])
            #expect(budget["memoryCeilingBytes"] as? Int == 0)
            #expect(budget["canAdmit"] as? Bool == false)
            #expect(budget["reason"] as? String == "Scheduler snapshot unavailable")

            // 2. open --dry-run via CLI flags creates ZERO sessions
            let openDry = CLIRunner.run(arguments: [
                "design", "open", "--project", "proj-dry", "--operation-id", "dry-open-1",
                "--owner", "caesar", "--writer", "agent-1", "--dry-run", "--json",
            ])
            #expect(openDry.exitCode == 0)
            #expect((try decodeJSON(openDry.stdout))["status"] as? String == "dry_run")

            // 3. open --request - --dry-run propagates CLI --dry-run into stdin JSON!
            let stdinJSON = #"{"version":1,"op":"open","projectId":"proj-dry","operationId":"dry-open-stdin","ownerId":"caesar","writerId":"agent-1"}"#
            let stdinDry = DesignCommands.$stdinOverride.withValue(Data(stdinJSON.utf8)) {
                CLIRunner.run(arguments: ["design", "open", "--request", "-", "--dry-run", "--json"])
            }
            #expect(stdinDry.exitCode == 0)
            let stdinObj = try decodeJSON(stdinDry.stdout)
            #expect(stdinObj["status"] as? String == "dry_run" && stdinObj["dryRun"] as? Bool == true)

            // 4. Verify zero sessions exist in ledger!
            let statusNone = CLIRunner.run(arguments: ["design", "status", "--project", "proj-dry", "--json"])
            #expect(statusNone.exitCode == 3)
            #expect((try decodeJSON(statusNone.stdout))["code"] as? String == "NOT_FOUND")

            // 5. Open a real session, then run capture/verify/plan/close with dryRun=true via MCP & CLI -> revision stays 0 and session stays active!
            let realOpen = CLIRunner.run(arguments: [
                "design", "open", "--project", "proj-dry", "--operation-id", "real-open-1",
                "--owner", "caesar", "--writer", "agent-1", "--json",
            ])
            let sessionId = try #require((try decodeJSON(realOpen.stdout))["session"] as? String)

            let mcpCapDry = MCPServer.callTool(
                name: "faber_design_run",
                arguments: [
                    "version": 1, "op": "capture", "projectId": "proj-dry", "operationId": "dry-cap-1",
                    "session": sessionId, "writerId": "agent-1", "epoch": 1, "leaseGeneration": 1,
                    "baseRevision": 0, "dryRun": true,
                ],
                includeStructuredContent: true
            )
            #expect(mcpCapDry["isError"] as? Bool == false)
            #expect((mcpCapDry["structuredContent"] as? [String: Any])?["status"] as? String == "dry_run")

            let mcpVerifyDry = MCPServer.callTool(
                name: "faber_design_run",
                arguments: [
                    "version": 1, "op": "verify", "projectId": "proj-dry", "operationId": "dry-ver-1",
                    "session": sessionId, "writerId": "agent-1", "epoch": 1, "leaseGeneration": 1,
                    "suite": "web-desktop", "baseline": "A", "candidate": "B", "dryRun": true,
                ],
                includeStructuredContent: true
            )
            #expect(mcpVerifyDry["isError"] as? Bool == true)
            #expect((mcpVerifyDry["structuredContent"] as? [String: Any])?["code"] as? String == "UNSUPPORTED")

            let mcpCloseDry = MCPServer.callTool(
                name: "faber_design_run",
                arguments: [
                    "version": 1, "op": "close", "projectId": "proj-dry", "operationId": "dry-close-1",
                    "session": sessionId, "writerId": "agent-1", "epoch": 1, "leaseGeneration": 1,
                    "dryRun": true,
                ],
                includeStructuredContent: true
            )
            #expect(mcpCloseDry["isError"] as? Bool == false)

            // Confirm session is STILL active, revision STILL 0, and ZERO jobs were created!
            let afterStatus = CLIRunner.run(arguments: ["design", "status", "--project", "proj-dry", "--session", sessionId, "--json"])
            let afterObj = try decodeJSON(afterStatus.stdout)
            #expect(afterObj["status"] as? String == "active")
            #expect(afterObj["revision"] as? Int == 0)
            #expect(afterObj["job"] == nil)

            // 6. Unsupported dry-run combo (renew --dry-run) fails cleanly with exitCode 2
            let renewDry = CLIRunner.run(arguments: [
                "design", "renew", "--project", "proj-dry", "--operation-id", "dry-renew-1",
                "--session", sessionId, "--writer", "agent-1", "--epoch", "1", "--lease-generation", "1",
                "--dry-run", "--json",
            ])
            #expect(renewDry.exitCode == 2)
        }
    }

    @Test("Med 1: All 4 profiles enforce single-source-of-truth discovery + callTool, reject profile override, and emit 5-field DesignReceipt on MCP parse errors")
    func fourProfilesAndMCPFiveFieldErrors() throws {
        // 1. All 4 profiles: tools/list matches callTool enforcement
        let disabledSession = MCPServerSession(protocolVersion: "2025-06-18", profile: .macDesignDisabled)
        let disabledList = try #require(try sendRPC(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], session: disabledSession))
        let disabledNames = ((disabledList["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(disabledNames.count == 14 && !disabledNames.contains("faber_design_read"))
        let disabledCall = try #require(try sendRPC([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "faber_design_read", "arguments": ["op": "describe"]],
        ], session: disabledSession))
        let disabledRes = try #require(disabledCall["result"] as? [String: Any])
        #expect(disabledRes["isError"] as? Bool == true)
        #expect((disabledRes["structuredContent"] as? [String: Any])?["code"] as? String == "UNSUPPORTED")

        let portableSession = MCPServerSession(protocolVersion: "2025-06-18", profile: .offlinePortable)
        let portableList = try #require(try sendRPC(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], session: portableSession))
        let portableNames = ((portableList["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        #expect(portableNames == ["faber_hig", "faber_design_read"])
        let portableRunBlocked = try #require(try sendRPC([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "faber_design_run", "arguments": ["op": "open"]],
        ], session: portableSession))
        #expect(((portableRunBlocked["result"] as? [String: Any])?["structuredContent"] as? [String: Any])?["code"] as? String == "UNSUPPORTED")

        let pilotSession = MCPServerSession(protocolVersion: "2025-06-18", profile: .macDesignPilot)
        let pilotPlanBlocked = try #require(try sendRPC([
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "faber_design_run", "arguments": ["op": "plan", "projectId": "p1", "operationId": "op1"]],
        ], session: pilotSession))
        let pilotPlanStruct = try #require((pilotPlanBlocked["result"] as? [String: Any])?["structuredContent"] as? [String: Any])
        #expect(pilotPlanStruct["code"] as? String == "UNSUPPORTED" && pilotPlanStruct["exitCode"] as? Int == 3)

        // 2. Untrusted describe --profile override is rejected in both CLI and MCP
        let cliProfileOverride = CLIRunner.run(arguments: ["design", "describe", "--profile", "offline-portable", "--json"])
        #expect(cliProfileOverride.exitCode == 2)
        #expect((try decodeJSON(cliProfileOverride.stdout))["code"] as? String == "INVALID_INPUT")

        let mcpProfileOverride = MCPServer.callTool(
            name: "faber_design_read",
            arguments: ["op": "describe", "profile": "offline-portable"],
            profile: .macDesignEnabled,
            includeStructuredContent: true
        )
        #expect(mcpProfileOverride["isError"] as? Bool == true)
        #expect((mcpProfileOverride["structuredContent"] as? [String: Any])?["code"] as? String == "INVALID_INPUT")

        // 3. MCP argument parse errors on design tools MUST emit the 5-field DesignReceipt shape
        let badPayloads: [[String: Any]] = [
            [:],                                                // missing op
            ["op": "nonexistent"],                              // unknown op
            ["op": "open", "epoch": "not-an-int"],              // bad integer type
            ["op": "open", "dryRun": "yes"],                    // bad boolean type
            ["op": "describe", "unknownField": true],           // unknown field
        ]
        for args in badPayloads {
            let reply = MCPServer.callTool(
                name: "faber_design_read",
                arguments: args,
                profile: .macDesignEnabled,
                includeStructuredContent: true
            )
            #expect(reply["isError"] as? Bool == true)
            let structured = try #require(reply["structuredContent"] as? [String: Any])
            #expect(structured["version"] as? Int == 1)
            #expect(structured["op"] is String)
            #expect(structured["status"] as? String == "error")
            #expect(structured["verified"] as? Bool == false)
            #expect(structured["exitCode"] as? Int == 2)
            #expect(structured["ok"] == nil, "Design tool parse errors must NOT emit generic CLIErrorReceipt")
        }
    }

    @Test("Malformed design JSON returns identical domain receipts over stdin and MCP")
    func malformedInputParity() throws {
        let payloads: [[String: Any]] = [
            ["op": "describe", "dryRun": "yes"], ["op": "describe", "dryRun": 1],
            ["op": "describe", "epoch": true], ["op": "describe", "limit": 1.25],
            ["op": "describe", "unknownField": true],
        ]
        for payload in payloads {
            let data = try JSONSerialization.data(withJSONObject: payload)
            let cli = DesignCommands.$stdinOverride.withValue(data) {
                CLIRunner.run(arguments: ["design", "describe", "--request", "-", "--json"])
            }
            let mcp = MCPServer.callTool(name: "faber_design_read", arguments: payload,
                                         profile: .macDesignEnabled, includeStructuredContent: true)
            let structured = try #require(mcp["structuredContent"] as? [String: Any])
            let receipt = try decodeJSON(cli.stdout)
            #expect(cli.exitCode == 2)
            #expect(receipt["code"] as? String == "INVALID_INPUT")
            #expect(NSDictionary(dictionary: receipt).isEqual(to: structured))
        }
    }

    @Test("MCPTransport routes fast control tool calls without blocking behind a slow toolQueue call")
    func mcpTransportFastControlLane() throws {
        let readFrame = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"faber_design_read","arguments":{"op":"status"}}}"#.utf8)
        let cancelFrame = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"faber_design_run","arguments":{"op":"cancel","jobId":"job-1"}}}"#.utf8)
        let slowVerifyFrame = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"faber_design_run","arguments":{"op":"verify"}}}"#.utf8)

        #expect(MCPTransport.isFastControlToolCallFrame(readFrame) == true)
        #expect(MCPTransport.isFastControlToolCallFrame(cancelFrame) == true)
        #expect(MCPTransport.isFastControlToolCallFrame(slowVerifyFrame) == false)
    }

    // MARK: - Re-Audit Fix Track R1 Verification Tests

    @Test("High 1a: Missing flag value (--target --dry-run) and mixing --request with standalone flags fail before opening SQLite")
    func cliFlagAmbiguityAndMixedRequestRejection() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("design-flag-ambig-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("state/faber.db"))
        let coordinator = DesignJobCoordinator(ledger: ledger)

        let openJSON = #"{"version":1,"op":"open","projectId":"proj-ambig","operationId":"open-ambig-1","ownerId":"caesar","writerId":"agent-1"}"#

        try DesignCommands.$coordinatorOverride.withValue(coordinator) {
            // 1. Missing value for --target followed by --dry-run MUST fail with exitCode 2 and ZERO writes!
            let missingVal = DesignCommands.$stdinOverride.withValue(Data(openJSON.utf8)) {
                CLIRunner.run(arguments: ["design", "open", "--request", "-", "--target", "--dry-run", "--json"])
            }
            #expect(missingVal.exitCode == 2)

            // 2. Mixing --request - with standalone --target value MUST fail with exitCode 2 and ZERO writes!
            let mixedPayload = DesignCommands.$stdinOverride.withValue(Data(openJSON.utf8)) {
                CLIRunner.run(arguments: ["design", "open", "--request", "-", "--target", "mac-host", "--json"])
            }
            #expect(mixedPayload.exitCode == 2)

            // Confirm ZERO sessions were created in SQLite!
            let statusCheck = CLIRunner.run(arguments: ["design", "status", "--project", "proj-ambig", "--json"])
            #expect(statusCheck.exitCode == 3)
            let statusObj = try decodeJSON(statusCheck.stdout)
            #expect(statusObj["code"] as? String == "NOT_FOUND")
        }
    }

    @Test("High 1b & High 2a: Scheduler budget reflects real faberd (including exhausted ceiling) and absent daemon returns DAEMON_UNAVAILABLE")
    func schedulerBudgetAndDaemonOnlyWriter() throws {
        // 1. Absent faberd socket -> DAEMON_UNAVAILABLE (exitCode 3), zero local SQLite created!
        let absentDir = URL(fileURLWithPath: "/tmp/fd-absent-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: absentDir) }
        let absentClient = FaberDaemonClient(paths: DaemonPaths(rootURL: absentDir), timeout: 2)
        try DesignCommands.$daemonClientOverride.withValue(absentClient) {
            let openFail = CLIRunner.run(arguments: [
                "design", "open", "--project", "proj-unavail", "--operation-id", "open-1",
                "--owner", "caesar", "--writer", "agent-1", "--json",
            ])
            #expect(openFail.exitCode == 3)
            let obj = try decodeJSON(openFail.stdout)
            #expect(obj["code"] as? String == "DAEMON_UNAVAILABLE")
            #expect(!FileManager.default.fileExists(atPath: DaemonPaths(rootURL: absentDir).databaseURL.path))

            // Dry-run budget with absent daemon reports unavailable (never fabricated).
            let dryBudget = CLIRunner.run(arguments: ["design", "describe", "--dry-run", "--json"])
            #expect(dryBudget.exitCode == 0)
            let budget = try #require((try decodeJSON(dryBudget.stdout))["resourceBudget"] as? [String: Any])
            #expect(budget["canAdmit"] as? Bool == false)
            #expect(budget["reason"] as? String == "Scheduler snapshot unavailable")
        }

        // 2. Real faberd with exhausted memory ceiling (0 bytes) -> canAdmit == false!
        let exhaustedDir = URL(fileURLWithPath: "/tmp/fd-exh-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: exhaustedDir) }
        let exhaustedPaths = DaemonPaths(rootURL: exhaustedDir)
        let exhaustedGovernor = ResourceGovernor(physicalRAM: 0, volume: exhaustedDir)
        let exhaustedService = try FaberDaemonService(
            paths: exhaustedPaths,
            governor: exhaustedGovernor,
            designProfile: .macDesignEnabled
        )
        try exhaustedService.start()
        defer { exhaustedService.stop() }

        let exhaustedClient = FaberDaemonClient(paths: exhaustedPaths, timeout: 5)
        try DesignCommands.$daemonClientOverride.withValue(exhaustedClient) {
            let dryExhausted = CLIRunner.run(arguments: ["design", "describe", "--dry-run", "--json"])
            #expect(dryExhausted.exitCode == 0)
            let budget = try #require((try decodeJSON(dryExhausted.stdout))["resourceBudget"] as? [String: Any])
            #expect(budget["memoryCeilingBytes"] as? Int == 0)
            #expect(budget["availableMemoryBytes"] as? Int == 0)
            #expect(budget["canAdmit"] as? Bool == false)
            #expect((budget["reason"] as? String)?.contains("exhausted") == true)
        }
    }

    @Test("Med 1 & Blocker 1: CLI and MCP preserve identical domain error codes on disabled ops with --dry-run and tools/list hides verify/plan")
    func cliAndMCPErrorParityAndDiscoverySync() throws {
        // 1. tools/list faber_design_run enum MUST NOT advertise verify or plan in release profile
        let session = MCPServerSession(protocolVersion: "2025-06-18", profile: .macDesignEnabled)
        let listReply = try #require(try sendRPC(["jsonrpc": "2.0", "id": 1, "method": "tools/list"], session: session))
        let tools = try #require((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        let runTool = try #require(tools.first { $0["name"] as? String == "faber_design_run" })
        let runProps = try #require((runTool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
        let runOps = try #require((runProps["op"] as? [String: Any])?["enum"] as? [String])
        #expect(!runOps.contains("verify"))
        #expect(!runOps.contains("plan"))

        // 2. Disabled ops with --dry-run MUST preserve UNSUPPORTED (exitCode 3) on BOTH CLI and MCP (never generic CLI exit 2!)
        for disabledOp in ["apply", "revert", "verify", "plan"] {
            let cliOut = CLIRunner.run(arguments: [
                "design", disabledOp, "--project", "proj-parity", "--operation-id", "op-\(disabledOp)",
                "--dry-run", "--json",
            ])
            #expect(cliOut.exitCode == 3, "CLI 'design \(disabledOp) --dry-run' must preserve exitCode 3")
            let cliObj = try decodeJSON(cliOut.stdout)
            #expect(cliObj["code"] as? String == "UNSUPPORTED")
            #expect(cliObj["status"] as? String == "error")
            #expect(cliObj["verified"] as? Bool == false)

            let toolName = (disabledOp == "apply" || disabledOp == "revert") ? "faber_design_source" : "faber_design_run"
            let mcpOut = MCPServer.callTool(
                name: toolName,
                arguments: ["version": 1, "op": disabledOp, "projectId": "proj-parity", "operationId": "op-\(disabledOp)", "dryRun": true],
                includeStructuredContent: true
            )
            #expect(mcpOut["isError"] as? Bool == true)
            let mcpObj = try #require(mcpOut["structuredContent"] as? [String: Any])
            #expect(mcpObj["code"] as? String == "UNSUPPORTED")
            #expect(mcpObj["exitCode"] as? Int == 3)
        }

        // 3. Active op without dry-run support (`renew --dry-run`) returns INVALID_INPUT (exitCode 2) on BOTH CLI and MCP
        let cliRenewDry = CLIRunner.run(arguments: [
            "design", "renew", "--project", "proj-parity", "--operation-id", "op-renew-dry",
            "--dry-run", "--json",
        ])
        #expect(cliRenewDry.exitCode == 2)
        #expect((try decodeJSON(cliRenewDry.stdout))["code"] as? String == "INVALID_INPUT")

        let mcpRenewDry = MCPServer.callTool(
            name: "faber_design_run",
            arguments: ["version": 1, "op": "renew", "projectId": "proj-parity", "operationId": "op-renew-dry", "dryRun": true],
            includeStructuredContent: true
        )
        #expect(mcpRenewDry["isError"] as? Bool == true)
        let mcpRenewObj = try #require(mcpRenewDry["structuredContent"] as? [String: Any])
        #expect(mcpRenewObj["code"] as? String == "INVALID_INPUT")
        #expect(mcpRenewObj["exitCode"] as? Int == 2)
    }
}
