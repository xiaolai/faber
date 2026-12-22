use faber_review_core::storage::{fits, more, transact, PAGE};
use std::ffi::c_void;

#[no_mangle]
pub extern "C" fn faber_review_transaction_v1(
    context: *mut c_void,
    run: Option<extern "C" fn(*mut c_void, u32) -> u32>,
) -> u32 {
    let Some(run) = run else { return 0 };
    u32::from(transact(|step| run(context, step as u32) == 1))
}

#[no_mangle]
pub extern "C" fn faber_review_fits_v1(used: u64, bytes: u64) -> u32 {
    u32::from(fits(used, bytes))
}

#[no_mangle]
pub extern "C" fn faber_review_page_v1(count: u64) -> u64 {
    if more(count) {
        PAGE
    } else {
        0
    }
}

// Statements are immutable, NUL-terminated and live for the process lifetime.
// No user value is interpolated into SQL. The host binds all arguments.
#[no_mangle]
pub extern "C" fn faber_review_sql_v1(operation: u32) -> *const std::ffi::c_char {
    match operation {
        1 => c"CREATE TABLE review_outputs (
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
INSERT INTO review_schema(singleton, version) VALUES (1, 1);".as_ptr(),
        2 => c"CREATE TABLE IF NOT EXISTS review_schema (singleton INTEGER PRIMARY KEY CHECK(singleton=1), version INTEGER NOT NULL)".as_ptr(),
        3 => c"SELECT version FROM review_schema WHERE singleton=1".as_ptr(),
        4 => c"SELECT 1 FROM review_objects WHERE profile=? AND root_id=? AND digest=?".as_ptr(),
        5 => c"SELECT COALESCE(SUM(bytes),0) FROM review_objects WHERE profile=? AND root_id=?".as_ptr(),
        6 => c"INSERT INTO review_objects(profile, root_id, digest, bytes) VALUES(?,?,?,?)".as_ptr(),
        7 => c"SELECT path, root_id, state_json FROM review_outputs WHERE id=? AND profile=? AND revoked=0".as_ptr(),
        8 => c"SELECT path, root_id, state_json FROM review_outputs WHERE profile=? AND revoked=0 ORDER BY rowid DESC".as_ptr(),
        9 => c"SELECT path, root_id, state_json FROM review_outputs WHERE path=? AND root_id=? AND profile=? AND revoked=0".as_ptr(),
        10 => c"INSERT INTO review_outputs(id, profile, path, root_id, state_json) VALUES(?,?,?,?,?)".as_ptr(),
        11 => c"UPDATE review_outputs SET state_json=?, revoked=? WHERE id=? AND revoked=0".as_ptr(),
        12 => c"SELECT revision_json FROM review_revisions WHERE output_id=? AND revision_id=?".as_ptr(),
        13 => c"INSERT INTO review_revisions(output_id, generation, revision_id, revision_json) VALUES(?,?,?,?)".as_ptr(),
        14 => c"SELECT issue_json FROM review_issues WHERE output_id=? AND issue_id=?".as_ptr(),
        15 => c"INSERT INTO review_issues(output_id, issue_id, issue_json) VALUES(?,?,?)".as_ptr(),
        16 => c"UPDATE review_issues SET issue_json=? WHERE output_id=? AND issue_id=?".as_ptr(),
        17 => c"SELECT COALESCE(MAX(cursor),0) FROM review_events WHERE output_id=?".as_ptr(),
        18 => c"INSERT INTO review_events(output_id, cursor, event_json) SELECT ?1,?2,?3 WHERE CAST(?2 AS INTEGER)=(SELECT COALESCE(MAX(cursor),0)+1 FROM review_events WHERE output_id=?1) RETURNING cursor".as_ptr(),
        19 => c"SELECT cursor, event_json FROM review_events WHERE output_id=? AND cursor>? ORDER BY cursor LIMIT 100".as_ptr(),
        20 => c"SELECT revision_json FROM review_revisions WHERE output_id=? ORDER BY generation DESC LIMIT 101 OFFSET ?".as_ptr(),
        21 => c"SELECT issue_json FROM review_issues WHERE output_id=? ORDER BY rowid DESC LIMIT 101 OFFSET ?".as_ptr(),
        22 => c"SELECT cursor, event_json FROM review_events WHERE output_id=? ORDER BY cursor DESC LIMIT 101 OFFSET ?".as_ptr(),
        23 => c"SELECT o.output_id, o.request_digest, o.receipt_json, e.event_json FROM review_ops o LEFT JOIN review_events e ON e.output_id=o.output_id AND e.cursor=json_extract(o.receipt_json,'$.cursor') WHERE o.profile=? AND o.operation_id=?".as_ptr(),
        24 => c"INSERT INTO review_ops(profile, operation_id, request_digest, output_id, receipt_json) SELECT ?1,?2,?3,?4,?5 WHERE EXISTS (SELECT 1 FROM review_events WHERE output_id=?4 AND cursor=json_extract(?5,'$.cursor') AND event_json=?6) RETURNING operation_id".as_ptr(),
        _ => std::ptr::null(),
    }
}

