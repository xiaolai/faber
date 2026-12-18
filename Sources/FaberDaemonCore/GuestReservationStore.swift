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
            updatedAtMs: Int64 = 0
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
        }
    }

    public enum Failure: Error, Equatable {
        case sqlite(String)
        case notFound(String)
        case invalidRecord(String)
    }

    private let db: OpaquePointer
    private let lock = NSLock()
    private let nowMs: @Sendable () -> Int64
    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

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
            try query("INSERT OR IGNORE INTO reservation_meta(key, value) VALUES ('boot_generation', '1')")
        }
    }

    deinit { sqlite3_close(db) }

    public func currentBootGeneration() throws -> UInt64 {
        try lock.withLock {
            guard let raw = try query("SELECT value FROM reservation_meta WHERE key='boot_generation'").first?.first.flatMap({ $0 }),
                  let value = UInt64(raw) else {
                throw Failure.invalidRecord("Missing boot_generation")
            }
            return value
        }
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
        guard !record.host.isEmpty, !record.guest.isEmpty, !record.jobId.isEmpty, !record.leaseId.isEmpty else {
            throw Failure.invalidRecord("Reservation host, guest, jobId, and leaseId must be non-empty")
        }
        return try transaction {
            let now = nowMs()
            let created = record.createdAtMs > 0 ? record.createdAtMs : now
            let updated = record.updatedAtMs > 0 ? record.updatedAtMs : now
            try query("""
                INSERT INTO guest_reservations(
                    lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
                    ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
                    requires_foreground, measured, state, created_at, updated_at
                ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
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
            ])
            var stored = record
            stored.updatedAtMs = updated
            return Record(
                host: stored.host,
                guest: stored.guest,
                platform: stored.platform,
                workloadKind: stored.workloadKind,
                bootGeneration: stored.bootGeneration,
                jobId: stored.jobId,
                leaseId: stored.leaseId,
                ramReservedBytes: stored.ramReservedBytes,
                diskReservedBytes: stored.diskReservedBytes,
                guestInternalRAMBytes: stored.guestInternalRAMBytes,
                guestInternalDiskBytes: stored.guestInternalDiskBytes,
                requiresForeground: stored.requiresForeground,
                measured: stored.measured,
                state: stored.state,
                createdAtMs: created,
                updatedAtMs: updated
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
        measured: Bool? = nil
    ) throws -> Record {
        try transaction {
            guard var current = try fetchRecordUnlocked(leaseId: leaseId) else {
                throw Failure.notFound(leaseId)
            }
            let now = nowMs()
            let nextBoot = bootGeneration ?? current.bootGeneration
            let nextRAM = ramReservedBytes ?? current.ramReservedBytes
            let nextDisk = diskReservedBytes ?? current.diskReservedBytes
            let nextGuestRAM = guestInternalRAMBytes ?? current.guestInternalRAMBytes
            let nextGuestDisk = guestInternalDiskBytes ?? current.guestInternalDiskBytes
            let nextMeasured = measured ?? current.measured
            try query("""
                UPDATE guest_reservations
                SET state=?, boot_generation=?, ram_reserved_bytes=?, disk_reserved_bytes=?,
                    guest_internal_ram_bytes=?, guest_internal_disk_bytes=?, measured=?, updated_at=?
                WHERE lease_id=?
                """, [
                state.rawValue,
                String(nextBoot),
                String(nextRAM),
                String(nextDisk),
                String(nextGuestRAM),
                String(nextGuestDisk),
                nextMeasured ? "1" : "0",
                String(now),
                leaseId,
            ])
            current.state = state
            current.ramReservedBytes = nextRAM
            current.diskReservedBytes = nextDisk
            current.guestInternalRAMBytes = nextGuestRAM
            current.guestInternalDiskBytes = nextGuestDisk
            current.measured = nextMeasured
            current.updatedAtMs = now
            return Record(
                host: current.host,
                guest: current.guest,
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
                updatedAtMs: now
            )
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
                SELECT lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
                       ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
                       requires_foreground, measured, state, created_at, updated_at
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
                SELECT lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
                       ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
                       requires_foreground, measured, state, created_at, updated_at
                FROM guest_reservations
                WHERE state IN ('queued','reserving','running','paused','suspended','unverified','reprobeRequired')
                  AND (?1 IS NULL OR host=?1)
                  AND (?2 IS NULL OR guest=?2)
                ORDER BY rowid ASC
                """, [host, guest])
            return try rows.map(decodeRow)
        }
    }

    public func allRecords() throws -> [Record] {
        try lock.withLock {
            let rows = try query("""
                SELECT lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
                       ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
                       requires_foreground, measured, state, created_at, updated_at
                FROM guest_reservations
                ORDER BY rowid ASC
                """)
            return try rows.map(decodeRow)
        }
    }

    private func fetchRecordUnlocked(leaseId: String) throws -> Record? {
        let rows = try query("""
            SELECT lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
                   ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
                   requires_foreground, measured, state, created_at, updated_at
            FROM guest_reservations
            WHERE lease_id=?
            """, [leaseId])
        guard let first = rows.first else { return nil }
        return try decodeRow(first)
    }

    private func decodeRow(_ row: [String?]) throws -> Record {
        guard row.count == 16,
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
            updatedAtMs: updated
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
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_guest_reservations_host_guest_state
            ON guest_reservations(host, guest, state);
        CREATE INDEX IF NOT EXISTS idx_guest_reservations_job_id
            ON guest_reservations(job_id);
        """
}
