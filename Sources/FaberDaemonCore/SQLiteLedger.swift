import FaberProtocol
import FaberRuntime
import Foundation
import SQLite3

/// Single connection per instance. All access is serialized by the lock. SQLite
/// write transactions also serialize reservations across independent connections.
public final class SQLiteLedger: @unchecked Sendable {
    // Presence expires on daemon restart. Access only under the ledger transaction lock.
    var reviewActivity: [String: ContinuousClock.Instant] = [:]
    public struct Session: Codable, Equatable, Sendable {
        public let session: String
        public let targetId: String
        public let platform: FaberPlatform
        public let device, posture: String?
        public let captureKind: CaptureKind
        public let epoch: UInt64
        public let status: String
        public let manifestPath: String?
        public var ramReservedBytes: UInt64 = 0
        public var diskReservedBytes: UInt64 = 0
    }

    public enum Failure: Error {
        case sqlite(String)
        case invalidSession
        case corruptRecord
    }

    let db: OpaquePointer
    let lock = NSLock()
    let nowMs: @Sendable () -> Int64

    public init(url: URL, nowMs: @escaping @Sendable () -> Int64 = {
        Int64(Date.now.timeIntervalSince1970 * 1_000)
    }) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // macOS temporary directories may be rooted at the /var symlink.
        // Resolve the parent but never follow a symlink in place of the database.
        guard let parent = realpath(directory.path, nil) else { throw Failure.sqlite("Invalid ledger directory") }
        defer { free(parent) }
        let file = String(cString: parent) + "/" + url.lastPathComponent
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        let result = sqlite3_open_v2(file, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure.sqlite("Could not open the daemon ledger")
        }
        self.db = handle
        self.nowMs = nowMs
        sqlite3_busy_timeout(db, 5_000)
        guard try query("PRAGMA journal_mode=WAL").first?.first == "wal" else {
            throw Failure.sqlite("The daemon ledger requires WAL")
        }
        try query("PRAGMA synchronous=NORMAL")
        try query("PRAGMA foreign_keys=ON")
        try transaction {
            guard sqlite3_exec(db, Self.schema, nil, nil, nil) == SQLITE_OK else { throw sqliteError }
            try migrateDesignSchemaLocked()
            #if !FABER_APP_STORE
            try migrateReviewSchemaLocked()
            #endif
        }
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    public func startSession(targetId: String, platform: FaberPlatform, device: String? = nil,
                             posture: String? = nil, captureKind: CaptureKind = .sampledPreview,
                             sessionId: String? = nil, manifestPath: String? = nil,
                             ramReservedBytes: UInt64 = 0, diskReservedBytes: UInt64 = 0,
                             unverified: Bool = false) throws -> Session {
        guard !targetId.isEmpty, sessionId?.isEmpty != true else { throw Failure.invalidSession }
        return try transaction {
            let id: String
            if let sessionId {
                id = sessionId
            } else {
                guard let row = try query("SELECT COALESCE(MAX(rowid),0) FROM sessions").first,
                      let raw = row[0], var sequence = UInt64(raw) else { throw Failure.corruptRecord }
                let sessionPrefix = FaberRuntimeProfile.current.sessionPrefix
                repeat { sequence += 1 }
                while try !query("SELECT 1 FROM sessions WHERE session_id=?", ["\(sessionPrefix)s\(sequence)"]).isEmpty
                id = "\(sessionPrefix)s\(sequence)"
            }
            let now = String(nowMs())
            let status = unverified ? "unverified" : "running"
            try query("""
                INSERT INTO sessions(session_id,target_id,platform,device,posture,status,capture_kind,epoch,
                                     created_at,updated_at,manifest_path,ram_reserved_bytes,disk_reserved_bytes)
                VALUES (?,?,?,?,?,?,?,1,?,?,?,?,?)
                """, [id, targetId, platform.rawValue, device, posture, status, captureKind.rawValue, now, now, manifestPath,
                      String(ramReservedBytes), String(diskReservedBytes)])
            if let manifestPath {
                try recordDesignLiveTargetLocked(id, targetId: targetId, platform: platform, path: manifestPath)
            }
            return Session(session: id, targetId: targetId, platform: platform, device: device, posture: posture,
                           captureKind: captureKind, epoch: 1, status: status, manifestPath: manifestPath,
                           ramReservedBytes: ramReservedBytes, diskReservedBytes: diskReservedBytes)
        }
    }

