//! Rust owns SQLite handles, migrations, bindings, execution and transactions.
//! The native application supplies the system SQLite library and a lock per
//! connection. Every callback is synchronous, including the transaction body.
mod catalog;
mod update;
use super::faber_review_sql_v1;
use faber_review_core::storage::{transact, Step};
use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::ptr::{null, null_mut};

const MAX_STMT_CACHE: usize = 128;

type Handle = *mut c_void;
type Cell = extern "C" fn(Handle, c_int, *const u8, c_int);
type Apply = extern "C" fn(Handle) -> u32;
#[link(name = "sqlite3")]
extern "C" {
    fn sqlite3_open_v2(
        path: *const c_char,
        out: *mut Handle,
        flags: c_int,
        vfs: *const c_char,
    ) -> c_int;
    fn sqlite3_close(db: Handle) -> c_int;
    fn sqlite3_busy_timeout(db: Handle, ms: c_int) -> c_int;
    fn sqlite3_exec(
        db: Handle,
        sql: *const c_char,
        callback: Option<extern "C" fn(Handle, c_int, *mut *mut c_char, *mut *mut c_char) -> c_int>,
        ctx: Handle,
        err: *mut *mut c_char,
    ) -> c_int;
    fn sqlite3_prepare_v2(
        db: Handle,
        sql: *const c_char,
        n: c_int,
        out: *mut Handle,
        tail: *mut *const c_char,
    ) -> c_int;
    fn sqlite3_finalize(stmt: Handle) -> c_int;
    fn sqlite3_reset(stmt: Handle) -> c_int;
    fn sqlite3_clear_bindings(stmt: Handle) -> c_int;
    fn sqlite3_bind_parameter_count(stmt: Handle) -> c_int;
    fn sqlite3_bind_null(stmt: Handle, i: c_int) -> c_int;
    fn sqlite3_bind_text(
        stmt: Handle,
        i: c_int,
        text: *const c_char,
        n: c_int,
        destructor: Option<extern "C" fn(Handle)>,
    ) -> c_int;
    fn sqlite3_step(stmt: Handle) -> c_int;
    fn sqlite3_column_count(stmt: Handle) -> c_int;
    fn sqlite3_column_text(stmt: Handle, i: c_int) -> *const u8;
    fn sqlite3_column_type(stmt: Handle, i: c_int) -> c_int;
    fn sqlite3_column_bytes(stmt: Handle, i: c_int) -> c_int;
    fn sqlite3_errmsg(db: Handle) -> *const c_char;
    fn sqlite3_changes(db: Handle) -> c_int;
}
struct Connection(Handle, RefCell<HashMap<CString, Statement>>, bool);
impl Connection {
    fn new(handle: Handle, read_only: bool) -> Self {
        Self(handle, RefCell::new(HashMap::new()), read_only)
    }
}
impl Drop for Connection {
    fn drop(&mut self) {
        // Finalize all cached prepared statements strictly before closing the SQLite handle.
        self.1.get_mut().clear();
        unsafe {
            if !self.2 {
                let _ = sqlite3_exec(
                    self.0,
                    c"PRAGMA wal_checkpoint(TRUNCATE)".as_ptr(),
                    None,
                    null_mut(),
                    null_mut(),
                );
            }
            sqlite3_close(self.0);
        }
    }
}
struct Statement(Handle);
impl Drop for Statement {
    fn drop(&mut self) {
        unsafe {
            sqlite3_finalize(self.0);
        }
    }
}
struct CachedStmt<'a> {
    conn: &'a Connection,
    sql: &'a CStr,
    stmt: Option<Statement>,
}
impl Drop for CachedStmt<'_> {
    fn drop(&mut self) {
        let Some(stmt) = self.stmt.take() else {
            return;
        };
        // Reset and clear SQLITE_STATIC bindings before returning the statement to the cache
        // so borrowed slices can never outlive `query()`.
        unsafe {
            sqlite3_reset(stmt.0);
            sqlite3_clear_bindings(stmt.0);
        }
        let mut cache = self.conn.1.borrow_mut();
        if cache.len() < MAX_STMT_CACHE && !cache.contains_key(self.sql) {
            cache.insert(self.sql.to_owned(), stmt);
        }
    }
}
impl Connection {
    fn exec(&self, sql: &CStr) -> bool {
        unsafe { sqlite3_exec(self.0, sql.as_ptr(), None, null_mut(), null_mut()) == 0 }
    }
    fn batch(&self, sql: &str) -> bool {
        CString::new(sql).is_ok_and(|s| self.exec(&s))
    }
    fn transaction(&self, mut body: impl FnMut() -> bool) -> u32 {
        let mut status = 0;
        let ok = transact(|step| match step {
            Step::Begin => self.exec(c"BEGIN IMMEDIATE"),
            Step::Apply => {
                let applied = body();
                if !applied {
                    status = 2;
                }
                applied
            }
            Step::Commit => self.exec(c"COMMIT"),
            Step::Rollback => {
                if !self.exec(c"ROLLBACK") {
                    status = 0;
                }
                true
            }
            _ => false,
        });
        if ok {
            1
        } else {
            status
        }
    }
    fn query(
        &self,
        sql: &CStr,
        bytes: &[u8],
        lengths: &[i32],
        mut visit: impl FnMut(i32, Option<&[u8]>),
    ) -> bool {
        // SQLITE_STATIC is safe because 'bytes' is borrowed until CachedStmt resets & clears bindings.
        unsafe {
            let cached = self.1.borrow_mut().remove(sql);
            let stmt = match cached {
                Some(s) => s,
                None => {
                    let mut raw = null_mut();
                    if sqlite3_prepare_v2(self.0, sql.as_ptr(), -1, &mut raw, null_mut()) != 0
                        || raw.is_null()
                    {
                        return false;
                    }
                    Statement(raw)
                }
            };
            let raw = stmt.0;
            let _guard = CachedStmt {
                conn: self,
                sql,
                stmt: Some(stmt),
            };
            if sqlite3_bind_parameter_count(raw) as usize != lengths.len() {
                return false;
            }
            let mut data = bytes;
            for (i, &n) in lengths.iter().enumerate() {
                let index = (i + 1) as i32;
                let rc = if n == -1 {
                    sqlite3_bind_null(raw, index)
                } else {
                    if n < 0 || n as usize > data.len() {
                        return false;
                    }
                    let (part, tail) = data.split_at(n as usize);
                    data = tail;
                    let ptr = if part.is_empty() {
                        c"".as_ptr()
                    } else {
                        part.as_ptr().cast()
                    };
                    sqlite3_bind_text(raw, index, ptr, n, None)
                };
                if rc != 0 {
                    return false;
                }
            }
            if !data.is_empty() {
                return false;
            }
            loop {
                match sqlite3_step(raw) {
                    101 => return true,
                    100 => {
                        for i in 0..sqlite3_column_count(raw) {
                            if sqlite3_column_type(raw, i) == 5 {
                                visit(i, None);
                                continue;
                            }
                            let ptr = sqlite3_column_text(raw, i);
                            if ptr.is_null() {
                                return false;
                            }
                            let len = sqlite3_column_bytes(raw, i);
                            visit(i, Some(std::slice::from_raw_parts(ptr, len as usize)));
                        }
                    }
                    _ => return false,
                }
            }
        }
    }
    fn first(&self, sql: &CStr) -> Option<Option<Vec<u8>>> {
        let mut value = None;
        self.query(sql, &[], &[], |_, cell| value = cell.map(<[u8]>::to_vec))
            .then_some(value)
    }
    fn migrate(&self, kind: u32) -> bool {
        if kind == 2 {
            if !self.batch(include_str!("guests.sql")) {
                return false;
            }
            let mut cols = Vec::new();
            if !self.query(
                c"PRAGMA table_info(guest_reservations)",
                &[],
                &[],
                |i, v| {
                    if i == 1 {
                        if let Some(v) = v {
                            cols.push(v.to_vec())
                        }
                    }
                },
            ) {
                return false;
            }
            for (key, ty) in [
                ("configured_host_ram_bytes", "INTEGER"),
                ("process_id", "INTEGER"),
                ("process_identity", "TEXT"),
                ("cancel_requested", "INTEGER NOT NULL DEFAULT 0"),
            ] {
                if !cols.iter().any(|s| s == key.as_bytes())
                    && !self.batch(&format!(
                        "ALTER TABLE guest_reservations ADD COLUMN {key} {ty}"
                    ))
                {
                    return false;
                }
            }
            return self.batch(include_str!("indexes.sql"))&&self.exec(c"INSERT OR IGNORE INTO reservation_meta(key, value) VALUES ('boot_generation', '1')");
        }
        if !self.batch(include_str!("ledger.sql")) || !self.batch(include_str!("design.sql")) ||
           !self.exec(c"INSERT OR REPLACE INTO design_schema_meta(key, value) VALUES ('design_schema_version', '2')"){return false}
        if kind != 3 {
            let mut session_cols = Vec::new();
            if !self.query(c"PRAGMA table_info(sessions)", &[], &[], |i, v| {
                if i == 1 {
                    if let Some(v) = v {
                        session_cols.push(v.to_vec());
                    }
                }
            }) {
                return false;
            }
            if !session_cols.iter().any(|s| s == b"stop_reason")
                && !self.batch("ALTER TABLE sessions ADD COLUMN stop_reason TEXT")
            {
                return false;
            }
        }
        if kind == 1 {
            return true;
        }
        let sql = |n| unsafe { CStr::from_ptr(faber_review_sql_v1(n)) };
        self.exec(sql(2))
            && match self.first(sql(3)) {
                Some(None) => self.exec(sql(1)),
                Some(Some(_)) => true,
                None => false,
            }
    }
}

