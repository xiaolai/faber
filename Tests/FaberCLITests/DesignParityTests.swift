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
        let persistedFrameDigest = try artifacts.put(Data("PARITY-REAL-PNG-FRAME".utf8))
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

            // 4. capture via MCP (using real persisted artifact), inspect status + evidence + result via CLI (cross-client continuity)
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

    @Test("Blocker 4: Independent-client faberd lifecycle (open, real capture, async verify, status, cancel, result, evidence) without asyncJobExecutorOverride")
    func faberdIndependentClientDesignJobLifecycle() throws {
        let dir = URL(fileURLWithPath: "/tmp/fd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DaemonPaths(rootURL: dir)

        let jobStarted = DispatchSemaphore(value: 0)
        let releaseJob = DispatchSemaphore(value: 0)
        let jobFinished = DispatchSemaphore(value: 0)

        let daemonExecutor: DesignJobCoordinator.JobExecutor = { _, _, isCancelled in
            jobStarted.signal()
            _ = releaseJob.wait(timeout: .now() + .seconds(5))
            defer { jobFinished.signal() }
            return isCancelled() ? .cancelled : .succeeded
        }

        let service = try FaberDaemonService(
            paths: paths,
            designProfile: .macDesignEnabled,
            designJobExecutor: daemonExecutor
        )
        try service.start()
        defer { service.stop() }

        // Persist a real frame in faberd's ArtifactStore before capture.
        let store = ArtifactStore(root: paths.artifactsURL)
        let realFrameDigest = try store.put(Data("DAEMON-REAL-PNG-BYTES".utf8))

        // Client 1: opens session, captures real evidence, submits slow verify job, then exits.
        let (sessionId, jobId): (String, String) = try {
            let client1 = FaberDaemonClient(paths: paths, timeout: 10)
            return try DesignCommands.$daemonClientOverride.withValue(client1) {
                let openOut = CLIRunner.run(arguments: [
                    "design", "open", "--project", "proj-nb", "--operation-id", "open-nb-1",
                    "--owner", "caesar", "--writer", "agent-1", "--json",
                ])
                #expect(openOut.exitCode == 0)
                let sid = try #require((try decodeJSON(openOut.stdout))["session"] as? String)

                let capOut = CLIRunner.run(arguments: [
                    "design", "capture", "--project", "proj-nb", "--operation-id", "cap-nb-1",
                    "--session", sid, "--writer", "agent-1", "--epoch", "1",
                    "--lease-generation", "1", "--base-revision", "0",
                    "--frame-digest", realFrameDigest, "--kind", "warm", "--json",
                ])
                #expect(capOut.exitCode == 0)

                // Submit slow verify job -> returns IMMEDIATELY with exit 0, status=accepted, verified=false
                let verifyOut = CLIRunner.run(arguments: [
                    "design", "verify", "--project", "proj-nb", "--operation-id", "verify-nb-1",
                    "--session", sid, "--writer", "agent-1", "--epoch", "1",
                    "--lease-generation", "1", "--suite", "web-desktop", "--baseline", "A", "--candidate", "B", "--json",
                ])
                #expect(verifyOut.exitCode == 0)
                let acceptedObj = try decodeJSON(verifyOut.stdout)
                #expect(acceptedObj["status"] as? String == "accepted")
                #expect(acceptedObj["verified"] as? Bool == false)
                let jid = try #require(acceptedObj["jobId"] as? String)
                return (sid, jid)
            }
        }()

        // Wait until background worker inside faberd is actively running.
        #expect(jobStarted.wait(timeout: .now() + .seconds(2)) == .success)

        // Client 2 (independent connection after Client 1 exited): queries status, evidence, cancels, and polls result!
        let client2 = FaberDaemonClient(paths: paths, timeout: 10)
        try DesignCommands.$daemonClientOverride.withValue(client2) {
            let statusMCP = MCPServer.callTool(
                name: "faber_design_read",
                arguments: ["op": "status", "projectId": "proj-nb", "jobId": jobId],
                includeStructuredContent: true
            )
            #expect(statusMCP["isError"] as? Bool == false)
            let statusStruct = try #require(statusMCP["structuredContent"] as? [String: Any])
            #expect((statusStruct["job"] as? [String: Any])?["state"] as? String == "running")

            let evidenceMCP = MCPServer.callTool(
                name: "faber_design_read",
                arguments: ["op": "evidence", "projectId": "proj-nb", "session": sessionId],
                includeStructuredContent: true
            )
            #expect(evidenceMCP["isError"] as? Bool == false)
            let evItems = try #require((evidenceMCP["structuredContent"] as? [String: Any])?["evidenceItems"] as? [[String: Any]])
            #expect(evItems.count == 1 && evItems.first?["frameDigest"] as? String == realFrameDigest)

            let cancelCLI = CLIRunner.run(arguments: [
                "design", "cancel", "--project", "proj-nb", "--operation-id", "cancel-nb-1",
                "--job-id", jobId, "--json",
            ])
            #expect(cancelCLI.exitCode == 0)
            let cancelObj = try decodeJSON(cancelCLI.stdout)
            #expect((cancelObj["job"] as? [String: Any])?["state"] as? String == "cancelling")
            #expect((cancelObj["job"] as? [String: Any])?["cancelRequested"] as? Bool == true)

            // Unblock worker and confirm clean transition to `cancelled`.
            releaseJob.signal()
            #expect(jobFinished.wait(timeout: .now() + .seconds(2)) == .success)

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
            // 1. describe --dry-run includes resourceBudget metadata
            let descDry = CLIRunner.run(arguments: ["design", "describe", "--dry-run", "--json"])
            #expect(descDry.exitCode == 0)
            let descObj = try decodeJSON(descDry.stdout)
            #expect(descObj["dryRun"] as? Bool == true)
            let budget = try #require(descObj["resourceBudget"] as? [String: Any])
            #expect((budget["memoryCeilingBytes"] as? Int ?? 0) > 0)
            #expect(budget["canAdmit"] as? Bool == true)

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
            #expect(mcpVerifyDry["isError"] as? Bool == false)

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