    public func sessions(targetId: String? = nil, platform: FaberPlatform? = nil,
                         includeSuspended: Bool = false) throws -> [Session] {
        try lock.withLock {
            let rows = try query("""
                SELECT session_id,target_id,platform,device,posture,capture_kind,epoch,status,manifest_path,
                       ram_reserved_bytes,disk_reserved_bytes FROM sessions
                WHERE (status='running' OR (?3='1' AND status IN ('suspended','paused','unverified')))
                  AND (?1 IS NULL OR target_id=?1) AND (?2 IS NULL OR platform=?2)
                ORDER BY rowid
                """, [targetId, platform?.rawValue, includeSuspended ? "1" : "0"])
            return try rows.map { row in
                guard let id = row[0], let targetId = row[1], let platform = row[2].flatMap(FaberPlatform.init),
                      let kind = row[5].flatMap(CaptureKind.init), let epoch = row[6].flatMap(UInt64.init),
                      let status = row[7], let ram = row[9].flatMap(UInt64.init),
                      let disk = row[10].flatMap(UInt64.init) else { throw Failure.corruptRecord }
                return Session(session: id, targetId: targetId, platform: platform, device: row[3], posture: row[4],
                               captureKind: kind, epoch: epoch, status: status, manifestPath: row[8],
                               ramReservedBytes: ram, diskReservedBytes: disk)
            }
        }
    }

    /// The daemon has just acquired both sockets. Keep durable identities and
    /// action outcomes, but never dispatch a new action using pre-boot refs.
    func beginBoot() throws {
        try transaction {
            _ = try query("UPDATE sessions SET epoch=epoch+1,updated_at=? WHERE status='running'",
                          [String(nowMs())])
            try reconcileDesignAfterBootLocked()
        }
    }

    /// Persist the original charge separately. A suspended guest consumes no
    /// RAM, but must reacquire the same amount before the driver may resume.
    func suspendedRAM(_ id: String) throws -> UInt64 {
        try lock.withLock {
            guard let row = try query("SELECT ram_bytes FROM suspended_guests WHERE session_id=?", [id]).first,
                  let ram = row[0].flatMap(UInt64.init) else { throw Failure.corruptRecord }
            return ram
        }
    }

    func confirmSuspension(_ id: String) throws {
        try transaction {
            try query("""
                INSERT INTO suspended_guests(session_id,ram_bytes)
                SELECT session_id,ram_reserved_bytes FROM sessions WHERE session_id=? AND status='running'
                """, [id])
            try query("""
                UPDATE sessions SET status='suspended',ram_reserved_bytes=0,updated_at=?
                WHERE session_id=? AND status='running'
                """, [String(nowMs()), id])
            guard sqlite3_changes(db) == 1 else { throw Failure.invalidSession }
        }
    }

    /// Journal a charged but non-interactive state *before* dispatch. If the
    /// daemon crashes during launch, restart must not refund a live process.
    func beginResume(_ id: String) throws {
        try lock.withLock {
            try query("""
                UPDATE sessions SET status='unverified',epoch=epoch+1,updated_at=?,
                    ram_reserved_bytes=(SELECT ram_bytes FROM suspended_guests WHERE session_id=?)
                WHERE session_id=? AND status='suspended'
                """, [String(nowMs()), id, id])
            guard sqlite3_changes(db) == 1 else { throw Failure.invalidSession }
        }
    }

