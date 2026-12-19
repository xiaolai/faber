import FaberProtocol
import FaberRuntime
import Foundation
import SQLite3

/// Dedicated crash-safe SQLite store for two-layer host/guest resource reservations.
/// Kept separate from `SQLiteLedger` and `DesignLedger` so scheduling & recovery
/// never contend on design-operation or session-event locks.
public final class GuestReservationStore: @unchecked Sendable {
    public enum ReservationState: String, Codable, Equatable, Sendable, CaseIterable {
        case queued
        case reserving
        case running
        case paused
        case suspended
        case unverified
        case reprobeRequired
        case cancelled
        case released

        public var isActive: Bool {
            switch self {
            case .queued, .reserving, .running, .paused, .suspended, .unverified, .reprobeRequired:
                return true
            case .cancelled, .released:
                return false
            }
        }

        public var holdsResources: Bool {
            switch self {
            case .reserving, .running, .paused, .suspended, .unverified, .reprobeRequired:
                return true
            case .queued, .cancelled, .released:
                return false
            }
        }

        public var holdsForeground: Bool {
            switch self {
            case .reserving, .running, .paused, .unverified, .reprobeRequired:
                return true
            case .queued, .suspended, .cancelled, .released:
                return false
            }
        }
    }

    public struct Record: Codable, Equatable, Sendable {
        public let host: String
        public let guest: String
        public let platform: FaberPlatform
        public let workloadKind: ResourceGovernor.WorkloadKind
        public let bootGeneration: UInt64
        public let jobId: String
        public let leaseId: String
        public var ramReservedBytes: UInt64
        public var diskReservedBytes: UInt64
        public var guestInternalRAMBytes: UInt64
        public var guestInternalDiskBytes: UInt64
        public let requiresForeground: Bool
        public var measured: Bool
        public var state: ReservationState
        public let createdAtMs: Int64
        public var updatedAtMs: Int64
        public var configuredHostRAMBytes: UInt64?
        public var processId: Int32?
        public var processIdentity: String?
        public var cancelRequested: Bool

        public init(
            host: String = "local",
            guest: String,
            platform: FaberPlatform,
            workloadKind: ResourceGovernor.WorkloadKind,
            bootGeneration: UInt64,
            jobId: String,
            leaseId: String,
            ramReservedBytes: UInt64,
            diskReservedBytes: UInt64,
            guestInternalRAMBytes: UInt64,
            guestInternalDiskBytes: UInt64,
            requiresForeground: Bool = true,
            measured: Bool = false,
            state: ReservationState,
            createdAtMs: Int64 = 0,
            updatedAtMs: Int64 = 0,
            configuredHostRAMBytes: UInt64? = nil,
            processId: Int32? = nil,
            processIdentity: String? = nil,
            cancelRequested: Bool = false
        ) {
            self.host = host
            self.guest = guest
            self.platform = platform
            self.workloadKind = workloadKind
            self.bootGeneration = bootGeneration
            self.jobId = jobId
            self.leaseId = leaseId
            self.ramReservedBytes = ramReservedBytes
            self.diskReservedBytes = diskReservedBytes
            self.guestInternalRAMBytes = guestInternalRAMBytes
            self.guestInternalDiskBytes = guestInternalDiskBytes
            self.requiresForeground = requiresForeground
            self.measured = measured
            self.state = state
            self.createdAtMs = createdAtMs
            self.updatedAtMs = updatedAtMs
            self.configuredHostRAMBytes = configuredHostRAMBytes
            self.processId = processId
            self.processIdentity = processIdentity
            self.cancelRequested = cancelRequested
        }
    }

    /// Durable physical VM guest instance record persisted independently of individual job leases,
    /// so custom configured RAM (e.g. 16 GiB) and process identity survive job exits, warm reuse,
    /// and daemon restarts without reverting to default 8 GiB.
    public struct GuestInstance: Codable, Equatable, Sendable {
        public let host: String
        public let guest: String
        public let platform: FaberPlatform
        public let bootGeneration: UInt64
        public var configuredRAMBytes: UInt64
        public var hostRAMReservedBytes: UInt64
        public var hostDiskReservedBytes: UInt64
        public var processId: Int32?
        public var processIdentity: String?
        public var state: ReservationState
        public var updatedAtMs: Int64

        public init(
            host: String = "local",
            guest: String,
            platform: FaberPlatform,
            bootGeneration: UInt64,
            configuredRAMBytes: UInt64,
            hostRAMReservedBytes: UInt64,
            hostDiskReservedBytes: UInt64,
            processId: Int32? = nil,
            processIdentity: String? = nil,
            state: ReservationState,
            updatedAtMs: Int64 = 0
        ) {
            self.host = host
            self.guest = guest
            self.platform = platform
            self.bootGeneration = bootGeneration
            self.configuredRAMBytes = configuredRAMBytes
            self.hostRAMReservedBytes = hostRAMReservedBytes
            self.hostDiskReservedBytes = hostDiskReservedBytes
            self.processId = processId
            self.processIdentity = processIdentity
            self.state = state
            self.updatedAtMs = updatedAtMs
        }
    }

    public enum Failure: Error, Equatable {
        case sqlite(String)
        case capacityInsufficient(String)
        case staleStopReceipt
        case notFound(String)
        case invalidRecord(String)
        case foregroundContended(host: String, guest: String, holderLeaseId: String?)
    }

    public enum PromotionOutcome: Equatable, Sendable {
        case promoted(Record)
        case notEligible
        case foregroundContended(host: String, guest: String, holderLeaseId: String?)
        case capacityInsufficient(reason: String)
    }

    private let db: OpaquePointer
    private let lock = NSLock()
    private let nowMs: @Sendable () -> Int64
    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static let recordColumns = """
        lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
        ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
        requires_foreground, measured, state, created_at, updated_at,
        configured_host_ram_bytes, process_id, process_identity, cancel_requested
        """