/// # Safety
/// Path points to a NUL-terminated file name. The returned connection is
/// exclusively owned and must be closed once after all callbacks finish.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_open_v1(path: *const c_char, kind: u32) -> Handle {
    if path.is_null() || kind > 3 {
        return null_mut();
    }
    if kind == 3 {
        // SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW (0x0100_0001): read-only projection, zero migrations.
        let mut handle = null_mut();
        let rc = unsafe { sqlite3_open_v2(path, &mut handle, 0x0100_0001, null()) };
        if handle.is_null() {
            return null_mut();
        }
        let db = Connection::new(handle, true);
        if rc != 0
            || unsafe { sqlite3_busy_timeout(handle, 5000) } != 0
            || !db.exec(c"PRAGMA query_only=ON; PRAGMA foreign_keys=ON;")
        {
            return null_mut();
        }
        return Box::into_raw(Box::new(db)).cast();
    }
    let mut handle = null_mut();
    // READWRITE | CREATE | NOFOLLOW
    let rc = unsafe { sqlite3_open_v2(path, &mut handle, 0x0100_0006, null()) };
    if handle.is_null() {
        return null_mut();
    }
    let db = Connection::new(handle, false);
    if rc != 0
        || unsafe { sqlite3_busy_timeout(handle, 5000) } != 0
        || db.first(c"PRAGMA journal_mode=WAL") != Some(Some(b"wal".to_vec()))
        || !db.exec(c"PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA journal_size_limit=4194304;")
        || db.transaction(|| db.migrate(kind)) != 1
    {
        return null_mut();
    }
    db.1.borrow_mut().clear();
    let _ = db.exec(c"PRAGMA wal_checkpoint(TRUNCATE);");
    Box::into_raw(Box::new(db)).cast()
}
/// # Safety
/// Consume a valid owned connection. No active calls are allowed.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_close_v1(db: Handle) {
    if !db.is_null() {
        drop(unsafe { Box::from_raw(db.cast::<Connection>()) });
    }
}
/// # Safety
/// Connection must be live and locked. Copy the result before the next query.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_error_v1(db: Handle) -> *const c_char {
    let Some(db) = (unsafe { db.cast::<Connection>().as_ref() }) else {
        return null();
    };
    unsafe { sqlite3_errmsg(db.0) }
}
/// # Safety
/// Connection must be live and locked.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_changes_v1(db: Handle) -> i32 {
    let Some(db) = (unsafe { db.cast::<Connection>().as_ref() }) else {
        return 0;
    };
    unsafe { sqlite3_changes(db.0) }
}
/// # Safety
/// Hold the host lock across the transaction. The callback can query this
/// connection, but cannot close it, retain context, or release the lock.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_transaction_v1(
    db: Handle,
    ctx: Handle,
    body: Option<Apply>,
) -> u32 {
    let (Some(db), Some(body)) = (unsafe { db.cast::<Connection>().as_ref() }, body) else {
        return 0;
    };
    db.transaction(|| body(ctx) == 1)
}
/// # Safety
/// Connection is live and locked. SQL is NUL-terminated. Buffers are
/// readable for the specified sizes. Visitor copies cells before returning.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_query_v1(
    db: Handle,
    sql: *const c_char,
    bytes: *const u8,
    len: usize,
    lengths: *const i32,
    count: usize,
    ctx: Handle,
    visit: Option<Cell>,
) -> u32 {
    let (Some(db), Some(visit)) = (unsafe { db.cast::<Connection>().as_ref() }, visit) else {
        return 0;
    };
    if sql.is_null()
        || len > isize::MAX as usize
        || count > isize::MAX as usize / 4
        || (count != 0 && lengths.is_null())
        || (len != 0 && bytes.is_null())
    {
        return 0;
    }
    let bytes = if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(bytes, len) }
    };
    let lengths = if count == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(lengths, count) }
    };
    u32::from(db.query(
        unsafe { CStr::from_ptr(sql) },
        bytes,
        lengths,
        |index, cell| match cell {
            None => visit(ctx, index, null(), -1),
            Some(s) => visit(ctx, index, s.as_ptr(), s.len() as i32),
        },
    ))
}