    func finishResume(_ id: String, running: Bool) throws {
        try transaction {
            try query("""
                UPDATE sessions SET status=?,updated_at=?,ram_reserved_bytes=CASE WHEN ?='1' THEN ram_reserved_bytes ELSE 0 END
                WHERE session_id=? AND status='unverified'
                """, [running ? "running" : "suspended", String(nowMs()), running ? "1" : "0", id])
            guard sqlite3_changes(db) == 1 else { throw Failure.invalidSession }
            if running { try query("DELETE FROM suspended_guests WHERE session_id=?", [id]) }
        }
    }

    public func stopSession(_ session: String) throws {
        try transaction {
            try query("""
                UPDATE sessions SET status='stopped',updated_at=?,ram_reserved_bytes=0,disk_reserved_bytes=0,pid=NULL
                WHERE session_id=? AND status IN ('running','suspended','paused','unverified')
                """, [String(nowMs()), session])
            guard sqlite3_changes(db) == 1 else { throw Failure.invalidSession }
            try query("DELETE FROM suspended_guests WHERE session_id=?", [session])
        }
    }

    @discardableResult
    public func advanceEpoch(_ session: String) throws -> UInt64 {
        try lock.withLock {
            let rows = try query("""
                UPDATE sessions SET epoch=epoch+1,updated_at=?
                WHERE session_id=? AND status='running' RETURNING epoch
                """, [String(nowMs()), session])
            guard let row = rows.first, let epoch = row[0].flatMap(UInt64.init) else { throw Failure.invalidSession }
            return epoch
        }
    }

    func setPosture(_ posture: FaberPosture, session: String) throws {
        try lock.withLock {
            try query("UPDATE sessions SET posture=?,updated_at=? WHERE session_id=? AND status='running'",
                      [posture.rawValue, String(nowMs()), session])
            guard sqlite3_changes(db) == 1 else { throw Failure.invalidSession }
        }
    }

    func recordCaptureKind(_ kind: CaptureKind, session: Session) throws {
        guard kind != session.captureKind else { return }
        try lock.withLock {
            try query("""
                UPDATE sessions SET capture_kind=? WHERE session_id=? AND epoch=? AND status='running'
                """, [kind.rawValue, session.session, String(session.epoch)])
            guard sqlite3_changes(db) == 1 else { throw Self.stale() }
        }
    }

    public func saveSnapshot(_ observation: InspectObservation, cleanSHA256: String? = nil,
                             somSHA256: String? = nil, treeSHA256: String? = nil) throws {
        try lock.withLock {
            let now = nowMs()
            guard let duration = Int64(exactly: observation.expiresInMs),
                  now <= Int64.max - duration else { throw Failure.corruptRecord }
            try query("""
                INSERT INTO snapshots(snapshot_ref,session_id,epoch,revision,route_observed,clean_sha256,som_sha256,
                                      tree_json_sha256,consistency,skew_bound_ms,created_at,expires_at)
                SELECT ?,session_id,epoch,?,?,?,?,?,?,?,?,? FROM sessions
                WHERE session_id=? AND platform=? AND epoch=? AND status='running'
                """, [observation.snapshot, String(observation.revision), observation.routeObserved, cleanSHA256,
                      somSHA256, treeSHA256, observation.consistency.rawValue, observation.skewBoundMs.map(String.init),
                      String(now), String(now + duration), observation.session, observation.platform.rawValue,
                      String(observation.epoch)])
            guard sqlite3_changes(db) == 1 else { throw Self.stale() }
        }
    }

    /// A manual interaction invalidates outstanding automation references,
    /// even when the transport loses the acknowledgement.
    func expireSnapshots(for session: Session) throws {
        _ = try lock.withLock {
            try query("UPDATE snapshots SET expires_at=0 WHERE session_id=? AND epoch=? AND expires_at>0",
                      [session.session, String(session.epoch)])
        }
    }