#[repr(C)]
#[derive(Default)]
pub struct FaberReviewWindow {
    pub first: u64,
    pub cursor: u64,
    pub count: u64,
    pub page: u64,
}

#[no_mangle]
pub extern "C" fn faber_review_window_v1(
    head: u64,
    position: u64,
    history: u32,
) -> FaberReviewWindow {
    let Some(w) = faber_review_core::storage::Window::events(head, position, history == 1) else {
        return FaberReviewWindow::default();
    };
    FaberReviewWindow {
        first: w.first,
        cursor: w.cursor,
        count: w.count,
        page: PAGE,
    }
}

#[no_mangle]
pub extern "C" fn faber_review_watch_v1(following: u32, foreground: u32, recent: u32) -> u32 {
    faber_review_core::storage::watch(following == 1, foreground == 1, recent == 1).into()
}
mod sqlite;

#[no_mangle]
pub extern "C" fn faber_journal_matches_v1(
    session: bool,
    identifier: bool,
    snapshot: bool,
    epoch: bool,
    sent: bool,
    effect: bool,
    settle: bool,
) -> bool {
    faber_review_core::actions::faber_journal_matches_v1(
        session, identifier, snapshot, epoch, sent, effect, settle,
    )
}

#[no_mangle]
pub extern "C" fn faber_journal_replay_v1(
    saved: bool,
    request: bool,
    unsent: bool,
    unverified: bool,
    payload: bool,
    valid: bool,
    snapshot: bool,
    epoch: bool,
) -> u8 {
    faber_review_core::actions::replay(faber_review_core::actions::JournalFacts {
        saved,
        request,
        unsent,
        unverified,
        payload,
        valid,
        snapshot,
        epoch,
    })
}

#[no_mangle]
pub extern "C" fn faber_journal_ack_v1(stale: bool, matched: bool, typing: bool) -> u8 {
    faber_review_core::actions::faber_journal_ack_v1(stale, matched, typing)
}

#[no_mangle]
pub extern "C" fn faber_journal_start_v1(
    target: bool,
    empty: bool,
    unverified: bool,
    manifest: bool,
) -> u8 {
    faber_review_core::actions::start(target, empty, unverified, manifest)
}
#[no_mangle]
pub extern "C" fn faber_journal_cached_v1(
    present: bool,
    decoded: bool,
    platform: bool,
    pending: bool,
) -> u8 {
    faber_review_core::actions::cached(present, decoded, platform, pending)
}
#[no_mangle]
pub extern "C" fn faber_journal_fresh_v1(
    now: i64,
    expiry: i64,
    session: bool,
    platform: bool,
    epoch: bool,
    reference: bool,
) -> bool {
    now >= 0
        && expiry >= 0
        && faber_review_core::actions::fresh(
            now as u64,
            expiry as u64,
            session,
            platform,
            epoch,
            reference,
        )
}