impl Connection {
    fn reconcile(&self, now: &[u8], all: bool) -> bool {
        // Freeze before changing job states so a crash cannot expose an
        // uncertain operation as redispatchable. All edits share one epoch.
        let run = |sql: &CStr| self.query(sql, now, &[now.len() as i32], |_, _| {});
        (!all||run(c"UPDATE sessions SET epoch=epoch+1,updated_at=? WHERE status='running'"))
        && run(c"UPDATE design_sessions SET epoch=epoch+1,updated_at=? WHERE closed=0")
        && run(c"UPDATE design_jobs SET state='cancelled_before_dispatch', cancel_requested=1, updated_at=? WHERE state='queued'")
        && run(c"UPDATE design_ops SET phase='cancelled_before_dispatch',updated_at=? WHERE phase='queued' AND job_id IN (SELECT job_id FROM design_jobs WHERE state='cancelled_before_dispatch')")
        && run(c"UPDATE design_sessions SET frozen=1,updated_at=? WHERE id IN (
            SELECT o.session_id FROM design_ops o JOIN design_jobs j ON o.project_id=j.project_id AND o.operation_id=j.operation_id
            WHERE j.state IN ('running','cancelling','reconciling'))")
        && run(c"UPDATE design_ops SET phase='outcome_unknown',updated_at=? WHERE job_id IN (
            SELECT job_id FROM design_jobs WHERE state IN ('running','cancelling','reconciling'))")
        && run(c"UPDATE design_jobs SET state='outcome_unknown',effect='unknown',updated_at=? WHERE state IN ('running','cancelling','reconciling')")
    }