    public func latestSnapshot(session: String) throws -> String? {
        try lock.withLock { try currentSnapshot(session)?.ref }
    }

    public func snapshotTreeSHA256(session: String, snapshot: String) throws -> String? {
        try snapshotHashes(session: session, snapshot: snapshot)?.tree
    }

    public func snapshotCleanSHA256(session: String, snapshot: String) throws -> String? {
        try snapshotHashes(session: session, snapshot: snapshot)?.clean
    }

    // A ref may be reused after navigation. Resolve both artifact IDs from
    // one SQLite read snapshot so a concurrent epoch change can't mix frames.
    func snapshotHashes(session: String, snapshot: String) throws -> (tree: String?, clean: String?)? {
        try lock.withLock {
            let rows = try query("""
                SELECT tree_json_sha256,clean_sha256 FROM snapshots JOIN sessions USING(session_id,epoch)
                WHERE session_id=? AND snapshot_ref=? AND status='running'
                """, [session, snapshot])
            return rows.first.map { ($0[0], $0[1]) }
        }
    }

    private func currentSnapshot(_ session: String) throws -> (id: String, ref: String, epoch: UInt64)? {
        // Test expiry after selecting the most recent snapshot. An older ref
        // must never become valid again when a newer, shorter-lived one expires.
        let rows = try query("""
            SELECT snapshot_id,snapshot_ref,epoch,expires_at FROM snapshots JOIN sessions USING(session_id,epoch)
            WHERE session_id=? AND status='running' ORDER BY snapshot_id DESC LIMIT 1
            """, [session])
        guard let row = rows.first else { return nil }
        guard let id = row[0], let ref = row[1], let epoch = row[2].flatMap(UInt64.init),
              let expiry = row[3].flatMap(Int64.init) else { throw Failure.corruptRecord }
        return expiry > nowMs() ? (id, ref, epoch) : nil
    }

    /// Reserve the action *before* handing input to the driver. If the daemon
    /// disappears after this commit, the only safe answer is OUTCOME_UNKNOWN.
    /// Never hold a database lock while waiting for the driver.
    public func performAction(_ request: ActRequest, dispatch: () throws -> ActReceipt) throws -> ActReceipt {
        let unknown = AgentFailure(code: .outcomeUnknown, message: "No confirmed outcome for this action ID.",
                                   actionId: request.actionId)
        // Compare canonical requests without persisting keystrokes or text fields.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let fingerprint = ArtifactStore.sha256(try encoder.encode(request))
        let summary = try Self.json(["op": request.action.op.rawValue, "sha256": fingerprint])
        func matches(_ receipt: ActReceipt) -> Bool {
            receipt.session == request.session && receipt.actionId == request.actionId &&
            receipt.snapshot == request.snapshot && receipt.epoch == request.epoch
        }
        let cached: ActReceipt? = try transaction {
            if let row = try query("SELECT request_json,dispatch_state,effect_state,settle_state,result_json FROM actions WHERE action_id=?",
                                   [request.actionId]).first {
                guard row[0] == summary else { throw unknown }
                if row[1] == "notSent", row[2] == "unverified", row[4] == nil { throw Self.stale(request.actionId) }
                // A damaged or mismatched receipt does not authorize a replay or
                // establish a successful outcome for this request.
                guard let result = row[4],
                      let receipt = try? JSONDecoder().decode(ActReceipt.self, from: Data(result.utf8)),
                      matches(receipt), receipt.dispatch.rawValue == row[1],
                      receipt.effect.rawValue == row[2], receipt.settle.rawValue == row[3] else { throw unknown }
                return receipt
            }
            guard let snapshot = try currentSnapshot(request.session),
                  snapshot.ref == request.snapshot, snapshot.epoch == request.epoch else {
                throw Self.stale(request.actionId)
            }
            try query("""
                INSERT INTO actions(action_id,session_id,epoch,snapshot_id,request_json,dispatch_state,effect_state,created_at)
                VALUES (?,?,?,?,?,'unknown','unknown',?)
                """, [request.actionId, request.session, String(request.epoch), snapshot.id, summary, String(nowMs())])
            return nil
        }
        if let cached { return cached }

        let receipt: ActReceipt
        do {
            receipt = try dispatch()
        } catch let failure as AgentFailure where failure.code == .staleRef {
            try lock.withLock {
                _ = try query("UPDATE actions SET dispatch_state='notSent',effect_state='unverified' WHERE action_id=?",
                          [request.actionId])
            }
            throw failure
        } catch {
            throw unknown
        }
        guard matches(receipt) else { throw unknown }
        do {
            // Observations may echo sensitive form values. Keep only the action
            // acknowledgement on disk. A new inspect supplies fresh page data.
            let compact = try ActReceipt(session: receipt.session, epoch: receipt.epoch, snapshot: receipt.snapshot,
                                         actionId: receipt.actionId, dispatch: receipt.dispatch, effect: receipt.effect,
                                         settle: receipt.settle, routeObserved: request.action.op == .type ? nil : receipt.routeObserved)
            try lock.withLock {
                try query("""
                    UPDATE actions SET dispatch_state=?,effect_state=?,settle_state=?,result_json=? WHERE action_id=?
                    """, [receipt.dispatch.rawValue, receipt.effect.rawValue, receipt.settle.rawValue,
                          try Self.json(compact), request.actionId])
                guard sqlite3_changes(db) == 1 else { throw unknown }
            }
        } catch {
            throw unknown
        }
        return receipt
    }

