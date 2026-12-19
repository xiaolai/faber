import FaberRust
import FaberProtocol
import FaberSpecRegistry
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

// MARK: - SQLite Design Invariant Report

public struct DesignInvariantReport: Equatable, Sendable {
    public let invalidVerifiedEvidenceIds: [String]
    public let duplicateOperationKeys: [String]
    public let orphanOrMismatchedOpIds: [String]
    public let invalidJobLinkOpIds: [String]

    public var isClean: Bool {
        faber_design_invariant_v1(!invalidVerifiedEvidenceIds.isEmpty, !duplicateOperationKeys.isEmpty,
                                  !orphanOrMismatchedOpIds.isEmpty, !invalidJobLinkOpIds.isEmpty)
    }
}

// MARK: - SQLiteLedger Design Extension (WI-002)

extension SQLiteLedger {
    private static func advance(_ base: Int64, by delta: Int64, counter: Bool = false) throws -> Int64 {
        let value = faber_design_advance_v1(base, delta)
        guard value > 0, !counter || value <= DesignContract.maxSafeCounter else {
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid design interval or counter overflow.")
        }
        return value
    }

    private static func sessionStatus(_ decision: UInt32) -> String {
        switch decision {
        case 0, 4: "active"
        case 1: "closed"
        case 2: "frozen"
        default: "expired"
        }
    }

    private static func checkSessionStatus(_ status: UInt32) throws {
        switch status {
        case 1: return
        case 6:
            throw DesignContractError.domain(code: .invalidInput, message: "Invalid design interval or counter overflow.")
        case 7:
            throw DesignContractError.domain(code: .invalidInput, message: "Multiple running sessions match this project and target.",
                                             hint: "Stop duplicate targets before opening a design session.")
        default: throw Failure.corruptRecord
        }
    }