    fn session(&self, op: u8, now: i64, id: &[u8]) -> u32 {
        let stamp = now.to_string();
        if op <= 1 {
            return u32::from(self.reconcile(stamp.as_bytes(), op == 0));
        }
        if id.is_empty() || id.len() > i32::MAX as usize {
            return 2;
        }
        let key = |sql: &CStr| self.query(sql, id, &[id.len() as i32], |_, _| {});
        let sql=match op{
            2=>{
                if !key(c"INSERT INTO suspended_guests(session_id,ram_bytes) SELECT session_id,ram_reserved_bytes FROM sessions WHERE session_id=? AND status='running'"){return 0}
                c"UPDATE sessions SET status='suspended',ram_reserved_bytes=0,updated_at=?1 WHERE session_id=?2 AND status='running'"
            }
            3=>c"UPDATE sessions SET status='unverified',epoch=epoch+1,updated_at=?1,ram_reserved_bytes=(SELECT ram_bytes FROM suspended_guests WHERE session_id=?2) WHERE session_id=?2 AND status='suspended'",
            4=>c"UPDATE sessions SET status='running',updated_at=?1 WHERE session_id=?2 AND status='unverified'",
            5=>c"UPDATE sessions SET status='suspended',updated_at=?1,ram_reserved_bytes=0 WHERE session_id=?2 AND status='unverified'",
            6=>c"UPDATE sessions SET status='stopped',updated_at=?1,ram_reserved_bytes=0,disk_reserved_bytes=0,pid=NULL WHERE session_id=?2 AND status IN ('running','suspended','paused','unverified')",
            _=>return 2
        };
        let data = [stamp.as_bytes(), id].concat();
        if !self.query(
            sql,
            &data,
            &[stamp.len() as i32, id.len() as i32],
            |_, _| {},
        ) {
            return 0;
        }
        if unsafe { sqlite3_changes(self.0) } != 1 {
            return 2;
        }
        if matches!(op, 4 | 6) && !key(c"DELETE FROM suspended_guests WHERE session_id=?") {
            return 0;
        }
        1
    }
}
/// # Safety
/// Connection held under a write transaction, ID borrowed for len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_session_v1(
    db: Handle,
    op: u8,
    now: i64,
    id: *const u8,
    len: usize,
) -> u32 {
    let Some(db) = (unsafe { db.cast::<Connection>().as_ref() }) else {
        return 0;
    };
    if len > i32::MAX as usize || (id.is_null() && len != 0) {
        return 0;
    }
    let key = if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(id, len) }
    };
    db.session(op, now, key)
}
#[cfg(test)]
mod tests {
    use super::*;
    struct Fixture(CString);
    impl Fixture {
        fn new() -> Self {
            // Parallel tests can observe the same system clock tick.
            use std::sync::atomic::{AtomicUsize, Ordering};
            static NEXT: AtomicUsize = AtomicUsize::new(0);
            let path = std::env::temp_dir().join(format!(
                "faber-sqlite-{}-{}-{}",
                NEXT.fetch_add(1, Ordering::Relaxed),
                std::process::id(),
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap()
                    .as_nanos()
            ));
            std::fs::create_dir(&path).unwrap();
            Self(
                CString::new(
                    path.canonicalize()
                        .unwrap()
                        .join("store.sqlite")
                        .to_str()
                        .unwrap(),
                )
                .unwrap(),
            )
        }
        fn open(&self, kind: u32) -> Box<Connection> {
            let raw = unsafe { faber_sql_open_v1(self.0.as_ptr(), kind) };
            assert!(!raw.is_null());
            unsafe { Box::from_raw(raw.cast()) }
        }
    }
    impl Drop for Fixture {
        fn drop(&mut self) {
            let path = std::path::Path::new(self.0.to_str().unwrap());
            std::fs::remove_dir_all(path.parent().unwrap()).unwrap();
        }
    }
    #[test]
    fn sqlite_reopen_and_bound_cells() {
        let file = Fixture::new();
        let db = file.open(0);
        assert_eq!(db.first(c"PRAGMA foreign_keys"), Some(Some(b"1".to_vec())));
        let mut out = Vec::new();
        assert!(
            db.query(c"SELECT ?,?,?,?", b"a\0bcd", &[3, 0, -1, 2], |_, v| out
                .push(v.map(<[u8]>::to_vec)))
        );
        assert_eq!(
            out,
            vec![
                Some(b"a\0b".to_vec()),
                Some(vec![]),
                None,
                Some(b"cd".to_vec())
            ]
        );
        for bad in [&[-2][..], &[3], &[], &[1, 1]] {
            assert!(!db.query(c"SELECT ?", b"ab", bad, |_, _| panic!()))
        }
        assert!(db.exec(c"CREATE TABLE records(value TEXT)"));
        assert_eq!(
            db.transaction(|| {
                assert!(db.exec(c"INSERT INTO records VALUES('success')"));
                assert_eq!(db.transaction(|| panic!()), 0);
                true
            }),
            1
        );
        assert_eq!(
            db.transaction(|| {
                assert!(db.exec(c"DELETE FROM records"));
                false
            }),
            2
        );
        drop(db);
        assert_eq!(
            file.open(0).first(c"SELECT value FROM records"),
            Some(Some(b"success".to_vec()))
        );
    }
    #[test]
    fn design_lifecycle_and_rollback() {
        let file = Fixture::new();
        let db = file.open(1);
        let session = [
            Some("s"),
            Some("ds-"),
            Some("p"),
            None,
            Some("owner"),
            Some("w"),
            Some("10"),
            None,
            None,
            None,
            Some("1"),
        ];
        assert!(db.exec(c"BEGIN IMMEDIATE"));
        assert_eq!(
            db.service(10, &session).unwrap().1,
            [Some("s".into()), Some("11".into()), None]
        );
        assert_eq!(db.service(10, &session), Err(4));
        let renew = [
            Some("s"),
            Some("p"),
            Some("1"),
            Some("1"),
            Some("2"),
            Some("10"),
        ];
        assert_eq!(
            db.service(12, &renew).unwrap().1,
            [Some("2".into()), Some("12".into())]
        );
        assert_eq!(db.service(12, &renew), Err(4));
        assert!(db.exec(c"COMMIT"));
        let mut evidence = [
            Some("e"),
            Some("s"),
            Some("1"),
            Some("warm"),
            None,
            None,
            None,
            None,
            None,
            Some("0"),
            Some("3"),
            Some("p"),
            Some("1"),
            Some("2"),
            Some("0"),
            Some("404"),
        ];
        assert!(db.exec(c"BEGIN IMMEDIATE"));
        assert_eq!(db.service(15, &evidence), Err(0));
        assert!(db.exec(c"ROLLBACK"));
        assert_eq!(
            db.first(c"SELECT revision FROM design_sessions"),
            Some(Some(b"0".to_vec()))
        );
        assert!(db.exec(c"BEGIN IMMEDIATE"));
        evidence[15] = None;
        db.service(15, &evidence).unwrap();
        assert_eq!(db.service(15, &evidence), Err(4));
        let receipt = r#"{"writerId":"w","epoch":1,"leaseGeneration":2,"revision":1,"status":"accepted","jobId":"j"}"#;
        let job = [
            Some("j"),
            Some("p"),
            Some("op"),
            Some("digest"),
            Some("11"),
            Some("4"),
            Some("s"),
            Some("hash"),
            Some(receipt),
        ];
        db.service(9, &job).unwrap();
        assert!(db.exec(c"COMMIT"));
        drop(db);
        let db = file.open(1);
        assert!(db.exec(c"BEGIN IMMEDIATE"));
        assert_eq!(
            db.service(6, &[Some("p"), Some("op"), Some("digest")])
                .unwrap()
                .1[1]
                .as_deref(),
            Some(receipt)
        );
        let run = [Some("j"), Some("5"), Some("hash")];
        assert_eq!(db.service(2, &run).unwrap().0, 1);
        assert_eq!(db.service(2, &run).unwrap().0, 2);
        db.service(13, &[Some("6"), Some("s"), Some("p")]).unwrap();
        assert_eq!(
            db.first(c"SELECT closed FROM design_sessions"),
            Some(Some(b"1".to_vec()))
        );
        assert!(db.exec(c"COMMIT"));
    }