    private static func stale(_ actionId: String? = nil) -> AgentFailure {
        AgentFailure(code: .staleRef, message: "Inspect the current session again.", actionId: actionId)
    }

    func recordRun(id: String, project: String, kind: String, verdict: String,
                   platforms: [String], receiptSHA256: String) throws {
        try lock.withLock {
            _ = try query("""
                INSERT INTO runs(run_id,project_id,kind,verdict,platforms_json,receipt_sha256,created_at)
                VALUES (?,?,?,?,?,?,?)
                """, [id, project, kind, verdict, try Self.json(platforms), receiptSHA256, String(nowMs())])
        }
    }

    struct StoredPin {
        let record: PinRecord
        let sourceTree: String
    }

    func insertPin(_ pin: PinRecord, source: InspectObservation, contextDigest: String) throws {
        try transaction {
            guard let snapshot = try currentSnapshot(pin.session), snapshot.epoch == source.epoch,
                  snapshot.ref == source.snapshot else { throw Self.stale() }
            try query("""
                INSERT INTO pins(pin_id,project_id,session_id,target_id,platform,device_class,screen_id,scenario_json,
                    nx,ny,node_json,measured_rule_ids_json,note,node_crop_sha256,context_crop_sha256,before_sha256,status,created_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,'open',?)
                """, [pin.pinId, pin.projectId, pin.session, pin.targetId, pin.platform.rawValue, pin.deviceClass.rawValue,
                      pin.screenId, try Self.json(pin.scenario), String(pin.nx), String(pin.ny), try pin.node.map(Self.json),
                      try Self.json(pin.measuredRuleIds), pin.note, pin.beforeSha256, contextDigest,
                      pin.beforeSha256, String(nowMs())])
            try query("INSERT INTO pin_sources(pin_id,snapshot_id,reproduce) VALUES(?,?,?)",
                      [pin.pinId, snapshot.id, pin.reproduce])
        }
    }

