import FaberProtocol
import FaberSpecRegistry
import Foundation
import SQLite3

// MARK: - SQLite Design Invariant Report

public struct DesignInvariantReport: Equatable, Sendable {
    public let invalidVerifiedEvidenceIds: [String]
    public let duplicateOperationKeys: [String]
    public let orphanOrMismatchedOpIds: [String]
    public let invalidJobLinkOpIds: [String]

    public var isClean: Bool {
        invalidVerifiedEvidenceIds.isEmpty
            && duplicateOperationKeys.isEmpty
            && orphanOrMismatchedOpIds.isEmpty
            && invalidJobLinkOpIds.isEmpty
    }
}

// MARK: - SQLiteLedger Design Extension (WI-002)

extension SQLiteLedger {
    static let designSchemaVersion = "1"

    static let designSchema = """
        CREATE TABLE IF NOT EXISTS design_schema_meta (
            key TEXT PRIMARY KEY NOT NULL,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS design_sessions (
            id TEXT PRIMARY KEY NOT NULL,
            project_id TEXT NOT NULL,
            target_id TEXT,
            epoch INTEGER NOT NULL,
            owner_id TEXT NOT NULL,
            writer_id TEXT NOT NULL,
            lease_generation INTEGER NOT NULL,
            expires_at INTEGER NOT NULL,
            revision INTEGER NOT NULL DEFAULT 0,
            scene_digest TEXT,
            source_digest TEXT,
            build_id TEXT,
            frozen INTEGER NOT NULL DEFAULT 0,
            closed INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS design_sessions_project ON design_sessions(project_id, id);
        CREATE TABLE IF NOT EXISTS design_ops (
            project_id TEXT NOT NULL,
            operation_id TEXT NOT NULL,
            request_digest TEXT NOT NULL,
            session_id TEXT NOT NULL REFERENCES design_sessions(id),
            phase TEXT NOT NULL,
            job_id TEXT,
            receipt_digest TEXT,
            receipt_json TEXT,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY (project_id, operation_id)
        );
        CREATE INDEX IF NOT EXISTS design_ops_session ON design_ops(session_id, updated_at);
        CREATE TABLE IF NOT EXISTS design_evidence (
            id TEXT PRIMARY KEY NOT NULL,
            session_id TEXT NOT NULL REFERENCES design_sessions(id),
            revision INTEGER NOT NULL,
            kind TEXT NOT NULL CHECK (kind IN ('preview', 'warm', 'cold')),
            scene_digest TEXT,
            source_digest TEXT,
            build_id TEXT,
            frame_digest TEXT,
            receipt_digest TEXT,
            verified INTEGER NOT NULL DEFAULT 0 CHECK (
                verified = 0 OR (
                    verified = 1 AND kind = 'cold'
                    AND receipt_digest IS NOT NULL
                    AND frame_digest IS NOT NULL
                    AND build_id IS NOT NULL
                    AND scene_digest IS NOT NULL
                )
            ),
            created_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS design_evidence_session ON design_evidence(session_id, revision);
        CREATE TABLE IF NOT EXISTS design_jobs (
            job_id TEXT PRIMARY KEY NOT NULL,
            project_id TEXT NOT NULL,
            operation_id TEXT NOT NULL,
            input_digest TEXT NOT NULL,
            state TEXT NOT NULL CHECK (
                state IN (
                    'queued', 'running', 'cancelling', 'reconciling',
                    'succeeded', 'failed', 'cancelled_before_dispatch', 'cancelled', 'outcome_unknown'
                )
            ),
            deadline INTEGER NOT NULL,
            cancel_requested INTEGER NOT NULL DEFAULT 0,
            effect TEXT,
            result_digest TEXT,
            updated_at INTEGER NOT NULL,
            FOREIGN KEY (project_id, operation_id) REFERENCES design_ops(project_id, operation_id)
        );
        CREATE INDEX IF NOT EXISTS design_jobs_project_op ON design_jobs(project_id, operation_id);
        """

    func migrateDesignSchemaLocked() throws {
        guard sqlite3_exec(db, Self.designSchema, nil, nil, nil) == SQLITE_OK else {
            throw sqliteError
        }
        try query(
            "INSERT OR REPLACE INTO design_schema_meta(key, value) VALUES ('design_schema_version', ?)",
            [Self.designSchemaVersion]
        )
    }

    /// Reconciles design leases and in-flight jobs on daemon restart (`beginBoot`).
    /// - Increments `epoch` on all open `design_sessions`, invalidating pre-restart write leases.
    /// - Marks `queued` jobs (provably never dispatched) as `cancelled_before_dispatch`.
    /// - Marks `running`/`cancelling`/`reconciling` jobs as `outcome_unknown` and freezes their sessions
    ///   so dependent writes cannot proceed until explicitly reconciled.
    func reconcileDesignAfterBootLocked() throws {
        let now = String(nowMs())
        try query(
            "UPDATE design_sessions SET epoch = epoch + 1, updated_at = ? WHERE closed = 0",
            [now]
        )
        // Jobs still queued were never dispatched -> safe to cancel before dispatch.
        try query(
            """
            UPDATE design_jobs
               SET state = 'cancelled_before_dispatch', cancel_requested = 1, updated_at = ?
             WHERE state = 'queued'
            """,
            [now]
        )
        try query(
            """
            UPDATE design_ops
               SET phase = 'cancelled_before_dispatch', updated_at = ?
             WHERE job_id IN (SELECT job_id FROM design_jobs WHERE state = 'cancelled_before_dispatch')
               AND phase = 'queued'
            """,
            [now]
        )
        // Jobs already running or cancelling have unknown external outcome -> freeze session & mark outcome_unknown.
        let inFlightRows = try query(
            """
            SELECT j.job_id, o.session_id
              FROM design_jobs j
              JOIN design_ops o ON o.project_id = j.project_id AND o.operation_id = j.operation_id
             WHERE j.state IN ('running', 'cancelling', 'reconciling')
            """
        )
        for row in inFlightRows {
            guard let jobId = row[0], let sessionId = row[1] else { continue }
            try query(
                "UPDATE design_jobs SET state = 'outcome_unknown', effect = 'unknown', updated_at = ? WHERE job_id = ?",
                [now, jobId]
            )
            try query(
                "UPDATE design_ops SET phase = 'outcome_unknown', updated_at = ? WHERE job_id = ?",
                [now, jobId]
            )
            try query(
                "UPDATE design_sessions SET frozen = 1, updated_at = ? WHERE id = ?",
                [now, sessionId]
            )
        }
    }

