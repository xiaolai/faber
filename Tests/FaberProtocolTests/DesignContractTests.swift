import FaberProtocol
import Foundation
import Testing

@Suite("Design Contract Schema, Errors, Exit Codes & MCP Version Negotiation (WI-002)")
struct DesignContractTests {
    private let sceneA = String(repeating: "a", count: 64)
    private let sourceB = String(repeating: "b", count: 64)
    private let frameC = String(repeating: "c", count: 64)

    @Test("Pilot preview request, receipt, and failure cases match 20261218-0932-faber-local-design.cases.json")
    func pilotSchemaValidAndInvalidCases() throws {
        // Valid preview request
        let validReqJSON = """
        {
          "version": 1, "op": "preview", "operationId": "op-17", "session": "sandbox-1",
          "epoch": 3, "writerId": "writer-1", "leaseGeneration": 5,
          "sceneDigest": "\(sceneA)", "baseRevision": 7,
          "sourceDigest": "\(sourceB)", "buildId": "build-42",
          "binding": "export.header.gap", "points": 8
        }
        """
        let req = try JSONDecoder().decode(DesignPreviewRequest.self, from: Data(validReqJSON.utf8))
        #expect(req.points == 8 && req.binding == "export.header.gap" && req.baseRevision == 7)

        // Valid preview receipt
        let validReceiptJSON = """
        {
          "version": 1, "operationId": "op-17", "session": "sandbox-1",
          "epoch": 3, "writerId": "writer-1", "leaseGeneration": 5,
          "status": "previewed", "revision": 8,
          "frameDigest": "\(frameC)", "verified": false, "next": "compare"
        }
        """
        let receipt = try JSONDecoder().decode(DesignPreviewReceipt.self, from: Data(validReceiptJSON.utf8))
        #expect(receipt.verified == false && receipt.revision == 8 && receipt.next == .compare)

        // Valid failures with exact retry policy mapping
        let validFailures: [(String, DesignFailureCode, DesignRetryPolicy)] = [
            ("OUTCOME_UNKNOWN", .outcomeUnknown, .reconcile),
            ("STALE_BASE", .staleBase, .refresh),
            ("ID_CONFLICT", .idConflict, .never),
            ("BUSY", .busy, .backoff),
        ]
        for (rawCode, expectedCode, expectedRetry) in validFailures {
            let json = """
            {
              "version": 1, "operationId": "op-17", "session": "sandbox-1", "epoch": 3,
              "status": "error", "verified": false, "code": "\(rawCode)", "retry": "\(expectedRetry.rawValue)"
            }
            """
            let failure = try JSONDecoder().decode(DesignFailure.self, from: Data(json.utf8))
            #expect(failure.code == expectedCode && failure.retry == expectedRetry && failure.verified == false)
        }

        // Invalid preview requests (all 9 request counterexamples from cases.json)
        let invalidRequests: [String] = [
            // points: 9 (not in 4, 8, 12)
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":5,"sceneDigest":"\(sceneA)","baseRevision":7,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"export.header.gap","points":9}
            """,
            // forbidden shared constant binding
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":5,"sceneDigest":"\(sceneA)","baseRevision":7,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"StudioMetrics.spaceMD","points":8}
            """,
            // missing sourceDigest
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":5,"sceneDigest":"\(sceneA)","baseRevision":7,"buildId":"build-42","binding":"export.header.gap","points":8}
            """,
            // negative epoch
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":-1,"writerId":"writer-1","leaseGeneration":5,"sceneDigest":"\(sceneA)","baseRevision":7,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"export.header.gap","points":8}
            """,
            // baseRevision > MAX_SAFE_INTEGER
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":5,"sceneDigest":"\(sceneA)","baseRevision":10000000000000000,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"export.header.gap","points":8}
            """,
            // unknown extra field "script"
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":5,"sceneDigest":"\(sceneA)","baseRevision":7,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"export.header.gap","points":8,"script":"unexpected"}
            """,
            // missing writerId
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"leaseGeneration":5,"sceneDigest":"\(sceneA)","baseRevision":7,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"export.header.gap","points":8}
            """,
            // missing leaseGeneration
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","sceneDigest":"\(sceneA)","baseRevision":7,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"export.header.gap","points":8}
            """,
            // negative leaseGeneration
            """
            {"version":1,"op":"preview","operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":-1,"sceneDigest":"\(sceneA)","baseRevision":7,"sourceDigest":"\(sourceB)","buildId":"build-42","binding":"export.header.gap","points":8}
            """,
        ]
        for bad in invalidRequests {
            #expect(throws: Error.self) {
                _ = try JSONDecoder().decode(DesignPreviewRequest.self, from: Data(bad.utf8))
            }
        }

        // Invalid preview receipts (verified: true, empty frameDigest, empty writerId)
        let invalidReceipts: [String] = [
            """
            {"version":1,"operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":5,"status":"previewed","revision":8,"frameDigest":"\(frameC)","verified":true,"next":"compare"}
            """,
            """
            {"version":1,"operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"writer-1","leaseGeneration":5,"status":"previewed","revision":8,"frameDigest":"","verified":false,"next":"compare"}
            """,
            """
            {"version":1,"operationId":"op-17","session":"sandbox-1","epoch":3,"writerId":"","leaseGeneration":5,"status":"previewed","revision":8,"frameDigest":"\(frameC)","verified":false,"next":"compare"}
            """,
        ]
        for bad in invalidReceipts {
            #expect(throws: Error.self) {
                _ = try JSONDecoder().decode(DesignPreviewReceipt.self, from: Data(bad.utf8))
            }
        }

        // Invalid failures (mismatched retry policies)
        let invalidFailures: [String] = [
            """
            {"version":1,"operationId":"op-17","session":"sandbox-1","epoch":3,"status":"error","verified":false,"code":"OUTCOME_UNKNOWN","retry":"backoff"}
            """,
            """
            {"version":1,"operationId":"op-17","session":"sandbox-1","epoch":3,"status":"error","verified":false,"code":"STALE_BASE","retry":"never"}
            """,
        ]
        for bad in invalidFailures {
            #expect(throws: Error.self) {
                _ = try JSONDecoder().decode(DesignFailure.self, from: Data(bad.utf8))
            }
        }
    }

    @Test("Strict exit-code and retry-policy mapping across all design failure codes")
    func exitCodeAndRetryMapping() {
        #expect(DesignFailureCode.staleBase.exitCode == 1 && DesignFailureCode.staleBase.retryPolicy == .refresh)
        #expect(DesignFailureCode.idConflict.exitCode == 1 && DesignFailureCode.idConflict.retryPolicy == .never)
        #expect(DesignFailureCode.busy.exitCode == 1 && DesignFailureCode.busy.retryPolicy == .backoff)
        #expect(DesignFailureCode.incomparable.exitCode == 1 && DesignFailureCode.incomparable.retryPolicy == .never)
        #expect(DesignFailureCode.expiredLease.exitCode == 1 && DesignFailureCode.expiredLease.retryPolicy == .never)
        #expect(DesignFailureCode.unauthorized.exitCode == 1 && DesignFailureCode.unauthorized.retryPolicy == .never)

        #expect(DesignFailureCode.invalidInput.exitCode == 2 && DesignFailureCode.invalidInput.retryPolicy == .never)

        #expect(DesignFailureCode.missingEvidence.exitCode == 3 && DesignFailureCode.missingEvidence.retryPolicy == .never)
        #expect(DesignFailureCode.unsupported.exitCode == 3 && DesignFailureCode.unsupported.retryPolicy == .never)
        #expect(DesignFailureCode.notFound.exitCode == 3 && DesignFailureCode.notFound.retryPolicy == .never)
        #expect(DesignFailureCode.daemonUnavailable.exitCode == 3 && DesignFailureCode.daemonUnavailable.retryPolicy == .backoff)

        #expect(DesignFailureCode.outcomeUnknown.exitCode == 5 && DesignFailureCode.outcomeUnknown.retryPolicy == .reconcile)
        #expect(DesignFailureCode.sessionFrozen.exitCode == 5 && DesignFailureCode.sessionFrozen.retryPolicy == .reconcile)
    }

    @Test("MCP protocol version negotiation returns only genuinely supported versions")
    func mcpVersionNegotiation() {
        #expect(DesignContract.negotiateMCPProtocolVersion("2025-06-18") == "2025-06-18")
        #expect(DesignContract.negotiateMCPProtocolVersion("2025-03-26") == "2025-03-26")
        #expect(DesignContract.negotiateMCPProtocolVersion("2099-01-01") == "2025-06-18")
        #expect(DesignContract.negotiateMCPProtocolVersion("") == "2025-06-18")
        #expect(DesignContract.negotiateMCPProtocolVersion(nil) == "2025-06-18")
        #expect(DesignContract.supportsStructuredOutput(for: "2025-06-18") == true)
        #expect(DesignContract.supportsStructuredOutput(for: "2025-03-26") == false)
    }

    @Test("Accepted and preview receipts can never carry verified=true; cold evidence requires all digests")
    func receiptAndEvidenceInvariants() throws {
        let accepted = DesignReceipt(op: .verify, status: "accepted", verified: true, exitCode: 0, jobId: "job-1")
        #expect(accepted.verified == false)
        #expect(accepted.exitCode == 0)

        let preview = DesignReceipt(op: .preview, status: "previewed", verified: true, exitCode: 0)
        #expect(preview.verified == false)

        // Warm evidence cannot be verified=true
        #expect(throws: DesignContractError.self) {
            _ = try DesignEvidenceRecord(
                id: "ev-1", sessionId: "ds-1", revision: 1, kind: .warm,
                sceneDigest: sceneA, sourceDigest: sourceB, buildId: "b1",
                frameDigest: frameC, receiptDigest: sceneA, verified: true
            )
        }
        // Cold evidence missing buildId cannot be verified=true
        #expect(throws: DesignContractError.self) {
            _ = try DesignEvidenceRecord(
                id: "ev-2", sessionId: "ds-1", revision: 1, kind: .cold,
                sceneDigest: sceneA, sourceDigest: sourceB, buildId: nil,
                frameDigest: frameC, receiptDigest: sceneA, verified: true
            )
        }
        // Cold evidence with all 4 digests succeeds
        let cold = try DesignEvidenceRecord(
            id: "ev-3", sessionId: "ds-1", revision: 1, kind: .cold,
            sceneDigest: sceneA, sourceDigest: sourceB, buildId: "build-1",
            frameDigest: frameC, receiptDigest: sceneA, verified: true
        )
        #expect(cold.verified == true && cold.kind == .cold)
    }

    @Test("DesignRequest rejects unknown fields and produces deterministic canonical digests")
    func designRequestStrictDecodingAndDigest() throws {
        let valid = try DesignRequest(
            op: .open, projectId: "proj-1", operationId: "op-1",
            ownerId: "caesar", writerId: "agent-1"
        )
        let same = try DesignRequest(
            op: .open, projectId: "proj-1", operationId: "op-1",
            ownerId: "caesar", writerId: "agent-1"
        )
        let different = try DesignRequest(
            op: .open, projectId: "proj-1", operationId: "op-1",
            ownerId: "caesar", writerId: "agent-2"
        )
        #expect(try valid.normalizedRequestDigest() == same.normalizedRequestDigest())
        #expect(try valid.normalizedRequestDigest() != different.normalizedRequestDigest())

        let unknownFieldJSON = #"{"version":1,"op":"describe","evil":true}"#
        #expect(throws: Error.self) {
            _ = try JSONDecoder().decode(DesignRequest.self, from: Data(unknownFieldJSON.utf8))
        }
    }

    @Test("All 4 build profiles derive descriptors and enabled tool groups from one table; source-write tools stay disabled")
    func fourBuildProfilesSingleSourceOfTruth() {
        // 1. macDesignDisabled: 0 ops, 0 design tool groups
        #expect(DesignOp.enabledOps(for: .macDesignDisabled).isEmpty)
        #expect(DesignOp.descriptors(for: .macDesignDisabled).isEmpty)
        #expect(DesignOp.enabledToolGroups(for: .macDesignDisabled).isEmpty)

        // 2. offlinePortable: describe only
        #expect(DesignOp.enabledOps(for: .offlinePortable) == [.describe])
        let portableDescs = DesignOp.descriptors(for: .offlinePortable)
        #expect(portableDescs.count == 1 && portableDescs.first?.op == .describe && portableDescs.first?.enabled == true)
        #expect(DesignOp.enabledToolGroups(for: .offlinePortable) == [.read])

        // 3. macDesignPilot: WI-002 only; unbacked verify/plan and source writes stay disabled
        let pilotEnabled = DesignOp.enabledOps(for: .macDesignPilot)
        #expect(!pilotEnabled.contains(.verify))
        #expect(!pilotEnabled.contains(.plan))
        #expect(!pilotEnabled.contains(.apply) && !pilotEnabled.contains(.revert))
        #expect(DesignOp.enabledToolGroups(for: .macDesignPilot) == [.read, .run])

        // 4. macDesignEnabled: WI-002 only; unbacked verify/plan and source writes stay disabled
        let fullEnabled = DesignOp.enabledOps(for: .macDesignEnabled)
        #expect(!fullEnabled.contains(.verify) && !fullEnabled.contains(.plan))
        #expect(!fullEnabled.contains(.apply) && !fullEnabled.contains(.revert))
        #expect(DesignOp.enabledToolGroups(for: .macDesignEnabled) == [.read, .run])
        let fullDescs = DesignOp.descriptors(for: .macDesignEnabled)
        for desc in fullDescs {
            #expect(desc.enabled == fullEnabled.contains(desc.op))
        }
    }

    @Test("DesignRequest enforces dryRun support rules and DesignReceipt keeps dryRun verified=false")
    func dryRunContractValidation() throws {
        // Supported dry-run ops decode cleanly
        for op in [DesignOp.describe, .open, .close, .capture] {
            let req = try DesignRequest(op: op, dryRun: true)
            #expect(req.dryRun == true)
            try req.validateDryRun()
        }

        // Unsupported active ops reject dryRun with INVALID_INPUT (exitCode 2)
        for op in [DesignOp.status, .result, .evidence, .renew, .cancel] {
            do {
                _ = try DesignRequest(op: op, dryRun: true)
                Issue.record("Expected INVALID_INPUT for \(op.rawValue) --dry-run")
            } catch let error as DesignContractError {
                #expect(error.code == .invalidInput && error.exitCode == 2)
            }
        }

        // Disabled ops (including unbacked verify/plan and source writes) reject dryRun with UNSUPPORTED (exitCode 3)
        for op in [DesignOp.verify, .plan, .apply, .revert, .restore, .preview] {
            do {
                _ = try DesignRequest(op: op, dryRun: true)
                Issue.record("Expected UNSUPPORTED for \(op.rawValue) --dry-run")
            } catch let error as DesignContractError {
                #expect(error.code == .unsupported && error.exitCode == 3)
            }
        }

        // Dry-run receipts can never claim verified=true
        let dryReceipt = DesignReceipt(op: .open, status: "dry_run", verified: true, exitCode: 0, dryRun: true)
        #expect(dryReceipt.verified == false)
    }
}