    func storedPins(project: String?, id: String?, store: ArtifactStore) throws -> [StoredPin] {
        let rows = try lock.withLock {
            try query("""
                SELECT p.pin_id,p.project_id,p.session_id,p.target_id,p.platform,p.device_class,p.screen_id,p.scenario_json,
                       p.nx,p.ny,p.node_json,p.measured_rule_ids_json,p.note,p.node_crop_sha256,p.context_crop_sha256,
                       s.reproduce,p.before_sha256,p.after_sha256,p.verify_state,p.status,p.created_at,p.resolved_at,
                       p.resolved_sha,o.tree_json_sha256
                FROM pins p JOIN pin_sources s USING(pin_id) JOIN snapshots o USING(snapshot_id)
                WHERE (?1 IS NULL OR p.project_id=?1) AND (?2 IS NULL OR p.pin_id=?2) ORDER BY p.rowid DESC
                """, [project, id])
        }
        return try rows.map { row in
            func required(_ index: Int) throws -> String {
                guard let value = row[index] else { throw Failure.corruptRecord }
                return value
            }
            func timestamp(_ value: String) throws -> String {
                guard let ms = Int64(value) else { throw Failure.corruptRecord }
                return Date(timeIntervalSince1970: Double(ms) / 1000).ISO8601Format()
            }
            guard let platform = row[4].flatMap(FaberPlatform.init), let device = row[5].flatMap(PinRecord.DeviceClass.init),
                  let x = row[8].flatMap(Double.init), let y = row[9].flatMap(Double.init),
                  let status = row[19].flatMap(PinRecord.Status.init) else { throw Failure.corruptRecord }
            let decoder = JSONDecoder()
            let pin = try PinRecord(pinId: required(0), projectId: required(1), session: required(2), targetId: required(3),
                platform: platform, deviceClass: device, screenId: required(6),
                scenario: decoder.decode(PinRecord.Scenario.self, from: Data(required(7).utf8)), nx: x, ny: y,
                node: row[10].map { try decoder.decode(InspectNode.self, from: Data($0.utf8)) },
                measuredRuleIds: decoder.decode([String].self, from: Data(required(11).utf8)), note: row[12],
                nodeCrop: store.url(for: required(13)).path, contextCrop: store.url(for: required(14)).path,
                reproduce: required(15), beforeSha256: row[16], afterSha256: row[17],
                verifyState: row[18].flatMap(PinRecord.Verification.init), status: status, createdAt: timestamp(required(20)),
                resolvedAt: row[21].map(timestamp), resolvedSha: row[22])
            return try StoredPin(record: pin, sourceTree: required(23))
        }
    }

    func verifyPin(_ pin: PinRecord, against observation: InspectObservation,
                   crop: String, state: PinRecord.Verification) throws {
        try transaction {
            guard let snapshot = try currentSnapshot(pin.session), snapshot.epoch == observation.epoch,
                  snapshot.ref == observation.snapshot else { throw Self.stale() }
            try query("UPDATE pins SET after_sha256=?,verify_state=? WHERE pin_id=? AND status='open'",
                      [crop, state.rawValue, pin.pinId])
            guard sqlite3_changes(db) == 1 else { throw Failure.invalidSession }
        }
    }

    func setPinVerifyState(_ id: String, state: PinRecord.Verification) throws {
        try lock.withLock {
            _ = try query("UPDATE pins SET verify_state=? WHERE pin_id=? AND status='open'",
                          [state.rawValue, id])
            guard sqlite3_changes(db) == 1 else { throw Failure.invalidSession }
        }
    }

    func resolvePin(_ id: String, resolvedSha: String? = nil) throws {
        try lock.withLock {
            if let sha = resolvedSha?.trimmingCharacters(in: .whitespacesAndNewlines), !sha.isEmpty {
                _ = try query("""
                    UPDATE pins SET status='resolved',resolved_at=?,resolved_sha=?
                    WHERE pin_id=? AND status='open'
                    """, [String(nowMs()), sha, id])
            } else {
                _ = try query("""
                    UPDATE pins SET status='resolved',resolved_at=?,resolved_sha=COALESCE(after_sha256,before_sha256)
                    WHERE pin_id=? AND status='open'
                    """, [String(nowMs()), id])
            }
        }
    }

