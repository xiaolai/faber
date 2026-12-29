import Darwin
import FaberRust
import FaberProtocol
import FaberRuntime
import Foundation

/// Exclusive advisory writer lease (`<db>.writer.lock`) guaranteeing `faberd`
/// is the single authoritative SQLite writer for a given database path.
public final class DaemonWriterLease: @unchecked Sendable {
    public let lockURL: URL
    private let fd: Int32
    private let lock = NSLock()
    private var released = false

    public init(databaseURL: URL) throws {
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lockURL = dir.appendingPathComponent(databaseURL.lastPathComponent + ".writer.lock", isDirectory: false)
        let fd = open(lockURL.path, O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else {
            throw SQLiteLedger.Failure.sqlite("Cannot open writer lease file \(lockURL.lastPathComponent)")
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else {
            Darwin.close(fd)
            throw SQLiteLedger.Failure.sqlite("Writer lease file failed ownership check")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw SQLiteLedger.Failure.writerLeaseHeld(path: databaseURL.path)
        }
        self.lockURL = lockURL
        self.fd = fd
        FaberProcessLeases.markHeld(lockURL)
    }

    public func release() {
        lock.lock()
        defer { lock.unlock() }
        guard !released else { return }
        released = true
        FaberProcessLeases.markReleased(lockURL)
        Darwin.close(fd)
    }

    deinit {
        release()
    }
}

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

    public enum Failure: Error, LocalizedError {
        case sqlite(String)
        case invalidSession
        case corruptRecord
        case readOnly
        case writerLeaseHeld(path: String)

        public var errorDescription: String? {
            switch self {
            case .sqlite(let detail):
                return detail
            case .invalidSession:
                return "Session does not exist or is no longer active."
            case .corruptRecord:
                return "Stored ledger record is corrupt or unreadable."
            case .readOnly:
                return "Cannot modify a read-only ledger handle; route mutations through faberd."
            case .writerLeaseHeld(let path):
                let name = URL(fileURLWithPath: path).lastPathComponent
                return "Another Faber daemon already holds the SQLite writer lease for \(name)."
            }
        }
    }

    public let readOnly: Bool
    let db: SQLStore
    let lock = NSLock()
    let nowMs: @Sendable () -> Int64

    public init(url: URL, readOnly: Bool = false, nowMs: @escaping @Sendable () -> Int64 = {
        Int64(Date.now.timeIntervalSince1970 * 1_000)
    }) throws {
        let directory = url.deletingLastPathComponent()
        if !readOnly {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        // macOS temporary directories may be rooted at the /var symlink.
        // Resolve the parent but never follow a symlink in place of the database.
        guard let parent = realpath(directory.path, nil) else { throw Failure.sqlite("Invalid ledger directory") }
        defer { free(parent) }
        let file = String(cString: parent) + "/" + url.lastPathComponent
        self.readOnly = readOnly
        self.db = try SQLStore(file, guest: false, readOnly: readOnly, failure: Failure.sqlite)
        self.nowMs = nowMs
    }


    @discardableResult
    public func startSession(targetId: String, platform: FaberPlatform, device: String? = nil,
                             posture: String? = nil, captureKind: CaptureKind = .sampledPreview,
                             sessionId: String? = nil, manifestPath: String? = nil,
                             ramReservedBytes: UInt64 = 0, diskReservedBytes: UInt64 = 0,
                             unverified: Bool = false) throws -> Session {
        let plan = faber_journal_start_v1(!targetId.isEmpty, sessionId?.isEmpty == true, unverified, manifestPath != nil)
        guard (1...4).contains(plan) else { throw Failure.invalidSession }
        return try transaction {
            let id: String
            if let sessionId {
                id = sessionId
            } else {
                id = try db.nextID(table: "sessions", prefix: FaberRuntimeProfile.current.sessionPrefix + "s")
            }
            let now = String(nowMs())
            let status = plan == 1 || plan == 3 ? "unverified" : "running"
            try query(.createSession, [id, targetId, platform.rawValue, device, posture, status, captureKind.rawValue, now, now, manifestPath,
                      String(ramReservedBytes), String(diskReservedBytes)])
            if plan >= 3, let manifestPath {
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
            let rows = try query(.sessions, [targetId, platform?.rawValue, includeSuspended ? "1" : "0"])
            return try rows.map(Self.decodeSessionRow)
        }
    }

    /// Single-row primary-key lookup avoiding full `sessions()` scans on preview ticks.
    public func session(_ id: String) throws -> Session? {
        try lock.withLock {
            guard let row = try query(.sessionById, [id]).first else { return nil }
            return try Self.decodeSessionRow(row)
        }
    }

    private static func decodeSessionRow(_ row: [String?]) throws -> Session {
        guard let id = row[0], let targetId = row[1], let platform = row[2].flatMap(FaberPlatform.init),
              let kind = row[5].flatMap(CaptureKind.init), let epoch = row[6].flatMap(UInt64.init),
              let status = row[7], let ram = row[9].flatMap(UInt64.init),
              let disk = row[10].flatMap(UInt64.init) else { throw Failure.corruptRecord }
        return Session(session: id, targetId: targetId, platform: platform, device: row[3], posture: row[4],
                       captureKind: kind, epoch: epoch, status: status, manifestPath: row[8],
                       ramReservedBytes: ram, diskReservedBytes: disk)
    }

    /// The daemon has just acquired both sockets. Keep durable identities and
    /// action outcomes, but never dispatch a new action using pre-boot refs.
    func beginBoot() throws {
        _ = try transaction { try db.session(.boot, now: nowMs()) }
    }

    /// Persist the original charge separately. A suspended guest consumes no
    /// RAM, but must reacquire the same amount before the driver may resume.
    func suspendedRAM(_ id: String) throws -> UInt64 {
        try lock.withLock {
            guard let row = try query(.suspendedRAM, [id]).first,
                  let ram = row[0].flatMap(UInt64.init) else { throw Failure.corruptRecord }
            return ram
        }
    }

    func confirmSuspension(_ id: String) throws {
        _ = try transaction { try db.session(.suspend, now: nowMs(), id: id) }
    }

    /// Persist the charge before dispatch so a crash cannot refund a running guest.
    func beginResume(_ id: String) throws {
        _ = try transaction { try db.session(.prepareResume, now: nowMs(), id: id) }
    }

    func finishResume(_ id: String, running: Bool) throws {
        _ = try transaction { try db.session(running ? .resume : .undoResume, now: nowMs(), id: id) }
    }

    public func stopSession(_ session: String) throws {
        _ = try transaction { try db.session(.stop, now: nowMs(), id: session) }
    }

    public func stopSession(_ session: String, reason: String) throws {
        _ = try transaction {
            try query(.stopSessionWithReason, [reason, String(nowMs()), session])
            guard db.changes == 1 else { throw Failure.invalidSession }
            try query(.deleteSuspendedGuest, [session])
        }
    }

    func recordBootGCedSession(
        sessionId: String,
        targetId: String,
        platform: FaberPlatform,
        device: String?,
        posture: String?
    ) throws {
        let now = String(nowMs())
        _ = try transaction {
            try query(.recordBootGCedSession, [
                sessionId, targetId, platform.rawValue, device, posture, now, now
            ])
        }
    }

    public func sessionRecordSummary(_ sessionId: String) throws -> (status: String, stopReason: String?)? {
        try lock.withLock {
            guard let row = try query(.sessionRecordSummary, [sessionId]).first,
                  let status = row[0] else {
                return nil
            }
            return (status: status, stopReason: row[1])
        }
    }

    @discardableResult
    public func advanceEpoch(_ session: String) throws -> UInt64 {
        try lock.withLock {
            let rows = try query(.advanceEpoch, [String(nowMs()), session])
            guard let row = rows.first, let epoch = row[0].flatMap(UInt64.init) else { throw Failure.invalidSession }
            return epoch
        }
    }

    func setPosture(_ posture: FaberPosture, session: String) throws {
        try lock.withLock {
            try query(.updatePosture,
                      [posture.rawValue, String(nowMs()), session])
            guard db.changes == 1 else { throw Failure.invalidSession }
        }
    }

    func recordCaptureKind(_ kind: CaptureKind, session: Session) throws {
        guard kind != session.captureKind else { return }
        try lock.withLock {
            try query(.updateCapture, [kind.rawValue, session.session, String(session.epoch)])
            guard db.changes == 1 else { throw Self.stale() }
        }
    }

    public func saveSnapshot(_ observation: InspectObservation, cleanSHA256: String? = nil,
                             somSHA256: String? = nil, treeSHA256: String? = nil) throws {
        try lock.withLock {
            let now = nowMs()
            let expiry = faber_design_advance_v1(now, Int64(clamping: observation.expiresInMs))
            guard expiry > 0 else { throw Failure.corruptRecord }
            try query(.insertSnapshot, [observation.snapshot, String(observation.revision), observation.routeObserved, cleanSHA256,
                      somSHA256, treeSHA256, observation.consistency.rawValue, observation.skewBoundMs.map(String.init),
                      String(now), String(expiry), observation.session, observation.platform.rawValue,
                      String(observation.epoch)])
            guard db.changes == 1 else { throw Self.stale() }
        }
    }

    /// A manual interaction invalidates outstanding automation references,
    /// even when the transport loses the acknowledgement.
    func expireSnapshots(for session: Session) throws {
        _ = try lock.withLock {
            try query(.expireSnapshots,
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
            let rows = try query(.snapshotDigests, [session, snapshot])
            return rows.first.map { ($0[0], $0[1]) }
        }
    }

    private func currentSnapshot(_ session: String, pin: PinRecord? = nil,
                                 source: InspectObservation? = nil) throws -> (id: String, ref: String, epoch: UInt64)? {
        // Test expiry after selecting the most recent snapshot. An older ref
        // must never become valid again when a newer, shorter-lived one expires.
        let rows = try query(.latestSnapshot, [session])
        guard let row = rows.first else { return nil }
        guard let id = row[0], let ref = row[1], let epoch = row[2].flatMap(UInt64.init),
              let expiry = row[3].flatMap(Int64.init) else { throw Failure.corruptRecord }
        let fresh = faber_journal_fresh_v1(
            nowMs(), expiry, source.map { $0.session == session } ?? true,
            source.map { $0.platform == pin?.platform } ?? true,
            source.map { $0.epoch == epoch } ?? true, source.map { $0.snapshot == ref } ?? true
        )
        return fresh ? (id, ref, epoch) : nil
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
        func matches(_ receipt: ActReceipt, journal: [String?]? = nil) -> Bool {
            faber_journal_matches_v1(
                receipt.session == request.session, receipt.actionId == request.actionId,
                receipt.snapshot == request.snapshot, receipt.epoch == request.epoch,
                journal.map { receipt.dispatch.rawValue == $0[1] } ?? true,
                journal.map { receipt.effect.rawValue == $0[2] } ?? true,
                journal.map { receipt.settle.rawValue == $0[3] } ?? true
            )
        }
        let cached: ActReceipt? = try transaction {
            let row = try query(.actionReceipt, [request.actionId]).first
            let snapshot = row == nil ? try currentSnapshot(request.session) : nil
            let result = row?[4].flatMap { try? JSONDecoder().decode(ActReceipt.self, from: Data($0.utf8)) }
            let decision = faber_journal_replay_v1(
                row != nil, row?[0] == summary, row?[1] == "notSent", row?[2] == "unverified",
                row?[4] != nil, result.map { matches($0, journal: row) } ?? false,
                snapshot?.ref == request.snapshot, snapshot?.epoch == request.epoch
            )
            switch decision {
            case 0: break
            case 1:
                guard let result else { throw unknown }
                return result
            case 2: throw Self.stale(request.actionId)
            default: throw unknown
            }
            guard let snapshot else { throw unknown }
            try query(.reserveAction, [request.actionId, request.session, String(request.epoch), snapshot.id, summary, String(nowMs())])
            return nil
        }
        if let cached { return cached }

        let receipt: ActReceipt
        do {
            receipt = try dispatch()
        } catch let failure as AgentFailure where faber_journal_ack_v1(failure.code == .staleRef, false, false) == 1 {
            try lock.withLock {
                _ = try query(.rejectAction,
                          [request.actionId])
            }
            throw failure
        } catch {
            throw unknown
        }
        let ack = faber_journal_ack_v1(false, matches(receipt), request.action.op == .type)
        guard ack == 2 || ack == 3 else { throw unknown }
        do {
            // Observations may echo sensitive form values. Keep only the action
            // acknowledgement on disk. A new inspect supplies fresh page data.
            let compact = try ActReceipt(session: receipt.session, epoch: receipt.epoch, snapshot: receipt.snapshot,
                                         actionId: receipt.actionId, dispatch: receipt.dispatch, effect: receipt.effect,
                                         settle: receipt.settle, routeObserved: ack == 3 ? receipt.routeObserved : nil,
                                         effectOutcome: receipt.effectOutcome)
            try lock.withLock {
                try query(.finishAction, [receipt.dispatch.rawValue, receipt.effect.rawValue, receipt.settle.rawValue,
                          try Self.json(compact), request.actionId])
                guard db.changes == 1 else { throw unknown }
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
            _ = try query(.saveRun, [id, project, kind, verdict, try Self.json(platforms), receiptSHA256, String(nowMs())])
        }
    }

    struct StoredPin {
        let record: PinRecord
        let sourceTree: String
    }

    func insertPin(_ pin: PinRecord, source: InspectObservation, contextDigest: String) throws {
        _ = try transaction {
            guard let snapshot = try currentSnapshot(pin.session, pin: pin, source: source) else { throw Self.stale() }
            try query(.createPin, [pin.pinId, pin.projectId, pin.session, pin.targetId, pin.platform.rawValue, pin.deviceClass.rawValue,
                      pin.screenId, try Self.json(pin.scenario), String(pin.nx), String(pin.ny), try pin.node.map(Self.json),
                      try Self.json(pin.measuredRuleIds), pin.note, pin.beforeSha256, contextDigest,
                      pin.beforeSha256, String(nowMs())])
            try query(.attachPin,
                      [pin.pinId, snapshot.id, pin.reproduce])
        }
    }

    func storedPins(project: String?, id: String?, store: ArtifactStore) throws -> [StoredPin] {
        let rows = try lock.withLock {
            try query(.pins, [project, id])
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
        _ = try transaction {
            guard try currentSnapshot(pin.session, pin: pin, source: observation) != nil else { throw Self.stale() }
            try query(.verifyPin,
                      [crop, state.rawValue, pin.pinId])
            guard db.changes == 1 else { throw Failure.invalidSession }
        }
    }

    func setPinVerifyState(_ id: String, state: PinRecord.Verification) throws {
        try lock.withLock {
            _ = try query(.markPinVerification,
                          [state.rawValue, id])
            guard db.changes == 1 else { throw Failure.invalidSession }
        }
    }

    func resolvePin(_ id: String, resolvedSha: String? = nil) throws {
        try lock.withLock {
            var values = [String(nowMs())]
            if let sha = resolvedSha?.trimmingCharacters(in: .whitespacesAndNewlines), !sha.isEmpty {
                values.append(sha)
            }
            values.append(id)
            try query(.resolvePin, values)
        }
    }

    func runtimeCapability(_ platform: FaberPlatform, includePending: Bool = false) throws -> RuntimeCapability? {
        try lock.withLock {
            let value = try query(.runtimeCapability, [platform.rawValue]).first?[0]
            let proof = value.flatMap { try? JSONDecoder().decode(RuntimeCapability.self, from: Data($0.utf8)) }
            switch faber_journal_cached_v1(value != nil, proof != nil, proof?.platform == platform, includePending) {
            case 1: return proof
            case 2: break
            default: return nil
            }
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
        let ledger = try SQLiteLedger(url: paths.databaseURL, readOnly: true)
        return try ledger.cachedRuntimeCapabilities()
    }

    func invalidateRuntimeCapability(_ platform: FaberPlatform) throws {
        try lock.withLock {
            // A suspended or interrupted check cannot restore legacy access.
            _ = try query(.invalidateCapability,
                          [platform.rawValue])
        }
    }

    func hasRecordedAction(_ id: String) throws -> Bool {
        try lock.withLock { try !query(.actionExists, [id]).isEmpty }
    }

    func saveRuntimeCapability(_ proof: RuntimeCapability) throws {
        try lock.withLock {
            _ = try query(.storeCapability,
                          [proof.platform.rawValue, try Self.json(proof)])
        }
    }

    static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func readOnlyQuery<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock(body)
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        guard !readOnly else { throw Failure.readOnly }
        return try lock.withLock {
            let before = reviewActivity
            do { return try db.transaction(body) }
            catch {
                reviewActivity = before
                throw error
            }
        }
    }

    @discardableResult
    func query(_ statement: LedgerStatement, _ values: [String?] = []) throws -> [[String?]] {
        try db.query(statement, values)
    }

    @discardableResult
    func query(_ sql: String, _ values: [String?] = []) throws -> [[String?]] {
        try db.query(sql, values)
    }
}