    #[test]
    fn migrates_guest_columns_before_indexes() {
        let file = Fixture::new();
        let db = file.open(1);
        assert!(db.exec(c"CREATE TABLE guest_reservations(host,guest,state,job_id,boot_generation,requires_foreground)"));
        drop(db);
        for _ in 0..2 {
            let db = file.open(2);
            assert!(db.query(c"SELECT cancel_requested,process_identity,process_id,configured_host_ram_bytes FROM guest_reservations",&[],&[],|_,_|panic!()));
            assert_eq!(
                db.first(c"SELECT value FROM reservation_meta WHERE key='boot_generation'"),
                Some(Some(b"1".to_vec()))
            );
        }
    }

    #[test]
    fn readonly_mode_projects_without_mutating() {
        let file = Fixture::new();
        assert!(unsafe { faber_sql_open_v1(file.0.as_ptr(), 3) }.is_null());
        let writer = file.open(0);
        assert!(writer.exec(c"INSERT INTO sessions(session_id,target_id,platform,status,capture_kind,epoch,created_at,updated_at) VALUES ('s1','t1','web','running','sampledPreview',1,1,1)"));
        drop(writer);
        let reader = file.open(3);
        assert_eq!(
            reader.first(c"SELECT target_id FROM sessions WHERE session_id='s1'"),
            Some(Some(b"t1".to_vec()))
        );
        assert!(!reader.exec(c"INSERT INTO sessions(session_id,target_id,platform,status,capture_kind,epoch,created_at,updated_at) VALUES ('s2','t2','web','running','sampledPreview',1,2,2)"));
        drop(reader);
    }

