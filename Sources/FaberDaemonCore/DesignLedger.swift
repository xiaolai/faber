#if FABER_RUST_CORE
import FaberRust
#endif
import FaberProtocol
import FaberSpecRegistry
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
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
    static let designSchemaVersion = "2"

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
        CREATE TABLE IF NOT EXISTS design_live_targets (
            session_id TEXT PRIMARY KEY REFERENCES sessions(session_id),
            project_id TEXT NOT NULL, manifest_digest TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS design_live_bindings (
            design_id TEXT PRIMARY KEY REFERENCES design_sessions(id),
            live_id TEXT NOT NULL REFERENCES design_live_targets(session_id)
        );
        CREATE TABLE IF NOT EXISTS design_live_observations (
            evidence_id TEXT PRIMARY KEY REFERENCES design_evidence(id),
            snapshot_id INTEGER NOT NULL REFERENCES snapshots(snapshot_id)
        );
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
        CREATE TABLE IF NOT EXISTS design_frame_provenance (
            frame_digest TEXT NOT NULL,
            project_id TEXT NOT NULL,
            session_id TEXT NOT NULL REFERENCES design_sessions(id),
            width INTEGER NOT NULL CHECK (width > 0),
            height INTEGER NOT NULL CHECK (height > 0),
            captured_at INTEGER NOT NULL,
            expires_at INTEGER NOT NULL,
            PRIMARY KEY (frame_digest, session_id)
        );
        CREATE INDEX IF NOT EXISTS design_frame_provenance_digest ON design_frame_provenance(frame_digest);
        """

    public static let defaultFrameFreshnessMs: Int64 = 300_000

    /// Validates that `data` actually decodes as a real raster image with positive pixel dimensions.
    /// Rejects empty blobs, ASCII text, JSON receipts, and truncated 8-byte PNG signature stubs.
    public static func validateDecodedImage(_ data: Data) -> (width: Int, height: Int)? {
        guard !data.isEmpty else { return nil }
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0,
              image.height > 0
        else {
            return nil
        }
        return (image.width, image.height)
        #else
        return nil
        #endif
    }

    /// Persists a real decoded image frame into `ArtifactStore` and records its
    /// session/project provenance and capture freshness window in SQLite.
    @discardableResult
    public func registerDesignFrame(
        projectId: String,
        sessionId: String,
        frameData: Data,
        artifactStore: ArtifactStore? = nil,
        capturedAt: Int64? = nil,
        expiresAt: Int64? = nil
    ) throws -> String {
        guard let dims = Self.validateDecodedImage(frameData) else {
            throw DesignContractError.domain(
                code: .missingEvidence,
                message: "Frame artifact bytes failed real image decode (expected decodable image with width > 0 and height > 0).",
                session: sessionId
            )
        }
        return try transaction {
            let now = nowMs()
            let lease = try loadSessionLocked(projectId: projectId, sessionId: sessionId)
            guard !lease.closed else {
                throw DesignContractError.domain(
                    code: .expiredLease,
                    message: "Cannot register frame for closed design session '\(sessionId)'.",
                    session: sessionId,
                    epoch: lease.epoch
                )
            }
            guard let store = artifactStore ?? defaultArtifactStoreLocked() else {
                throw DesignContractError.domain(
                    code: .missingEvidence,
                    message: "ArtifactStore is unavailable; cannot persist real frame bytes.",
                    session: sessionId,
                    epoch: lease.epoch
                )
            }
            let digest = try store.put(frameData)
            let readBack = try store.read(digest)
            guard PureSwiftSHA256.hexDigest(of: readBack) == digest,
                  Self.validateDecodedImage(readBack) != nil
            else {
                throw DesignContractError.domain(
                    code: .missingEvidence,
                    message: "Persisted frame artifact '\(digest)' failed readback verification.",
                    session: sessionId,
                    epoch: lease.epoch
                )
            }
            let capAt = capturedAt ?? now
            let expAt = expiresAt ?? (capAt + Self.defaultFrameFreshnessMs)
            try query(
                """
                INSERT OR REPLACE INTO design_frame_provenance(
                    frame_digest, project_id, session_id, width, height, captured_at, expires_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    digest, projectId, sessionId,
                    String(dims.width), String(dims.height),
                    String(capAt), String(expAt),
                ]
            )
            return digest
        }
    }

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

    // MARK: - Zero-Mutation Dry-Run Preflight (Blocker 1)

    /// Pure preflight validation for `--dry-run` / `dryRun: true` that executes BEFORE opening
    /// or mutating SQLite. Guarantees zero side effects on tables, revisions, leases, or jobs.
    public static func preflightDryRun(
        _ request: DesignRequest,
        resourceBudget: DesignResourceBudgetMetadata? = nil
    ) throws -> DesignReceipt {
        try request.validateDryRun()
        switch request.op {
        case .describe:
            return DesignReceipt(
                op: .describe,
                status: "dry_run",
                verified: false,
                exitCode: 0,
                dryRun: true,
                resourceBudget: resourceBudget
            )
        case .open:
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
            return DesignReceipt(
                op: .open,
                status: "dry_run",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: request.session,
                projectId: projectId,
                targetId: request.targetId,
                ownerId: ownerId,
                writerId: writerId,
                dryRun: true,
                resourceBudget: resourceBudget
            )
        case .close:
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
            return DesignReceipt(
                op: .close,
                status: "dry_run",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                writerId: writerId,
                epoch: epoch,
                leaseGeneration: leaseGeneration,
                dryRun: true,
                resourceBudget: resourceBudget
            )
        case .capture:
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
            return DesignReceipt(
                op: .capture,
                status: "dry_run",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: sessionId,
                projectId: projectId,
                writerId: writerId,
                epoch: epoch,
                leaseGeneration: leaseGeneration,
                revision: baseRevision,
                dryRun: true,
                resourceBudget: resourceBudget
            )
        case .verify, .plan:
            guard let projectId = request.projectId,
                  let operationId = request.operationId
            else {
                throw DesignContractError.domain(
                    code: .invalidInput,
                    message: "\(request.op.rawValue) requires projectId and operationId."
                )
            }
            if request.session != nil {
                guard request.writerId != nil, request.epoch != nil, request.leaseGeneration != nil else {
                    throw DesignContractError.domain(
                        code: .invalidInput,
                        message: "\(request.op.rawValue) with explicit session requires writerId, epoch, and leaseGeneration."
                    )
                }
            }
            return DesignReceipt(
                op: request.op,
                status: "dry_run",
                verified: false,
                exitCode: 0,
                operationId: operationId,
                session: request.session,
                projectId: projectId,
                writerId: request.writerId,
                epoch: request.epoch,
                leaseGeneration: request.leaseGeneration,
                dryRun: true,
                resourceBudget: resourceBudget
            )
        default:
            let code: DesignFailureCode = request.op.isEnabled(in: .macDesignEnabled) ? .invalidInput : .unsupported
            throw DesignContractError.domain(
                code: code,
                message: "Operation '\(request.op.rawValue)' does not support --dry-run.",
                operationId: request.operationId,
                session: request.session,
                epoch: request.epoch
            )
        }
    }

    // MARK: - Session Lease Operations (open / renew / close)

    public func openDesignSession(_ request: DesignRequest) throws -> DesignReceipt {
        guard request.op == .open else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'open'.")
        }
        if request.dryRun == true {
            return try Self.preflightDryRun(request)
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
            let now = nowMs()
            if let existing = try lookupOperationLocked(projectId: projectId, operationId: operationId, requestDigest: digest) {
                return try annotateReplayValidityLocked(existing, projectId: projectId, now: now)
            }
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
                sessionId = try nextSequenceIDLocked(prefix: "\(FaberRuntimeProfile.current.sessionPrefix)ds", table: "design_sessions", column: "id")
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

            let boundSession = try request.targetId.flatMap { try uniqueLiveTargetLocked(project: projectId, target: $0) }
            if let id = boundSession {
                try query("INSERT INTO design_live_bindings(design_id, live_id) VALUES (?,?)", [sessionId, id])
            }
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
                next: boundSession == nil ? ["status", "renew", "close"] : ["capture", "status", "renew", "close"],
                hint: boundSession == nil
                    ? "No live target bound. Start the manifest target and open a new design session with its project id and --target."
                    : nil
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
        try request.validateDryRun()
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
                return try annotateReplayValidityLocked(existing, projectId: projectId, now: nowMs())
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
        if request.dryRun == true {
            return try Self.preflightDryRun(request)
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
                return try annotateReplayValidityLocked(existing, projectId: projectId, now: nowMs())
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

    // Pin the original manifest identity to a live session. Replacing a manifest
    // or restarting a target cannot transfer an existing design lease to another app.
    func recordDesignLiveTargetLocked(_ id: String, targetId: String, platform: FaberPlatform, path: String) throws {
        let url = URL(fileURLWithPath: path)
        guard let data = try? Data(contentsOf: url) else { return }
        let manifest: FaberManifest?
        if url.lastPathComponent == "faber.routes.json" {
            manifest = try? FaberManifest(legacyJSON: data)
        } else if let yaml = String(data: data, encoding: .utf8) {
            manifest = try? FaberManifest.parse(yaml: yaml)
        } else {
            return
        }
        guard let manifest, manifest.targets[targetId]?.platform == platform else { return }
        try query("INSERT INTO design_live_targets(session_id, project_id, manifest_digest) VALUES (?,?,?)",
                  [id, manifest.project.id, PureSwiftSHA256.hexDigest(of: data)])
    }

    private func uniqueLiveTargetLocked(project: String, target: String) throws -> String? {
        let matches = try query("""
            SELECT session_id FROM design_live_targets JOIN sessions USING(session_id)
            WHERE project_id=? AND target_id=? AND status='running' LIMIT 2
            """, [project, target])
        guard matches.count <= 1 else {
            throw DesignContractError.domain(code: .invalidInput, message: "Multiple running sessions match this project and target.",
                                             hint: "Stop duplicate targets before opening a design session.")
        }
        return matches.first?[0]
    }

    private func boundTargetLocked(project: String, session: String) throws -> String? {
        guard let row = try query("""
            SELECT s.session_id, s.manifest_path, t.manifest_digest, s.status
            FROM design_sessions d JOIN design_live_bindings b ON d.id=b.design_id
            JOIN design_live_targets t ON b.live_id=t.session_id AND d.project_id=t.project_id
            JOIN sessions s ON s.session_id=b.live_id AND d.target_id=s.target_id
            WHERE d.id=? AND d.project_id=?
            """, [session, project]).first else { return nil }
        guard let id = row[0], let path = row[1], row[3] == "running",
              let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)),
              PureSwiftSHA256.hexDigest(of: bytes) == row[2] else {
            throw DesignContractError.domain(code: .missingEvidence, message: "Bound target stopped or manifest changed.",
                                             hint: "Restart the target and open a new design session.")
        }
        return id
    }

    func designWorkloadSession(_ request: DesignRequest) throws -> String? {
        try lock.withLock {
            guard let project = request.projectId else { return nil }
            if let design = request.session, request.op != .open {
                let lease = try loadSessionLocked(projectId: project, sessionId: design)
                guard request.targetId == nil || request.targetId == lease.targetId else { return nil }
                return try boundTargetLocked(project: project, session: design)
            }
            guard let target = request.targetId else { return nil }
            return try uniqueLiveTargetLocked(project: project, target: target)
        }
    }

    /// Check authorization before touching a guest. Repeat it inside the evidence
    /// transaction because inspection may outlive the lease or a concurrent write.
    func designCaptureBinding(_ request: DesignRequest) throws -> String? {
        try lock.withLock {
            guard let project = request.projectId, let operation = request.operationId, let id = request.session,
                  let writer = request.writerId, let epoch = request.epoch, let generation = request.leaseGeneration,
                  let revision = request.baseRevision else { return nil }
            if try lookupOperationLocked(projectId: project, operationId: operation,
                                         requestDigest: request.normalizedRequestDigest()) != nil { return nil }
            let lease = try loadAndValidateLeaseLocked(projectId: project, sessionId: id, writerId: writer,
                epoch: epoch, leaseGeneration: generation, operationId: operation, now: nowMs(), allowFrozen: false)
            guard lease.revision == revision else {
                throw DesignContractError.domain(code: .staleBase, message: "Refresh the design revision before capturing.")
            }
            guard request.targetId == nil || request.targetId == lease.targetId else {
                throw DesignContractError.domain(code: .invalidInput, message: "Target differs from the design session.")
            }
            guard let live = try boundTargetLocked(project: project, session: id) else { return nil }
            guard request.evidenceKind != .cold, request.receiptDigest == nil else {
                throw DesignContractError.domain(code: .invalidInput, message: "Live capture generates its own receipt and cannot prove a cold start.")
            }
            return live
        }
    }

    public struct LiveSnapshot: Sendable {
        let session: String
        let epoch: UInt64
        let ref: String
    }

    private func liveFrameLocked(_ source: LiveSnapshot, project: String, design: String,
                                 store: ArtifactStore?, now: Int64) throws -> (id: String, data: Data, expiry: Int64) {
        guard let store, try boundTargetLocked(project: project, session: design) == source.session,
              let row = try query("""
                SELECT snapshot_id,snapshot_ref,revision,tree_json_sha256,clean_sha256,expires_at,platform
                FROM snapshots JOIN sessions USING(session_id,epoch)
                WHERE session_id=? AND epoch=? AND status='running' ORDER BY snapshot_id DESC LIMIT 1
                """, [source.session, String(source.epoch)]).first,
              let id = row[0], row[1] == source.ref, let treeHash = row[3], let frameHash = row[4],
              let expiry = row[5].flatMap(Int64.init), expiry > now,
              let tree = try? store.read(treeHash), PureSwiftSHA256.hexDigest(of: tree) == treeHash,
              let observation = try? JSONDecoder().decode(InspectObservation.self, from: tree),
              observation.isGradable, observation.session == source.session, observation.epoch == source.epoch,
              observation.snapshot == source.ref, String(observation.revision) == row[2],
              observation.platform.rawValue == row[6], let bytes = try? store.read(frameHash),
              PureSwiftSHA256.hexDigest(of: bytes) == frameHash else {
            throw DesignContractError.domain(code: .missingEvidence, message: "Live observation is stale, unstable or incomplete.",
                                             hint: "Retry capture without a frame digest to inspect again.")
        }
        return (id, bytes, expiry)
    }

    // MARK: - Optimistic Revision Capture & Immutable Evidence

    public func captureDesignEvidence(
        _ request: DesignRequest,
        frameData: Data? = nil,
        artifactStore: ArtifactStore? = nil,
        frameExpiresAt: Int64? = nil,
        allowSyntheticForTesting: Bool = false,
        verified: Bool = false,
        liveSnapshot: LiveSnapshot? = nil
    ) throws -> DesignReceipt {
        guard request.op == .capture else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'capture'.")
        }
        if request.dryRun == true {
            return try Self.preflightDryRun(request)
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
                return try annotateReplayValidityLocked(existing, projectId: projectId, now: nowMs())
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

            let live = try liveSnapshot.map {
                try liveFrameLocked($0, project: projectId, design: sessionId, store: artifactStore, now: now)
            }
            let frameData = live?.data ?? frameData
            let frameExpiresAt = live?.expiry ?? frameExpiresAt
            if let frameExpiresAt, frameExpiresAt <= now {
                throw DesignContractError.domain(
                    code: .missingEvidence,
                    message: "Captured frame expired before persistence.",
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
            let store = artifactStore ?? defaultArtifactStoreLocked()

            // Blocker 2: Production capture requires real decodable image bytes persisted in ArtifactStore,
            // re-verified on readback, and bound by session/project provenance + capture freshness.
            let frameDigest: String
            if let frameData {
                guard !frameData.isEmpty else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Captured frame payload is empty.",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                guard let dims = Self.validateDecodedImage(frameData) else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Captured frame payload failed real image decode (width > 0 and height > 0 required).",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                guard let store else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "ArtifactStore is unavailable; cannot persist real frame bytes.",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                let storedDigest = try store.put(frameData)
                let readBack: Data
                do {
                    readBack = try store.read(storedDigest)
                } catch {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Persisted frame artifact '\(storedDigest)' failed readback verification: \(error.localizedDescription)",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                let verifiedDigest = PureSwiftSHA256.hexDigest(of: readBack)
                guard verifiedDigest == storedDigest, Self.validateDecodedImage(readBack) != nil else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Frame artifact digest or image decode mismatch on readback for '\(storedDigest)'.",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                if let requestedDigest = request.frameDigest, requestedDigest != storedDigest {
                    throw DesignContractError.domain(
                        code: .invalidInput,
                        message: "Requested frameDigest '\(requestedDigest)' does not match stored artifact digest '\(storedDigest)'.",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                let expAt = frameExpiresAt ?? (now + Self.defaultFrameFreshnessMs)
                try query(
                    """
                    INSERT OR REPLACE INTO design_frame_provenance(
                        frame_digest, project_id, session_id, width, height, captured_at, expires_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        storedDigest, projectId, sessionId,
                        String(dims.width), String(dims.height),
                        String(now), String(expAt),
                    ]
                )
                frameDigest = storedDigest
            } else if let requestedDigest = request.frameDigest {
                if allowSyntheticForTesting {
                    frameDigest = requestedDigest
                } else {
                    guard let store else {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "ArtifactStore is unavailable; cannot verify frameDigest '\(requestedDigest)'.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    let readBack: Data
                    do {
                        readBack = try store.read(requestedDigest)
                    } catch {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "Frame artifact '\(requestedDigest)' is missing or corrupt in ArtifactStore.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    guard PureSwiftSHA256.hexDigest(of: readBack) == requestedDigest else {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "Frame artifact '\(requestedDigest)' failed digest verification on readback.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    guard Self.validateDecodedImage(readBack) != nil else {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "Frame artifact '\(requestedDigest)' is not a valid decodable image (JSON receipts and truncated stubs are rejected).",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    // Verify session/project provenance and capture freshness for referenced frameDigest.
                    let provRows = try query(
                        """
                        SELECT project_id, session_id, captured_at, expires_at
                          FROM design_frame_provenance
                         WHERE frame_digest = ?
                        """,
                        [requestedDigest]
                    )
                    guard !provRows.isEmpty else {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "Frame artifact '\(requestedDigest)' has no verified capture provenance for session '\(sessionId)'.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    guard let matching = provRows.first(where: { $0[1] == sessionId }) else {
                        let anySameProject = provRows.contains { $0[0] == projectId }
                        throw DesignContractError.domain(
                            code: anySameProject ? .missingEvidence : .unauthorized,
                            message: "Frame artifact '\(requestedDigest)' was captured for a different session/project and cannot be attached to session '\(sessionId)'.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    guard let provProject = matching[0],
                          let capturedAt = matching[2].flatMap(Int64.init),
                          let provExpiresAt = matching[3].flatMap(Int64.init)
                    else {
                        throw Failure.corruptRecord
                    }
                    guard provProject == projectId else {
                        throw DesignContractError.domain(
                            code: .unauthorized,
                            message: "Frame artifact '\(requestedDigest)' belongs to project '\(provProject)', not '\(projectId)'.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    guard provExpiresAt > now, capturedAt <= now + 5_000 else {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "Frame artifact '\(requestedDigest)' is stale or expired (expiresAt=\(provExpiresAt), now=\(now)).",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    frameDigest = requestedDigest
                }
            } else if allowSyntheticForTesting {
                let syntheticBytes = Data("\(sessionId):\(nextRevision):\(operationId)".utf8)
                if let store {
                    frameDigest = try store.put(syntheticBytes)
                } else {
                    frameDigest = PureSwiftSHA256.hexDigest(of: syntheticBytes)
                }
            } else {
                throw DesignContractError.domain(
                    code: .missingEvidence,
                    message: "Capture requires real frame bytes persisted in ArtifactStore (missing frame).",
                    hint: "Start a manifest target, then open a design session with its project id and --target.",
                    operationId: operationId,
                    session: sessionId,
                    epoch: lease.epoch
                )
            }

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

            if let live {
                try query("INSERT INTO design_live_observations(evidence_id,snapshot_id) VALUES (?,?)",
                          [evidenceId, live.id])
            }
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
        if request.dryRun == true {
            return try Self.preflightDryRun(request)
        }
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
                guard let writerId = request.writerId,
                      let epoch = request.epoch,
                      let leaseGeneration = request.leaseGeneration
                else {
                    throw DesignContractError.domain(
                        code: .invalidInput,
                        message: "Async job with explicit session requires writerId, epoch, and leaseGeneration.",
                        operationId: operationId,
                        session: explicitSession
                    )
                }
                let loaded = try loadAndValidateLeaseLocked(
                    projectId: projectId,
                    sessionId: explicitSession,
                    writerId: writerId,
                    epoch: epoch,
                    leaseGeneration: leaseGeneration,
                    operationId: operationId,
                    now: now,
                    allowFrozen: false
                )
                if let baseRevision = request.baseRevision, loaded.revision != baseRevision {
                    throw DesignContractError.domain(
                        code: .staleBase,
                        message: "Base revision \(baseRevision) does not match current session revision \(loaded.revision).",
                        hint: "Call 'faber design status' to refresh revision before retrying.",
                        operationId: operationId,
                        session: explicitSession,
                        epoch: loaded.epoch
                    )
                }
                sessionId = explicitSession
                lease = loaded
            } else {
                // Create an internal logical run session for suite-level async jobs (e.g. web verify).
                sessionId = try nextSequenceIDLocked(prefix: "\(FaberRuntimeProfile.current.sessionPrefix)ds", table: "design_sessions", column: "id")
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

    /// Transitions a `queued` job to `running` after re-validating cancellation, job deadline,
    /// and the bound session's writer/epoch/leaseGeneration/revision/expiry inside the dispatch transaction.
    /// Returns `false` if the job was cancelled, expired, or invalidated before dispatch.
    public func beginDesignJobExecution(jobId: String) throws -> Bool {
        try transaction {
            let now = nowMs()
            let nowStr = String(now)
            let rows = try query(
                """
                SELECT j.state, j.cancel_requested, j.project_id, j.operation_id, j.deadline,
                       o.session_id, o.receipt_json
                  FROM design_jobs j
                  JOIN design_ops o ON o.project_id = j.project_id AND o.operation_id = j.operation_id
                 WHERE j.job_id = ?
                """,
                [jobId]
            )
            guard let row = rows.first,
                  let rawState = row[0],
                  let state = DesignJobState(rawValue: rawState),
                  let projectId = row[2],
                  let deadline = row[4].flatMap(Int64.init),
                  let sessionId = row[5]
            else {
                throw DesignContractError.domain(code: .notFound, message: "Design job '\(jobId)' not found.", jobId: jobId)
            }
            if state != .queued || row[1] == "1" {
                if state == .queued && row[1] == "1" {
                    try query(
                        "UPDATE design_jobs SET state = 'cancelled_before_dispatch', updated_at = ? WHERE job_id = ?",
                        [nowStr, jobId]
                    )
                    try query(
                        "UPDATE design_ops SET phase = 'cancelled_before_dispatch', updated_at = ? WHERE job_id = ?",
                        [nowStr, jobId]
                    )
                }
                return false
            }

            func failBeforeDispatch(effect: String) throws -> Bool {
                try query(
                    "UPDATE design_jobs SET state = 'failed', effect = ?, updated_at = ? WHERE job_id = ? AND state = 'queued'",
                    [effect, nowStr, jobId]
                )
                try query(
                    "UPDATE design_ops SET phase = 'failed', updated_at = ? WHERE job_id = ?",
                    [nowStr, jobId]
                )
                return false
            }

            // Re-validate job deadline before dispatch.
            if deadline <= now {
                return try failBeforeDispatch(effect: "deadline_expired")
            }

            // Re-validate bound session lease, writer, epoch, leaseGeneration, and revision inside the dispatch transaction.
            let lease = try loadSessionLocked(projectId: projectId, sessionId: sessionId)
            if lease.closed || lease.expiresAt <= now {
                return try failBeforeDispatch(effect: "expired_lease")
            }
            if lease.frozen {
                return try failBeforeDispatch(effect: "session_frozen")
            }
            guard let receiptJSON = row[6],
                  let accepted = try? JSONDecoder().decode(DesignReceipt.self, from: Data(receiptJSON.utf8)),
                  let expectedWriter = accepted.writerId,
                  let expectedEpoch = accepted.epoch,
                  let expectedGen = accepted.leaseGeneration,
                  let expectedRev = accepted.revision
            else {
                return try failBeforeDispatch(effect: "corrupt_accepted_snapshot")
            }
            if expectedWriter != lease.writerId {
                return try failBeforeDispatch(effect: "unauthorized")
            }
            if expectedEpoch != lease.epoch {
                return try failBeforeDispatch(effect: "stale_base")
            }
            if expectedGen != lease.leaseGeneration {
                return try failBeforeDispatch(effect: "stale_base")
            }
            if expectedRev != lease.revision {
                return try failBeforeDispatch(effect: "stale_base")
            }

            try query(
                "UPDATE design_jobs SET state = 'running', updated_at = ? WHERE job_id = ? AND state = 'queued'",
                [nowStr, jobId]
            )
            try query(
                "UPDATE design_ops SET phase = 'running', updated_at = ? WHERE job_id = ?",
                [nowStr, jobId]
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
        try request.validateDryRun()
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
        try request.validateDryRun()
        if request.operationId != nil || request.targetOperationId != nil || request.evidenceId != nil {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "status does not accept operationId, targetOperationId, or evidenceId; query by jobId, session, or projectId."
            )
        }
        return try lock.withLock {
            let now = nowMs()
            let lease: DesignLease
            let resolvedJob: DesignJobSnapshot?

            if let jobId = request.jobId {
                let job = try loadJobLocked(jobId: jobId)
                if let requestedProjectId = request.projectId, job.projectId != requestedProjectId {
                    throw DesignContractError.domain(
                        code: .unauthorized,
                        message: "Job '\(jobId)' does not belong to project '\(requestedProjectId)'.",
                        jobId: jobId
                    )
                }
                let opRows = try query(
                    "SELECT session_id FROM design_ops WHERE project_id = ? AND operation_id = ?",
                    [job.projectId, job.operationId]
                )
                guard let jobSessionId = opRows.first?[0] else {
                    throw Failure.corruptRecord
                }
                if let requestedSession = request.session, requestedSession != jobSessionId {
                    throw DesignContractError.domain(
                        code: .invalidInput,
                        message: "Ambiguous status query: job '\(jobId)' belongs to session '\(jobSessionId)', not '\(requestedSession)'.",
                        session: requestedSession,
                        jobId: jobId
                    )
                }
                lease = try loadSessionLocked(projectId: job.projectId, sessionId: jobSessionId)
                resolvedJob = job
            } else {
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
                        message: "status requires jobId, session, or projectId."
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
                resolvedJob = try jobRows.first?[0].map { try loadJobLocked(jobId: $0) }
            }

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
                jobId: resolvedJob?.jobId,
                job: resolvedJob,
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
                return try annotateReplayValidityLocked(
                    stored,
                    projectId: projectId,
                    now: nowMs(),
                    markReplayed: false
                )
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

    public func designEvidence(
        _ request: DesignRequest,
        artifactStore: ArtifactStore? = nil,
        verifyArtifacts: Bool = true
    ) throws -> DesignReceipt {
        guard request.op == .evidence else {
            throw DesignContractError.domain(code: .invalidInput, message: "Expected op 'evidence'.")
        }
        try request.validateDryRun()
        return try lock.withLock {
            let store = verifyArtifacts ? (artifactStore ?? defaultArtifactStoreLocked()) : nil

            func verifyFrameArtifact(_ record: DesignEvidenceRecord) throws {
                guard let store, let frameDigest = record.frameDigest else { return }
                let bytes: Data
                do {
                    bytes = try store.read(frameDigest)
                } catch {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Frame artifact '\(frameDigest)' for evidence '\(record.id)' is missing or corrupt in ArtifactStore.",
                        session: record.sessionId
                    )
                }
                guard PureSwiftSHA256.hexDigest(of: bytes) == frameDigest,
                      Self.validateDecodedImage(bytes) != nil
                else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Frame artifact '\(frameDigest)' for evidence '\(record.id)' failed digest or image decode verification on readback.",
                        session: record.sessionId
                    )
                }
            }

            if let evidenceId = request.evidenceId {
                let rows = try query(
                    """
                    SELECT e.id, e.session_id, e.revision, e.kind, e.scene_digest, e.source_digest,
                           e.build_id, e.frame_digest, e.receipt_digest, e.verified, s.project_id
                      FROM design_evidence e
                      JOIN design_sessions s ON s.id = e.session_id
                     WHERE e.id = ?
                    """,
                    [evidenceId]
                )
                guard let row = rows.first, let authoritativeProjectId = row[10] else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Design evidence '\(evidenceId)' not found."
                    )
                }
                let record = try decodeEvidenceRow(row)
                if let requestedProjectId = request.projectId, requestedProjectId != authoritativeProjectId {
                    throw DesignContractError.domain(
                        code: .unauthorized,
                        message: "Design evidence '\(evidenceId)' does not belong to project '\(requestedProjectId)'.",
                        session: record.sessionId
                    )
                }
                if let requestedSession = request.session, requestedSession != record.sessionId {
                    throw DesignContractError.domain(
                        code: .unauthorized,
                        message: "Design evidence '\(evidenceId)' does not belong to session '\(requestedSession)'.",
                        session: requestedSession
                    )
                }
                try verifyFrameArtifact(record)
                return DesignReceipt(
                    op: .evidence,
                    status: "ok",
                    verified: record.verified,
                    exitCode: 0,
                    session: record.sessionId,
                    projectId: authoritativeProjectId,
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
            // Enforce authoritative session ownership & projectId isolation before returning items.
            let lease = try loadSessionLocked(projectId: request.projectId, sessionId: sessionId)
            let limit = request.limit ?? 50
            let offset = request.offset ?? 0
            let rows = try query(
                """
                SELECT e.id, e.session_id, e.revision, e.kind, e.scene_digest, e.source_digest,
                       e.build_id, e.frame_digest, e.receipt_digest, e.verified
                  FROM design_evidence e
                  JOIN design_sessions s ON s.id = e.session_id
                 WHERE e.session_id = ? AND s.project_id = ?
                 ORDER BY e.revision ASC, e.rowid ASC
                 LIMIT ? OFFSET ?
                """,
                [lease.session, lease.projectId, String(limit), String(offset)]
            )
            let items = try rows.map(decodeEvidenceRow)
            for item in items {
                try verifyFrameArtifact(item)
            }
            return DesignReceipt(
                op: .evidence,
                status: "ok",
                verified: false,
                exitCode: 0,
                session: lease.session,
                projectId: lease.projectId,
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
        let sameWriter = lease.writerId == writerId
        let identity = lease.epoch == epoch && lease.leaseGeneration == leaseGeneration
        let expired = lease.expiresAt <= now
        let decision: UInt32
        #if FABER_RUST_CORE
        decision = faber_design_write_v1(lease.closed, expired, lease.frozen, allowFrozen, sameWriter, identity)
        #else
        if lease.closed || expired { decision = 1 }
        else if lease.frozen && !allowFrozen { decision = 2 }
        else if !sameWriter { decision = 3 }
        else if !identity { decision = 4 }
        else { decision = 0 }
        #endif
        switch decision {
        case 0: return lease
        case 1:
            throw DesignContractError.domain(
                code: .expiredLease,
                message: "Lease for session '\(sessionId)' is closed or expired.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        case 2:
            throw DesignContractError.domain(
                code: .sessionFrozen,
                message: "Session '\(sessionId)' is frozen by an OUTCOME_UNKNOWN event; reconcile before writing.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        case 3:
            throw DesignContractError.domain(
                code: .unauthorized,
                message: "Writer '\(writerId)' does not hold the lease for session '\(sessionId)'.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        default:
            throw DesignContractError.domain(
                code: .staleBase,
                message: "Stale lease identity (epoch \(epoch)/gen \(leaseGeneration)); current is epoch \(lease.epoch)/gen \(lease.leaseGeneration).",
                hint: "Call 'faber design status' to refresh lease metadata.",
                operationId: operationId,
                session: sessionId,
                epoch: lease.epoch
            )
        }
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

    private func defaultArtifactStoreLocked() -> ArtifactStore? {
        guard let cPath = sqlite3_db_filename(db, "main") else { return nil }
        let path = String(cString: cPath)
        guard !path.isEmpty else { return nil }
        let dbURL = URL(fileURLWithPath: path)
        let root = dbURL.deletingLastPathComponent().deletingLastPathComponent()
        return ArtifactStore(root: root.appendingPathComponent("artifacts/sha256", isDirectory: true))
    }

    private func annotateReplayValidityLocked(
        _ historical: DesignReceipt,
        projectId: String,
        now: Int64,
        markReplayed: Bool = true
    ) throws -> DesignReceipt {
        guard let sessionId = historical.session else {
            return historical
        }
        let lease = try loadSessionLocked(projectId: projectId, sessionId: sessionId)
        let isExpired = lease.closed || lease.expiresAt <= now
        let generationMatches = historical.epoch == lease.epoch && historical.leaseGeneration == lease.leaseGeneration
        let decision: UInt32
        #if FABER_RUST_CORE
        decision = faber_design_replay_v1(lease.closed, lease.expiresAt <= now, lease.frozen, generationMatches)
        #else
        if lease.closed { decision = 1 }
        else if lease.frozen { decision = 2 }
        else if isExpired { decision = 3 }
        else if !generationMatches { decision = 4 }
        else { decision = 0 }
        #endif
        let currentStatus: String
        switch decision {
        case 0, 4: currentStatus = "active"
        case 1: currentStatus = "closed"
        case 2: currentStatus = "frozen"
        default: currentStatus = "expired"
        }
        let valid = decision == 0
        let validity = decision == 4 ? "active with a newer lease" : currentStatus
        let invalidMessage = markReplayed
            ? "Replayed historical \(historical.op.rawValue) receipt; session '\(sessionId)' is currently \(validity)."
            : "Historical \(historical.op.rawValue) receipt; session '\(sessionId)' is currently \(validity)."
        return DesignReceipt(
            version: historical.version,
            op: historical.op,
            status: historical.status,
            verified: historical.verified,
            exitCode: historical.exitCode,
            operationId: historical.operationId,
            session: historical.session,
            projectId: lease.projectId,
            targetId: historical.targetId,
            ownerId: historical.ownerId,
            writerId: historical.writerId,
            epoch: historical.epoch,
            leaseGeneration: historical.leaseGeneration,
            expiresAt: historical.expiresAt,
            revision: historical.revision,
            jobId: historical.jobId,
            job: historical.job,
            evidence: historical.evidence,
            evidenceItems: historical.evidenceItems,
            operations: historical.operations,
            profile: historical.profile,
            supportedMCPProtocolVersions: historical.supportedMCPProtocolVersions,
            webSuite: historical.webSuite,
            dryRun: historical.dryRun,
            resourceBudget: historical.resourceBudget,
            replayed: markReplayed ? true : historical.replayed,
            currentSessionStatus: currentStatus,
            sessionValid: valid,
            frozen: lease.frozen,
            expired: isExpired,
            next: valid ? historical.next : [],
            code: historical.code,
            retry: historical.retry,
            message: valid ? historical.message : invalidMessage,
            hint: historical.hint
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
    private let workerQueue = DispatchQueue(label: "review.faber.design.jobs", qos: .userInitiated, attributes: .concurrent)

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
                if finalState.isTerminal {
                    _ = try? ledgerRef.finishDesignJob(jobId: jobId, state: finalState)
                } else {
                    _ = try? ledgerRef.finishDesignJob(
                        jobId: jobId,
                        state: .outcomeUnknown,
                        effect: "non_terminal_executor_return:\(finalState.rawValue)"
                    )
                }
            } catch {
                _ = try? ledgerRef.finishDesignJob(jobId: jobId, state: .outcomeUnknown, effect: "unknown")
            }
        }
        return receipt
    }
}