    /// Public entry point for daemon restart reconciliation (used by startup and restart tests).
    public func reconcileDesignAfterRestart() throws {
        try transaction {
            try reconcileDesignAfterBootLocked()
        }
    }

    // MARK: - Integrity Invariants (Plan lines 268-280)

    /// Executes the exact 4 integrity invariant queries from the Faber Local Design Plan.
    /// All 4 queries MUST return empty sets on a healthy ledger.
    public func verifyDesignInvariants() throws -> DesignInvariantReport {
        try lock.withLock {
            let q1 = try query(
                """
                SELECT id FROM design_evidence
                 WHERE verified = 1 AND (kind IS NULL OR kind <> 'cold' OR receipt_digest IS NULL
                       OR frame_digest IS NULL OR build_id IS NULL OR scene_digest IS NULL)
                """
            ).compactMap { $0[0] }

            let q2 = try query(
                """
                SELECT project_id, operation_id FROM design_ops
                 GROUP BY project_id, operation_id HAVING count(*) > 1
                """
            ).compactMap { row -> String? in
                guard let p = row[0], let o = row[1] else { return nil }
                return "\(p):\(o)"
            }

            let q3 = try query(
                """
                SELECT o.operation_id FROM design_ops o
                 LEFT JOIN design_sessions s ON o.session_id = s.id
                 WHERE s.id IS NULL OR s.project_id <> o.project_id
                """
            ).compactMap { $0[0] }

            let q4 = try query(
                """
                SELECT o.operation_id FROM design_ops o LEFT JOIN design_jobs j ON j.job_id = o.job_id
                 WHERE o.job_id IS NOT NULL AND (j.job_id IS NULL OR j.project_id <> o.project_id
                       OR j.operation_id <> o.operation_id)
                """
            ).compactMap { $0[0] }

            return DesignInvariantReport(
                invalidVerifiedEvidenceIds: q1,
                duplicateOperationKeys: q2,
                orphanOrMismatchedOpIds: q3,
                invalidJobLinkOpIds: q4
            )
        }
    }

    // MARK: - Session Lease Operations (open / renew / close)