    #[test]
    fn null_handle_guards_for_error_and_changes() {
        assert!(unsafe { faber_sql_error_v1(null_mut()) }.is_null());
        assert_eq!(unsafe { faber_sql_changes_v1(null_mut()) }, 0);
    }

    #[test]
    fn journal_size_limit_stmt_cache_and_wal_checkpoint() {
        let file = Fixture::new();
        let db = file.open(0);
        assert_eq!(
            db.first(c"PRAGMA journal_size_limit"),
            Some(Some(b"4194304".to_vec()))
        );
        // Repeated identical SQL reuses the cached prepared statement without leaking across drop.
        assert!(db.exec(c"CREATE TABLE cache_probe(k TEXT PRIMARY KEY, v TEXT)"));
        let insert_sql = c"INSERT INTO cache_probe(k, v) VALUES (?, ?)";
        let select_sql = c"SELECT v FROM cache_probe WHERE k = ?";
        for i in 0..5 {
            let k = format!("k{i}");
            let v = format!("val{i}");
            let payload = [k.as_bytes(), v.as_bytes()].concat();
            assert!(db.query(insert_sql, &payload, &[k.len() as i32, v.len() as i32], |_, _| {}));
        }
        assert!(db.1.borrow().contains_key(insert_sql));
        let mut fetched = Vec::new();
        assert!(db.query(select_sql, b"k3", &[2], |_, cell| {
            fetched.push(cell.map(<[u8]>::to_vec));
        }));
        assert_eq!(fetched, vec![Some(b"val3".to_vec())]);
        assert!(db.1.borrow().contains_key(select_sql));
        // Clean drop clears stmt_cache before sqlite3_close and checkpoints WAL cleanly.
        drop(db);
        let wal_path = std::path::PathBuf::from(format!("{}-wal", file.0.to_str().unwrap()));
        if let Ok(meta) = std::fs::metadata(&wal_path) {
            assert_eq!(meta.len(), 0);
        }
        assert_eq!(
            file.open(0).first(c"SELECT COUNT(*) FROM cache_probe"),
            Some(Some(b"5".to_vec()))
        );
    }
}
mod services;
