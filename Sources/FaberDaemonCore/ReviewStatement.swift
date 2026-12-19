#if !FABER_APP_STORE
#if FABER_RUST_CORE
import FaberRust
#endif

// IDs are stable across the SQLite adapter ABI. Bind parameters separately.
enum ReviewStatement: UInt32 {
    case schema = 1
    case createSchema = 2
    case version = 3
    case object = 4
    case usage = 5
    case charge = 6
    case output = 7
    case outputs = 8
    case lookup = 9
    case createOutput = 10
    case updateOutput = 11
    case revision = 12
    case appendRevision = 13
    case issue = 14
    case createIssue = 15
    case updateIssue = 16
    case cursor = 17
    case appendEvent = 18
    case events = 19
    case revisionsPage = 20
    case issuesPage = 21
    case eventsPage = 22
    case replay = 23
    case record = 24

    func sql() throws -> String {
        #if FABER_RUST_CORE
        guard let statement = faber_review_sql_v1(rawValue) else { throw SQLiteLedger.Failure.corruptRecord }
        return String(cString: statement)
        #else
        // Reference implementation for SwiftPM without the product archive.
        switch self {
        case .schema: return """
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
        case .createSchema: return "CREATE TABLE IF NOT EXISTS review_schema (singleton INTEGER PRIMARY KEY CHECK(singleton=1), version INTEGER NOT NULL)"
        case .version: return "SELECT version FROM review_schema WHERE singleton=1"
        case .object: return "SELECT 1 FROM review_objects WHERE profile=? AND root_id=? AND digest=?"
        case .usage: return "SELECT COALESCE(SUM(bytes),0) FROM review_objects WHERE profile=? AND root_id=?"
        case .charge: return "INSERT INTO review_objects(profile, root_id, digest, bytes) VALUES(?,?,?,?)"
        case .output: return "SELECT path, root_id, state_json FROM review_outputs WHERE id=? AND profile=? AND revoked=0"
        case .outputs: return "SELECT path, root_id, state_json FROM review_outputs WHERE profile=? AND revoked=0 ORDER BY rowid DESC"
        case .lookup: return "SELECT path, root_id, state_json FROM review_outputs WHERE path=? AND root_id=? AND profile=? AND revoked=0"
        case .createOutput: return "INSERT INTO review_outputs(id, profile, path, root_id, state_json) VALUES(?,?,?,?,?)"
        case .updateOutput: return "UPDATE review_outputs SET state_json=?, revoked=? WHERE id=? AND revoked=0"
        case .revision: return "SELECT revision_json FROM review_revisions WHERE output_id=? AND revision_id=?"
        case .appendRevision: return "INSERT INTO review_revisions(output_id, generation, revision_id, revision_json) VALUES(?,?,?,?)"
        case .issue: return "SELECT issue_json FROM review_issues WHERE output_id=? AND issue_id=?"
        case .createIssue: return "INSERT INTO review_issues(output_id, issue_id, issue_json) VALUES(?,?,?)"
        case .updateIssue: return "UPDATE review_issues SET issue_json=? WHERE output_id=? AND issue_id=?"
        case .cursor: return "SELECT COALESCE(MAX(cursor),0) FROM review_events WHERE output_id=?"
        case .appendEvent: return "INSERT INTO review_events(output_id, cursor, event_json) SELECT ?1,?2,?3 WHERE CAST(?2 AS INTEGER)=(SELECT COALESCE(MAX(cursor),0)+1 FROM review_events WHERE output_id=?1) RETURNING cursor"
        case .events: return "SELECT cursor, event_json FROM review_events WHERE output_id=? AND cursor>? ORDER BY cursor LIMIT 100"
        case .revisionsPage: return "SELECT revision_json FROM review_revisions WHERE output_id=? ORDER BY generation DESC LIMIT 101 OFFSET ?"
        case .issuesPage: return "SELECT issue_json FROM review_issues WHERE output_id=? ORDER BY rowid DESC LIMIT 101 OFFSET ?"
        case .eventsPage: return "SELECT cursor, event_json FROM review_events WHERE output_id=? ORDER BY cursor DESC LIMIT 101 OFFSET ?"
        case .replay: return "SELECT o.output_id, o.request_digest, o.receipt_json, e.event_json FROM review_ops o LEFT JOIN review_events e ON e.output_id=o.output_id AND e.cursor=json_extract(o.receipt_json,'$.cursor') WHERE o.profile=? AND o.operation_id=?"
        case .record: return "INSERT INTO review_ops(profile, operation_id, request_digest, output_id, receipt_json) SELECT ?1,?2,?3,?4,?5 WHERE EXISTS (SELECT 1 FROM review_events WHERE output_id=?4 AND cursor=json_extract(?5,'$.cursor') AND event_json=?6) RETURNING operation_id"
        }
        #endif
    }
}
#endif