    func runtimeCapability(_ platform: FaberPlatform, includePending: Bool = false) throws -> RuntimeCapability? {
        try lock.withLock {
            guard let value = try query("SELECT receipt_json FROM runtime_capabilities WHERE platform=?",
                                        [platform.rawValue]).first?[0] else { return nil }
            if let proof = try? JSONDecoder().decode(RuntimeCapability.self, from: Data(value.utf8)),
               proof.platform == platform { return proof }
            guard includePending else { return nil }
            return RuntimeCapability(platform: platform, fingerprint: nil, checkedAt: "", status: "UNKNOWN",
                passed: [], quarantined: [], remediation: "No usable receipt. Run faber doctor --deep.")
        }
    }

    public func cachedRuntimeCapabilities() throws -> [String: DaemonRuntimeCapability] {
        var result: [String: DaemonRuntimeCapability] = [:]
        for platform in FaberPlatform.allCases {
            let recorded = try runtimeCapability(platform, includePending: true)
            result[platform.rawValue] = DaemonRuntimeCapability(
                status: recorded?.status ?? "UNKNOWN",
                remediation: recorded?.remediation,
                quarantined: recorded?.quarantined ?? [],
                checkedAt: recorded?.checkedAt ?? ""
            )
        }
        return result
    }

    public static func cachedRuntimeCapabilities(paths: DaemonPaths = .standard) throws -> [String: DaemonRuntimeCapability] {
        guard FileManager.default.fileExists(atPath: paths.databaseURL.path) else {
            return Dictionary(uniqueKeysWithValues: FaberPlatform.allCases.map {
                ($0.rawValue, DaemonRuntimeCapability(status: "UNKNOWN"))
            })
        }
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        return try ledger.cachedRuntimeCapabilities()
    }

    func invalidateRuntimeCapability(_ platform: FaberPlatform) throws {
        try lock.withLock {
            // A suspended or interrupted check cannot restore legacy access.
            _ = try query("INSERT OR REPLACE INTO runtime_capabilities(platform,receipt_json) VALUES (?, 'null')",
                          [platform.rawValue])
        }
    }

    func hasRecordedAction(_ id: String) throws -> Bool {
        try lock.withLock { try !query("SELECT 1 FROM actions WHERE action_id=?", [id]).isEmpty }
    }

    func saveRuntimeCapability(_ proof: RuntimeCapability) throws {
        try lock.withLock {
            _ = try query("INSERT OR REPLACE INTO runtime_capabilities(platform, receipt_json) VALUES (?,?)",
                          [proof.platform.rawValue, try Self.json(proof)])
        }
    }

