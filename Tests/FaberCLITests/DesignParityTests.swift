import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("Design CLI <-> MCP Parity, MCP 2025-06-18 Negotiation & Non-Blocking Control Plane (WI-002)")
struct DesignParityTests {
    private let sceneDigest = String(repeating: "a", count: 64)
    private let sourceDigest = String(repeating: "b", count: 64)
    private let frameDigest = String(repeating: "c", count: 64)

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

        // tools/list includes 17 tools WITH outputSchema
        let listReply = try #require(try sendRPC([
            "jsonrpc": "2.0",
            "id": 2,
            "method": "tools/list",
        ], session: session618))
        let tools = try #require((listReply["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == 17)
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

            // 4. capture via MCP, inspect status + evidence + result via CLI (cross-client continuity)
            let mcpCapture = MCPServer.callTool(
                name: "faber_design_run",
                arguments: [
                    "version": 1, "op": "capture", "projectId": "proj-1", "operationId": "cap-mcp-1",
                    "session": sessionId, "writerId": "agent-cli", "epoch": 1, "leaseGeneration": 1,
                    "baseRevision": 0, "frameDigest": frameDigest, "evidenceKind": "warm",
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

    @Test("Short control requests (status and cancel) return immediately while a mock build job is blocked")
    func nonBlockingStatusAndCancelWhileMockBuildJobBlocked() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("design-nonblock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("state/faber.db"))
        let coordinator = DesignJobCoordinator(ledger: ledger)

        let jobStarted = DispatchSemaphore(value: 0)
        let releaseJob = DispatchSemaphore(value: 0)
        let jobFinished = DispatchSemaphore(value: 0)

        let blockingExecutor: DesignJobCoordinator.JobExecutor = { _, _, isCancelled in
            jobStarted.signal()
            _ = releaseJob.wait(timeout: .now() + .seconds(5))
            defer { jobFinished.signal() }
            return isCancelled() ? .cancelled : .succeeded
        }

        try DesignCommands.$coordinatorOverride.withValue(coordinator) {
            try DesignCommands.$asyncJobExecutorOverride.withValue(blockingExecutor) {
                // Open a session
                let openOut = CLIRunner.run(arguments: [
                    "design", "open", "--project", "proj-nb", "--operation-id", "open-nb-1",
                    "--owner", "caesar", "--writer", "agent-1", "--json",
                ])
                #expect(openOut.exitCode == 0)
                let sessionId = try #require((try decodeJSON(openOut.stdout))["session"] as? String)

                // Submit slow verify job -> returns IMMEDIATELY with exit 0, status=accepted, verified=false
                let verifyOut = CLIRunner.run(arguments: [
                    "design", "verify", "--project", "proj-nb", "--operation-id", "verify-nb-1",
                    "--session", sessionId, "--suite", "web-desktop", "--baseline", "A", "--candidate", "B", "--json",
                ])
                #expect(verifyOut.exitCode == 0)
                let acceptedObj = try decodeJSON(verifyOut.stdout)
                #expect(acceptedObj["status"] as? String == "accepted")
                #expect(acceptedObj["verified"] as? Bool == false)
                let jobId = try #require(acceptedObj["jobId"] as? String)

                // Wait until background mock build worker is actively blocked inside `blockingExecutor`.
                #expect(jobStarted.wait(timeout: .now() + .seconds(2)) == .success)

                // WHILE the mock build job is blocked, both `status` and `cancel` MUST return immediately!
                let statusMCP = MCPServer.callTool(
                    name: "faber_design_read",
                    arguments: ["op": "status", "projectId": "proj-nb", "session": sessionId],
                    includeStructuredContent: true
                )
                #expect(statusMCP["isError"] as? Bool == false)
                let statusStruct = try #require(statusMCP["structuredContent"] as? [String: Any])
                #expect((statusStruct["job"] as? [String: Any])?["state"] as? String == "running")

                let cancelCLI = CLIRunner.run(arguments: [
                    "design", "cancel", "--project", "proj-nb", "--operation-id", "cancel-nb-1",
                    "--job-id", jobId, "--json",
                ])
                #expect(cancelCLI.exitCode == 0)
                let cancelObj = try decodeJSON(cancelCLI.stdout)
                #expect((cancelObj["job"] as? [String: Any])?["state"] as? String == "cancelling")
                #expect((cancelObj["job"] as? [String: Any])?["cancelRequested"] as? Bool == true)

                // Now unblock the mock build worker and verify it transitions cleanly to `cancelled`.
                releaseJob.signal()
                #expect(jobFinished.wait(timeout: .now() + .seconds(2)) == .success)

                // Poll briefly for SQLite commit of final state
                var finalState: String?
                for _ in 0..<40 {
                    let res = CLIRunner.run(arguments: [
                        "design", "result", "--project", "proj-nb", "--job-id", jobId, "--json",
                    ])
                    finalState = ((try? decodeJSON(res.stdout))?["job"] as? [String: Any])?["state"] as? String
                    if finalState == "cancelled" { break }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                #expect(finalState == "cancelled")
                #expect(try ledger.verifyDesignInvariants().isClean)
            }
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
}
