import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Review v2 founder surface attention queue and 1-ID trace", .serialized)
struct ReviewV2FounderSurfaceTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func insertPacket(
        _ ledger: SQLiteLedger,
        packet: ReviewPacketV2,
        createdAtMs: Int64
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = String(decoding: try encoder.encode(packet), as: UTF8.self)
        _ = try ledger.reviewTransaction {
            try ledger.query(
                """
                INSERT OR REPLACE INTO review_v2_packets
                (packet_id, output_id, revision_id, sequence, blade_id, slot, round, source_sha256, media_type, payload_json, created_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                """,
                [
                    packet.packetId, packet.outputId, packet.revisionId, String(packet.sequence),
                    packet.bladeId, packet.slot, String(packet.round), packet.sourceRef.digest,
                    packet.sourceRef.mediaType, payload, String(createdAtMs),
                ]
            )
        }
    }

    private func insertDecision(
        _ ledger: SQLiteLedger,
        decision: ReviewDecisionRecord
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = String(decoding: try encoder.encode(decision), as: UTF8.self)
        _ = try ledger.reviewTransaction {
            try ledger.query(
                """
                INSERT INTO review_v2_decisions
                (decision_id, output_id, packet_id, revision_id, action, actor, note, round, payload_json, created_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                """,
                [
                    decision.decisionId, decision.outputId, decision.packetId, decision.revisionId,
                    decision.action, decision.actor, decision.note, String(decision.round),
                    payload, String(decision.createdAtMs),
                ]
            )
        }
    }

    private func insertAnchor(_ ledger: SQLiteLedger, anchor: ReviewAnchorRecord) throws {
        _ = try ledger.reviewTransaction {
            try ledger.query(
                """
                INSERT INTO review_v2_anchors
                (anchor_id, output_id, packet_id, revision_id, scheme, uri, note, kind, status, created_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                """,
                [
                    anchor.anchorId, anchor.outputId, anchor.packetId, anchor.revisionId,
                    anchor.scheme, anchor.uri, anchor.note, anchor.kind, anchor.status,
                    String(anchor.createdAtMs),
                ]
            )
        }
    }

    private func insertPatch(_ ledger: SQLiteLedger, patch: ReviewPatchRecord, createdAtMs: Int64) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = String(decoding: try encoder.encode(patch), as: UTF8.self)
        _ = try ledger.reviewTransaction {
            try ledger.query(
                """
                INSERT INTO review_v2_patches
                (patch_id, output_id, base_revision_id, base_digest, candidate_digest, anchor_uri, op_name, committed, payload_json, created_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                """,
                [
                    patch.patchId, patch.outputId, patch.baseRevisionId, patch.baseDigest,
                    patch.candidateDigest, patch.anchorUri, patch.opName,
                    patch.committed ? "1" : "0", payload, String(createdAtMs),
                ]
            )
        }
    }

    private func insertScar(_ ledger: SQLiteLedger, scar: ReviewScarRecord, createdAtMs: Int64) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = String(decoding: try encoder.encode(scar), as: UTF8.self)
        _ = try ledger.reviewTransaction {
            try ledger.query(
                """
                INSERT INTO review_v2_scars
                (scar_id, output_id, blade_id, issue_id, rule_tier, status, applied_to, payload_json, created_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
                """,
                [
                    scar.scarId, scar.outputId, scar.bladeId, scar.issueId,
                    scar.ruleTier, scar.status, scar.appliedTo, payload, String(createdAtMs),
                ]
            )
        }
    }

    @Test("Attention queue excludes clean approved packets and sorts exceptions by blocking, fail status, then newest")
    func attentionQueueFiltersAndSorts() throws {
        let dir = try makeTempDir("faber-track4-attention")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts)
        try engine.ensureSchema()

        let sha = String(repeating: "a", count: 64)

        // 1. Clean approved output (rev 1 superseded unapproved, rev 2 clean approved -> MUST be excluded!)
        let cleanRev1 = ReviewPacketV2(
            packetId: "pkt_clean_1",
            outputId: "out_clean",
            revisionId: "rev_clean_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 10),
            sourceTitle: "clean-v1.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .fail, blocking: 1, advisory: 0, digest: sha)]
        )
        let cleanRev2 = ReviewPacketV2(
            packetId: "pkt_clean_2",
            outputId: "out_clean",
            revisionId: "rev_clean_2",
            sequence: 2,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 12),
            sourceTitle: "clean-v2.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .pass, blocking: 0, advisory: 0, digest: sha)]
        )
        try insertPacket(ledger, packet: cleanRev1, createdAtMs: 1_000)
        try insertPacket(ledger, packet: cleanRev2, createdAtMs: 2_000)
        try insertDecision(ledger, decision: ReviewDecisionRecord(
            decisionId: "dec_clean",
            outputId: "out_clean",
            packetId: "pkt_clean_2",
            revisionId: "rev_clean_2",
            action: "approve",
            createdAtMs: 2_100
        ))

        // 2. Approved output with 1 open anchor issue -> MUST be included!
        let openIssuePkt = ReviewPacketV2(
            packetId: "pkt_open",
            outputId: "out_open",
            revisionId: "rev_open_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 20),
            sourceTitle: "open-issue.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .pass, blocking: 0, advisory: 0, digest: sha)]
        )
        try insertPacket(ledger, packet: openIssuePkt, createdAtMs: 5_000)
        try insertDecision(ledger, decision: ReviewDecisionRecord(
            decisionId: "dec_open",
            outputId: "out_open",
            packetId: "pkt_open",
            revisionId: "rev_open_1",
            action: "approve",
            createdAtMs: 5_100
        ))
        try insertAnchor(ledger, anchor: ReviewAnchorRecord(
            anchorId: "anc_open_1",
            outputId: "out_open",
            packetId: "pkt_open",
            revisionId: "rev_open_1",
            scheme: "doc.v1",
            uri: "doc.v1:sec-1#aa",
            note: "Clarify SLA",
            status: "open",
            createdAtMs: 5_200
        ))

        // 3. Unapproved clean packet (older than openIssuePkt) -> included, sorted after newer non-blocking/non-fail
        let unapprovedPkt = ReviewPacketV2(
            packetId: "pkt_unapproved",
            outputId: "out_unapproved",
            revisionId: "rev_unapproved_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 20),
            sourceTitle: "unapproved.md",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .pass, blocking: 0, advisory: 1, digest: sha)]
        )
        try insertPacket(ledger, packet: unapprovedPkt, createdAtMs: 3_000)

        // 4. Failed check with 0 blocking -> must sort above passing packets
        let failedNoBlock = ReviewPacketV2(
            packetId: "pkt_fail_0",
            outputId: "out_fail_0",
            revisionId: "rev_fail_0",
            sequence: 1,
            bladeId: "faber.code-diff",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/x-diff", bytes: 30),
            sourceTitle: "fail-zero.diff",
            checkReceipts: [ReviewCheckReceiptV2(source: "faber.code-diff", status: .fail, blocking: 0, advisory: 0, digest: sha)]
        )
        try insertPacket(ledger, packet: failedNoBlock, createdAtMs: 1_500)

        // 5. Blocking count = 2 (older) and blocking count = 1 (newer)
        let block2 = ReviewPacketV2(
            packetId: "pkt_block_2",
            outputId: "out_block_2",
            revisionId: "rev_block_2",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 40),
            sourceTitle: "block-two.md",
            checkReceipts: [ReviewCheckReceiptV2(
                source: "faber.doc-v1",
                status: .fail,
                blocking: 2,
                advisory: 0,
                digest: sha,
                findings: [
                    ReviewFindingV2(id: "F1", severity: "blocking", ruleId: "R1", message: "Missing title"),
                    ReviewFindingV2(id: "F2", severity: "blocking", ruleId: "R2", message: "Broken link"),
                ]
            )]
        )
        let block1 = ReviewPacketV2(
            packetId: "pkt_block_1",
            outputId: "out_block_1",
            revisionId: "rev_block_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha, mediaType: "text/markdown", bytes: 35),
            sourceTitle: "block-one.md",
            checkReceipts: [ReviewCheckReceiptV2(
                source: "faber.doc-v1",
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: sha,
                findings: [
                    ReviewFindingV2(id: "F3", severity: "blocking", ruleId: "R3", message: "Leak"),
                ]
            )]
        )
        try insertPacket(ledger, packet: block2, createdAtMs: 1_200)
        try insertPacket(ledger, packet: block1, createdAtMs: 9_000)

        let receipt = engine.run(ReviewV2Request(op: .attention))
        #expect(receipt.ok)
        let queue = try #require(receipt.attention)
        #expect(queue.totalPackets == 6)
        #expect(queue.attentionCount == 5)
        #expect(queue.blockingTotal == 3)
        #expect(queue.openIssuesTotal == 1)
        #expect(queue.items.map(\.packet.packetId) == [
            "pkt_block_2",
            "pkt_block_1",
            "pkt_fail_0",
            "pkt_open",
            "pkt_unapproved",
        ])
        #expect(!queue.items.contains { $0.packet.outputId == "out_clean" })
        #expect(queue.items[0].reasons.contains("blocking"))
        #expect(queue.items[0].reasons.contains("check_failed"))
        #expect(queue.items[3].reasons == ["open_issues"])
        #expect(queue.items[4].reasons == ["unapproved"])
    }

    @Test("Trace resolves by outputId, packetId, and revisionId with full timeline and fails honestly with notFound")
    func traceResolvesAllIDsAndFailsHonestly() throws {
        let dir = try makeTempDir("faber-track4-trace")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts)
        try engine.ensureSchema()

        let sha1 = String(repeating: "1", count: 64)
        let sha2 = String(repeating: "2", count: 64)
        let pkt1 = ReviewPacketV2(
            packetId: "pkt_tr_1",
            outputId: "out_tr",
            revisionId: "rev_tr_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha1, mediaType: "text/markdown", bytes: 100),
            sourceTitle: "spec.md",
            checkReceipts: [
                ReviewCheckReceiptV2(
                    source: "faber.doc-v1",
                    status: .fail,
                    blocking: 1,
                    advisory: 0,
                    digest: sha1,
                    summary: "1 blocking issue",
                    findings: [
                        ReviewFindingV2(id: "F-100", severity: "blocking", ruleId: "DOC-001", message: "Missing owner", anchor: "doc.v1:sec-1#01"),
                    ]
                ),
            ]
        )
        let pkt2 = ReviewPacketV2(
            packetId: "pkt_tr_2",
            outputId: "out_tr",
            revisionId: "rev_tr_2",
            sequence: 2,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha2, mediaType: "text/markdown", bytes: 120),
            sourceTitle: "spec.md",
            checkReceipts: [
                ReviewCheckReceiptV2(source: "faber.doc-v1", status: .pass, blocking: 0, advisory: 0, digest: sha2, summary: "Clean"),
            ]
        )
        try insertPacket(ledger, packet: pkt1, createdAtMs: 10_000)
        try insertPacket(ledger, packet: pkt2, createdAtMs: 20_000)
        try insertAnchor(ledger, anchor: ReviewAnchorRecord(
            anchorId: "anc_tr_1",
            outputId: "out_tr",
            packetId: "pkt_tr_1",
            revisionId: "rev_tr_1",
            scheme: "doc.v1",
            uri: "doc.v1:sec-1#01",
            note: "Add owner",
            createdAtMs: 12_000
        ))
        try insertPatch(ledger, patch: ReviewPatchRecord(
            patchId: "ptc_tr_1",
            outputId: "out_tr",
            baseRevisionId: "rev_tr_1",
            baseDigest: sha1,
            candidateDigest: sha2,
            anchorUri: "doc.v1:sec-1#01",
            opName: "replaceNodeText",
            dryRun: false,
            committed: true,
            mutatedSource: false,
            previewSummary: "Inserted owner field"
        ), createdAtMs: 15_000)
        try insertDecision(ledger, decision: ReviewDecisionRecord(
            decisionId: "dec_tr_1",
            outputId: "out_tr",
            packetId: "pkt_tr_2",
            revisionId: "rev_tr_2",
            action: "approve",
            actor: "human",
            note: "LGTM",
            round: 2,
            createdAtMs: 25_000
        ))
        try insertScar(ledger, scar: ReviewScarRecord(
            scarId: "scar_tr_1",
            outputId: "out_tr",
            bladeId: "faber.doc-v1",
            issueId: "anc_tr_1",
            ruleTier: "project_rule",
            ruleId: "DOC-001",
            status: "PROMOTED",
            detail: "Require owner header",
            appliedTo: ".faber/scars/doc-001.json"
        ), createdAtMs: 30_000)

        // Resolve by outputId (returns latest revision rev_tr_2)
        let byOutput = engine.run(ReviewV2Request(op: .trace, outputId: "out_tr"))
        #expect(byOutput.ok)
        let tOut = try #require(byOutput.trace)
        #expect(tOut.matchedBy == "outputId")
        #expect(tOut.packetId == "pkt_tr_2")
        #expect(tOut.revisions.map(\.revisionId) == ["rev_tr_1", "rev_tr_2"])
        #expect(tOut.patches.map(\.patchId) == ["ptc_tr_1"])
        #expect(tOut.decisions.map(\.decisionId) == ["dec_tr_1"])
        #expect(tOut.scars.map(\.scarId) == ["scar_tr_1"])
        #expect(tOut.anchors.map(\.anchorId) == ["anc_tr_1"])
        #expect(tOut.timeline.map(\.stage) == [
            "packet",
            "revision",
            "revision",
            "check",
            "anchor",
            "patch",
            "decision",
            "scar",
        ])

        // Resolve via generic traceId matching outputId
        let byGenericOutput = engine.run(ReviewV2Request(op: .trace, traceId: "out_tr"))
        #expect(byGenericOutput.ok)
        #expect(byGenericOutput.trace?.matchedBy == "outputId")
        #expect(byGenericOutput.trace?.packetId == "pkt_tr_2")

        // Resolve by persisted operation_id in review_v2_patch_ops (both explicit operationId & generic traceId)
        let opReceiptJSON = String(decoding: try JSONEncoder().encode(
            ReviewV2Receipt(
                message: "Committed patch",
                packet: pkt1,
                patch: ReviewPatchRecord(
                    patchId: "ptc_tr_1",
                    outputId: "out_tr",
                    baseRevisionId: "rev_tr_1",
                    baseDigest: sha1,
                    candidateDigest: sha2,
                    anchorUri: "doc.v1:sec-1#01",
                    opName: "replaceNodeText",
                    dryRun: false,
                    committed: true,
                    mutatedSource: false,
                    previewSummary: "Inserted owner field"
                )
            )
        ), as: UTF8.self)
        _ = try ledger.reviewTransaction {
            try ledger.query(
                """
                INSERT INTO review_v2_patch_ops
                (operation_id, output_id, input_digest, state, patch_id, response_json, created_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                """,
                ["op-commit-1", "out_tr", sha1, "3", "ptc_tr_1", opReceiptJSON, "15000"]
            )
        }
        let byOpExplicit = engine.run(ReviewV2Request(op: .trace, operationId: "op-commit-1"))
        #expect(byOpExplicit.ok)
        #expect(byOpExplicit.trace?.matchedBy == "operationId")
        #expect(byOpExplicit.trace?.packetId == "pkt_tr_1")
        #expect(byOpExplicit.trace?.timeline.contains { $0.id == "operation:op-commit-1" && $0.status == "COMMITTED" } == true)
        let byOpGeneric = engine.run(ReviewV2Request(op: .trace, traceId: "op-commit-1"))
        #expect(byOpGeneric.ok)
        #expect(byOpGeneric.trace?.matchedBy == "operationId")
        #expect(byOpGeneric.trace?.packetId == "pkt_tr_1")

        // Contradictory packetId filter MUST fail with notFound rather than overriding persisted operation receipt.
        let byOpMismatch = engine.run(ReviewV2Request(op: .trace, operationId: "op-commit-1", packetId: "pkt_tr_2"))
        #expect(!byOpMismatch.ok)
        #expect(byOpMismatch.code == "notFound")

        // Failed operation with NULL response_json and no linked patch MUST fail honestly rather than attaching to latest revision.
        _ = try ledger.reviewTransaction {
            try ledger.query(
                """
                INSERT INTO review_v2_patch_ops
                (operation_id, output_id, input_digest, state, patch_id, response_json, created_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                """,
                ["op-failed-null", "out_tr", sha1, "4", nil, nil, "16000"]
            )
        }
        let byFailedOp = engine.run(ReviewV2Request(op: .trace, operationId: "op-failed-null"))
        #expect(!byFailedOp.ok)
        #expect(byFailedOp.code == "conflict")

        // Resolve by packetId (targets pkt_tr_1 and exposes its finding!)
        let byPacket = engine.run(ReviewV2Request(op: .trace, traceId: "pkt_tr_1"))
        #expect(byPacket.ok)
        let tPkt = try #require(byPacket.trace)
        #expect(tPkt.matchedBy == "packetId")
        #expect(tPkt.revisionId == "rev_tr_1")
        #expect(tPkt.findings.map(\.id) == ["F-100"])
        #expect(tPkt.timeline.map(\.stage) == [
            "packet",
            "revision",
            "revision",
            "check",
            "finding",
            "anchor",
            "patch",
            "decision",
            "scar",
        ])

        // Resolve by revisionId
        let byRevision = engine.run(ReviewV2Request(op: .trace, traceId: "rev_tr_1"))
        #expect(byRevision.ok)
        let tRev = try #require(byRevision.trace)
        #expect(tRev.matchedBy == "revisionId")
        #expect(tRev.packetId == "pkt_tr_1")
        #expect(tRev.findings.map(\.id) == ["F-100"])

        // Shared revisionId across two distinct outputs: explicit outputId disambiguates; bare revisionId fails with conflict.
        let sharedRevA = ReviewPacketV2(
            packetId: "pkt_shared_a",
            outputId: "out_shared_a",
            revisionId: "rev_collision_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha1, mediaType: "text/markdown", bytes: 10),
            sourceTitle: "a.md"
        )
        let sharedRevB = ReviewPacketV2(
            packetId: "pkt_shared_b",
            outputId: "out_shared_b",
            revisionId: "rev_collision_1",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: sha1, mediaType: "text/markdown", bytes: 10),
            sourceTitle: "b.md"
        )
        try insertPacket(ledger, packet: sharedRevA, createdAtMs: 40_000)
        try insertPacket(ledger, packet: sharedRevB, createdAtMs: 41_000)

        let bareCollision = engine.run(ReviewV2Request(op: .trace, traceId: "rev_collision_1"))
        #expect(!bareCollision.ok)
        #expect(bareCollision.code == "conflict")

        let scopedCollision = engine.run(ReviewV2Request(op: .trace, outputId: "out_shared_b", revisionId: "rev_collision_1"))
        #expect(scopedCollision.ok)
        #expect(scopedCollision.trace?.packetId == "pkt_shared_b")
        #expect(scopedCollision.trace?.outputId == "out_shared_b")

        // Unknown ID fails honestly with notFound
        let missing = engine.run(ReviewV2Request(op: .trace, traceId: "does_not_exist"))
        #expect(!missing.ok)
        #expect(missing.code == "notFound")
        #expect(missing.trace == nil)

        // Missing ID returns invalidRequest
        let empty = engine.run(ReviewV2Request(op: .trace))
        #expect(!empty.ok)
        #expect(empty.code == "invalidRequest")
    }

    @Test("Read-only SQLite query errors stay failures instead of masquerading as empty queue or notFound")
    func readOnlyQueryErrorsDoNotMasquerade() throws {
        let dir = try makeTempDir("faber-track4-ro-err")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("corrupt.sqlite")
        let rwLedger = try SQLiteLedger(url: dbURL)
        // Intentionally create malformed review_v2_packets missing created_at_ms ("no such column" != "no such table").
        _ = try rwLedger.reviewTransaction {
            try rwLedger.query("CREATE TABLE review_v2_packets (packet_id TEXT PRIMARY KEY, payload_json TEXT NOT NULL)")
        }
        let roLedger = try SQLiteLedger(url: dbURL, readOnly: true)
        let roEngine = ReviewV2Engine(ledger: roLedger, artifacts: ArtifactStore(root: dir.appendingPathComponent("artifacts")))

        let att = roEngine.run(ReviewV2Request(op: .attention))
        #expect(!att.ok)
        #expect(att.code == "failed")
        #expect(att.attention == nil)

        let tr = roEngine.run(ReviewV2Request(op: .trace, traceId: "pkt_any"))
        #expect(!tr.ok)
        #expect(tr.code == "failed")
        #expect(tr.trace == nil)

        // Meanwhile a truly pre-v2 DB (no review_v2_* tables) returns honest empty queue / notFound.
        let preV2URL = dir.appendingPathComponent("prev2.sqlite")
        _ = try SQLiteLedger(url: preV2URL)
        let preV2Ledger = try SQLiteLedger(url: preV2URL, readOnly: true)
        let preV2Engine = ReviewV2Engine(ledger: preV2Ledger, artifacts: ArtifactStore(root: dir.appendingPathComponent("artifacts2")))
        let preAtt = preV2Engine.run(ReviewV2Request(op: .attention))
        #expect(preAtt.ok)
        #expect(preAtt.attention?.totalPackets == 0)
        let preTr = preV2Engine.run(ReviewV2Request(op: .trace, traceId: "pkt_any"))
        #expect(!preTr.ok)
        #expect(preTr.code == "notFound")
    }
}