    public init(
        url: URL,
        nowMs: @escaping @Sendable () -> Int64 = {
            Int64(Date.now.timeIntervalSince1970 * 1_000)
        }
    ) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard let parent = realpath(directory.path, nil) else {
            throw Failure.sqlite("Invalid reservation store directory")
        }
        defer { free(parent) }
        let file = String(cString: parent) + "/" + url.lastPathComponent
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        let result = sqlite3_open_v2(file, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw Failure.sqlite("Could not open guest reservation store")
        }
        self.db = handle
        self.nowMs = nowMs
        sqlite3_busy_timeout(db, 5_000)
        guard try query("PRAGMA journal_mode=WAL").first?.first == "wal" else {
            throw Failure.sqlite("Guest reservation store requires WAL mode")
        }
        try query("PRAGMA synchronous=NORMAL")
        try query("PRAGMA foreign_keys=ON")
        try transaction {
            guard sqlite3_exec(db, Self.schema, nil, nil, nil) == SQLITE_OK else {
                throw sqliteError
            }
            try ensureColumnUnlocked(table: "guest_reservations", column: "configured_host_ram_bytes", definition: "INTEGER")
            try ensureColumnUnlocked(table: "guest_reservations", column: "process_id", definition: "INTEGER")
            try ensureColumnUnlocked(table: "guest_reservations", column: "process_identity", definition: "TEXT")
            try ensureColumnUnlocked(table: "guest_reservations", column: "cancel_requested", definition: "INTEGER NOT NULL DEFAULT 0")
            guard sqlite3_exec(db, Self.indexesSchema, nil, nil, nil) == SQLITE_OK else {
                throw sqliteError
            }
            try query("INSERT OR IGNORE INTO reservation_meta(key, value) VALUES ('boot_generation', '1')")
        }
    }

    deinit { sqlite3_close(db) }

    public func currentBootGeneration() throws -> UInt64 {
        try lock.withLock { try bootGenerationUnlocked() }
    }

    private func bootGenerationUnlocked() throws -> UInt64 {
        guard let raw = try query("SELECT value FROM reservation_meta WHERE key='boot_generation'").first?.first.flatMap({ $0 }),
              let value = UInt64(raw) else {
            throw Failure.invalidRecord("Missing boot_generation")
        }
        return value
    }

    @discardableResult
    public func advanceBootGeneration() throws -> UInt64 {
        try transaction {
            guard let raw = try query("SELECT value FROM reservation_meta WHERE key='boot_generation'").first?.first.flatMap({ $0 }),
                  let current = UInt64(raw) else {
                throw Failure.invalidRecord("Missing boot_generation")
            }
            let next = current &+ 1
            try query("UPDATE reservation_meta SET value=? WHERE key='boot_generation'", [String(next)])
            return next
        }
    }

    @discardableResult
    public func insert(_ record: Record) throws -> Record {
        try insert(record, admission: nil)
    }

    /// A physical host charge is shared by all jobs on one guest. A separate
    /// process can have an empty governor even when the guest is already warm.
    struct Admission {
        let instance: GuestInstance
        let ramLimit: UInt64
        let diskLimit: UInt64
        let heavyLimit: Int
        let guestRAMLimit: UInt64
        let guestDiskLimit: UInt64
        let guestRAM: UInt64
        let guestDisk: UInt64
    }

    func checkCapacity(_ admission: Admission) throws {
        try lock.withLock { _ = try checkedInstanceUnlocked(admission) }
    }

    private func checkedInstanceUnlocked(_ admission: Admission) throws -> GuestInstance {
        var instance = admission.instance
        if let prior = try fetchGuestInstanceUnlocked(host: instance.host, guest: instance.guest),
           prior.state.holdsResources {
            instance.configuredRAMBytes = max(prior.configuredRAMBytes, instance.configuredRAMBytes)
            instance.hostRAMReservedBytes = max(prior.hostRAMReservedBytes, instance.hostRAMReservedBytes)
            instance.hostDiskReservedBytes = max(prior.hostDiskReservedBytes, instance.hostDiskReservedBytes)
            if prior.state.holdsForeground { instance.state = prior.state }
        }
        let totals = try query("""
            SELECT
              (SELECT COALESCE(SUM(host_ram_reserved_bytes),0) FROM guest_instances
                WHERE host=?1 AND guest<>?2 AND state IN ('reserving','running','paused','unverified','reprobeRequired')),
              (SELECT COALESCE(SUM(host_disk_reserved_bytes),0) FROM guest_instances
                WHERE host=?1 AND guest<>?2 AND state IN ('reserving','running','paused','unverified','reprobeRequired','suspended')),
              (SELECT COUNT(*) FROM guest_instances WHERE host=?1 AND guest<>?2
                AND platform IN ('macos','linux','windows') AND state IN ('reserving','running','paused','unverified','reprobeRequired')),
              COALESCE(SUM(CASE WHEN guest=?2 THEN guest_internal_ram_bytes ELSE 0 END),0),
              COALESCE(SUM(CASE WHEN guest=?2 THEN guest_internal_disk_bytes ELSE 0 END),0),
              COALESCE(SUM(guest_internal_disk_bytes),0)
            FROM guest_reservations
            WHERE host=?1 AND state IN ('reserving','running','paused','unverified','reprobeRequired')
            """, [instance.host, instance.guest])
        guard let row = totals.first, row.count == 6 else { throw Failure.invalidRecord("Missing capacity totals") }
        func used(_ index: Int) throws -> UInt64 {
            guard let value = row[index].flatMap(UInt64.init) else { throw Failure.invalidRecord("Invalid capacity total") }
            return value
        }
        func check(_ label: String, _ limit: UInt64, _ costs: UInt64...) throws {
            var remaining = limit
            for cost in costs {
                guard cost <= remaining else { throw Failure.capacityInsufficient(label + " exhausted in reservation store") }
                remaining -= cost
            }
        }
        try check("Host RAM", admission.ramLimit, used(0), instance.hostRAMReservedBytes)
        try check("Host disk", admission.diskLimit, used(1), instance.hostDiskReservedBytes, used(5), admission.guestDisk)
        if instance.host == "local" && [.macos, .linux, .windows].contains(instance.platform) {
            try check("Heavy VM limit", UInt64(max(0, admission.heavyLimit)), used(2), 1)
        }
        try check("Guest RAM", admission.guestRAMLimit, used(3), admission.guestRAM)
        try check("Guest disk", admission.guestDiskLimit, used(4), admission.guestDisk)
        return instance
    }

    /// Claim the suspended guest and its original foreground lock before
    /// dispatching the resume. A crash after this commit retains the RAM.
    func reserveResume(_ record: Record, admission: Admission) throws {
        try transaction {
            guard record.state == .suspended, try fetchRecordUnlocked(leaseId: record.leaseId) == record,
                  try bootGenerationUnlocked() == record.bootGeneration else {
                throw Failure.invalidRecord("Suspended lease changed during resume")
            }
            if record.requiresForeground, let holder = try activeForegroundRecordUnlocked(
                host: record.host, guest: record.guest, bootGeneration: nil
            ) {
                throw Failure.foregroundContended(host: record.host, guest: record.guest, holderLeaseId: holder.leaseId)
            }
            var instance = try checkedInstanceUnlocked(admission)
            instance.state = .unverified
            _ = try upsertGuestInstanceUnlocked(instance)
            try query("""
                UPDATE guest_reservations SET state='unverified', ram_reserved_bytes=?,
                    guest_internal_ram_bytes=?, updated_at=? WHERE lease_id=?
                """, [String(instance.hostRAMReservedBytes), String(admission.guestRAM), String(nowMs()), record.leaseId])
        }
    }

    @discardableResult
    func insert(_ record: Record, admission: Admission?) throws -> Record {
        guard !record.host.isEmpty, !record.guest.isEmpty, !record.jobId.isEmpty, !record.leaseId.isEmpty else {
            throw Failure.invalidRecord("Reservation host, guest, jobId, and leaseId must be non-empty")
        }
        return try transaction {
            if record.requiresForeground && record.state.holdsForeground {
                if let holder = try activeForegroundRecordUnlocked(
                    host: record.host,
                    guest: record.guest,
                    bootGeneration: admission == nil ? record.bootGeneration : nil
                ), holder.leaseId != record.leaseId {
                    throw Failure.foregroundContended(
                        host: record.host,
                        guest: record.guest,
                        holderLeaseId: holder.leaseId
                    )
                }
            }
            if let admission {
                guard try bootGenerationUnlocked() == record.bootGeneration else {
                    throw Failure.capacityInsufficient("Daemon boot changed during admission. Retry.")
                }
                _ = try upsertGuestInstanceUnlocked(checkedInstanceUnlocked(admission))
            }
            let now = nowMs()
            let created = record.createdAtMs > 0 ? record.createdAtMs : now
            let updated = record.updatedAtMs > 0 ? record.updatedAtMs : now
            do {
                try query("""
                    INSERT INTO guest_reservations(
                        lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
                        ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
                        requires_foreground, measured, state, created_at, updated_at,
                        configured_host_ram_bytes, process_id, process_identity, cancel_requested
                    ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    """, [
                    record.leaseId,
                    record.host,
                    record.guest,
                    record.platform.rawValue,
                    record.workloadKind.rawValue,
                    String(record.bootGeneration),
                    record.jobId,
                    String(record.ramReservedBytes),
                    String(record.diskReservedBytes),
                    String(record.guestInternalRAMBytes),
                    String(record.guestInternalDiskBytes),
                    record.requiresForeground ? "1" : "0",
                    record.measured ? "1" : "0",
                    record.state.rawValue,
                    String(created),
                    String(updated),
                    record.configuredHostRAMBytes.map(String.init),
                    record.processId.map(String.init),
                    record.processIdentity,
                    record.cancelRequested ? "1" : "0",
                ])
            } catch Failure.sqlite(let message) where message.contains("UNIQUE constraint failed") &&
                record.requiresForeground && record.state.holdsForeground {
                let holder = try? activeForegroundRecordUnlocked(
                    host: record.host,
                    guest: record.guest,
                    bootGeneration: record.bootGeneration
                )
                throw Failure.foregroundContended(
                    host: record.host,
                    guest: record.guest,
                    holderLeaseId: holder?.leaseId
                )
            }
            return Record(
                host: record.host,
                guest: record.guest,
                platform: record.platform,
                workloadKind: record.workloadKind,
                bootGeneration: record.bootGeneration,
                jobId: record.jobId,
                leaseId: record.leaseId,
                ramReservedBytes: record.ramReservedBytes,
                diskReservedBytes: record.diskReservedBytes,
                guestInternalRAMBytes: record.guestInternalRAMBytes,
                guestInternalDiskBytes: record.guestInternalDiskBytes,
                requiresForeground: record.requiresForeground,
                measured: record.measured,
                state: record.state,
                createdAtMs: created,
                updatedAtMs: updated,
                configuredHostRAMBytes: record.configuredHostRAMBytes,
                processId: record.processId,
                processIdentity: record.processIdentity,
                cancelRequested: record.cancelRequested
            )
        }
    }

    @discardableResult
    public func updateState(
        leaseId: String,
        state: ReservationState,
        bootGeneration: UInt64? = nil,
        ramReservedBytes: UInt64? = nil,
        diskReservedBytes: UInt64? = nil,
        guestInternalRAMBytes: UInt64? = nil,
        guestInternalDiskBytes: UInt64? = nil,
        measured: Bool? = nil,
        guest: String? = nil,
        configuredHostRAMBytes: UInt64? = nil,
        processId: Int32? = nil,
        processIdentity: String? = nil,
        cancelRequested: Bool? = nil,
        expectedLiveStop: Record? = nil
    ) throws -> Record {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                throw Failure.notFound(leaseId)
            }
            if let expectedLiveStop {
                try validateLiveStopUnlocked(expectedLiveStop, current: current, next: state)
            }
            let nextGuest = guest ?? current.guest
            let nextBoot = bootGeneration ?? current.bootGeneration
            if current.requiresForeground && state.holdsForeground {
                if let holder = try activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: nextGuest,
                    bootGeneration: nextBoot
                ), holder.leaseId != leaseId {
                    throw Failure.foregroundContended(
                        host: current.host,
                        guest: nextGuest,
                        holderLeaseId: holder.leaseId
                    )
                }
            }
            let now = nowMs()
            let nextRAM = ramReservedBytes ?? current.ramReservedBytes
            let nextDisk = diskReservedBytes ?? current.diskReservedBytes
            let nextGuestRAM = guestInternalRAMBytes ?? current.guestInternalRAMBytes
            let nextGuestDisk = guestInternalDiskBytes ?? current.guestInternalDiskBytes
            let nextMeasured = measured ?? current.measured
            let nextConfiguredRAM = configuredHostRAMBytes ?? current.configuredHostRAMBytes
            let nextPID = processId ?? current.processId
            let nextIdentity = processIdentity ?? current.processIdentity
            let nextCancel = cancelRequested ?? current.cancelRequested
            do {
                try query("""
                    UPDATE guest_reservations
                    SET guest=?, state=?, boot_generation=?, ram_reserved_bytes=?, disk_reserved_bytes=?,
                        guest_internal_ram_bytes=?, guest_internal_disk_bytes=?, measured=?,
                        configured_host_ram_bytes=?, process_id=?, process_identity=?, cancel_requested=?,
                        updated_at=?
                    WHERE lease_id=?
                    """, [
                    nextGuest,
                    state.rawValue,
                    String(nextBoot),
                    String(nextRAM),
                    String(nextDisk),
                    String(nextGuestRAM),
                    String(nextGuestDisk),
                    nextMeasured ? "1" : "0",
                    nextConfiguredRAM.map(String.init),
                    nextPID.map(String.init),
                    nextIdentity,
                    nextCancel ? "1" : "0",
                    String(now),
                    leaseId,
                ])
            } catch Failure.sqlite(let message) where message.contains("UNIQUE constraint failed") &&
                current.requiresForeground && state.holdsForeground {
                let holder = try? activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: nextGuest,
                    bootGeneration: nextBoot
                )
                throw Failure.foregroundContended(
                    host: current.host,
                    guest: nextGuest,
                    holderLeaseId: holder?.leaseId
                )
            }
            return Record(
                host: current.host,
                guest: nextGuest,
                platform: current.platform,
                workloadKind: current.workloadKind,
                bootGeneration: nextBoot,
                jobId: current.jobId,
                leaseId: current.leaseId,
                ramReservedBytes: nextRAM,
                diskReservedBytes: nextDisk,
                guestInternalRAMBytes: nextGuestRAM,
                guestInternalDiskBytes: nextGuestDisk,
                requiresForeground: current.requiresForeground,
                measured: nextMeasured,
                state: state,
                createdAtMs: current.createdAtMs,
                updatedAtMs: now,
                configuredHostRAMBytes: nextConfiguredRAM,
                processId: nextPID,
                processIdentity: nextIdentity,
                cancelRequested: nextCancel
            )
        }
    }

    private func validateLiveStopUnlocked(_ expectedLiveStop: Record, current: Record, next: ReservationState) throws {
        guard expectedLiveStop == current, try bootGenerationUnlocked() == current.bootGeneration,
              let identity = current.processIdentity, current.state.holdsResources,
              !next.holdsResources else { throw Failure.staleStopReceipt }
        let matches = try query("""
            SELECT lease_id FROM guest_reservations WHERE process_identity=? AND platform=?
              AND state IN ('reserving','running','paused','suspended','unverified','reprobeRequired')
            LIMIT 2
            """, [identity, current.platform.rawValue])
        guard matches.count == 1 else { throw Failure.staleStopReceipt }
    }

    #if !FABER_APP_STORE
    /// Inspect sibling charges and commit both tiers under one SQLite writer
    /// lock. A crash cannot leave a released lease paired with an active VM
    /// solely because the process died between two independent commits.
    func settle(_ record: Record, verified: Bool, releaseHostIfIdle: Bool,
                expectedLiveStop: Record?) throws -> GuestScheduling.Exit? {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: record.leaseId),
                  current.bootGeneration == record.bootGeneration, current.host == record.host,
                  current.guest == record.guest, current.processIdentity == record.processIdentity,
                  current.processId == record.processId else { throw Failure.staleStopReceipt }
            guard current.state.holdsResources else { return nil }
            let siblings = try query("""
                SELECT DISTINCT state FROM guest_reservations
                WHERE host=? AND guest=? AND lease_id<>?
                """, [current.host, current.guest, current.leaseId]).map { row -> ReservationState in
                    guard let raw = row[0], let state = ReservationState(rawValue: raw) else {
                        throw Failure.invalidRecord("Invalid guest reservation state")
                    }
                    return state
                }
            let plan = try GuestScheduling.exit(verified: verified, cancelled: current.cancelRequested,
                release: releaseHostIfIdle, queued: siblings.contains(.queued),
                occupied: siblings.contains(where: \.holdsResources))
            if let expectedLiveStop {
                try validateLiveStopUnlocked(expectedLiveStop, current: current, next: plan.state)
            }
            let now = String(nowMs())
            if plan == .retain {
                try query("UPDATE guest_reservations SET state='unverified', updated_at=? WHERE lease_id=?",
                          [now, current.leaseId])
            } else {
                try query("""
                    UPDATE guest_reservations SET state=?, ram_reserved_bytes=0, disk_reserved_bytes=0,
                        guest_internal_ram_bytes=0, guest_internal_disk_bytes=0, updated_at=?
                    WHERE lease_id=?
                    """, [plan.state.rawValue, now, current.leaseId])
            }
            if plan == .retain || plan.releaseHostIfIdle {
                try query("UPDATE guest_instances SET state=?, updated_at=? WHERE host=? AND guest=?",
                          [plan == .retain ? "unverified" : "released", now, current.host, current.guest])
            }
            return plan
        }
    }
    #endif

    @discardableResult
    public func markCancelRequested(leaseId: String) throws -> Record {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                throw Failure.notFound(leaseId)
            }
            let now = nowMs()
            try query("""
                UPDATE guest_reservations
                SET cancel_requested=1, updated_at=?
                WHERE lease_id=?
                """, [String(now), leaseId])
            var updated = current
            updated.cancelRequested = true
            updated.updatedAtMs = now
            return updated
        }
    }

    /// Atomically cancel a still-queued lease inside `BEGIN IMMEDIATE`.
    /// Returns the updated `.cancelled` record if and only if `sqlite3_changes == 1`
    /// (i.e. the row was still in `'queued'` state); returns `nil` if another connection
    /// already promoted or transitioned the row out of `'queued'`.
    public func cancelQueuedRecord(leaseId: String) throws -> Record? {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                throw Failure.notFound(leaseId)
            }
            guard current.state == .queued else { return nil }
            let now = nowMs()
            try query("""
                UPDATE guest_reservations
                SET state='cancelled',
                    ram_reserved_bytes=0,
                    disk_reserved_bytes=0,
                    guest_internal_ram_bytes=0,
                    guest_internal_disk_bytes=0,
                    cancel_requested=1,
                    updated_at=?
                WHERE lease_id=?
                  AND state='queued'
                """, [String(now), leaseId])
            guard sqlite3_changes(db) == 1 else {
                return nil
            }
            var updated = current
            updated.state = .cancelled
            updated.ramReservedBytes = 0
            updated.diskReservedBytes = 0
            updated.guestInternalRAMBytes = 0
            updated.guestInternalDiskBytes = 0
            updated.cancelRequested = true
            updated.updatedAtMs = now
            return updated
        }
    }

    /// Atomically promote a queued reservation to `.reserving` inside one `BEGIN IMMEDIATE`
    /// transaction. Verifies `state = 'queued'`, `cancel_requested = 0`, `boot_generation`,
    /// foreground exclusivity, and capacity inside the same transaction; only the caller
    /// whose conditional `UPDATE` yields `sqlite3_changes == 1` may launch the workload.
    public func promoteQueuedRecord(
        leaseId: String,
        expectedBootGeneration: UInt64,
        targetBootGeneration: UInt64? = nil,
        ramReservedBytes: UInt64,
        diskReservedBytes: UInt64,
        guestInternalRAMBytes: UInt64,
        guestInternalDiskBytes: UInt64,
        hostPlatform: FaberPlatform? = nil,
        configuredHostRAMBytes: UInt64? = nil,
        hostInstanceRAMBytes: UInt64? = nil,
        hostInstanceDiskBytes: UInt64? = nil,
        reusedGuest: Bool = false,
        hostRAMCeilingBytes: UInt64? = nil,
        guestInternalRAMCeilingBytes: UInt64? = nil,
        guestInternalDiskCeilingBytes: UInt64? = nil,
        hostDiskCeilingBytes: UInt64? = nil,
        heavyLimit: Int? = nil
    ) throws -> PromotionOutcome {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                return .notEligible
            }
            guard current.state == .queued,
                  !current.cancelRequested,
                  current.bootGeneration == expectedBootGeneration else {
                return .notEligible
            }
            let nextBoot = targetBootGeneration ?? expectedBootGeneration
            if current.requiresForeground {
                if let holder = try activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: current.guest,
                    bootGeneration: nextBoot
                ) {
                    return .foregroundContended(
                        host: current.host,
                        guest: current.guest,
                        holderLeaseId: holder.leaseId
                    )
                }
            }
            let proposal = GuestInstance(
                host: current.host, guest: current.guest, platform: hostPlatform ?? current.platform,
                bootGeneration: nextBoot, configuredRAMBytes: configuredHostRAMBytes ?? 0,
                hostRAMReservedBytes: hostInstanceRAMBytes ?? ramReservedBytes,
                hostDiskReservedBytes: hostInstanceDiskBytes ?? diskReservedBytes,
                state: reusedGuest ? .running : .reserving
            )
            let instance: GuestInstance
            do {
                instance = try checkedInstanceUnlocked(Admission(
                    instance: proposal, ramLimit: hostRAMCeilingBytes ?? .max,
                    diskLimit: hostDiskCeilingBytes ?? .max, heavyLimit: heavyLimit ?? .max,
                    guestRAMLimit: guestInternalRAMCeilingBytes ?? .max,
                    guestDiskLimit: guestInternalDiskCeilingBytes ?? .max,
                    guestRAM: guestInternalRAMBytes, guestDisk: guestInternalDiskBytes
                ))
            } catch Failure.capacityInsufficient(let reason) {
                return .capacityInsufficient(reason: reason)
            }

            let now = nowMs()
            do {
                try query("""
                    UPDATE guest_reservations
                    SET state='reserving',
                        boot_generation=?,
                        ram_reserved_bytes=?,
                        disk_reserved_bytes=?,
                        guest_internal_ram_bytes=?,
                        guest_internal_disk_bytes=?,
                        updated_at=?
                    WHERE lease_id=?
                      AND state='queued'
                      AND cancel_requested=0
                      AND boot_generation=?
                    """, [
                    String(nextBoot),
                    String(ramReservedBytes),
                    String(diskReservedBytes),
                    String(guestInternalRAMBytes),
                    String(guestInternalDiskBytes),
                    String(now),
                    leaseId,
                    String(expectedBootGeneration),
                ])
            } catch Failure.sqlite(let message) where message.contains("UNIQUE constraint failed") &&
                current.requiresForeground {
                let holder = try? activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: current.guest,
                    bootGeneration: nextBoot
                )
                return .foregroundContended(
                    host: current.host,
                    guest: current.guest,
                    holderLeaseId: holder?.leaseId
                )
            }
            guard sqlite3_changes(db) == 1 else {
                return .notEligible
            }

            if hostPlatform != nil, configuredHostRAMBytes != nil,
               hostInstanceRAMBytes != nil, hostInstanceDiskBytes != nil {
                _ = try upsertGuestInstanceUnlocked(instance)
            }

            let updated = Record(
                host: current.host,
                guest: current.guest,
                platform: current.platform,
                workloadKind: current.workloadKind,
                bootGeneration: nextBoot,
                jobId: current.jobId,
                leaseId: current.leaseId,
                ramReservedBytes: ramReservedBytes,
                diskReservedBytes: diskReservedBytes,
                guestInternalRAMBytes: guestInternalRAMBytes,
                guestInternalDiskBytes: guestInternalDiskBytes,
                requiresForeground: current.requiresForeground,
                measured: current.measured,
                state: .reserving,
                createdAtMs: current.createdAtMs,
                updatedAtMs: now,
                configuredHostRAMBytes: current.configuredHostRAMBytes,
                processId: current.processId,
                processIdentity: current.processIdentity,
                cancelRequested: current.cancelRequested
            )
            return .promoted(updated)
        }
    }

    public func activeForegroundRecord(
        host: String,
        guest: String,
        bootGeneration: UInt64? = nil
    ) throws -> Record? {
        try lock.withLock {
            try activeForegroundRecordUnlocked(host: host, guest: guest, bootGeneration: bootGeneration)
        }
    }

    public func record(leaseId: String) throws -> Record? {
        try lock.withLock {
            try fetchRecordUnlocked(leaseId: leaseId)
        }
    }

    public func records(forJobId jobId: String) throws -> [Record] {
        try lock.withLock {
            let rows = try query("""
                SELECT \(Self.recordColumns)
                FROM guest_reservations
                WHERE job_id=?
                ORDER BY rowid ASC
                """, [jobId])
            return try rows.map(decodeRow)
        }
    }

    public func activeRecords(host: String? = nil, guest: String? = nil) throws -> [Record] {
        try lock.withLock {
            let rows = try query("""
                SELECT \(Self.recordColumns)
                FROM guest_reservations
                WHERE state IN ('queued','reserving','running','paused','suspended','unverified','reprobeRequired')
                  AND (?1 IS NULL OR host=?1)
                  AND (?2 IS NULL OR guest=?2)
                ORDER BY rowid ASC
                """, [host, guest])
            return try rows.map(decodeRow)
        }
    }

    public func queuedRecords() throws -> [Record] {
        try lock.withLock {
            let rows = try query("""
                SELECT \(Self.recordColumns)
                FROM guest_reservations
                WHERE state='queued'
                ORDER BY rowid ASC
                """)
            return try rows.map(decodeRow)
        }
    }

    public func allRecords() throws -> [Record] {
        try lock.withLock {
            let rows = try query("""
                SELECT \(Self.recordColumns)
                FROM guest_reservations
                ORDER BY rowid ASC
                """)
            return try rows.map(decodeRow)
        }
    }

    // MARK: - Durable Guest Instance Persistence

    @discardableResult
    public func upsertGuestInstance(_ instance: GuestInstance) throws -> GuestInstance {
        guard !instance.host.isEmpty, !instance.guest.isEmpty else {
            throw Failure.invalidRecord("Guest instance host and guest must be non-empty")
        }
        return try transaction { try upsertGuestInstanceUnlocked(instance) }
    }

    private func upsertGuestInstanceUnlocked(_ instance: GuestInstance) throws -> GuestInstance {
        let now = nowMs()
        let updatedAt = instance.updatedAtMs > 0 ? instance.updatedAtMs : now
        try query("""
            INSERT INTO guest_instances(
                host, guest, platform, boot_generation, configured_ram_bytes,
                host_ram_reserved_bytes, host_disk_reserved_bytes,
                process_id, process_identity, state, updated_at
            ) VALUES (?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(host, guest) DO UPDATE SET
                platform=excluded.platform,
                boot_generation=excluded.boot_generation,
                configured_ram_bytes=excluded.configured_ram_bytes,
                host_ram_reserved_bytes=excluded.host_ram_reserved_bytes,
                host_disk_reserved_bytes=excluded.host_disk_reserved_bytes,
                process_id=COALESCE(excluded.process_id, guest_instances.process_id),
                process_identity=COALESCE(excluded.process_identity, guest_instances.process_identity),
                state=excluded.state,
                updated_at=excluded.updated_at
            """, [
            instance.host,
            instance.guest,
            instance.platform.rawValue,
            String(instance.bootGeneration),
            String(instance.configuredRAMBytes),
            String(instance.hostRAMReservedBytes),
            String(instance.hostDiskReservedBytes),
            instance.processId.map(String.init),
            instance.processIdentity,
            instance.state.rawValue,
            String(updatedAt),
        ])
        var stored = instance
        stored.updatedAtMs = updatedAt
        return stored
    }

    public func guestInstance(host: String = "local", guest: String) throws -> GuestInstance? {
        try lock.withLock {
            try fetchGuestInstanceUnlocked(host: host, guest: guest)
        }
    }

    public func activeGuestInstances(host: String? = nil) throws -> [GuestInstance] {
        try lock.withLock {
            let rows = try query("""
                SELECT host, guest, platform, boot_generation, configured_ram_bytes,
                       host_ram_reserved_bytes, host_disk_reserved_bytes,
                       process_id, process_identity, state, updated_at
                FROM guest_instances
                WHERE state IN ('reserving','running','paused','suspended','unverified','reprobeRequired')
                  AND (?1 IS NULL OR host=?1)
                ORDER BY rowid ASC
                """, [host])
            return try rows.map(decodeGuestInstanceRow)
        }
    }

    @discardableResult
    public func updateGuestInstanceState(
        host: String = "local",
        guest: String,
        state: ReservationState,
        bootGeneration: UInt64? = nil,
        configuredRAMBytes: UInt64? = nil,
        hostRAMReservedBytes: UInt64? = nil,
        hostDiskReservedBytes: UInt64? = nil,
        processId: Int32? = nil,
        processIdentity: String? = nil
    ) throws -> GuestInstance? {
        try transaction {
            guard let current = try fetchGuestInstanceUnlocked(host: host, guest: guest) else {
                return nil
            }
            let now = nowMs()
            if state == .released {
                let holders = try query("""
                    SELECT 1 FROM guest_reservations WHERE host=? AND guest=?
                    AND state IN ('reserving','running','paused','suspended','unverified','reprobeRequired') LIMIT 1
                    """, [host, guest])
                if !holders.isEmpty { return current }
            }
            let nextBoot = bootGeneration ?? current.bootGeneration
            let nextConfigured = configuredRAMBytes ?? current.configuredRAMBytes
            let nextHostRAM = hostRAMReservedBytes ?? current.hostRAMReservedBytes
            let nextHostDisk = hostDiskReservedBytes ?? current.hostDiskReservedBytes
            let nextPID = processId ?? current.processId
            let nextIdentity = processIdentity ?? current.processIdentity
            try query("""
                UPDATE guest_instances
                SET state=?, boot_generation=?, configured_ram_bytes=?,
                    host_ram_reserved_bytes=?, host_disk_reserved_bytes=?,
                    process_id=?, process_identity=?, updated_at=?
                WHERE host=? AND guest=?
                """, [
                state.rawValue,
                String(nextBoot),
                String(nextConfigured),
                String(nextHostRAM),
                String(nextHostDisk),
                nextPID.map(String.init),
                nextIdentity,
                String(now),
                host,
                guest,
            ])
            return GuestInstance(
                host: current.host,
                guest: current.guest,
                platform: current.platform,
                bootGeneration: nextBoot,
                configuredRAMBytes: nextConfigured,
                hostRAMReservedBytes: nextHostRAM,
                hostDiskReservedBytes: nextHostDisk,
                processId: nextPID,
                processIdentity: nextIdentity,
                state: state,
                updatedAtMs: now
            )
        }
    }

    public func rebindGuestInstance(
        host: String = "local",
        from oldGuest: String,
        to newGuest: String,
        processIdentity: String? = nil
    ) throws {
        guard oldGuest != newGuest else { return }
        try transaction {
            guard let existing = try fetchGuestInstanceUnlocked(host: host, guest: oldGuest) else { return }
            let now = nowMs()
            try query("DELETE FROM guest_instances WHERE host=? AND guest=?", [host, oldGuest])
            try query("""
                INSERT INTO guest_instances(
                    host, guest, platform, boot_generation, configured_ram_bytes,
                    host_ram_reserved_bytes, host_disk_reserved_bytes,
                    process_id, process_identity, state, updated_at
                ) VALUES (?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(host, guest) DO UPDATE SET
                    configured_ram_bytes=MAX(guest_instances.configured_ram_bytes, excluded.configured_ram_bytes),
                    host_ram_reserved_bytes=MAX(guest_instances.host_ram_reserved_bytes, excluded.host_ram_reserved_bytes),
                    host_disk_reserved_bytes=MAX(guest_instances.host_disk_reserved_bytes, excluded.host_disk_reserved_bytes),
                    process_identity=COALESCE(excluded.process_identity, guest_instances.process_identity),
                    state=excluded.state,
                    updated_at=excluded.updated_at
                """, [
                existing.host,
                newGuest,
                existing.platform.rawValue,
                String(existing.bootGeneration),
                String(existing.configuredRAMBytes),
                String(existing.hostRAMReservedBytes),
                String(existing.hostDiskReservedBytes),
                existing.processId.map(String.init),
                processIdentity ?? existing.processIdentity,
                existing.state.rawValue,
                String(now),
            ])
        }
    }

    // MARK: - Private SQLite Helpers

    private func ensureColumnUnlocked(table: String, column: String, definition: String) throws {
        let cols = try query("PRAGMA table_info(\(table))")
        let names = Set(cols.compactMap { $0.count > 1 ? $0[1] : nil })
        if !names.contains(column) {
            try query("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
        }
    }

    private func activeForegroundRecordUnlocked(
        host: String,
        guest: String,
        bootGeneration: UInt64?
    ) throws -> Record? {
        let rows: [[String?]]
        if let bootGeneration {
            rows = try query("""
                SELECT \(Self.recordColumns)
                FROM guest_reservations
                WHERE host=? AND guest=? AND boot_generation=?
                  AND requires_foreground=1
                  AND state IN ('reserving','running','paused','unverified','reprobeRequired')
                ORDER BY rowid ASC
                LIMIT 1
                """, [host, guest, String(bootGeneration)])
        } else {
            rows = try query("""
                SELECT \(Self.recordColumns)
                FROM guest_reservations
                WHERE host=? AND guest=?
                  AND requires_foreground=1
                  AND state IN ('reserving','running','paused','unverified','reprobeRequired')
                ORDER BY rowid ASC
                LIMIT 1
                """, [host, guest])
        }
        guard let first = rows.first else { return nil }
        return try decodeRow(first)
    }

    private func fetchRecordUnlocked(leaseId: String) throws -> Record? {
        let rows = try query("""
            SELECT \(Self.recordColumns)
            FROM guest_reservations
            WHERE lease_id=?
            """, [leaseId])
        guard let first = rows.first else { return nil }
        return try decodeRow(first)
    }

    private func fetchGuestInstanceUnlocked(host: String, guest: String) throws -> GuestInstance? {
        let rows = try query("""
            SELECT host, guest, platform, boot_generation, configured_ram_bytes,
                   host_ram_reserved_bytes, host_disk_reserved_bytes,
                   process_id, process_identity, state, updated_at
            FROM guest_instances
            WHERE host=? AND guest=?
            """, [host, guest])
        guard let first = rows.first else { return nil }
        return try decodeGuestInstanceRow(first)
    }

    private func decodeRow(_ row: [String?]) throws -> Record {
        guard row.count == 20,
              let leaseId = row[0],
              let host = row[1],
              let guest = row[2],
              let platform = row[3].flatMap(FaberPlatform.init),
              let workloadKind = row[4].flatMap(ResourceGovernor.WorkloadKind.init),
              let bootGeneration = row[5].flatMap(UInt64.init),
              let jobId = row[6],
              let ram = row[7].flatMap(UInt64.init),
              let disk = row[8].flatMap(UInt64.init),
              let guestRAM = row[9].flatMap(UInt64.init),
              let guestDisk = row[10].flatMap(UInt64.init),
              let reqFG = row[11],
              let measured = row[12],
              let state = row[13].flatMap(ReservationState.init),
              let created = row[14].flatMap(Int64.init),
              let updated = row[15].flatMap(Int64.init) else {
            throw Failure.invalidRecord("Corrupt guest_reservations row")
        }
        let configuredHostRAM = row[16].flatMap(UInt64.init)
        let processId = row[17].flatMap(Int32.init)
        let processIdentity = row[18]
        let cancelRequested = row[19] == "1"
        return Record(
            host: host,
            guest: guest,
            platform: platform,
            workloadKind: workloadKind,
            bootGeneration: bootGeneration,
            jobId: jobId,
            leaseId: leaseId,
            ramReservedBytes: ram,
            diskReservedBytes: disk,
            guestInternalRAMBytes: guestRAM,
            guestInternalDiskBytes: guestDisk,
            requiresForeground: reqFG == "1",
            measured: measured == "1",
            state: state,
            createdAtMs: created,
            updatedAtMs: updated,
            configuredHostRAMBytes: configuredHostRAM,
            processId: processId,
            processIdentity: processIdentity,
            cancelRequested: cancelRequested
        )
    }

    private func decodeGuestInstanceRow(_ row: [String?]) throws -> GuestInstance {
        guard row.count == 11,
              let host = row[0],
              let guest = row[1],
              let platform = row[2].flatMap(FaberPlatform.init),
              let bootGeneration = row[3].flatMap(UInt64.init),
              let configuredRAM = row[4].flatMap(UInt64.init),
              let hostRAM = row[5].flatMap(UInt64.init),
              let hostDisk = row[6].flatMap(UInt64.init),
              let state = row[9].flatMap(ReservationState.init),
              let updatedAt = row[10].flatMap(Int64.init) else {
            throw Failure.invalidRecord("Corrupt guest_instances row")
        }
        return GuestInstance(
            host: host,
            guest: guest,
            platform: platform,
            bootGeneration: bootGeneration,
            configuredRAMBytes: configuredRAM,
            hostRAMReservedBytes: hostRAM,
            hostDiskReservedBytes: hostDisk,
            processId: row[7].flatMap(Int32.init),
            processIdentity: row[8],
            state: state,
            updatedAtMs: updatedAt
        )
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else {
                throw sqliteError
            }
            do {
                let value = try body()
                guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else {
                    throw sqliteError
                }
                return value
            } catch {
                sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
                throw error
            }
        }
    }

    @discardableResult
    private func query(_ sql: String, _ params: [String?] = []) throws -> [[String?]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw sqliteError
        }
        defer { sqlite3_finalize(stmt) }
        for (index, param) in params.enumerated() {
            let bindIndex = Int32(index + 1)
            let status: Int32
            if let param {
                status = sqlite3_bind_text(stmt, bindIndex, param, -1, Self.transientDestructor)
            } else {
                status = sqlite3_bind_null(stmt, bindIndex)
            }
            guard status == SQLITE_OK else { throw sqliteError }
        }
        var rows: [[String?]] = []
        let columnCount = sqlite3_column_count(stmt)
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                var row: [String?] = []
                row.reserveCapacity(Int(columnCount))
                for col in 0..<columnCount {
                    if let cString = sqlite3_column_text(stmt, col) {
                        row.append(String(cString: cString))
                    } else {
                        row.append(nil)
                    }
                }
                rows.append(row)
            } else if step == SQLITE_DONE {
                break
            } else {
                throw sqliteError
            }
        }
        return rows
    }

    private var sqliteError: Failure {
        let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? "Unknown SQLite error"
        return .sqlite(message)
    }

    private static let schema = """
        CREATE TABLE IF NOT EXISTS reservation_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS guest_reservations (
            lease_id TEXT PRIMARY KEY,
            host TEXT NOT NULL,
            guest TEXT NOT NULL,
            platform TEXT NOT NULL,
            workload_kind TEXT NOT NULL,
            boot_generation INTEGER NOT NULL,
            job_id TEXT NOT NULL,
            ram_reserved_bytes INTEGER NOT NULL,
            disk_reserved_bytes INTEGER NOT NULL,
            guest_internal_ram_bytes INTEGER NOT NULL,
            guest_internal_disk_bytes INTEGER NOT NULL,
            requires_foreground INTEGER NOT NULL,
            measured INTEGER NOT NULL,
            state TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            configured_host_ram_bytes INTEGER,
            process_id INTEGER,
            process_identity TEXT,
            cancel_requested INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS guest_instances (
            host TEXT NOT NULL,
            guest TEXT NOT NULL,
            platform TEXT NOT NULL,
            boot_generation INTEGER NOT NULL,
            configured_ram_bytes INTEGER NOT NULL,
            host_ram_reserved_bytes INTEGER NOT NULL,
            host_disk_reserved_bytes INTEGER NOT NULL,
            process_id INTEGER,
            process_identity TEXT,
            state TEXT NOT NULL,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY (host, guest)
        );
        """

    private static let indexesSchema = """
        CREATE INDEX IF NOT EXISTS idx_guest_reservations_host_guest_state
            ON guest_reservations(host, guest, state);
        CREATE INDEX IF NOT EXISTS idx_guest_reservations_job_id
            ON guest_reservations(job_id);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_guest_reservations_unique_active_fg
            ON guest_reservations(host, guest, boot_generation)
            WHERE requires_foreground = 1
              AND state IN ('reserving', 'running', 'paused', 'unverified', 'reprobeRequired');
        """
}
