import FaberDaemonCore
import FaberProtocol
import Foundation
import SQLite3
import Synchronization
import Testing

@Suite("SQLite Design Ledger, Leases, Async Jobs & Invariants (WI-002)")
struct DesignLedgerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("design-ledger-\(UUID().uuidString)")
    private var database: URL { root.appendingPathComponent("state/faber.db") }
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private let sceneDigest = String(repeating: "a", count: 64)
    private let sourceDigest = String(repeating: "b", count: 64)
    private let frameDigest1 = String(repeating: "c", count: 64)
    private let frameDigest2 = String(repeating: "d", count: 64)
    private let receiptDigest = String(repeating: "e", count: 64)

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

    @Test("Concurrent revision writes at baseRevision allow at most 1 success and reject others with STALE_BASE")
    func concurrentRevisionWritesAtMostOneSucceeds() async throws {
        defer { cleanup() }
        let ledger1 = try SQLiteLedger(url: database)
        let ledger2 = try SQLiteLedger(url: database)
        let opened = try openSession(ledger1)
        let sessionId = try #require(opened.session)

        let reqA = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-A",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frameDigest1, evidenceKind: .warm
        )
        let reqB = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-B",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frameDigest2, evidenceKind: .warm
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

        let captureReq = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-17",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frameDigest1, evidenceKind: .warm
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
        #expect(recovered.evidence?.frameDigest == frameDigest1)

        // 2. Re-sending identical request returns stored receipt WITHOUT incrementing revision.
        let replayed = try ledger.captureDesignEvidence(captureReq)
        #expect(replayed.revision == 1)
        #expect(replayed.evidence?.id == first.evidence?.id)

        // 3. Re-using same operationId with a DIFFERENT payload fails with ID_CONFLICT.
        let conflictingReq = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-17",
            session: sessionId, writerId: "writer-1",
            epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
            baseRevision: 0, frameDigest: frameDigest2, evidenceKind: .warm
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
            session: sessionId, writerId: "writer-1", epoch: opened.epoch,
            suite: "web-desktop", baseline: "A", candidate: "B"
        )
        let accepted = try ledger.enqueueDesignJob(jobReq)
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
            session: sessionId, writerId: "writer-1", epoch: opened.epoch,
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
        do {
            _ = try conn3.captureDesignEvidence(try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-stale-gen",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: 1, baseRevision: 0, frameDigest: frameDigest1
            ))
            Issue.record("Expected STALE_BASE for old leaseGeneration")
        } catch let error as DesignContractError {
            #expect(error.code == .staleBase)
        }

        // Capture with renewed leaseGeneration=2 succeeds.
        let capReq = try DesignRequest(
            op: .capture, projectId: "proj-1", operationId: "cap-ok",
            session: sessionId, writerId: "writer-1",
            epoch: renewed.epoch, leaseGeneration: 2, baseRevision: 0, frameDigest: frameDigest1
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
                epoch: renewed.epoch, leaseGeneration: 2, baseRevision: 1, frameDigest: frameDigest2
            ))
            Issue.record("Expected EXPIRED_LEASE after close")
        } catch let error as DesignContractError {
            #expect(error.code == .expiredLease && error.exitCode == 1)
        }

        // Dedup records are preserved after close: replaying `cap-ok` returns the original receipt!
        let replayedAfterClose = try conn3.captureDesignEvidence(capReq)
        #expect(replayedAfterClose.revision == 1 && replayedAfterClose.operationId == "cap-ok")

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
            session: sessionId, writerId: "writer-1", epoch: opened.epoch,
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
            session: sessionId, writerId: "writer-1", epoch: opened.epoch,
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
            session: sessionId, writerId: "writer-1", epoch: opened.epoch,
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
        let queuedJob = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "pre-boot-q",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch,
            suite: "web-desktop", baseline: "A", candidate: "B"
        ))
        let runningJob = try ledger.enqueueDesignJob(try DesignRequest(
            op: .verify, projectId: "proj-1", operationId: "pre-boot-r",
            session: sessionId, writerId: "writer-1", epoch: opened.epoch,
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
                epoch: 2, leaseGeneration: opened.leaseGeneration, baseRevision: 0, frameDigest: frameDigest1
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
                epoch: 1, leaseGeneration: opened2.leaseGeneration, baseRevision: 0, frameDigest: frameDigest1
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

        // Valid cold verified evidence succeeds.
        let cold = try ledger.captureDesignEvidence(
            try DesignRequest(
                op: .capture, projectId: "proj-1", operationId: "cap-cold",
                session: sessionId, writerId: "writer-1",
                epoch: opened.epoch, leaseGeneration: opened.leaseGeneration,
                baseRevision: 0, sceneDigest: sceneDigest, sourceDigest: sourceDigest,
                buildId: "build-1", frameDigest: frameDigest1, receiptDigest: receiptDigest,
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
            VALUES ('ev-bad', '\(sessionId)', 99, 'warm', '\(sceneDigest)', 'build-1', '\(frameDigest1)', '\(receiptDigest)', 1, 1000);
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
}