    private func createSessionLocked(_ request: DesignRequest, project: String, operation: String, owner: String,
                                     writer: String, now: Int64, ttl: Int64, job: Bool) throws -> (String, Int64, String?) {
        let (status, row) = try db.service(job ? .jobSession : .openSession, [
            job ? nil : request.session, "\(FaberRuntimeProfile.current.sessionPrefix)ds-", project, request.targetId,
            owner, writer, String(ttl), request.sceneDigest, request.sourceDigest, request.buildId, String(now),
        ])
        if status == 4, let id = request.session {
            throw DesignContractError.domain(code: .busy, message: "Design session '\(id)' already exists.",
                                             operationId: operation, session: id)
        }
        try Self.checkSessionStatus(status)
        guard row.count == 3, let id = row[0], let expiry = row[1].flatMap(Int64.init) else { throw Failure.corruptRecord }
        return (id, expiry, row[2])
    }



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
            guard Self.readback(readBack, digest: digest) == 0 else {
                throw DesignContractError.domain(
                    code: .missingEvidence,
                    message: "Persisted frame artifact '\(digest)' failed readback verification.",
                    session: sessionId,
                    epoch: lease.epoch
                )
            }
            let capAt = capturedAt ?? now
            let expAt = try expiresAt ?? Self.advance(capAt, by: Self.defaultFrameFreshnessMs)
            try query(.saveFrameProvenance,
                [
                    digest, projectId, sessionId,
                    String(dims.width), String(dims.height),
                    String(capAt), String(expAt),
                ]
            )
            return digest
        }
    }

    /// Reconciles design leases and in-flight jobs on daemon restart (`beginBoot`).
    /// - Increments `epoch` on all open `design_sessions`, invalidating pre-restart write leases.
    /// - Marks `queued` jobs (provably never dispatched) as `cancelled_before_dispatch`.
    /// - Marks `running`/`cancelling`/`reconciling` jobs as `outcome_unknown` and freezes their sessions
    ///   so dependent writes cannot proceed until explicitly reconciled.
    public func reconcileDesignAfterRestart() throws {
        try transaction { try db.session(.reconcileDesign, now: nowMs()) }
    }

    // MARK: - Integrity Invariants (Plan lines 268-280)

    /// Executes the exact 4 integrity invariant queries from the Faber Local Design Plan.
    /// All 4 queries MUST return empty sets on a healthy ledger.
    public func verifyDesignInvariants() throws -> DesignInvariantReport {
        try transaction {
            let q1 = try query(.invalidVerifiedEvidence).compactMap { $0[0] }

            let q2 = try query(.duplicateOperations).compactMap { row -> String? in
                guard let p = row[0], let o = row[1] else { return nil }
                return "\(p):\(o)"
            }

            let q3 = try query(.orphanedOperations).compactMap { $0[0] }

            let q4 = try query(.mismatchedJobs).compactMap { $0[0] }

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
            let (sessionId, expiresAt, boundSession) = try createSessionLocked(
                request, project: projectId, operation: operationId, owner: ownerId, writer: writerId,
                now: now, ttl: ttlMs, job: false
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
            let (status, row) = try db.service(.renewLease, [
                sessionId, projectId, String(epoch), String(leaseGeneration), String(now), String(ttlMs),
            ])
            if status == 4 {
                throw DesignContractError.domain(
                    code: .staleBase,
                    message: "Lease generation changed concurrently; refresh status.",
                    operationId: operationId,
                    session: sessionId,
                    epoch: epoch
                )
            }
            try Self.checkSessionStatus(status)
            guard row.count == 2, let nextGeneration = row[0].flatMap(Int64.init),
                  let nextExpiresAt = row[1].flatMap(Int64.init) else { throw Failure.corruptRecord }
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
            try Self.checkSessionStatus(db.service(.closeSession, [String(now), sessionId, projectId]).status)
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
        try query(.registerLiveTarget,
                  [id, manifest.project.id, PureSwiftSHA256.hexDigest(of: data)])
    }

    private func uniqueLiveTargetLocked(project: String, target: String) throws -> String? {
        let (status, row) = try db.service(.liveTarget, [project, target])
        try Self.checkSessionStatus(status)
        return row.first ?? nil
    }

    private func boundTargetLocked(project: String, session: String) throws -> String? {
        let row = try query(.boundSession, [session, project]).first
        let running = row?[3] == "running"
        let digest = running ? row?[1].flatMap { path in
            (try? Data(contentsOf: URL(fileURLWithPath: path))).map { PureSwiftSHA256.hexDigest(of: $0) }
        } : nil
        switch faber_design_binding_v1(row != nil, running, digest != nil && digest == row?[2]) {
        case 0: return nil
        case 1:
            guard let id = row?[0] else { throw Failure.corruptRecord }
            return id
        default:
            throw DesignContractError.domain(code: .missingEvidence, message: "Bound target stopped or manifest changed.",
                                             hint: "Restart the target and open a new design session.")
        }
    }

    func designWorkloadSession(_ request: DesignRequest) throws -> String? {
        try lock.withLock {
            func route(matching: Bool) -> UInt32 {
                faber_design_workload_v1(request.projectId != nil, request.session != nil, request.op == .open,
                                         request.targetId != nil, matching)
            }
            switch route(matching: true) {
            case 0: return nil
            case 1:
                guard let project = request.projectId, let target = request.targetId else { throw Failure.corruptRecord }
                return try uniqueLiveTargetLocked(project: project, target: target)
            case 2:
                guard let project = request.projectId, let design = request.session else { throw Failure.corruptRecord }
                let lease = try loadSessionLocked(projectId: project, sessionId: design)
                guard route(matching: request.targetId == lease.targetId) == 2 else { return nil }
                return try boundTargetLocked(project: project, session: design)
            default: throw Failure.corruptRecord
            }
        }
    }

    private func checkCapture(_ request: DesignRequest, lease: DesignLease, bound: Bool) throws -> Bool {
        let decision = faber_design_capture_v1(lease.revision, request.baseRevision ?? lease.revision,
                                               request.targetId != nil, request.targetId == lease.targetId, bound,
                                               request.evidenceKind == .cold, request.receiptDigest != nil)
        switch decision {
        case 0: return false
        case 1: return true
        case 2:
            throw DesignContractError.domain(code: .staleBase,
                message: "Base revision \(request.baseRevision ?? lease.revision) does not match current session revision \(lease.revision).",
                hint: "Call 'faber design status' to refresh revision before retrying.",
                operationId: request.operationId, session: lease.session, epoch: lease.epoch)
        case 3:
            throw DesignContractError.domain(code: .invalidInput, message: "Target differs from the design session.")
        case 4:
            throw DesignContractError.domain(code: .invalidInput, message: "Live capture generates its own receipt and cannot prove a cold start.")
        default: throw Failure.corruptRecord
        }
    }

    /// Check authorization before touching a guest. Repeat it inside the evidence
    /// transaction because inspection may outlive the lease or a concurrent write.
    func designCaptureBinding(_ request: DesignRequest) throws -> String? {
        try lock.withLock {
            guard let project = request.projectId, let operation = request.operationId, let id = request.session,
                  let writer = request.writerId, let epoch = request.epoch, let generation = request.leaseGeneration,
                  request.baseRevision != nil else { return nil }
            let replayed = try lookupOperationLocked(projectId: project, operationId: operation,
                                                      requestDigest: request.normalizedRequestDigest()) != nil
            guard faber_design_capture_ready_v1(request.op == .capture && request.dryRun != true, replayed) else { return nil }
            let lease = try loadAndValidateLeaseLocked(projectId: project, sessionId: id, writerId: writer,
                epoch: epoch, leaseGeneration: generation, operationId: operation, now: nowMs(), allowFrozen: false)
            _ = try checkCapture(request, lease: lease, bound: false)
            let live = try boundTargetLocked(project: project, session: id)
            return try checkCapture(request, lease: lease, bound: live != nil) ? live : nil
        }
    }

    public struct LiveSnapshot: Sendable {
        let session: String
        let epoch: UInt64
        let ref: String
    }

    private static func readback(_ data: Data, digest: String, requested: String? = nil) -> UInt32 {
        let matches = PureSwiftSHA256.hexDigest(of: data) == digest
        return faber_design_readback_v1(matches, matches && validateDecodedImage(data) != nil,
                                        requested != nil, requested == digest)
    }

    private func liveFrameLocked(_ source: LiveSnapshot, project: String, design: String,
                                 store: ArtifactStore?, now: Int64) throws -> (id: String, data: Data, expiry: Int64) {
        guard let store, let bound = try boundTargetLocked(project: project, session: design),
              let row = try query(.designSnapshot, [source.session, String(source.epoch)]).first,
              let id = row[0], let treeHash = row[3], let frameHash = row[4],
              let expiry = row[5].flatMap(Int64.init),
              faber_design_live_v1(bound == source.session, row[1] == source.ref, expiry, now),
              let tree = try? store.read(treeHash),
              let observation = try? JSONDecoder().decode(InspectObservation.self, from: tree),
              let bytes = try? store.read(frameHash),
              faber_design_observed_v1(FaberObservationFacts(
                  tree: PureSwiftSHA256.hexDigest(of: tree) == treeHash,
                  gradable: observation.isGradable, session: observation.session == source.session,
                  epoch: observation.epoch == source.epoch, snapshot: observation.snapshot == source.ref,
                  revision: String(observation.revision) == row[2], platform: observation.platform.rawValue == row[6],
                  frame: PureSwiftSHA256.hexDigest(of: bytes) == frameHash)) else {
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

            _ = try checkCapture(request, lease: lease, bound: liveSnapshot != nil)
            let live = try liveSnapshot.map {
                try liveFrameLocked($0, project: projectId, design: sessionId, store: artifactStore, now: now)
            }
            let frameData = live?.data ?? frameData
            let frameExpiresAt = live?.expiry ?? frameExpiresAt
            if let frameExpiresAt, !faber_design_live_v1(true, true, frameExpiresAt, now) {
                throw DesignContractError.domain(
                    code: .missingEvidence,
                    message: "Captured frame expired before persistence.",
                    operationId: operationId,
                    session: sessionId,
                    epoch: lease.epoch
                )
            }

            let nextRevision = try Self.advance(baseRevision, by: 1, counter: true)
            let evidenceId = try db.nextID(table: "design_evidence", prefix: "ev-")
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
                let verification = Self.readback(readBack, digest: storedDigest, requested: request.frameDigest)
                if verification == 1 || verification == 2 {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Frame artifact digest or image decode mismatch on readback for '\(storedDigest)'.",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                if verification == 3, let requestedDigest = request.frameDigest {
                    throw DesignContractError.domain(
                        code: .invalidInput,
                        message: "Requested frameDigest '\(requestedDigest)' does not match stored artifact digest '\(storedDigest)'.",
                        operationId: operationId,
                        session: sessionId,
                        epoch: lease.epoch
                    )
                }
                guard verification == 0 else { throw Failure.corruptRecord }
                let expAt = try frameExpiresAt ?? Self.advance(now, by: Self.defaultFrameFreshnessMs)
                try query(.saveFrameProvenance,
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
                    let verification = Self.readback(readBack, digest: requestedDigest)
                    if verification == 1 {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "Frame artifact '\(requestedDigest)' failed digest verification on readback.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    guard verification == 0 else {
                        throw DesignContractError.domain(
                            code: .missingEvidence,
                            message: "Frame artifact '\(requestedDigest)' is not a valid decodable image (JSON receipts and truncated stubs are rejected).",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    // Verify session/project provenance and capture freshness for referenced frameDigest.
                    let provRows = try query(.frameProvenance,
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
                    let provenance = faber_design_provenance_v1(provProject == projectId, matching[1] == sessionId,
                                                                now, provExpiresAt, capturedAt)
                    guard provenance != 1 else {
                        throw DesignContractError.domain(
                            code: .unauthorized,
                            message: "Frame artifact '\(requestedDigest)' belongs to project '\(provProject)', not '\(projectId)'.",
                            operationId: operationId,
                            session: sessionId,
                            epoch: lease.epoch
                        )
                    }
                    guard provenance == 0 else {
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

            let stored = try db.service(.commitEvidence, [
                evidence.id, evidence.sessionId, String(evidence.revision), evidence.kind.rawValue,
                evidence.sceneDigest, evidence.sourceDigest, evidence.buildId, evidence.frameDigest,
                evidence.receiptDigest, evidence.verified ? "1" : "0", String(now),
                projectId, String(epoch), String(leaseGeneration), String(baseRevision), live?.id,
            ])
            if stored.status == 4 {
                throw DesignContractError.domain(
                    code: .staleBase,
                    message: "Concurrent revision update detected on session '\(sessionId)'.",
                    operationId: operationId,
                    session: sessionId,
                    epoch: lease.epoch
                )
            }

            try Self.checkSessionStatus(stored.status)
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
                return try annotateReplayValidityLocked(existing, projectId: projectId, now: nowMs())
            }
            let now = nowMs()
            let deadline = try Self.advance(now, by: deadlineMs)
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
                _ = try checkCapture(request, lease: loaded, bound: false)
                sessionId = explicitSession
                lease = loaded
            } else {
                // Create an internal logical run session for suite-level async jobs (e.g. web verify).
                let ownerId = request.ownerId ?? "agent"
                let writerId = request.writerId ?? "job-runner"
                let (id, expiresAt, _) = try createSessionLocked(
                    request, project: projectId, operation: operationId, owner: ownerId, writer: writerId,
                    now: now, ttl: deadlineMs, job: true
                )
                sessionId = id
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

            let jobId = try db.nextID(table: "design_jobs", prefix: "job-")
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

            let receiptJSON = try Self.json(acceptedReceipt)
            let receiptDigest = PureSwiftSHA256.hexDigest(of: Data(receiptJSON.utf8))
            try db.service(.acceptJob, [
                jobId, projectId, operationId, digest, String(deadline), String(now), sessionId, receiptDigest, receiptJSON,
            ])
            return acceptedReceipt
        }
    }

    /// Transitions a `queued` job to `running` after re-validating cancellation, job deadline,
    /// and the bound session's writer/epoch/leaseGeneration/revision/expiry inside the dispatch transaction.
    /// Returns `false` if the job was cancelled, expired, or invalidated before dispatch.
    public func beginDesignJobExecution(jobId: String) throws -> Bool {
        try transaction {
            // The host codec verifies payload shape and hashes the exact stored
            // bytes. Rust binds this digest to the job and its active write lease.
            let raw = try query(.jobReceipt, [jobId]).first?[0]
            let digest = raw.flatMap { text -> String? in
                let bytes = Data(text.utf8)
                guard (try? JSONDecoder().decode(DesignReceipt.self, from: bytes)) != nil else { return nil }
                return PureSwiftSHA256.hexDigest(of: bytes)
            }
            switch try db.service(.dispatch, [jobId, String(nowMs()), digest]).status {
            case 1: return true
            case 2: return false
            case 3: throw DesignContractError.domain(code: .notFound, message: "Design job '\(jobId)' not found.", jobId: jobId)
            default: throw Failure.corruptRecord
            }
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
            try db.service(.finish, [jobId, String(nowMs()), state.rawValue, effect, resultDigest])
            return try loadJobLocked(jobId: jobId)
        }
    }

    /// Marks an operation/session as `OUTCOME_UNKNOWN`, freezing dependent writes until reconciled.
    public func markDesignOutcomeUnknown(projectId: String, operationId: String) throws {
        try transaction {
            if try db.service(.unknown, [projectId, operationId, String(nowMs())]).status == 3 {
                throw DesignContractError.domain(
                    code: .notFound,
                    message: "Design operation '\(operationId)' not found for project '\(projectId)'.",
                    operationId: operationId
                )
            }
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
            let result = try db.service(.cancel, [jobId, String(now), projectId])
            guard result.status == 1, let sessionId = result.row.first ?? nil else { throw Failure.corruptRecord }
            let updatedJob = try loadJobLocked(jobId: jobId)
            let nextState = updatedJob.state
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
                let opRows = try query(.operationSession,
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
                    let rows = try query(.latestDesignSession,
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

                let jobRows = try query(.latestDesignJob,
                    [lease.session]
                )
                resolvedJob = try jobRows.first?[0].map { try loadJobLocked(jobId: $0) }
            }

            let projection = faber_design_projection_v1(lease.closed, lease.expiresAt, now, lease.frozen, true, true)
            let statusText = Self.sessionStatus(projection.status)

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
                expired: projection.expired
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
                let opRows = try query(.operationSession,
                    [job.projectId, job.operationId]
                )
                let sessionId = opRows.first?[0]
                let exitCode = faber_design_exit_v1(job.state.rawValue)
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
            let rows = try query(.operationStatus,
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
                let exitCode = faber_design_exit_v1(job.state.rawValue)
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
                guard Self.readback(bytes, digest: frameDigest) == 0 else {
                    throw DesignContractError.domain(
                        code: .missingEvidence,
                        message: "Frame artifact '\(frameDigest)' for evidence '\(record.id)' failed digest or image decode verification on readback.",
                        session: record.sessionId
                    )
                }
            }

            if let evidenceId = request.evidenceId {
                let rows = try query(.evidence,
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
            let rows = try query(.evidencePage,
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
            let rows = try query(.cancellationRequested, [jobId])
            return rows.first?[0] == "1"
        }
    }

    // MARK: - Private Locked Helpers

    private func lookupOperationLocked(
        projectId: String,
        operationId: String,
        requestDigest: String
    ) throws -> DesignReceipt? {
        let (status, row) = try db.service(.replay, [projectId, operationId, requestDigest])
        if status == 3 { return nil }
        guard row.count == 2, let sessionId = row[0] else { throw Failure.corruptRecord }
        if status == 4 {
            throw DesignContractError.domain(
                code: .idConflict,
                message: "Operation ID '\(operationId)' was already used with a different request payload.",
                hint: "Generate a fresh operationId for a new request.",
                operationId: operationId,
                session: sessionId
            )
        }
        if status == 5 {
            throw DesignContractError.domain(
                code: .outcomeUnknown,
                message: "Operation '\(operationId)' ended with OUTCOME_UNKNOWN; reconcile before retrying.",
                operationId: operationId,
                session: sessionId
            )
        }
        guard status == 1, let receiptJSON = row[1],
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
        try db.service(.recordOperation, [
            projectId, operationId, requestDigest, sessionId,
            phase, jobId, receiptDigest, receiptJSON, String(now)
        ])
    }

    private func loadSessionLocked(projectId: String?, sessionId: String) throws -> DesignLease {
        let rows = try query(.designLease,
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
        let decision = faber_design_writer_v1(lease.closed, lease.expiresAt, now, lease.frozen, allowFrozen,
                                              sameWriter, lease.epoch == epoch, lease.leaseGeneration == leaseGeneration)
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
        let rows = try query(.designJob,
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
        let path = db.path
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
        let projection = faber_design_projection_v1(lease.closed, lease.expiresAt, now, lease.frozen,
                                                    historical.epoch == lease.epoch,
                                                    historical.leaseGeneration == lease.leaseGeneration)
        let currentStatus = Self.sessionStatus(projection.status)
        let valid = projection.valid
        let validity = projection.status == 4 ? "active with a newer lease" : currentStatus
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
            expired: projection.expired,
            next: valid ? historical.next : [],
            code: historical.code,
            retry: historical.retry,
            message: valid ? historical.message : invalidMessage,
            hint: historical.hint
        )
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
        guard faber_design_schedule_v1(receipt.status == "accepted", receipt.replayed == true, receipt.jobId != nil),
              let jobId = receipt.jobId else {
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
