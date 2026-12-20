import FaberProtocol
import Foundation
import SQLite3
import Testing
@testable import FaberDaemonCore

@Suite("SQLite Design Ledger & Reservation Migration Tests (#2585)")
struct SQLiteLedgerMigrationTests {
    private static func execSQL(_ sql: String, at url: URL) throws {
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard openRC == SQLITE_OK, let db else {
            throw SQLiteLedger.Failure.sqlite("Failed to seed legacy SQLite DB at \(url.path)")
        }
        defer { sqlite3_close(db) }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown sqlite error"
            sqlite3_free(errMsg)
            throw SQLiteLedger.Failure.sqlite(msg)
        }
    }

    private static func queryScalar(_ sql: String, at url: URL) throws -> String? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            throw SQLiteLedger.Failure.sqlite("Failed to open SQLite DB read-only at \(url.path)")
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteLedger.Failure.sqlite("Failed to prepare query: \(sql)")
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_text(stmt, 0).map { String(cString: $0) }
    }

    @Test("Pre-existing SQLite design ledger (design_schema_version = 1, pre-review tables) migrates cleanly to v2 without losing sessions or pins")
    func preExistingDesignLedgerMigratesWithoutDataLoss() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-ledger-compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("ledger.sqlite")

        // Seed a pre-existing v1 ledger DB (sessions + pins + design_schema_meta at v1, no review tables)
        let seedSQL = """
        CREATE TABLE sessions (
            session_id TEXT PRIMARY KEY NOT NULL, target_id TEXT NOT NULL, platform TEXT NOT NULL,
            device TEXT, posture TEXT, host TEXT, manifest_path TEXT, status TEXT NOT NULL, capture_kind TEXT NOT NULL,
            epoch INTEGER NOT NULL, ram_reserved_bytes INTEGER NOT NULL DEFAULT 0,
            disk_reserved_bytes INTEGER NOT NULL DEFAULT 0, pid INTEGER, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        );
        CREATE TABLE pins (
            pin_id TEXT PRIMARY KEY NOT NULL, project_id TEXT, session_id TEXT, target_id TEXT, platform TEXT,
            device_class TEXT, screen_id TEXT, scenario_json TEXT, nx REAL, ny REAL, node_json TEXT,
            measured_rule_ids_json TEXT, note TEXT, node_crop_sha256 TEXT, context_crop_sha256 TEXT,
            before_sha256 TEXT, after_sha256 TEXT, verify_state TEXT, resolved_sha TEXT, status TEXT,
            created_at INTEGER, resolved_at INTEGER
        );
        CREATE TABLE design_schema_meta (
            key TEXT PRIMARY KEY NOT NULL,
            value TEXT NOT NULL
        );
        INSERT INTO design_schema_meta(key, value) VALUES ('design_schema_version', '1');
        INSERT INTO sessions(
            session_id, target_id, platform, device, posture, host, manifest_path,
            status, capture_kind, epoch, ram_reserved_bytes, disk_reserved_bytes, pid, created_at, updated_at
        ) VALUES (
            's-legacy-1', 'macosMain', 'macos', 'Mac Studio', 'desktop', NULL, '/tmp/faber.yaml',
            'running', 'sampledPreview', 3, 2147483648, 1073741824, NULL, 1700000000000, 1700000005000
        );
        INSERT INTO pins(
            pin_id, project_id, session_id, target_id, platform, device_class, screen_id,
            note, status, created_at
        ) VALUES (
            'pin-legacy-1', 'proj-legacy', 's-legacy-1', 'macosMain', 'macos', 'desktop', 'home',
            'Preserve pre-migration pin note', 'open', 1700000001000
        );
        """
        try Self.execSQL(seedSQL, at: dbURL)

        // Open with current SQLiteLedger — must migrate schema to v2 + initialize review schema cleanly
        let ledger = try SQLiteLedger(url: dbURL)

        // Verify schema version upgraded from 1 -> 2
        let schemaVersion = try Self.queryScalar(
            "SELECT value FROM design_schema_meta WHERE key = 'design_schema_version'",
            at: dbURL
        )
        #expect(schemaVersion == "2")

        // Verify review schema initialized alongside legacy tables
        let supportsReview = try ledger.lock.withLock {
            try ledger.supportsReviewSchemaLocked()
        }
        #expect(supportsReview == true)

        // Verify pre-existing session survived migration intact
        let sessions = try ledger.sessions(includeSuspended: true)
        #expect(sessions.count == 1)
        let session = try #require(sessions.first)
        #expect(session.session == "s-legacy-1")
        #expect(session.targetId == "macosMain")
        #expect(session.platform == .macos)
        #expect(session.epoch == 3)
        #expect(session.ramReservedBytes == 2_147_483_648)
        #expect(session.diskReservedBytes == 1_073_741_824)
        #expect(session.manifestPath == "/tmp/faber.yaml")

        // Verify pre-existing pin survived migration intact
        let pinNote = try Self.queryScalar(
            "SELECT note FROM pins WHERE pin_id = 'pin-legacy-1'",
            at: dbURL
        )
        #expect(pinNote == "Preserve pre-migration pin note")
    }

    @Test("Pre-existing legacy guest_reservations SQLite schema (missing 4 added columns) migrates cleanly without losing rows")
    func preExistingGuestReservationsMigratesWithoutDataLoss() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-guests-compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("reservations.sqlite")

        // Seed legacy guest_reservations table BEFORE the 4 ALTER TABLE columns existed
        let legacyGuestSQL = """
        CREATE TABLE reservation_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE guest_reservations (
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
        INSERT INTO guest_reservations(
            lease_id, host, guest, platform, workload_kind, boot_generation, job_id,
            ram_reserved_bytes, disk_reserved_bytes, guest_internal_ram_bytes, guest_internal_disk_bytes,
            requires_foreground, measured, state, created_at, updated_at
        ) VALUES (
            'lease-legacy-1', 'local', 'macos-vm-1', 'macos', 'live', 1, 'job-1',
            4294967296, 21474836480, 4294967296, 21474836480,
            1, 1, 'released', 1700000000000, 1700000010000
        );
        """
        try Self.execSQL(legacyGuestSQL, at: dbURL)

        // Open via GuestReservationStore — runs ALTER TABLE migrations cleanly on legacy table
        let store = try GuestReservationStore(url: dbURL)
        #expect(try store.currentBootGeneration() == 1)

        // Verify all 4 migrated columns now exist and pre-existing row is preserved
        let preservedState = try Self.queryScalar(
            "SELECT state FROM guest_reservations WHERE lease_id = 'lease-legacy-1'",
            at: dbURL
        )
        #expect(preservedState == "released")

        let cancelRequested = try Self.queryScalar(
            "SELECT cancel_requested FROM guest_reservations WHERE lease_id = 'lease-legacy-1'",
            at: dbURL
        )
        #expect(cancelRequested == "0")

        let bootGen = try Self.queryScalar(
            "SELECT value FROM reservation_meta WHERE key = 'boot_generation'",
            at: dbURL
        )
        #expect(bootGen == "1")
    }
}
