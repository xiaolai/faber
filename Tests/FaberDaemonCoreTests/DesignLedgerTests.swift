import CoreGraphics
import FaberDaemonCore
import FaberProtocol
import FaberSpecRegistry
import Foundation
import ImageIO
import SQLite3
import Synchronization
import Testing

@Suite("SQLite Design Ledger, Leases, Async Jobs & Invariants (WI-002)")
struct DesignLedgerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("design-ledger-\(UUID().uuidString)")
    private var database: URL { root.appendingPathComponent("state/faber.db") }
    private var artifacts: ArtifactStore { ArtifactStore(root: root.appendingPathComponent("artifacts/sha256", isDirectory: true)) }
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private let sceneDigest = String(repeating: "a", count: 64)
    private let sourceDigest = String(repeating: "b", count: 64)
    private let receiptDigest = String(repeating: "e", count: 64)

    private func makeValidPNG(seed: UInt8) throws -> Data {
        let width = 4
        let height = 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = seed
            pixels[i + 1] = seed &+ 40
            pixels[i + 2] = seed &+ 80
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

    private func putFrame(
        _ ledger: SQLiteLedger,
        projectId: String = "proj-1",
        sessionId: String,
        seed: UInt8
    ) throws -> String {
        try ledger.registerDesignFrame(
            projectId: projectId,
            sessionId: sessionId,
            frameData: try makeValidPNG(seed: seed),
            artifactStore: artifacts
        )
    }

    private func openSession(
        _ ledger: SQLiteLedger,
        projectId: String = "proj-1",
        operationId: String = "open-1",
        ownerId: String = "caesar",
        writerId: String = "writer-1",
        ttlMs: Int64 = 60_000
    ) throws -> DesignReceipt {
        try ledger.openDesignSession(try DesignRequest(
            op: .open,
            projectId: projectId,
            operationId: operationId,
            targetId: "mac-host",
            ownerId: ownerId,
            writerId: writerId,
            ttlMs: ttlMs,
            sceneDigest: sceneDigest,
            sourceDigest: sourceDigest,
            buildId: "build-1"
        ))
    }

    @Test("Restart replays intact receipts and refuses valid JSON with a stale digest or malformed JSON")
    func corruptedOperationReceipt() throws {
        defer { cleanup() }
        let opened = try openSession(SQLiteLedger(url: database))
        let ledger = try SQLiteLedger(url: database)
        let valid = try openSession(ledger)
        #expect(valid.session == opened.session)
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        for expression in ["receipt_json || ' '", "'{'", "NULL"] {
            let sql = "UPDATE design_ops SET receipt_json = \(expression) WHERE operation_id = 'open-1'"
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
            #expect(throws: DesignContractError.self) { try openSession(ledger) }
            let result = try ledger.designResult(try DesignRequest(
                op: .result, projectId: "proj-1", targetOperationId: "open-1"
            ))
            #expect(result.code == .outcomeUnknown)
            #expect(result.exitCode == 5)
        }
    }

    @Test("Capture rejects a mismatched target even when the guest preflight is bypassed")
    func rejectsCrossTargetEvidence() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let opened = try openSession(ledger)
        let request = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "wrong-target",
            session: opened.session, targetId: "another-target", writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration, baseRevision: 0
        )
        do {
            _ = try ledger.captureDesignEvidence(request, allowSyntheticForTesting: true)
            Issue.record("Capture crossed targets")
        } catch let error as DesignContractError {
            #expect(error.code == .invalidInput)
        }
        let status = try ledger.designStatus(try DesignRequest(op: .status, session: opened.session))
        #expect(status.revision == 0)
    }

    @Test("Concurrent revision writes at baseRevision allow at most 1 success and reject others with STALE_BASE")
    func concurrentRevisionWritesAtMostOneSucceeds() async throws {
        defer { cleanup() }
        let ledger1 = try SQLiteLedger(url: database)
        let ledger2 = try SQLiteLedger(url: database)
        let opened = try openSession(ledger1)
        let sessionId = try #require(opened.session)
        let frame1 = try putFrame(ledger1, sessionId: sessionId, seed: 1)
        let frame2 = try putFrame(ledger1, sessionId: sessionId, seed: 2)

        let reqA = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-A",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frame1, evidenceKind: .warm
        )
        let reqB = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-B",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frame2, evidenceKind: .warm
        )

        let results: [Result<DesignReceipt, Error>] = await withTaskGroup(of: Result<DesignReceipt, Error>.self) { group in
            group.addTask { Result { try ledger1.captureDesignEvidence(reqA) } }
            group.addTask { Result { try ledger2.captureDesignEvidence(reqB) } }
            var out: [Result<DesignReceipt, Error>] = []
            for await r in group { out.append(r) }
            return out
        }

        let successes = results.compactMap { try? $0.get() }
        let failures = results.compactMap { res -> DesignContractError? in
            if case .failure(let err as DesignContractError) = res { return err }
            return nil
        }
        #expect(successes.count == 1)
        #expect(successes.first?.revision == 1)
        #expect(failures.count == 1)
        #expect(failures.first?.code == .staleBase)
        #expect(failures.first?.retry == .refresh)
        #expect(failures.first?.exitCode == 1)

        let invariants = try ledger1.verifyDesignInvariants()
        #expect(invariants.isClean)
    }

    @Test("Lost first receipt recovery by operationId and ID_CONFLICT on payload mismatch")
    func lostReceiptRecoveryAndIDConflict() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let opened = try openSession(ledger)
        let sessionId = try #require(opened.session)
        let frame1 = try putFrame(ledger, sessionId: sessionId, seed: 10)
        let frame2 = try putFrame(ledger, sessionId: sessionId, seed: 11)

        let captureReq = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-17",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frame1, evidenceKind: .warm
        )
        let first = try ledger.captureDesignEvidence(captureReq)
        #expect(first.revision == 1)

        // Simulate client disconnecting before receiving `first`:
        // 1. Query result by (projectId, operationId) recovers the exact receipt.
        let recovered = try ledger.designResult(try DesignRequest(
            op: .result, projectId: "proj-1", targetOperationId: "cap-17"
        ))
        #expect(recovered.operationId == "cap-17")
        #expect(recovered.revision == 1)
        #expect(recovered.evidence?.frameDigest == frame1)

        // 2. Re-sending identical request returns stored receipt WITHOUT incrementing revision.
        let replayed = try ledger.captureDesignEvidence(captureReq)
        #expect(replayed.revision == 1)
        #expect(replayed.evidence?.id == first.evidence?.id)

        // 3. Re-using same operationId with a DIFFERENT payload fails with ID_CONFLICT.
        let conflictingReq = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-17",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frame2, evidenceKind: .warm
        )
        do {
            _ = try ledger.captureDesignEvidence(conflictingReq)
            Issue.record("Expected ID_CONFLICT")
        } catch let error as DesignContractError {
            #expect(error.code == .idConflict)
            #expect(error.retry == .never)
            #expect(error.exitCode == 1)
        }

        // 4. Async job lost first receipt recovery by (projectId, operationId)
        let jobReq = try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "verify-17",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "B"
        )
        for interval: Int64 in [0, -1, Int64.max] {
            do {
                _ = try ledger.enqueueDesignJob(jobReq, deadlineMs: interval)
                Issue.record("Invalid deadline accepted")
            } catch let error as DesignContractError {
                #expect(error.code == .invalidInput)
            }
        }
        let accepted = try ledger.enqueueDesignJob(jobReq)
        let repeated = try ledger.enqueueDesignJob(jobReq)
        #expect(repeated.jobId == accepted.jobId && repeated.replayed == true)
        #expect(accepted.status == "accepted" && accepted.verified == false && accepted.exitCode == 0)
        let jobId = try #require(accepted.jobId)

        let recoveredJob = try ledger.designResult(try DesignRequest(
            op: .result, projectId: "proj-1", operationId: "verify-17"
        ))
        #expect(recoveredJob.jobId == jobId)
        #expect(recoveredJob.job?.state == .queued)

        // Same operationId with different candidate -> ID_CONFLICT
        let swappedCandidate = try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "verify-17",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "C"
        )
        do {
            _ = try ledger.enqueueDesignJob(swappedCandidate)
            Issue.record("Expected ID_CONFLICT for swapped candidate")
        } catch let error as DesignContractError {
            #expect(error.code == .idConflict)
        }

        #expect(try ledger.verifyDesignInvariants().isClean)
    }

    @Test("Short-connection-safe renew and close preserve dedup records across independent connections")
    func shortConnectionRenewAndClose() throws {
        defer { cleanup() }
        let clock = Mutex<Int64>(10_000)
        let now: @Sendable () -> Int64 = { clock.withLock { $0 } }

        // Connection 1 opens the session and disconnects.
        let opened: DesignReceipt
        do {
            let conn1 = try SQLiteLedger(url: database, nowMs: now)
            opened = try openSession(conn1, ttlMs: 30_000)
        }
        let sessionId = try #require(opened.session)
        #expect(opened.leaseGeneration == 1 && opened.expiresAt == 40_000)

        // Connection 2 renews the lease after 20s (short connection does not revoke lease).
        clock.withLock { $0 = 30_000 }
        let renewed: DesignReceipt
        do {
            let conn2 = try SQLiteLedger(url: database, nowMs: now)
            renewed = try conn2.renewDesignLease(try DesignRequest(
                op: .renew, projectId: "proj-1", operationId: "renew-1",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: opened.leaseGeneration, ttlMs: 60_000
            ))
        }
        #expect(renewed.leaseGeneration == 2 && renewed.expiresAt == 90_000)

        // Old leaseGeneration=1 is now stale.
        let conn3 = try SQLiteLedger(url: database, nowMs: now)
        let oldOpen = try openSession(conn3, ttlMs: 30_000)
        #expect(oldOpen.replayed == true && oldOpen.sessionValid == false)
        #expect(oldOpen.currentSessionStatus == "active" && oldOpen.leaseGeneration == 1)
        let frame1 = try putFrame(conn3, sessionId: sessionId, seed: 20)
        let frame2 = try putFrame(conn3, sessionId: sessionId, seed: 21)
        do {
            _ = try conn3.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-stale-gen",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: 1, baseRevision: 0, frameDigest: frame1
            ))
            Issue.record("Expected STALE_BASE for old leaseGeneration")
        } catch let error as DesignContractError {
            #expect(error.code == .staleBase)
        }

        // Capture with renewed leaseGeneration=2 succeeds.
        let capReq = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-ok",
            session: sessionId, writerId: "writer-1",
            epoch: renewed.epoch, leaseGeneration: 2, baseRevision: 0, frameDigest: frame1
        )
        let captured = try conn3.captureDesignEvidence(capReq)
        #expect(captured.revision == 1)

        // Close session on Connection 3.
        let closed = try conn3.closeDesignSession(try DesignRequest(
            op: .close, projectId: "proj-1", operationId: "close-1",
            session: sessionId, writerId: "writer-1",
            epoch: renewed.epoch, leaseGeneration: 2
        ))
        #expect(closed.status == "closed")

        // New writes after close fail with EXPIRED_LEASE.
        do {
            _ = try conn3.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-after-close",
                session: sessionId, writerId: "writer-1",
                epoch: renewed.epoch, leaseGeneration: 2, baseRevision: 1, frameDigest: frame2
            ))
            Issue.record("Expected EXPIRED_LEASE after close")
        } catch let error as DesignContractError {
            #expect(error.code == .expiredLease && error.exitCode == 1)
        }

        // Dedup records are preserved after close: replaying `cap-ok` returns the original receipt!
        let replayedAfterClose = try conn3.captureDesignEvidence(capReq)
        #expect(replayedAfterClose.revision == 1 && replayedAfterClose.operationId == "cap-ok")
        #expect(replayedAfterClose.expired == true && replayedAfterClose.sessionValid == false)
        let oldRenew = try conn3.renewDesignLease(try DesignRequest(
            op: .renew, projectId: "proj-1", operationId: "renew-1",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration, ttlMs: 60_000
        ))
        #expect(oldRenew.replayed == true && oldRenew.sessionValid == false)
        #expect(oldRenew.expired == true && oldRenew.currentSessionStatus == "closed")
        #expect(oldRenew.leaseGeneration == 2 && oldRenew.expiresAt == renewed.expiresAt)

        #expect(try conn3.verifyDesignInvariants().isClean)
    }

    @Test("Delayed cancel distinguishes cancelled_before_dispatch, cancelling, cancelled, and immutable succeeded")
    func delayedCancelAndTerminalImmutability() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let opened = try openSession(ledger)
        let sessionId = try #require(opened.session)

        // Case 1: Cancel while still queued -> cancelled_before_dispatch
        let qJob = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "v-queued",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "B"
        ))
        let qJobId = try #require(qJob.jobId)
        let cancelQueued = try ledger.requestDesignCancel(try DesignRequest(
            op: .cancel, projectId: "proj-1", operationId: "cancel-q-1", jobId: qJobId
        ))
        #expect(cancelQueued.job?.state == .cancelledBeforeDispatch)
        // Worker trying to start it must see shouldRun == false
        #expect(try ledger.beginDesignJobExecution(jobId: qJobId) == false)

        // Case 2: Delayed cancel while running -> cancelling -> worker finishes as cancelled
        let rJob = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "v-running",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "B"
        ))
        let rJobId = try #require(rJob.jobId)
        #expect(try ledger.beginDesignJobExecution(jobId: rJobId) == true)
        let cancelRunning = try ledger.requestDesignCancel(try DesignRequest(
            op: .cancel, projectId: "proj-1", operationId: "cancel-r-1", jobId: rJobId
        ))
        #expect(cancelRunning.job?.state == .cancelling && cancelRunning.job?.cancelRequested == true)
        #expect(try ledger.isDesignJobCancelRequested(jobId: rJobId) == true)
        let finishedCancelled = try ledger.finishDesignJob(jobId: rJobId, state: .cancelled)
        #expect(finishedCancelled.state == .cancelled)

        // Case 3: Terminal state is immutable (cancel after succeeded does not overwrite succeeded)
        let sJob = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "v-done",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "B"
        ))
        let sJobId = try #require(sJob.jobId)
        #expect(try ledger.beginDesignJobExecution(jobId: sJobId) == true)
        _ = try ledger.finishDesignJob(jobId: sJobId, state: .succeeded, effect: "verified")
        let lateCancel = try ledger.requestDesignCancel(try DesignRequest(
            op: .cancel, projectId: "proj-1", operationId: "cancel-s-1", jobId: sJobId
        ))
        #expect(lateCancel.job?.state == .succeeded)
        // Attempt to overwrite terminal state with failed is ignored
        let stillSucceeded = try ledger.finishDesignJob(jobId: sJobId, state: .failed)
        #expect(stillSucceeded.state == .succeeded)

        #expect(try ledger.verifyDesignInvariants().isClean)
    }

    @Test("Stale epoch, daemon restart reconciliation, and OUTCOME_UNKNOWN freeze dependent writes")
    func restartReconciliationAndOutcomeUnknownFreeze() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let opened = try openSession(ledger)
        let sessionId = try #require(opened.session)

        // Enqueue one queued job and one running job before restart.
        let frame1 = try putFrame(ledger, sessionId: sessionId, seed: 30)
        let queuedJob = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "pre-boot-q",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "B"
        ))
        let runningJob = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "pre-boot-r",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "C"
        ))
        #expect(try ledger.beginDesignJobExecution(jobId: try #require(runningJob.jobId)) == true)

        // Simulate daemon restart.
        try ledger.reconcileDesignAfterRestart()

        // Session epoch incremented (1 -> 2) and frozen due to in-flight job.
        let status = try ledger.designStatus(try DesignRequest(op: .status, projectId: "proj-1", session: sessionId))
        #expect(status.epoch == 2)
        #expect(status.frozen == true)
        #expect(status.status == "frozen")

        // Queued job was safely cancelled before dispatch; running job is outcome_unknown (exit 5).
        let qRes = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", jobId: queuedJob.jobId))
        #expect(qRes.job?.state == .cancelledBeforeDispatch && qRes.exitCode == 0)
        let rRes = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", jobId: runningJob.jobId))
        #expect(rRes.job?.state == .outcomeUnknown && rRes.exitCode == 5 && rRes.code == .outcomeUnknown)

        // Dependent write with updated epoch=2 is STILL blocked by SESSION_FROZEN (exit 5, reconcile).
        do {
            _ = try ledger.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "after-freeze",
                session: sessionId, writerId: "writer-1",
                epoch: 2, leaseGeneration: opened.leaseGeneration, baseRevision: 0, frameDigest: frame1
            ))
            Issue.record("Expected SESSION_FROZEN")
        } catch let error as DesignContractError {
            #expect(error.code == .sessionFrozen && error.exitCode == 5 && error.retry == .reconcile)
        }

        // Dependent write with stale epoch=1 is also rejected.
        let opened2 = try openSession(ledger, operationId: "open-2")
        let session2 = try #require(opened2.session)
        try ledger.reconcileDesignAfterRestart()
        do {
            _ = try ledger.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "stale-epoch-write",
                session: session2, writerId: "writer-1",
                epoch: 1, leaseGeneration: opened2.leaseGeneration, baseRevision: 0, frameDigest: frame1
            ))
            Issue.record("Expected STALE_BASE for pre-restart epoch")
        } catch let error as DesignContractError {
            #expect(error.code == .staleBase && error.exitCode == 1)
        }

        #expect(try ledger.verifyDesignInvariants().isClean)
    }

    @Test("SQLite CHECK constraint enforces verified=1 only for cold evidence with non-null digests")
    func sqliteEvidenceCheckConstraintAndInvariants() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let opened = try openSession(ledger)
        let sessionId = try #require(opened.session)

        // Valid cold verified evidence succeeds with real stored frame bytes.
        let frame1 = try putFrame(ledger, sessionId: sessionId, seed: 40)
        let cold = try ledger.captureDesignEvidence(
            try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-cold",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
                baseRevision: 0, sceneDigest: sceneDigest, sourceDigest: sourceDigest,
                buildId: "build-1", frameDigest: frame1, receiptDigest: receiptDigest,
                evidenceKind: .cold
            ),
            verified: true
        )
        #expect(cold.verified == true && cold.evidence?.kind == .cold)

        // Direct SQLite INSERT violating CHECK constraint (verified=1 with kind='warm') MUST be rejected by SQLite.
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let badSQL = """
            INSERT INTO design_evidence(id, session_id, revision, kind, scene_digest, build_id, frame_digest, receipt_digest, verified, created_at)
            VALUES ('ev-bad', '\(sessionId)', 99, 'warm', '\(sceneDigest)', 'build-1', '\(frame1)', '\(receiptDigest)', 1, 1000);
            """
        #expect(sqlite3_exec(db, badSQL, nil, nil, nil) != SQLITE_OK)

        // All 4 plan invariant queries return empty sets.
        let report = try ledger.verifyDesignInvariants()
        #expect(report.invalidVerifiedEvidenceIds.isEmpty)
        #expect(report.duplicateOperationKeys.isEmpty)
        #expect(report.orphanOrMismatchedOpIds.isEmpty)
        #expect(report.invalidJobLinkOpIds.isEmpty)
        #expect(report.isClean)
    }

    // MARK: - Audit Counterexample Tests (Blocker 1, Blocker 2, High 4)

    @Test("Blocker 2: Capture requires real frame bytes in ArtifactStore and fails on missing, expired, or corrupt frames")
    func realFrameCaptureAndReadbackVerification() throws {
        defer { cleanup() }
        let clock = Mutex<Int64>(50_000)
        let ledger = try SQLiteLedger(url: database, nowMs: { clock.withLock { $0 } })
        let opened = try openSession(ledger)
        let sessionId = try #require(opened.session)

        // 1. Missing frame (no frameData and no frameDigest) MUST fail with MISSING_EVIDENCE (exitCode 3).
        do {
            _ = try ledger.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-missing-1",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
                baseRevision: 0, evidenceKind: .warm
            ))
            Issue.record("Expected MISSING_EVIDENCE when frame is omitted on production path")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        // 2. Non-existent frameDigest in ArtifactStore MUST fail with MISSING_EVIDENCE.
        let bogusDigest = String(repeating: "9", count: 64)
        do {
            _ = try ledger.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-missing-2",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
                baseRevision: 0, frameDigest: bogusDigest, evidenceKind: .warm
            ))
            Issue.record("Expected MISSING_EVIDENCE for unpersisted frameDigest")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        // 3. Expired frame MUST fail with MISSING_EVIDENCE.
        let realBytes = try makeValidPNG(seed: 50)
        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-1", operationId: "cap-expired-frame",
                    session: sessionId, writerId: "writer-1",
                    epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
                    baseRevision: 0, evidenceKind: .warm
                ),
                frameData: realBytes,
                artifactStore: artifacts,
                frameExpiresAt: 49_999
            )
            Issue.record("Expected MISSING_EVIDENCE for expired frame")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        // A rejected digest must not consume the base revision.
        do {
            _ = try ledger.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-wrong-digest",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
                baseRevision: 0, frameDigest: bogusDigest, evidenceKind: .warm
            ), frameData: realBytes, artifactStore: artifacts)
            Issue.record("Mismatched requested digest accepted")
        } catch let error as DesignContractError {
            #expect(error.code == .invalidInput)
        }

        // 4. Real frame bytes persisted to ArtifactStore first, digest computed & verified on readback -> succeeds!
        let captured = try ledger.captureDesignEvidence(
            try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-real-1",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
                baseRevision: 0, evidenceKind: .warm
            ),
            frameData: realBytes,
            artifactStore: artifacts,
            frameExpiresAt: 60_000
        )
        let storedDigest = try #require(captured.evidence?.frameDigest)
        let evidenceId = try #require(captured.evidence?.id)
        #expect(storedDigest == PureSwiftSHA256.hexDigest(of: realBytes))
        #expect(try artifacts.read(storedDigest) == realBytes)

        // 5. Corrupting the stored artifact on disk causes readback via designEvidence to fail explicitly.
        let artifactURL = try artifacts.url(for: storedDigest)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: artifactURL.path)
        try Data("TAMPERED-BYTES".utf8).write(to: artifactURL)
        do {
            _ = try ledger.designEvidence(
                try DesignRequest(op: .evidence, projectId: "proj-1", evidenceId: evidenceId),
                artifactStore: artifacts
            )
            Issue.record("Expected MISSING_EVIDENCE on tampered artifact readback")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }
    }

    @Test("Blocker 2: designEvidence enforces projectId isolation on both evidenceId and session queries")
    func crossProjectEvidenceIsolation() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let openA = try openSession(ledger, projectId: "proj-A", operationId: "open-A")
        let sessionA = try #require(openA.session)
        let capA = try ledger.captureDesignEvidence(
            try DesignRequest(
                op: .capture, projectId: "proj-A", operationId: "cap-A-1",
                session: sessionA, writerId: "writer-1",
                epoch: openA.epoch, leaseGeneration: openA.leaseGeneration,
                baseRevision: 0, evidenceKind: .warm
            ),
            frameData: try makeValidPNG(seed: 60),
            artifactStore: artifacts
        )
        let evidenceIdA = try #require(capA.evidence?.id)

        // Project B querying Project A's evidence by evidenceId -> UNAUTHORIZED (exitCode 1)
        do {
            _ = try ledger.designEvidence(
                try DesignRequest(op: .evidence, projectId: "proj-B", evidenceId: evidenceIdA),
                artifactStore: artifacts
            )
            Issue.record("Expected UNAUTHORIZED for cross-project evidenceId query")
        } catch let error as DesignContractError {
            #expect(error.code == .unauthorized && error.exitCode == 1)
        }

        // Project B querying Project A's evidence by session -> UNAUTHORIZED (exitCode 1)
        do {
            _ = try ledger.designEvidence(
                try DesignRequest(op: .evidence, projectId: "proj-B", session: sessionA),
                artifactStore: artifacts
            )
            Issue.record("Expected UNAUTHORIZED for cross-project session evidence query")
        } catch let error as DesignContractError {
            #expect(error.code == .unauthorized && error.exitCode == 1)
        }

        // Valid query (even without request.projectId) returns authoritative session.project_id ("proj-A")
        let byId = try ledger.designEvidence(
            try DesignRequest(op: .evidence, evidenceId: evidenceIdA),
            artifactStore: artifacts
        )
        #expect(byId.projectId == "proj-A")
        let bySession = try ledger.designEvidence(
            try DesignRequest(op: .evidence, session: sessionA),
            artifactStore: artifacts
        )
        #expect(bySession.projectId == "proj-A" && bySession.evidenceItems?.count == 1)
    }

    @Test("High 4: Dual jobs status by jobId, expired-in-queue dispatch rejection, non-terminal executor -> outcome_unknown, and closed-open replay")
    func jobLeaseAndRetryHardening() throws {
        defer { cleanup() }
        let clock = Mutex<Int64>(10_000)
        let now: @Sendable () -> Int64 = { clock.withLock { $0 } }
        let ledger = try SQLiteLedger(url: database, nowMs: now)
        let opened = try openSession(ledger, ttlMs: 30_000)
        let sessionId = try #require(opened.session)

        // 1. Explicit-session enqueue without leaseGeneration is rejected.
        do {
            _ = try ledger.enqueueDesignJob(try DesignRequest(
                op: .verify, projectId: "proj-1", operationId: "v-no-gen",
                session: sessionId, writerId: "writer-1", epoch: opened.epoch
            ))
            Issue.record("Expected INVALID_INPUT when leaseGeneration is omitted for explicit session")
        } catch let error as DesignContractError {
            #expect(error.code == .invalidInput && error.exitCode == 2)
        }

        // 2. Dual jobs in the same session: status by explicit jobId returns the exact job.
        let j1 = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "dual-1",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "B"
        ), deadlineMs: 5_000)
        let j2 = try ledger.enqueueDesignJob(try DesignRequest(
            op: .plan, projectId: "proj-1", operationId: "dual-2",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch, leaseGeneration: opened.leaseGeneration
        ), deadlineMs: 25_000)
        let jobId1 = try #require(j1.jobId)
        let jobId2 = try #require(j2.jobId)

        let st1 = try ledger.designStatus(try DesignRequest(op: .status, projectId: "proj-1", jobId: jobId1))
        let st2 = try ledger.designStatus(try DesignRequest(op: .status, projectId: "proj-1", jobId: jobId2))
        #expect(st1.jobId == jobId1 && st1.job?.operationId == "dual-1")
        #expect(st2.jobId == jobId2 && st2.job?.operationId == "dual-2")

        // Ambiguous status query (jobId with mismatched session) is rejected.
        let otherOpen = try openSession(ledger, operationId: "open-other")
        let otherSession = try #require(otherOpen.session)
        do {
            _ = try ledger.designStatus(try DesignRequest(op: .status, projectId: "proj-1", session: otherSession, jobId: jobId1))
            Issue.record("Expected INVALID_INPUT for mismatched jobId + session")
        } catch let error as DesignContractError {
            #expect(error.code == .invalidInput && error.exitCode == 2)
        }

        // 3. Job 1 expires while queued (deadline 15_000 <= now 16_000) -> dispatch rejects and marks failed(deadline_expired).
        clock.withLock { $0 = 16_000 }
        #expect(try ledger.beginDesignJobExecution(jobId: jobId1) == false)
        let expiredRes = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", jobId: jobId1))
        #expect(expiredRes.job?.state == .failed && expiredRes.job?.effect == "deadline_expired")

        // 4. Job 2 is invalidated by leaseGeneration drift (renew) while queued -> dispatch rejects with stale_base.
        let renewed = try ledger.renewDesignLease(try DesignRequest(
            op: .renew, projectId: "proj-1", operationId: "renew-drift",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration, ttlMs: 60_000
        ))
        #expect(try ledger.beginDesignJobExecution(jobId: jobId2) == false)
        let driftRes = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", jobId: jobId2))
        #expect(driftRes.job?.state == .failed && driftRes.job?.effect == "stale_base")

        // 5. Non-terminal executor return in DesignJobCoordinator is NEVER coerced to succeeded -> outcome_unknown + frozen!
        let coordinator = DesignJobCoordinator(ledger: ledger)
        let doneSem = DispatchSemaphore(value: 0)
        let nonTermAccepted = try coordinator.submit(try DesignRequest(
            op: .plan, projectId: "proj-1", operationId: "non-term-1",
            session: sessionId, writerId: "writer-1",
            epoch: renewed.epoch, leaseGeneration: renewed.leaseGeneration
        )) { _, _, _ in
            defer { doneSem.signal() }
            return .running // Buggy non-terminal return!
        }
        let nonTermJobId = try #require(nonTermAccepted.jobId)
        #expect(doneSem.wait(timeout: .now() + .seconds(2)) == .success)
        var nonTermState: DesignJobState?
        for _ in 0..<40 {
            nonTermState = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", jobId: nonTermJobId)).job?.state
            if nonTermState == .outcomeUnknown { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(nonTermState == .outcomeUnknown)
        let frozenStatus = try ledger.designStatus(try DesignRequest(op: .status, projectId: "proj-1", session: sessionId))
        #expect(frozenStatus.frozen == true)

        // 6. Close session, then replay original `open` -> returns historical receipt PLUS explicit closed/invalid state!
        _ = try ledger.closeDesignSession(try DesignRequest(
            op: .close, projectId: "proj-1", operationId: "close-final",
            session: sessionId, writerId: "writer-1",
            epoch: renewed.epoch, leaseGeneration: renewed.leaseGeneration
        ))
        let replayedOpen = try openSession(ledger, ttlMs: 30_000)
        #expect(replayedOpen.session == sessionId)
        #expect(replayedOpen.status == "opened")
        #expect(replayedOpen.replayed == true)
        #expect(replayedOpen.currentSessionStatus == "closed")
        #expect(replayedOpen.sessionValid == false)
        #expect(replayedOpen.expired == true)

        #expect(try ledger.verifyDesignInvariants().isClean)
    }

    // MARK: - Re-Audit Counterexample Tests (Blocker 2 & High 2b)

    @Test("Blocker 2: Reject JSON receipts, 8-byte PNG stubs, unregistered digests, foreign-session frames, and stale frames")
    func realImageDecodeProvenanceAndFreshness() throws {
        defer { cleanup() }
        let clock = Mutex<Int64>(100_000)
        let ledger = try SQLiteLedger(url: database, nowMs: { clock.withLock { $0 } })
        let openA = try openSession(ledger, projectId: "proj-A", operationId: "open-A")
        let sessionA = try #require(openA.session)
        let openA2 = try openSession(ledger, projectId: "proj-A", operationId: "open-A2")
        let sessionA2 = try #require(openA2.session)
        let openB = try openSession(ledger, projectId: "proj-B", operationId: "open-B")
        let sessionB = try #require(openB.session)

        // 1. JSON receipt persisted in ArtifactStore MUST be rejected as a frame.
        let jsonReceiptBytes = Data(#"{"ok":true,"status":"OBSERVED","cells":6}"#.utf8)
        let jsonDigest = try artifacts.put(jsonReceiptBytes)
        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-A", operationId: "cap-json-blob",
                    session: sessionA, writerId: "writer-1",
                    epoch: openA.epoch, leaseGeneration: openA.leaseGeneration,
                    baseRevision: 0, frameDigest: jsonDigest, evidenceKind: .warm
                ),
                artifactStore: artifacts
            )
            Issue.record("Expected MISSING_EVIDENCE for JSON-as-frame")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        // 2. Truncated 8-byte PNG signature stub MUST be rejected both via frameData and via frameDigest.
        let stubPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("cell-a".utf8)
        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-A", operationId: "cap-stub-data",
                    session: sessionA, writerId: "writer-1",
                    epoch: openA.epoch, leaseGeneration: openA.leaseGeneration,
                    baseRevision: 0, evidenceKind: .warm
                ),
                frameData: stubPNG,
                artifactStore: artifacts
            )
            Issue.record("Expected MISSING_EVIDENCE for 8-byte PNG stub frameData")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        let stubDigest = try artifacts.put(stubPNG)
        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-A", operationId: "cap-stub-digest",
                    session: sessionA, writerId: "writer-1",
                    epoch: openA.epoch, leaseGeneration: openA.leaseGeneration,
                    baseRevision: 0, frameDigest: stubDigest, evidenceKind: .warm
                ),
                artifactStore: artifacts
            )
            Issue.record("Expected MISSING_EVIDENCE for 8-byte PNG stub frameDigest")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        // 3. Valid PNG dumped into ArtifactStore WITHOUT provenance registration MUST be rejected.
        let unregPNG = try makeValidPNG(seed: 71)
        let unregDigest = try artifacts.put(unregPNG)
        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-A", operationId: "cap-unregistered",
                    session: sessionA, writerId: "writer-1",
                    epoch: openA.epoch, leaseGeneration: openA.leaseGeneration,
                    baseRevision: 0, frameDigest: unregDigest, evidenceKind: .warm
                ),
                artifactStore: artifacts
            )
            Issue.record("Expected MISSING_EVIDENCE for unregistered frameDigest")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        // 4. Valid PNG registered for sessionA MUST be rejected in foreign sessionA2 (same project) and foreign sessionB (other project).
        let sessionADigest = try ledger.registerDesignFrame(
            projectId: "proj-A",
            sessionId: sessionA,
            frameData: try makeValidPNG(seed: 72),
            artifactStore: artifacts,
            capturedAt: 100_000,
            expiresAt: 110_000
        )
        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-A", operationId: "cap-foreign-session",
                    session: sessionA2, writerId: "writer-1",
                    epoch: openA2.epoch, leaseGeneration: openA2.leaseGeneration,
                    baseRevision: 0, frameDigest: sessionADigest, evidenceKind: .warm
                ),
                artifactStore: artifacts
            )
            Issue.record("Expected MISSING_EVIDENCE for foreign session frame")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-B", operationId: "cap-foreign-project",
                    session: sessionB, writerId: "writer-1",
                    epoch: openB.epoch, leaseGeneration: openB.leaseGeneration,
                    baseRevision: 0, frameDigest: sessionADigest, evidenceKind: .warm
                ),
                artifactStore: artifacts
            )
            Issue.record("Expected UNAUTHORIZED for foreign project frame")
        } catch let error as DesignContractError {
            #expect(error.code == .unauthorized && error.exitCode == 1)
        }

        // 5. Stale/expired frame provenance MUST be rejected once clock passes expiresAt.
        clock.withLock { $0 = 110_001 }
        do {
            _ = try ledger.captureDesignEvidence(
                try DesignRequest(
                    op: .capture, projectId: "proj-A", operationId: "cap-stale-frame",
                    session: sessionA, writerId: "writer-1",
                    epoch: openA.epoch, leaseGeneration: openA.leaseGeneration,
                    baseRevision: 0, frameDigest: sessionADigest, evidenceKind: .warm
                ),
                artifactStore: artifacts
            )
            Issue.record("Expected MISSING_EVIDENCE for stale frame")
        } catch let error as DesignContractError {
            #expect(error.code == .missingEvidence && error.exitCode == 3)
        }

        #expect(try ledger.verifyDesignInvariants().isClean)
    }

    @Test("High 2b: Missing/corrupt accepted snapshot halts dispatch, and result by operationId attaches current lease validity")
    func dispatchSnapshotIntegrityAndResultLeaseValidity() throws {
        defer { cleanup() }
        let clock = Mutex<Int64>(20_000)
        let ledger = try SQLiteLedger(url: database, nowMs: { clock.withLock { $0 } })
        let opened = try openSession(ledger, ttlMs: 30_000)
        let sessionId = try #require(opened.session)

        // 1. Enqueue a job, then corrupt its accepted receipt_json in SQLite -> dispatch MUST halt (never skip checks!).
        let job = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "corrupt-snap-1",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            suite: "web-desktop", baseline: "A", candidate: "B"
        ))
        let jobId = try #require(job.jobId)

        var db: OpaquePointer?
        try #require(sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(sqlite3_exec(db, "UPDATE design_ops SET receipt_json = '{bad-json' WHERE operation_id = 'corrupt-snap-1';", nil, nil, nil) == SQLITE_OK)

        #expect(try ledger.beginDesignJobExecution(jobId: jobId) == false)
        let failedJob = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", jobId: jobId))
        #expect(failedJob.job?.state == .failed)
        #expect(failedJob.job?.effect == "corrupt_accepted_snapshot")

        // 2. result by operationId while session is active -> historical receipt + sessionValid=true
        let activeRes = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", targetOperationId: "open-1"))
        #expect(activeRes.op == .open && activeRes.status == "opened")
        #expect(activeRes.currentSessionStatus == "active")
        #expect(activeRes.sessionValid == true)
        #expect(activeRes.expired == false)

        // 3. Advance clock past TTL -> result by operationId preserves historical receipt AND marks expired/invalid!
        clock.withLock { $0 = 60_000 }
        let expiredRes = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", targetOperationId: "open-1"))
        #expect(expiredRes.op == .open && expiredRes.status == "opened")
        #expect(expiredRes.currentSessionStatus == "expired")
        #expect(expiredRes.sessionValid == false)
        #expect(expiredRes.expired == true)

        // 4. Open second session, close it, then query result by operationId -> preserves historical receipt AND marks closed/invalid!
        let opened2 = try openSession(ledger, operationId: "open-2", ttlMs: 30_000)
        let session2 = try #require(opened2.session)
        _ = try ledger.closeDesignSession(try DesignRequest(
            op: .close, projectId: "proj-1", operationId: "close-2",
            session: session2, writerId: "writer-1",
            epoch: opened2.epoch, leaseGeneration: opened2.leaseGeneration
        ))
        let closedRes = try ledger.designResult(try DesignRequest(op: .result, projectId: "proj-1", targetOperationId: "open-2"))
        #expect(closedRes.op == .open && closedRes.status == "opened")
        #expect(closedRes.currentSessionStatus == "closed")
        #expect(closedRes.sessionValid == false)
        #expect(closedRes.expired == true)
    }
}