    static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            try query("BEGIN IMMEDIATE")
            do {
                let result = try body()
                try query("COMMIT")
                return result
            } catch {
                _ = try? query("ROLLBACK")
                throw error
            }
        }
    }

    var sqliteError: Failure { .sqlite(String(cString: sqlite3_errmsg(db))) }

    /// All user data goes through bound parameters, including strings containing
    /// embedded NULs. SQLite's declared column affinities convert numeric values.
    @discardableResult
    func query(_ sql: String, _ values: [String?] = []) throws -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw sqliteError }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == values.count else { throw Failure.corruptRecord }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            if let value {
                guard let length = Int32(exactly: value.utf8.count),
                      sqlite3_bind_text(statement, position, value, length,
                                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                    throw sqliteError
                }
            } else {
                guard sqlite3_bind_null(statement, position) == SQLITE_OK else { throw sqliteError }
            }
        }
        var rows = [[String?]]()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map { i in
                    guard let text = sqlite3_column_text(statement, i) else { return nil }
                    let bytes = UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(statement, i)))
                    return String(decoding: bytes, as: UTF8.self)
                })
            default: throw sqliteError
            }
        }
    }

    // The wire snapshot ref is session/epoch scoped (two drivers may both
    // produce p1). A separate numeric key keeps action foreign keys unambiguous.
    private static let schema = """
        CREATE TABLE IF NOT EXISTS sessions (
            session_id TEXT PRIMARY KEY NOT NULL, target_id TEXT NOT NULL, platform TEXT NOT NULL,
            device TEXT, posture TEXT, host TEXT, manifest_path TEXT, status TEXT NOT NULL, capture_kind TEXT NOT NULL,
            epoch INTEGER NOT NULL, ram_reserved_bytes INTEGER NOT NULL DEFAULT 0,
            disk_reserved_bytes INTEGER NOT NULL DEFAULT 0, pid INTEGER, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS suspended_guests (
            session_id TEXT PRIMARY KEY NOT NULL REFERENCES sessions(session_id), ram_bytes INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS snapshots (
            snapshot_id INTEGER PRIMARY KEY, snapshot_ref TEXT NOT NULL,
            session_id TEXT NOT NULL REFERENCES sessions(session_id), epoch INTEGER NOT NULL, revision INTEGER NOT NULL,
            route_observed TEXT, clean_sha256 TEXT, som_sha256 TEXT, tree_json_sha256 TEXT,
            consistency TEXT NOT NULL, skew_bound_ms INTEGER, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL,
            UNIQUE (session_id, epoch, snapshot_ref)
        );
        CREATE INDEX IF NOT EXISTS snapshots_latest ON snapshots(session_id,epoch,snapshot_id);
        CREATE TABLE IF NOT EXISTS actions (
            action_id TEXT PRIMARY KEY NOT NULL, session_id TEXT NOT NULL REFERENCES sessions(session_id),
            epoch INTEGER NOT NULL, snapshot_id INTEGER NOT NULL REFERENCES snapshots(snapshot_id),
            request_json TEXT NOT NULL, dispatch_state TEXT NOT NULL, effect_state TEXT NOT NULL,
            settle_state TEXT, result_json TEXT, created_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS pins (
            pin_id TEXT PRIMARY KEY NOT NULL, project_id TEXT, session_id TEXT, target_id TEXT, platform TEXT,
            device_class TEXT, screen_id TEXT, scenario_json TEXT, nx REAL, ny REAL, node_json TEXT,
            measured_rule_ids_json TEXT, note TEXT, node_crop_sha256 TEXT, context_crop_sha256 TEXT,
            before_sha256 TEXT, after_sha256 TEXT, verify_state TEXT, resolved_sha TEXT, status TEXT,
            created_at INTEGER, resolved_at INTEGER
        );
        CREATE TABLE IF NOT EXISTS parity_notes (
            profile TEXT NOT NULL, board TEXT NOT NULL, operation TEXT NOT NULL, request_sha TEXT NOT NULL,
            note_json TEXT NOT NULL, PRIMARY KEY(profile, board, operation)
        );
        CREATE TABLE IF NOT EXISTS pin_sources (
            pin_id TEXT PRIMARY KEY REFERENCES pins(pin_id),
            snapshot_id INTEGER NOT NULL REFERENCES snapshots(snapshot_id), reproduce TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS runtime_capabilities (
            platform TEXT PRIMARY KEY NOT NULL, receipt_json TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS runs (
            run_id TEXT PRIMARY KEY NOT NULL, project_id TEXT, kind TEXT, verdict TEXT, platforms_json TEXT,
            receipt_sha256 TEXT, git_sha TEXT, created_at INTEGER
        );
        CREATE TABLE IF NOT EXISTS baselines (
            baseline_id TEXT PRIMARY KEY NOT NULL, project_id TEXT, platform TEXT, target_id TEXT, route_id TEXT,
            scenario_hash TEXT, png_sha256 TEXT, ax_sha256 TEXT, metadata_json TEXT, created_at INTEGER
        );
        """
}
