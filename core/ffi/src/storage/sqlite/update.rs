//! The helper runs after the app exits. It uses these same read-only queries
//! to catch jobs, sessions and reservations created since the first check.
use super::{sqlite3_open_v2, Connection};
use faber_review_core::storage::update_gate;
use std::ffi::{c_char, CStr, CString};
use std::path::Path;
use std::ptr::{null, null_mut};

const CHECKS: [(&CStr, &CStr); 3] = [
    (c"SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='design_jobs')",
     c"SELECT EXISTS(SELECT 1 FROM design_jobs WHERE state IS NULL OR state NOT IN ('succeeded','failed','cancelled_before_dispatch','cancelled','outcome_unknown'))"),
    (c"SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='sessions')",
     c"SELECT EXISTS(SELECT 1 FROM sessions WHERE status IS NULL OR status!='stopped')"),
    (c"SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE name='guest_reservations')",
     c"SELECT EXISTS(SELECT 1 FROM guest_reservations WHERE state IS NULL OR state NOT IN ('stopped','released','failed','expired','cancelled'))")
];

#[no_mangle]
pub extern "C" fn faber_update_sql_v1(index: u32) -> *const c_char {
    match CHECKS.get(index as usize / 2) {
        Some((schema, active)) => if index & 1 == 0 { schema } else { active }.as_ptr(),
        None => null(),
    }
}

fn inspect(path: &CStr, checks: &[(&CStr, &CStr)]) -> Option<Vec<bool>> {
    let path = Path::new(path.to_str().ok()?);
    if !path.is_absolute() {
        return None;
    }
    match path.symlink_metadata() {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return Some(vec![false; checks.len()])
        }
        Ok(meta) if meta.is_file() => (),
        _ => return None,
    }
    let path = path.parent()?.canonicalize().ok()?.join(path.file_name()?);
    let file = CString::new(path.to_str()?).ok()?;
    let mut db = null_mut();
    // READONLY | NOFOLLOW. Resolve platform aliases for parent directories only.
    let rc = unsafe { sqlite3_open_v2(file.as_ptr(), &mut db, 0x0100_0001, null()) };
    let db = Connection::new(db, true);
    if rc != 0 || !db.exec(c"BEGIN") {
        return None;
    }
    let read = |sql: &CStr| match db.first(sql)??.as_slice() {
        b"1" => Some(true),
        b"0" => Some(false),
        _ => None,
    };
    checks
        .iter()
        .map(|(schema, active)| Some(read(schema)? && read(active)?))
        .collect()
}

/// # Safety
/// Both paths must point to valid, NUL-terminated UTF-8 for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_update_gate_v1(
    ledger: *const c_char,
    reservations: *const c_char,
    probe: u32,
) -> u32 {
    if ledger.is_null() || reservations.is_null() {
        return 4;
    }
    let jobs = inspect(unsafe { CStr::from_ptr(ledger) }, &CHECKS[..2]);
    let guests = inspect(unsafe { CStr::from_ptr(reservations) }, &CHECKS[2..]);
    match (jobs.as_deref(), guests.as_deref()) {
        (Some(&[jobs, sessions]), Some(&[guests])) => {
            update_gate(true, jobs, sessions, guests, probe)
        }
        _ => update_gate(false, false, false, false, probe),
    }
}
