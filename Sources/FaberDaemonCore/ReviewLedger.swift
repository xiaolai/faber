#if !FABER_APP_STORE
import FaberProtocol
import Foundation
import SQLite3

extension SQLiteLedger {
    // Independent from design sessions, pins, snapshots and their migration history.
    // Older daemons can continue to serve those tables if a newer review schema exists.
    func migrateReviewSchemaLocked() throws {
        try query("CREATE TABLE IF NOT EXISTS review_schema (singleton INTEGER PRIMARY KEY CHECK(singleton=1), version INTEGER NOT NULL)")
        guard try query("SELECT version FROM review_schema WHERE singleton=1").isEmpty else { return }
        let schema = """
            CREATE TABLE review_outputs (
                id TEXT PRIMARY KEY NOT NULL, profile TEXT NOT NULL, path TEXT NOT NULL,
                root_id TEXT NOT NULL, revoked INTEGER NOT NULL DEFAULT 0, state_json TEXT NOT NULL
            );
            CREATE UNIQUE INDEX review_authorized_path ON review_outputs(profile, path, root_id) WHERE revoked=0;
            CREATE TABLE review_objects (
                profile TEXT NOT NULL, root_id TEXT NOT NULL, digest TEXT NOT NULL, bytes INTEGER NOT NULL CHECK(bytes>0),
                PRIMARY KEY(profile, root_id, digest)
            );
            CREATE TABLE review_revisions (
                output_id TEXT NOT NULL REFERENCES review_outputs(id), generation INTEGER NOT NULL,
                revision_id TEXT NOT NULL UNIQUE, revision_json TEXT NOT NULL,
                PRIMARY KEY(output_id, generation)
            );
            CREATE TABLE review_issues (
                output_id TEXT NOT NULL REFERENCES review_outputs(id), issue_id TEXT PRIMARY KEY NOT NULL,
                issue_json TEXT NOT NULL
            );
            CREATE INDEX review_issues_by_output ON review_issues(output_id);
            CREATE TABLE review_events (
                output_id TEXT NOT NULL REFERENCES review_outputs(id), cursor INTEGER NOT NULL,
                event_json TEXT NOT NULL, PRIMARY KEY(output_id, cursor)
            );
            CREATE TABLE review_ops (
                profile TEXT NOT NULL, operation_id TEXT NOT NULL, request_digest TEXT NOT NULL,
                output_id TEXT NOT NULL REFERENCES review_outputs(id), receipt_json TEXT NOT NULL,
                PRIMARY KEY(profile, operation_id)
            );
            INSERT INTO review_schema(singleton, version) VALUES (1, 1);
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { throw sqliteError }
    }

    func supportsReviewSchemaLocked() throws -> Bool {
        try query("SELECT version FROM review_schema WHERE singleton=1").first?[0] == "1"
    }

    /// Account once per digest in each authorized folder. Check before staging a
    /// new object and again in the transaction that makes it visible.
    func reviewBudget(profile: String, root: String, digest: String, bytes: Int, commit: Bool) throws -> Bool {
        let key = [profile, root, digest]
        guard try query("SELECT 1 FROM review_objects WHERE profile=? AND root_id=? AND digest=?", key).isEmpty
        else { return true }
        let used = try query("SELECT COALESCE(SUM(bytes),0) FROM review_objects WHERE profile=? AND root_id=?",
                             [profile, root])
        guard let raw = used.first?[0], let count = Int(raw) else { throw Failure.corruptRecord }
        guard count <= 2 * 1024 * 1024 * 1024 - bytes else { return false }
        if commit {
            try query("INSERT INTO review_objects(profile, root_id, digest, bytes) VALUES(?,?,?,?)", key + [String(bytes)])
        }
        return true
    }

    // All helpers below run inside the caller's transaction, including replay checks.
    private func reviewDecode<T: Decodable>(_ text: String?) throws -> T {
        guard let text else { throw Failure.corruptRecord }
        return try JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    private func reviewSource(_ row: [String?]) throws -> ReviewSource {
        guard let path = row[0], let rootID = row[1] else { throw Failure.corruptRecord }
        return ReviewSource(path: path, rootID: rootID, output: try reviewDecode(row[2]))
    }

    func reviewSource(id: String, profile: String) throws -> ReviewSource? {
        try query("""
            SELECT path, root_id, state_json FROM review_outputs
             WHERE id=? AND profile=? AND revoked=0
            """, [id, profile]).first.map(reviewSource)
    }

    func reviewSources(profile: String) throws -> [ReviewSource] {
        try query("""
            SELECT path, root_id, state_json FROM review_outputs WHERE profile=? AND revoked=0 ORDER BY rowid DESC
            """, [profile]).map(reviewSource)
    }

    func reviewSource(path: String, rootID: String, profile: String) throws -> ReviewSource? {
        try query("""
            SELECT path, root_id, state_json FROM review_outputs
             WHERE path=? AND root_id=? AND profile=? AND revoked=0
            """, [path, rootID, profile]).first.map(reviewSource)
    }

    func insertReviewSource(_ source: ReviewSource, profile: String) throws {
        try query("""
            INSERT INTO review_outputs(id, profile, path, root_id, state_json) VALUES(?,?,?,?,?)
            """, [source.output.id, profile, source.path, source.rootID, try Self.json(source.output)])
    }

    func updateReviewOutput(_ output: ReviewOutput, revoked: Bool = false) throws {
        try query("UPDATE review_outputs SET state_json=?, revoked=? WHERE id=? AND revoked=0",
                  [try Self.json(output), revoked ? "1" : "0", output.id])
    }

    func reviewRevision(_ id: String, output: String) throws -> ReviewRevision? {
        try query("SELECT revision_json FROM review_revisions WHERE output_id=? AND revision_id=?",
                  [output, id]).first.map { try reviewDecode($0[0]) }
    }

    func insertReviewRevision(_ revision: ReviewRevision) throws {
        try query("""
            INSERT INTO review_revisions(output_id, generation, revision_id, revision_json) VALUES(?,?,?,?)
            """, [revision.outputId, String(revision.sequence), revision.id, try Self.json(revision)])
    }

    func reviewIssue(_ id: String, output: String) throws -> ReviewIssue? {
        try query("SELECT issue_json FROM review_issues WHERE output_id=? AND issue_id=?",
                  [output, id]).first.map { try reviewDecode($0[0]) }
    }

    func insertReviewIssue(_ issue: ReviewIssue, output: String) throws {
        try query("INSERT INTO review_issues(output_id, issue_id, issue_json) VALUES(?,?,?)",
                  [output, issue.id, try Self.json(issue)])
    }

    func updateReviewIssue(_ issue: ReviewIssue, output: String) throws {
        try query("UPDATE review_issues SET issue_json=? WHERE output_id=? AND issue_id=?",
                  [try Self.json(issue), output, issue.id])
    }

    func reviewCursor(_ output: String) throws -> Int {
        guard let raw = try query("SELECT COALESCE(MAX(cursor),0) FROM review_events WHERE output_id=?", [output])
            .first?[0], let cursor = Int(raw) else { throw Failure.corruptRecord }
        return cursor
    }

    func insertReviewEvent(_ event: ReviewEvent) throws {
        try query("INSERT INTO review_events(output_id, cursor, event_json) VALUES(?,?,?)",
                  [event.outputId, String(event.sequence), try Self.json(event)])
    }

    func reviewEvents(output: String, after: Int) throws -> [ReviewEvent] {
        try query("""
            SELECT event_json FROM review_events WHERE output_id=? AND cursor>? ORDER BY cursor LIMIT 100
            """, [output, String(after)]).map { try reviewDecode($0[0]) }
    }

    func reviewHistory(output: String, receipt: inout ReviewReceipt, offset: Int = 0) throws {
        let values = [output, String(offset)]
        let revisions = try query("""
            SELECT revision_json FROM review_revisions WHERE output_id=? ORDER BY generation DESC LIMIT 101 OFFSET ?
            """, values)
        let issues = try query("""
            SELECT issue_json FROM review_issues WHERE output_id=? ORDER BY rowid DESC LIMIT 101 OFFSET ?
            """, values)
        let events = try query("""
            SELECT event_json FROM review_events WHERE output_id=? ORDER BY cursor DESC LIMIT 101 OFFSET ?
            """, values)
        receipt.revisions = try revisions.prefix(100).reversed().map { try reviewDecode($0[0]) }
        receipt.issues = try issues.prefix(100).reversed().map { try reviewDecode($0[0]) }
        receipt.events = try events.prefix(100).reversed().map { try reviewDecode($0[0]) }
        receipt.nextOffset = [revisions.count, issues.count, events.count].contains(101) ? offset + 100 : nil
    }

    func reviewReplay(profile: String, operation: String) throws -> (String, String, ReviewReceipt)? {
        guard let row = try query("""
            SELECT output_id, request_digest, receipt_json FROM review_ops WHERE profile=? AND operation_id=?
            """, [profile, operation]).first else { return nil }
        guard let id = row[0], let digest = row[1] else { throw Failure.corruptRecord }
        return (id, digest, try reviewDecode(row[2]))
    }

    func insertReviewOperation(profile: String, operation: String, digest: String,
                               output: String, receipt: ReviewReceipt) throws {
        try query("""
            INSERT INTO review_ops(profile, operation_id, request_digest, output_id, receipt_json) VALUES(?,?,?,?,?)
            """, [profile, operation, digest, output, try Self.json(receipt)])
    }
}
#endif