    public func openDesignSession(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .open else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'open'.")
        }
        guard let projectId = request.projectId,
              let operationId = request.operationId,
              let ownerId = request.ownerId,
              let writerId = request.writerId
        else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "open requires projectId, operationId, ownerId, and writerId."
            )
        }
        let digest = try request.normalizedRequestDigest()
        let ttlMs = request.ttlMs ?? DesignContract.defaultLeaseTTLMs

        return try transaction {
            if let existing = try lookupOperationLocked(projectId: projectId, operationId: operationId, requestDigest: digest) {
                return existing
            }
            let now = nowMs()
            let sessionId: String
            if let requestedSession = request.session {
                let exists = try !query("SELECT 1 FROM design_sessions WHERE id = ?", [requestedSession]).isEmpty
                if exists {
                    throw DesignContractError.domain(
                        code: .busy,
                        message: "Design session '\(requestedSession)' already exists.",
                        operationId: operationId,
                        session: requestedSession
                    )
                }
                sessionId = requestedSession
            } else {
                sessionId = try nextSequenceIDLocked(prefix: "ds", table: "design_sessions", column: "id")
            }

            let expiresAt = now + ttlMs
            try query(
                """
                INSERT INTO design_sessions(
                    id, project_id, target_id, epoch, owner_id, writer_id, lease_generation,
                    expires_at, revision, scene_digest, source_digest, build_id, frozen, closed, updated_at
                ) VALUES (?, ?, ?, 1, ?, ?, 1, ?, 0, ?, ?, ?, 0, 0, ?)
                """,
                [
                    sessionId, projectId, request.targetId, ownerId, writerId,
                    String(expiresAt), request.sceneDigest, request.sourceDigest, request.buildId, String(now),
                ]
            )

            let receipt = DesignReceipt(
                op: .open,
                status: "opened",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                targetId: request.targetId,
                ownerId: ownerId,
                writerId: writerId,
                epoch: 1,
                leaseGeneration: 1,
                expiresAt: expiresAt,
                revision: 0,
                frozen: false,
                expired: false,
                next: ["capture", "status", "renew", "close"]
            )
            try recordOperationLocked(
                projectId: projectId,
                operationId: operationId,
                requestDigest: digest,
                sessionId: sessionId,
                phase: "completed",
                jobId: nil,
                receipt: receipt,
                now: now
            )
            return receipt
        }
    }

    public func renewDesignLease(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .renew else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'renew'.")
        }
        guard let projectId = request.projectId,
              let operationId = request.operationId,
              let sessionId = request.session,
              let writerId = request.writerId,
              let epoch = request.epoch,
              let leaseGeneration = request.leaseGeneration
        else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "renew requires projectId, operationId, session, writerId, epoch, and leaseGeneration."
            )
        }
        let digest = try request.normalizedRequestDigest()
        let ttlMs = request.ttlMs ?? DesignContract.defaultLeaseTTLMs

        return try transaction {
            if let existing = try lookupOperationLocked(projectId: projectId, operationId: operationId, requestDigest: digest) {
                return existing
            }
            let now = nowMs()
            let lease = try loadAndValidateLeaseLocked(
                projectId: projectId,
                sessionId: sessionId,
                writerId: writerId,
                epoch: epoch,
                leaseGeneration: leaseGeneration,
                operationId: operationId,
                now: now,
                allowFrozen: true
            )
            let nextGeneration = lease.leaseGeneration + 1
            let nextExpiresAt = now + ttlMs
            try query(
                """
                UPDATE design_sessions
                   SET lease_generation = ?, expires_at = ?, updated_at = ?
                 WHERE id = ? AND project_id = ? AND epoch = ? AND lease_generation = ? AND closed = 0
                """,
                [
                    String(nextGeneration), String(nextExpiresAt), String(now),
                    sessionId, projectId, String(epoch), String(leaseGeneration),
                ]
            )
            guard sqlite3_changes(db) == 1 else {
                throw DesignContractError.domain(
                    code: .staleBase,
                    message: "Lease generation changed concurrently; refresh status.",
                    operationId: operationId,
                    session: sessionId,
                    epoch: epoch
                )
            }
            let receipt = DesignReceipt(
                op: .renew,
                status: "renewed",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                targetId: lease.targetId,
                ownerId: lease.ownerId,
                writerId: writerId,
                epoch: lease.epoch,
                leaseGeneration: nextGeneration,
                expiresAt: nextExpiresAt,
                revision: lease.revision,
                frozen: lease.frozen,
                expired: false
            )
            try recordOperationLocked(
                projectId: projectId,
                operationId: operationId,
                requestDigest: digest,
                sessionId: sessionId,
                phase: "completed",
                jobId: nil,
                receipt: receipt,
                now: now
            )
            return receipt
        }
    }

    public func closeDesignSession(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .close else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'close'.")
        }
        guard let projectId = request.projectId,
              let operationId = request.operationId,
              let sessionId = request.session,
              let writerId = request.writerId,
              let epoch = request.epoch,
              let leaseGeneration = request.leaseGeneration
        else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "close requires projectId, operationId, session, writerId, epoch, and leaseGeneration."
            )
        }
        let digest = try request.normalizedRequestDigest()

        return try transaction {
            if let existing = try lookupOperationLocked(projectId: projectId, operationId: operationId, requestDigest: digest) {
                return existing
            }
            let now = nowMs()
            let lease = try loadAndValidateLeaseLocked(
                projectId: projectId,
                sessionId: sessionId,
                writerId: writerId,
                epoch: epoch,
                leaseGeneration: leaseGeneration,
                operationId: operationId,
                now: now,
                allowFrozen: true
            )
            try query(
                "UPDATE design_sessions SET closed = 1, updated_at = ? WHERE id = ? AND project_id = ?",
                [String(now), sessionId, projectId]
            )
            // Note: Dedup records in design_ops are intentionally preserved after close so late replays
            // return the stored receipt rather than executing a new mutation.
            let receipt = DesignReceipt(
                op: .close,
                status: "closed",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                targetId: lease.targetId,
                ownerId: lease.ownerId,
                writerId: writerId,
                epoch: lease.epoch,
                leaseGeneration: lease.leaseGeneration,
                expiresAt: lease.expiresAt,
                revision: lease.revision,
                frozen: lease.frozen,
                expired: false
            )
            try recordOperationLocked(
                projectId: projectId,
                operationId: operationId,
                requestDigest: digest,
                sessionId: sessionId,
                phase: "completed",
                jobId: nil,
                receipt: receipt,
                now: now
            )
            return receipt
        }
    }

    // MARK: - Optimistic Revision Capture & Immutable Evidence

    public func captureDesignEvidence(
        _ request: DesignRequest,
        verified: Bool = false
    ) throws -> DesignReceipt {
        guard request.op == .capture else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'capture'.")
        }
        guard let projectId = request.projectId,
              let operationId = request.operationId,
              let sessionId = request.session,
              let writerId = request.writerId,
              let epoch = request.epoch,
              let leaseGeneration = request.leaseGeneration,
              let baseRevision = request.baseRevision
        else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "capture requires projectId, operationId, session, writerId, epoch, leaseGeneration, and baseRevision."
            )
        }
        let kind = request.evidenceKind ?? .warm
        let digest = try request.normalizedRequestDigest()

        return try transaction {
            // 1. Check idempotency BEFORE revision/state checks (per WI-002 spec).
            if let existing = try lookupOperationLocked(projectId: projectId, operationId: operationId, requestDigest: digest) {
                return existing
            }

            let now = nowMs()
            let lease = try loadAndValidateLeaseLocked(
                projectId: projectId,
                sessionId: sessionId,
                writerId: writerId,
                epoch: epoch,
                leaseGeneration: leaseGeneration,
                operationId: operationId,
                now: now,
                allowFrozen: false
            )

            guard lease.revision == baseRevision else {
                throw DesignContractError.domain(
                    code: .staleBase,
                    message: "Base revision \(baseRevision) does not match current session revision \(lease.revision).",
                    hint: "Call 'faber design status' to refresh revision before retrying.",
                    operationId: operationId,
                    session: sessionId,
                    epoch: lease.epoch
                )
            }

            let nextRevision = baseRevision + 1
            let evidenceId = try nextSequenceIDLocked(prefix: "ev", table: "design_evidence", column: "id")
            let sceneDigest = request.sceneDigest ?? lease.sceneDigest
            let sourceDigest = request.sourceDigest ?? lease.sourceDigest
            let buildId = request.buildId ?? lease.buildId
            let frameDigest = request.frameDigest ?? PureSwiftSHA256.hexDigest(of: Data("\(sessionId):\(nextRevision):\(operationId)".utf8))
            let receiptDigest = request.receiptDigest ?? PureSwiftSHA256.hexDigest(of: Data("receipt:\(evidenceId):\(frameDigest)".utf8))

            // Validate evidence invariants in Swift before hitting SQLite CHECK constraint.
            let evidence = try DesignEvidenceRecord(
                id: evidenceId,
                sessionId: sessionId,
                revision: nextRevision,
                kind: kind,
                sceneDigest: sceneDigest,
                sourceDigest: sourceDigest,
                buildId: buildId,
                frameDigest: frameDigest,
                receiptDigest: receiptDigest,
                verified: verified
            )

            try query(
                """
                UPDATE design_sessions
                   SET revision = ?, scene_digest = COALESCE(?, scene_digest),
                       source_digest = COALESCE(?, source_digest), build_id = COALESCE(?, build_id),
                       updated_at = ?
                 WHERE id = ? AND project_id = ? AND epoch = ? AND lease_generation = ? AND revision = ? AND frozen = 0 AND closed = 0
                """,
                [
                    String(nextRevision), sceneDigest, sourceDigest, buildId, String(now),
                    sessionId, projectId, String(epoch), String(leaseGeneration), String(baseRevision),
                ]
            )
            guard sqlite3_changes(db) == 1 else {
                throw DesignContractError.domain(
                    code: .staleBase,
                    message: "Concurrent revision update detected on session '\(sessionId)'.",
                    operationId: operationId,
                    session: sessionId,
                    epoch: lease.epoch
                )
            }

            try query(
                """
                INSERT INTO design_evidence(
                    id, session_id, revision, kind, scene_digest, source_digest,
                    build_id, frame_digest, receipt_digest, verified, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    evidence.id, evidence.sessionId, String(evidence.revision), evidence.kind.rawValue,
                    evidence.sceneDigest, evidence.sourceDigest, evidence.buildId,
                    evidence.frameDigest, evidence.receiptDigest, evidence.verified ? "1" : "0", String(now),
                ]
            )

            let receipt = DesignReceipt(
                op: .capture,
                status: "captured",
                verified: evidence.verified,
                exitCode: 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                targetId: lease.targetId,
                ownerId: lease.ownerId,
                writerId: writerId,
                epoch: lease.epoch,
                leaseGeneration: lease.leaseGeneration,
                expiresAt: lease.expiresAt,
                revision: nextRevision,
                evidence: evidence,
                frozen: false,
                expired: false,
                next: ["status", "evidence", "capture"]
            )
            try recordOperationLocked(
                projectId: projectId,
                operationId: operationId,
                requestDigest: digest,
                sessionId: sessionId,
                phase: "completed",
                jobId: nil,
                receipt: receipt,
                now: now
            )
            return receipt
        }
    }

    // MARK: - Async Jobs, Lost Receipt Recovery & Non-Blocking Cancel

    /// Atomically persists intent (`design_ops` + `design_jobs`) BEFORE returning a `jobId`.
    /// Exit code is 0 and `verified` is strictly `false` on acceptance.
    public func enqueueDesignJob(
        _ request: DesignRequest,
        deadlineMs: Int64 = DesignContract.defaultJobDeadlineMs
    ) throws -> DesignReceipt {
        guard let projectId = request.projectId,
              let operationId = request.operationId
        else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "Async design operation requires projectId and operationId."
            )
        }
        let digest = try request.normalizedRequestDigest()

        return try transaction {
            if let existing = try lookupOperationLocked(projectId: projectId, operationId: operationId, requestDigest: digest) {
                return existing
            }
            let now = nowMs()
            let sessionId: String
            let lease: DesignLease
            if let explicitSession = request.session {
                let loaded = try loadSessionLocked(projectId: projectId, sessionId: explicitSession)
                if loaded.closed || loaded.expiresAt <= now {
                    throw DesignContractError.domain(
                        code: .expiredLease,
                        message: "Design session '\(explicitSession)' is closed or expired.",
                        operationId: operationId,
                        session: explicitSession,
                        epoch: loaded.epoch
                    )
                }
                if loaded.frozen {
                    throw DesignContractError.domain(
                        code: .sessionFrozen,
                        message: "Design session '\(explicitSession)' is frozen due to OUTCOME_UNKNOWN; reconcile before submitting new jobs.",
                        operationId: operationId,
                        session: explicitSession,
                        epoch: loaded.epoch
                    )
                }
                if let writerId = request.writerId, writerId != loaded.writerId {
                    throw DesignContractError.domain(
                        code: .staleBase,
                        message: "Writer mismatch for session '\(explicitSession)'.",
                        operationId: operationId,
                        session: explicitSession,
                        epoch: loaded.epoch
                    )
                }
                if let epoch = request.epoch, epoch != loaded.epoch {
                    throw DesignContractError.domain(
                        code: .staleBase,
                        message: "Stale epoch \(epoch); current epoch is \(loaded.epoch).",
                        operationId: operationId,
                        session: explicitSession,
                        epoch: loaded.epoch
                    )
                }
                sessionId = explicitSession
                lease = loaded
            } else {
                // Create an internal logical run session for suite-level async jobs (e.g. web verify).
                sessionId = try nextSequenceIDLocked(prefix: "ds", table: "design_sessions", column: "id")
                let ownerId = request.ownerId ?? "agent"
                let writerId = request.writerId ?? "job-runner"
                let expiresAt = now + deadlineMs
                try query(
                    """
                    INSERT INTO design_sessions(
                        id, project_id, target_id, epoch, owner_id, writer_id, lease_generation,
                        expires_at, revision, scene_digest, source_digest, build_id, frozen, closed, updated_at
                    ) VALUES (?, ?, ?, 1, ?, ?, 1, ?, 0, ?, ?, ?, 0, 0, ?)
                    """,
                    [
                        sessionId, projectId, request.targetId, ownerId, writerId,
                        String(expiresAt), request.sceneDigest, request.sourceDigest, request.buildId, String(now),
                    ]
                )
                lease = DesignLease(
                    session: sessionId,
                    projectId: projectId,
                    targetId: request.targetId,
                    ownerId: ownerId,
                    writerId: writerId,
                    epoch: 1,
                    leaseGeneration: 1,
                    expiresAt: expiresAt,
                    revision: 0,
                    sceneDigest: request.sceneDigest,
                    sourceDigest: request.sourceDigest,
                    buildId: request.buildId
                )
            }

            let jobId = try nextSequenceIDLocked(prefix: "job", table: "design_jobs", column: "job_id")
            let deadline = now + deadlineMs
            let jobSnapshot = DesignJobSnapshot(
                jobId: jobId,
                projectId: projectId,
                operationId: operationId,
                inputDigest: digest,
                state: .queued,
                deadline: deadline,
                cancelRequested: false
            )
            let acceptedReceipt = DesignReceipt(
                op: request.op,
                status: "accepted",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                targetId: lease.targetId,
                ownerId: lease.ownerId,
                writerId: lease.writerId,
                epoch: lease.epoch,
                leaseGeneration: lease.leaseGeneration,
                expiresAt: lease.expiresAt,
                revision: lease.revision,
                jobId: jobId,
                job: jobSnapshot,
                frozen: false,
                expired: false,
                next: ["result", "status", "cancel"]
            )

            // Insert design_ops first so design_jobs FK (project_id, operation_id) is satisfied.
            try recordOperationLocked(
                projectId: projectId,
                operationId: operationId,
                requestDigest: digest,
                sessionId: sessionId,
                phase: "queued",
                jobId: nil,
                receipt: acceptedReceipt,
                now: now
            )
            try query(
                """
                INSERT INTO design_jobs(
                    job_id, project_id, operation_id, input_digest, state, deadline,
                    cancel_requested, effect, result_digest, updated_at
                ) VALUES (?, ?, ?, ?, 'queued', ?, 0, NULL, NULL, ?)
                """,
                [jobId, projectId, operationId, digest, String(deadline), String(now)]
            )
            try query(
                "UPDATE design_ops SET job_id = ? WHERE project_id = ? AND operation_id = ?",
                [jobId, projectId, operationId]
            )
            return acceptedReceipt
        }
    }

    /// Transitions a `queued` job to `running`. Returns `false` if the job was already cancelled before dispatch.
    public func beginDesignJobExecution(jobId: String) throws -> Bool {
        try transaction {
            let now = String(nowMs())
            let rows = try query(
                "SELECT state, cancel_requested, project_id, operation_id FROM design_jobs WHERE job_id = ?",
                [jobId]
            )
            guard let row = rows.first, let rawState = row[0], let state = DesignJobState(rawValue: rawState) else {
                throw DesignContractError.domain(code: .notFound, message: "Design job '\(jobId)' not found.", jobId: jobId)
            }
            if state != .queued || row[1] == "1" {
                if state == .queued && row[1] == "1" {
                    try query(
                        "UPDATE design_jobs SET state = 'cancelled_before_dispatch', updated_at = ? WHERE job_id = ?",
                        [now, jobId]
                    )
                    try query(
                        "UPDATE design_ops SET phase = 'cancelled_before_dispatch', updated_at = ? WHERE job_id = ?",
                        [now, jobId]
                    )
                }
                return false
            }
            try query(
                "UPDATE design_jobs SET state = 'running', updated_at = ? WHERE job_id = ? AND state = 'queued'",
                [now, jobId]
            )
            try query(
                "UPDATE design_ops SET phase = 'running', updated_at = ? WHERE job_id = ?",
                [now, jobId]
            )
            return true
        }
    }

    /// Completes a non-terminal job into a terminal state. Terminal states are immutable.
    /// If `state == .outcomeUnknown`, freezes the associated session so dependent writes are blocked.
    @discardableResult
    public func finishDesignJob(
        jobId: String,
        state: DesignJobState,
        effect: String? = nil,
        resultDigest: String? = nil
    ) throws -> DesignJobSnapshot {
        guard state.isTerminal else {
            throw DesignContractError.domain(code: .invalidInput, message: "finishDesignJob requires a terminal state.", jobId: jobId)
        }
        return try transaction {
            let now = String(nowMs())
            let current = try loadJobLocked(jobId: jobId)
            if current.state.isTerminal {
                return current
            }
            try query(
                """
                UPDATE design_jobs
                   SET state = ?, effect = COALESCE(?, effect), result_digest = COALESCE(?, result_digest), updated_at = ?
                 WHERE job_id = ?
                """,
                [state.rawValue, effect, resultDigest, now, jobId]
            )
            try query(
                "UPDATE design_ops SET phase = ?, updated_at = ? WHERE job_id = ?",
                [state.rawValue, now, jobId]
            )
            if state == .outcomeUnknown {
                try query(
                    """
                    UPDATE design_sessions
                       SET frozen = 1, updated_at = ?
                     WHERE id = (SELECT session_id FROM design_ops WHERE job_id = ? LIMIT 1)
                    """,
                    [now, jobId]
                )
            }
            return try loadJobLocked(jobId: jobId)
        }
    }

    /// Marks an operation/session as `OUTCOME_UNKNOWN`, freezing dependent writes until reconciled.
    public func markDesignOutcomeUnknown(projectId: String, operationId: String) throws {
        try transaction {
            let now = String(nowMs())
            let rows = try query(
                "SELECT session_id, job_id FROM design_ops WHERE project_id = ? AND operation_id = ?",
                [projectId, operationId]
            )
            guard let row = rows.first, let sessionId = row[0] else {
                throw DesignContractError.domain(
                    code: .notFound,
                    message: "Design operation '\(operationId)' not found for project '\(projectId)'.",
                    operationId: operationId
                )
            }
            try query(
                "UPDATE design_ops SET phase = 'outcome_unknown', updated_at = ? WHERE project_id = ? AND operation_id = ?",
                [now, projectId, operationId]
            )
            if let jobId = row[1] {
                try query(
                    """
                    UPDATE design_jobs
                       SET state = 'outcome_unknown', effect = 'unknown', updated_at = ?
                     WHERE job_id = ? AND state NOT IN ('succeeded', 'failed', 'cancelled_before_dispatch', 'cancelled', 'outcome_unknown')
                    """,
                    [now, jobId]
                )
            }
            try query(
                "UPDATE design_sessions SET frozen = 1, updated_at = ? WHERE id = ? AND project_id = ?",
                [now, sessionId, projectId]
            )
        }
    }

    /// Cooperative cancellation with its own idempotent `operationId`.
    /// Never waits for a running worker; distinguishes `cancelled_before_dispatch`, `cancelling`,
    /// already-completed (`succeeded`/`failed`), `cancelled`, and `outcome_unknown`.
    public func requestDesignCancel(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .cancel else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'cancel'.")
        }
        guard let projectId = request.projectId,
              let operationId = request.operationId,
              let jobId = request.jobId
        else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "cancel requires projectId, operationId, and jobId."
            )
        }
        let digest = try request.normalizedRequestDigest()

        return try transaction {
            if let existing = try lookupOperationLocked(projectId: projectId, operationId: operationId, requestDigest: digest) {
                return existing
            }
            let now = nowMs()
            let job = try loadJobLocked(jobId: jobId)
            guard job.projectId == projectId else {
                throw DesignContractError.domain(
                    code: .unauthorized,
                    message: "Job '\(jobId)' does not belong to project '\(projectId)'.",
                    operationId: operationId,
                    jobId: jobId
                )
            }
            let opRows = try query(
                "SELECT session_id FROM design_ops WHERE project_id = ? AND operation_id = ?",
                [job.projectId, job.operationId]
            )
            guard let sessionId = opRows.first?[0] else {
                throw Failure.corruptRecord
            }

            let nextState: DesignJobState
            switch job.state {
            case .queued:
                nextState = .cancelledBeforeDispatch
                try query(
                    "UPDATE design_jobs SET state = 'cancelled_before_dispatch', cancel_requested = 1, updated_at = ? WHERE job_id = ?",
                    [String(now), jobId]
                )
                try query(
                    "UPDATE design_ops SET phase = 'cancelled_before_dispatch', updated_at = ? WHERE job_id = ?",
                    [String(now), jobId]
                )
            case .running, .cancelling, .reconciling:
                nextState = .cancelling
                try query(
                    "UPDATE design_jobs SET state = 'cancelling', cancel_requested = 1, updated_at = ? WHERE job_id = ?",
                    [String(now), jobId]
                )
                try query(
                    "UPDATE design_ops SET phase = 'cancelling', updated_at = ? WHERE job_id = ?",
                    [String(now), jobId]
                )
            case .succeeded, .failed, .cancelledBeforeDispatch, .cancelled, .outcomeUnknown:
                // Terminal state is immutable.
                nextState = job.state
            }

            let updatedJob = try loadJobLocked(jobId: jobId)
            let receipt = DesignReceipt(
                op: .cancel,
                status: nextState.rawValue,
                verified: false,
                exitCode: nextState == .outcomeUnknown ? 5 : 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                jobId: jobId,
                job: updatedJob,
                code: nextState == .outcomeUnknown ? .outcomeUnknown : nil,
                retry: nextState == .outcomeUnknown ? .reconcile : nil
            )
            try recordOperationLocked(
                projectId: projectId,
                operationId: operationId,
                requestDigest: digest,
                sessionId: sessionId,
                phase: "completed",
                jobId: nil,
                receipt: receipt,
                now: now
            )
            return receipt
        }
    }

    // MARK: - Short Read-Only Control Queries (status / result / evidence)

    public func designStatus(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .status else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'status'.")
        }
        return try lock.withLock {
            let now = nowMs()
            let lease: DesignLease
            if let sessionId = request.session {
                lease = try loadSessionLocked(projectId: request.projectId, sessionId: sessionId)
            } else if let projectId = request.projectId {
                let rows = try query(
                    """
                    SELECT id FROM design_sessions
                     WHERE project_id = ?
                     ORDER BY updated_at DESC, rowid DESC LIMIT 1
                    """,
                    [projectId]
                )
                guard let latestId = rows.first?[0] else {
                    throw DesignContractError.domain(
                        code: .notFound,
                        message: "No design session found for project '\(projectId)'."
                    )
                }
                lease = try loadSessionLocked(projectId: projectId, sessionId: latestId)
            } else {
                throw DesignContractError.domain(
                    code: .invalidInput,
                    message: "status requires session or projectId."
                )
            }

            let jobRows = try query(
                """
                SELECT j.job_id FROM design_jobs j
                  JOIN design_ops o ON o.project_id = j.project_id AND o.operation_id = j.operation_id
                 WHERE o.session_id = ?
                 ORDER BY j.updated_at DESC, j.rowid DESC LIMIT 1
                """,
                [lease.session]
            )
            let latestJob = try jobRows.first?[0].map { try loadJobLocked(jobId: $0) }
            let isExpired = lease.closed || lease.expiresAt <= now
            let statusText: String
            if lease.closed {
                statusText = "closed"
            } else if lease.frozen {
                statusText = "frozen"
            } else if isExpired {
                statusText = "expired"
            } else {
                statusText = "active"
            }

            return DesignReceipt(
                op: .status,
                status: statusText,
                verified: false,
                exitCode: 0,
                session: lease.session,
                projectId: lease.projectId,
                targetId: lease.targetId,
                ownerId: lease.ownerId,
                writerId: lease.writerId,
                epoch: lease.epoch,
                leaseGeneration: lease.leaseGeneration,
                expiresAt: lease.expiresAt,
                revision: lease.revision,
                jobId: latestJob?.jobId,
                job: latestJob,
                frozen: lease.frozen,
                expired: isExpired
            )
        }
    }

    /// Recovers a receipt or job state by `jobId` OR by `(projectId, targetOperationId ?? operationId)`
    /// (for lost-first-receipt recovery).
    public func designResult(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .result else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'result'.")
        }
        guard let projectId = request.projectId else {
            throw DesignContractError.domain(code: .invalidInput, message: "result requires projectId.")
        }
        return try lock.withLock {
            if let jobId = request.jobId {
                let job = try loadJobLocked(jobId: jobId)
                guard job.projectId == projectId else {
                    throw DesignContractError.domain(
                        code: .unauthorized,
                        message: "Job '\(jobId)' does not belong to project '\(projectId)'.",
                        jobId: jobId
                    )
                }
                let opRows = try query(
                    "SELECT session_id FROM design_ops WHERE project_id = ? AND operation_id = ?",
                    [job.projectId, job.operationId]
                )
                let sessionId = opRows.first?[0]
                let exitCode: Int32 = switch job.state {
                case .outcomeUnknown: 5
                case .failed: 1
                default: 0
                }
                return DesignReceipt(
                    op: .result,
                    status: job.state.rawValue,
                    verified: false,
                    exitCode: exitCode,
                    operationId: job.operationId,
                    session: sessionId,
                    projectId: projectId,
                    jobId: job.jobId,
                    job: job,
                    code: job.state == .outcomeUnknown ? .outcomeUnknown : nil,
                    retry: job.state == .outcomeUnknown ? .reconcile : nil
                )
            }

            let lookupOpId = request.targetOperationId ?? request.operationId
            guard let lookupOpId else {
                throw DesignContractError.domain(
                    code: .invalidInput,
                    message: "result requires jobId or operationId (or targetOperationId)."
                )
            }
            let rows = try query(
                """
                SELECT session_id, phase, job_id, receipt_json
                  FROM design_ops
                 WHERE project_id = ? AND operation_id = ?
                """,
                [projectId, lookupOpId]
            )
            guard let row = rows.first, let sessionId = row[0], let phase = row[1] else {
                throw DesignContractError.domain(
                    code: .notFound,
                    message: "No recorded operation '\(lookupOpId)' for project '\(projectId)'.",
                    operationId: lookupOpId
                )
            }
            if let jobId = row[2] {
                let job = try loadJobLocked(jobId: jobId)
                let exitCode: Int32 = switch job.state {
                case .outcomeUnknown: 5
                case .failed: 1
                default: 0
                }
                return DesignReceipt(
                    op: .result,
                    status: job.state.rawValue,
                    verified: false,
                    exitCode: exitCode,
                    operationId: lookupOpId,
                    session: sessionId,
                    projectId: projectId,
                    jobId: job.jobId,
                    job: job,
                    code: job.state == .outcomeUnknown ? .outcomeUnknown : nil,
                    retry: job.state == .outcomeUnknown ? .reconcile : nil
                )
            }
            if phase == "outcome_unknown" {
                return DesignReceipt(
                    op: .result,
                    status: "outcome_unknown",
                    verified: false,
                    exitCode: 5,
                    operationId: lookupOpId,
                    session: sessionId,
                    projectId: projectId,
                    code: .outcomeUnknown,
                    retry: .reconcile,
                    message: "Operation outcome is unknown; reconcile before retrying."
                )
            }
            if let receiptJSON = row[3],
               let stored = try? JSONDecoder().decode(DesignReceipt.self, from: Data(receiptJSON.utf8))
            {
                return stored
            }
            return DesignReceipt(
                op: .result,
                status: phase,
                verified: false,
                exitCode: 0,
                operationId: lookupOpId,
                session: sessionId,
                projectId: projectId
            )
        }
    }

    public func designEvidence(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .evidence else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'evidence'.")
        }
        return try lock.withLock {
            if let evidenceId = request.evidenceId {
                let rows = try query(
                    """
                    SELECT id, session_id, revision, kind, scene_digest, source_digest,
                           build_id, frame_digest, receipt_digest, verified
                      FROM design_evidence
                     WHERE id = ?
                    """,
                    [evidenceId]
                )
                guard let row = rows.first else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Design evidence '\(evidenceId)' not found."
                    )
                }
                let record = try decodeEvidenceRow(row)
                return DesignReceipt(
                    op: .evidence,
                    status: "ok",
                    verified: record.verified,
                    exitCode: 0,
                    session: record.sessionId,
                    projectId: request.projectId,
                    revision: record.revision,
                    evidence: record
                )
            }
            guard let sessionId = request.session else {
                throw DesignContractError.domain(
                    code: .invalidInput,
                    message: "evidence requires evidenceId or session."
                )
            }
            let limit = request.limit ?? 50
            let offset = request.offset ?? 0
            let rows = try query(
                """
                SELECT id, session_id, revision, kind, scene_digest, source_digest,
                       build_id, frame_digest, receipt_digest, verified
                  FROM design_evidence
                 WHERE session_id = ?
                 ORDER BY revision ASC, rowid ASC
                 LIMIT ? OFFSET ?
                """,
                [sessionId, String(limit), String(offset)]
            )
            let items = try rows.map(decodeEvidenceRow)
            return DesignReceipt(
                op: .evidence,
                status: "ok",
                verified: false,
                exitCode: 0,
                session: sessionId,
                projectId: request.projectId,
                evidenceItems: items
            )
        }
    }

    public func isDesignJobCancelRequested(jobId: String) throws -> Bool {
        try lock.withLock {
            let rows = try query("SELECT cancel_requested FROM design_jobs WHERE job_id = ?", [jobId])
            return rows.first?[0] == "1"
        }
    }

    // MARK: - Private Locked Helpers

    private func lookupOperationLocked(
        projectId: String,
        operationId: String,
        requestDigest: String
    ) throws -> DesignReceipt? {
        let rows = try query(
            "SELECT request_digest, session_id, phase, receipt_json FROM design_ops WHERE project_id = ? AND operation_id = ?",
            [projectId, operationId]
        )
        guard let row = rows.first else { return nil }
        guard let storedDigest = row[0], let sessionId = row[1], let phase = row[2] else {
            throw Failure.corruptRecord
        }
        guard storedDigest == requestDigest else {
            throw DesignContractError.domain(
                code: .idConflict,
                message: "Operation ID '\(operationId)' was already used with a different request payload.",
                hint: "Generate a fresh operationId for a new request.",
                operationId: operationId,
                session: sessionId
            )
        }
        if phase == "outcome_unknown" {
            throw DesignContractError.domain(
                code: .outcomeUnknown,
                message: "Operation '\(operationId)' ended with OUTCOME_UNKNOWN; reconcile before retrying.",
                operationId: operationId,
                session: sessionId
            )
        }
        guard let receiptJSON = row[3],
              let receipt = try? JSONDecoder().decode(DesignReceipt.self, from: Data(receiptJSON.utf8))
        else {
            throw DesignContractError.domain(
                code: .outcomeUnknown,
                message: "Stored receipt for '\(operationId)' is missing or unreadable.",
                operationId: operationId,
                session: sessionId
            )
        }
        return receipt
    }

    private func recordOperationLocked(
        projectId: String,
        operationId: String,
        requestDigest: String,
        sessionId: String,
        phase: String,
        jobId: String?,
        receipt: DesignReceipt,
        now: Int64
    ) throws {
        let receiptJSON = try Self.json(receipt)
        let receiptDigest = PureSwiftSHA256.hexDigest(of: Data(receiptJSON.utf8))
        try query(
            """
            INSERT INTO design_ops(
                project_id, operation_id, request_digest, session_id,
                phase, job_id, receipt_digest, receipt_json, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                projectId, operationId, requestDigest, sessionId,
                phase, jobId, receiptDigest, receiptJSON, String(now),
            ]
        )
    }

    private func loadSessionLocked(projectId: String?, sessionId: String) throws -> DesignLease {
        let rows = try query(
            """
            SELECT id, project_id, target_id, epoch, owner_id, writer_id, lease_generation,
                   expires_at, revision, scene_digest, source_digest, build_id, frozen, closed
              FROM design_sessions
             WHERE id = ?
            """,
            [sessionId]
        )
        guard let row = rows.first else {
            throw DesignContractError.domain(
                code: .notFound,
                message: "Design session '\(sessionId)' not found.",
                session: sessionId
            )
        }
        guard let id = row[0],
              let storedProject = row[1],
              let epoch = row[3].flatMap(Int64.init),
              let ownerId = row[4],
              let writerId = row[5],
              let leaseGeneration = row[6].flatMap(Int64.init),
              let expiresAt = row[7].flatMap(Int64.init),
              let revision = row[8].flatMap(Int64.init)
        else {
            throw Failure.corruptRecord
        }
        if let projectId, storedProject != projectId {
            throw DesignContractError.domain(
                code: .unauthorized,
                message: "Session '\(sessionId)' does not belong to project '\(projectId)'.",
                session: sessionId,
                epoch: epoch
            )
        }
        return DesignLease(
            session: id,
            projectId: storedProject,
            targetId: row[2],
            ownerId: ownerId,
            writerId: writerId,
            epoch: epoch,
            leaseGeneration: leaseGeneration,
            expiresAt: expiresAt,
            revision: revision,
            sceneDigest: row[9],
            sourceDigest: row[10],
            buildId: row[11],
            frozen: row[12] == "1",
            closed: row[13] == "1"
        )
    }

    private func loadAndValidateLeaseLocked(
        projectId: String,
        sessionId: String,
        writerId: String,
        epoch: Int64,
        leaseGeneration: Int64,
        operationId: String,
        now: Int64,
        allowFrozen: Bool
    ) throws -> DesignLease {
        let lease = try loadSessionLocked(projectId: projectId, sessionId: sessionId)
        if lease.closed || lease.expiresAt <= now {
            throw DesignContractError.domain(
                code: .expiredLease,
                message: "Lease for session '\(sessionId)' is closed or expired.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        }
        if !allowFrozen && lease.frozen {
            throw DesignContractError.domain(
                code: .sessionFrozen,
                message: "Session '\(sessionId)' is frozen by an OUTCOME_UNKNOWN event; reconcile before writing.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        }
        guard lease.writerId == writerId else {
            throw DesignContractError.domain(
                code: .unauthorized,
                message: "Writer '\(writerId)' does not hold the lease for session '\(sessionId)'.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        }
        guard lease.epoch == epoch, lease.leaseGeneration == leaseGeneration else {
            throw DesignContractError.domain(
                code: .staleBase,
                message: "Stale lease identity (epoch \(epoch)/gen \(leaseGeneration)); current is epoch \(lease.epoch)/gen \(lease.leaseGeneration).",
                hint: "Call 'faber design status' to refresh lease metadata.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        }
        return lease
    }

    private func loadJobLocked(jobId: String) throws -> DesignJobSnapshot {
        let rows = try query(
            """
            SELECT job_id, project_id, operation_id, input_digest, state, deadline,
                   cancel_requested, effect, result_digest
              FROM design_jobs
             WHERE job_id = ?
            """,
            [jobId]
        )
        guard let row = rows.first else {
            throw DesignContractError.domain(
                code: .notFound,
                message: "Design job '\(jobId)' not found.",
                jobId: jobId
            )
        }
        guard let id = row[0],
              let projectId = row[1],
              let operationId = row[2],
              let inputDigest = row[3],
              let stateRaw = row[4],
              let state = DesignJobState(rawValue: stateRaw),
              let deadline = row[5].flatMap(Int64.init)
        else {
            throw Failure.corruptRecord
        }
        return DesignJobSnapshot(
            jobId: id,
            projectId: projectId,
            operationId: operationId,
            inputDigest: inputDigest,
            state: state,
            deadline: deadline,
            cancelRequested: row[6] == "1",
            effect: row[7],
            resultDigest: row[8]
        )
    }

    private func decodeEvidenceRow(_ row: [String?]) throws -> DesignEvidenceRecord {
        guard let id = row[0],
              let sessionId = row[1],
              let revision = row[2].flatMap(Int64.init),
              let kindRaw = row[3],
              let kind = DesignEvidenceKind(rawValue: kindRaw)
        else {
            throw Failure.corruptRecord
        }
        return try DesignEvidenceRecord(
            id: id,
            sessionId: sessionId,
            revision: revision,
            kind: kind,
            sceneDigest: row[4],
            sourceDigest: row[5],
            buildId: row[6],
            frameDigest: row[7],
            receiptDigest: row[8],
            verified: row[9] == "1"
        )
    }

    private func nextSequenceIDLocked(prefix: String, table: String, column: String) throws -> String {
        guard let row = try query("SELECT COALESCE(MAX(rowid), 0) FROM \(table)").first,
              let raw = row[0], var seq = Int64(raw)
        else {
            throw Failure.corruptRecord
        }
        repeat { seq += 1 }
        while try !query("SELECT 1 FROM \(table) WHERE \(column) = ?", ["\(prefix)-\(seq)"]).isEmpty
        return "\(prefix)-\(seq)"
    }
}

// MARK: - Non-Blocking Async Design Job Coordinator

/// Coordinates async design jobs outside the SQLite lock so short control requests
/// (`status`, `result`, `cancel`) never block behind a slow build or verification worker.
public final class DesignJobCoordinator: @unchecked Sendable {
    public typealias JobExecutor = @Sendable (_ jobId: String, _ request: DesignRequest, _ isCancelled: @Sendable () -> Bool) -> DesignJobState

    public let ledger: SQLiteLedger
    private let workerQueue = DispatchQueue(label: "com.lixiaolai.faber.design.jobs", qos: .userInitiated, attributes: .concurrent)

    public init(ledger: SQLiteLedger) {
        self.ledger = ledger
    }

    /// Persists job intent atomically before dispatching `executor` asynchronously.
    /// Returns immediately with `status: "accepted"`, `verified: false`, `exitCode: 0`, and `jobId`.
    public func submit(
        _ request: DesignRequest,
        deadlineMs: Int64 = DesignContract.defaultJobDeadlineMs,
        executor: @escaping JobExecutor
    ) throws -> DesignReceipt {
        let receipt = try ledger.enqueueDesignJob(request, deadlineMs: deadlineMs)
        guard receipt.status == "accepted", let jobId = receipt.jobId else {
            return receipt
        }
        let ledgerRef = self.ledger
        workerQueue.async {
            do {
                let shouldRun = try ledgerRef.beginDesignJobExecution(jobId: jobId)
                guard shouldRun else { return }
                let finalState = executor(jobId, request) {
                    (try? ledgerRef.isDesignJobCancelRequested(jobId: jobId)) ?? false
                }
                let terminal: DesignJobState = finalState.isTerminal ? finalState : .succeeded
                _ = try? ledgerRef.finishDesignJob(jobId: jobId, state: terminal)
            } catch {
                _ = try? ledgerRef.finishDesignJob(jobId: jobId, state: .outcomeUnknown, effect: "unknown")
            }
        }
        return receipt
    }
}
