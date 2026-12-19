//! Application operations on a borrowed connection. Mutations share the
//! caller's write transaction with artifact receipts and authorization checks.
use super::*;
use faber_review_core::services::{cancel, route, terminal, Dispatch, Gate};
type Row = Vec<Option<String>>;
type Args<'a> = &'a [Option<&'a str>];
type Result<T> = std::result::Result<T, u32>;
const ERROR: u32 = 0;
const OK: u32 = 1;
const SKIPPED: u32 = 2;
const MISSING: u32 = 3;
const CONFLICT: u32 = 4;
const UNKNOWN: u32 = 5;
const INVALID_RANGE: u32 = 6;
const AMBIGUOUS: u32 = 7;

fn increment(base: &str, delta: &str) -> Result<String> {
    let next = advance(
        base.parse().map_err(|_| INVALID_RANGE)?,
        delta.parse().map_err(|_| INVALID_RANGE)?,
    );
    if next == 0 {
        return Err(INVALID_RANGE);
    }
    Ok(next.to_string())
}

fn unpack<'a>(mut data: &'a [u8], sizes: &[i32]) -> Result<Vec<Option<&'a str>>> {
    let mut args = Vec::new();
    for &size in sizes {
        if size == -1 {
            args.push(None);
            continue;
        }
        let Some((arg, rest)) = data.split_at_checked(size as usize) else {
            return Err(ERROR);
        };
        data = rest;
        args.push(Some(std::str::from_utf8(arg).map_err(|_| ERROR)?))
    }
    if !data.is_empty() {
        return Err(ERROR);
    }
    Ok(args)
}
impl Connection {
    fn row(&self, sql: &CStr, args: Args) -> Result<Row> {
        let mut bytes = vec![];
        let mut lengths = vec![];
        for arg in args {
            if let Some(value) = arg {
                bytes.extend_from_slice(value.as_bytes());
                lengths.push(i32::try_from(value.len()).map_err(|_| ERROR)?);
            } else {
                lengths.push(-1)
            }
        }
        let mut row = vec![];
        let mut valid = true;
        if !self.query(sql, &bytes, &lengths, |i, v| {
            valid &= i as usize == row.len();
            row.push(v.map(|s| String::from_utf8_lossy(s).into_owned()))
        }) || !valid
        {
            return Err(ERROR);
        }
        Ok(row)
    }
    fn write(&self, sql: &CStr, args: Args) -> Result<()> {
        self.row(sql, args)?;
        if unsafe { sqlite3_changes(self.0) } != 1 {
            return Err(ERROR);
        }
        Ok(())
    }
    fn sequence(&self, table: &str, prefix: &str) -> Result<String> {
        let (head, exists) = match table {
            "design_sessions" => (
                c"SELECT COALESCE(MAX(rowid),0) FROM design_sessions",
                c"SELECT 1 FROM design_sessions WHERE id=?",
            ),
            "design_jobs" => (
                c"SELECT COALESCE(MAX(rowid),0) FROM design_jobs",
                c"SELECT 1 FROM design_jobs WHERE job_id=?",
            ),
            "design_evidence" => (
                c"SELECT COALESCE(MAX(rowid),0) FROM design_evidence",
                c"SELECT 1 FROM design_evidence WHERE id=?",
            ),
            "sessions" => (
                c"SELECT COALESCE(MAX(rowid),0) FROM sessions",
                c"SELECT 1 FROM sessions WHERE session_id=?",
            ),
            _ => return Err(ERROR),
        };
        let mut seq = self
            .row(head, &[])?
            .first()
            .and_then(|v| v.as_ref()?.parse::<i64>().ok())
            .ok_or(ERROR)?;
        loop {
            seq = seq.checked_add(1).ok_or(ERROR)?;
            let id = format!("{prefix}{seq}");
            if self.row(exists, &[Some(&id)])?.is_empty() {
                return Ok(id);
            }
        }
    }

    fn publish_job(
        &self,
        id: &str,
        now: &str,
        state: &str,
        effect: Option<&str>,
        digest: Option<&str>,
        cancelled: bool,
    ) -> Result<()> {
        let cancel = if cancelled { "1" } else { "0" };
        self.write(c"UPDATE design_jobs SET state=?,effect=COALESCE(?,effect),result_digest=COALESCE(?,result_digest),
           cancel_requested=CASE WHEN ?='1' THEN 1 ELSE cancel_requested END, updated_at=? WHERE job_id=?",
           &[Some(state),effect,digest,Some(cancel),Some(now),Some(id)])?;
        self.write(
            c"UPDATE design_ops SET phase=?,updated_at=? WHERE job_id=?",
            &[Some(state), Some(now), Some(id)],
        )?;
        if state == "outcome_unknown" {
            self.write(c"UPDATE design_sessions SET frozen=1,updated_at=? WHERE id=(SELECT session_id FROM design_ops WHERE job_id=?)",&[Some(now),Some(id)])?;
        }
        Ok(())
    }

    fn dispatch(&self, id: &str, now: &str, decoded_digest: Option<&str>) -> Result<u32> {
        let row=self.row(c"SELECT j.state,j.cancel_requested,j.deadline>CAST(?1 AS INTEGER),
            s.closed=0 AND s.expires_at>CAST(?1 AS INTEGER),s.frozen,
            s.writer_id,s.epoch,s.lease_generation,s.revision,o.receipt_json,o.receipt_digest
            FROM design_jobs j JOIN design_ops o ON j.project_id=o.project_id AND j.operation_id=o.operation_id
            JOIN design_sessions s ON s.id=o.session_id AND s.project_id=j.project_id
            WHERE j.job_id=?2 AND o.job_id=j.job_id",&[Some(now),Some(id)])?;
        if row.is_empty() {
            return Err(MISSING);
        }
        let receipt = self.row(
            c"SELECT json_extract(?1,'$.writerId'),json_extract(?1,'$.epoch'),
            json_extract(?1,'$.leaseGeneration'),json_extract(?1,'$.revision'),
            json_extract(?1,'$.jobId'),json_extract(?1,'$.status')
            WHERE json_valid(?1)",
            &[row[9].as_deref()],
        )?;
        let valid = decoded_digest.is_some()
            && row[10].as_deref() == decoded_digest
            && receipt.len() == 6
            && receipt.iter().all(Option::is_some)
            && receipt[4].as_deref() == Some(id)
            && receipt[5].as_deref() == Some("accepted");
        let gate = Gate {
            queued: row[0].as_deref() == Some("queued"),
            cancel: row[1].as_deref() != Some("0"),
            deadline: row[2].as_deref() == Some("1"),
            lease: row[3].as_deref() == Some("1"),
            frozen: row[4].as_deref() != Some("0"),
            valid,
            writer: valid && row[5] == receipt[0],
            current: valid && row[6..9] == receipt[1..4],
        };
        let plan = gate.dispatch();
        let state = match plan {
            Dispatch::Keep => return Ok(SKIPPED),
            Dispatch::Cancel => "cancelled_before_dispatch",
            Dispatch::Run => "running",
            _ => "failed",
        };
        self.publish_job(id, now, state, plan.effect(), None, false)?;
        Ok(if plan == Dispatch::Run { OK } else { SKIPPED })
    }

    fn unique_live_target(&self, project: &str, target: &str) -> Result<Option<String>> {
        let row=self.row(c"SELECT COUNT(*), MIN(session_id) FROM (SELECT session_id FROM design_live_targets JOIN sessions USING(session_id)
            WHERE project_id=? AND target_id=? AND status='running' LIMIT 2)", &[Some(project),Some(target)])?;
        match row.first().and_then(Option::as_deref) {
            Some("0") => Ok(None),
            Some("1") => Ok(row[1].clone()),
            Some("2") => Err(AMBIGUOUS),
            _ => Err(ERROR),
        }
    }
    pub(super) fn service(&self, op: u32, args: Args) -> Result<(u32, Row)> {
        let mut out = vec![];
        let mut status = OK;
        match (op, args) {
            (1, [Some(table), Some(prefix)]) => out.push(Some(self.sequence(table, prefix)?)),
            (2, [Some(id), Some(now), decoded_digest]) => {
                status = self.dispatch(id, now, *decoded_digest)?
            }
            (3, [Some(id), Some(now), Some(state), effect, digest]) if terminal(state) => {
                let row = self.row(c"SELECT state FROM design_jobs WHERE job_id=?", &[Some(id)])?;
                let old = row.first().and_then(Option::as_deref).ok_or(MISSING)?;
                if !terminal(old) {
                    self.publish_job(id, now, state, *effect, *digest, false)?
                }
            }
            (4, [Some(id), Some(now), Some(project)]) => {
                let row=self.row(c"SELECT j.state,o.session_id FROM design_jobs j JOIN design_ops o ON j.job_id=o.job_id WHERE j.job_id=? AND j.project_id=?",&[Some(id),Some(project)])?;
                let old = row.first().and_then(Option::as_deref).ok_or(MISSING)?;
                if let Some(next) = cancel(old) {
                    self.publish_job(id, now, next, None, None, true)?
                }
                out.push(row[1].clone())
            }
            (5, [Some(project), Some(op), Some(now)]) => {
                let row=self.row(c"SELECT session_id, job_id FROM design_ops WHERE project_id=? AND operation_id=?",&[Some(project),Some(op)])?;
                if row.is_empty() {
                    return Err(MISSING);
                }
                self.write(c"UPDATE design_ops SET phase='outcome_unknown',updated_at=? WHERE project_id=? AND operation_id=?",&[Some(now),Some(project),Some(op)])?;
                if let Some(job) = &row[1] {
                    self.row(c"UPDATE design_jobs SET state='outcome_unknown',effect='unknown',updated_at=? WHERE job_id=? AND state IN ('queued','running','cancelling','reconciling')",&[Some(now),Some(job)])?;
                }
                self.write(
                    c"UPDATE design_sessions SET frozen=1,updated_at=? WHERE id=? AND project_id=?",
                    &[Some(now), row[0].as_deref(), Some(project)],
                )?;
            }
            (6, [Some(project), Some(op), Some(digest)]) => {
                let row=self.row(c"SELECT request_digest,session_id,phase,receipt_json,receipt_digest FROM design_ops WHERE project_id=? AND operation_id=?",&[Some(project),Some(op)])?;
                if row.is_empty() {
                    return Ok((MISSING, out));
                }
                status = if row[0].as_deref() != Some(digest) {
                    CONFLICT
                } else if row[2].as_deref() == Some("outcome_unknown") {
                    UNKNOWN
                } else {
                    OK
                };
                out = vec![
                    row[1].clone(),
                    if status == OK { row[3].clone() } else { None },
                    if status == OK { row[4].clone() } else { None },
                ];
            }
            (7, [Some(output), Some(cursor), Some(event), profile, key, digest, receipt]) => {
                let sql = |n| unsafe { CStr::from_ptr(faber_review_sql_v1(n)) };
                self.write(sql(18), &[Some(output), Some(cursor), Some(event)])?;
                match (profile, key, digest, receipt) {
                    (Some(_), Some(_), Some(_), Some(_)) => self.write(
                        sql(24),
                        &[*profile, *key, *digest, Some(output), *receipt, Some(event)],
                    )?,
                    (None, None, None, None) => (),
                    _ => return Err(ERROR),
                }
            }
            (8, [Some(_), Some(_), Some(_), Some(_), Some(_), _, Some(_), Some(_), Some(_)]) => {
                self.write(c"INSERT INTO design_ops(project_id,operation_id,request_digest,session_id,phase,job_id,receipt_digest,receipt_json,updated_at) VALUES(?,?,?,?,?,?,?,?,?)",args)?;
            }
            (
                9,
                [Some(id), Some(project), Some(op), Some(digest), Some(_), Some(now), Some(session), Some(hash), Some(receipt)],
            ) => {
                // The intent must exist before inserting the referencing job.
                self.service(
                    8,
                    &[
                        Some(project),
                        Some(op),
                        Some(digest),
                        Some(session),
                        Some("queued"),
                        None,
                        Some(hash),
                        Some(receipt),
                        Some(now),
                    ],
                )?;
                self.write(c"INSERT INTO design_jobs(job_id,project_id,operation_id,input_digest,state,deadline,cancel_requested,effect,result_digest,updated_at)
                  VALUES(?,?,?,?,'queued',?,0,NULL,NULL,?)",&args[..6])?;
                self.write(c"UPDATE design_ops SET job_id=? WHERE project_id=? AND operation_id=? AND request_digest=? AND job_id IS NULL AND phase='queued'",
                    &[Some(id),Some(project),Some(op),Some(digest)])?;
            }

            (
                10 | 11,
                [requested, Some(prefix), Some(project), target, Some(owner), Some(writer), Some(ttl), scene, source, build, Some(now)],
            ) => {
                let expiry = increment(now, ttl)?;
                let id = if let Some(id) = requested {
                    if !self
                        .row(
                            catalog::lookup("designSessionExists", 1).ok_or(ERROR)?,
                            &[Some(id)],
                        )?
                        .is_empty()
                    {
                        return Err(CONFLICT);
                    }
                    id.to_string()
                } else {
                    self.sequence("design_sessions", prefix)?
                };
                let (key, bound) = if op == 10 {
                    (
                        "openDesignSession",
                        target
                            .map(|t| self.unique_live_target(project, t))
                            .transpose()?
                            .flatten(),
                    )
                } else {
                    ("createJobSession", None)
                };
                self.write(
                    catalog::lookup(key, 10).ok_or(ERROR)?,
                    &[
                        Some(&id),
                        Some(project),
                        *target,
                        Some(owner),
                        Some(writer),
                        Some(&expiry),
                        *scene,
                        *source,
                        *build,
                        Some(now),
                    ],
                )?;
                if let Some(live) = &bound {
                    self.write(
                        catalog::lookup("bindDesignSession", 2).ok_or(ERROR)?,
                        &[Some(&id), Some(live)],
                    )?;
                }
                out = vec![Some(id), Some(expiry), bound];
            }
            (
                12,
                [Some(id), Some(project), Some(epoch), Some(generation), Some(now), Some(ttl)],
            ) => {
                let next = increment(generation, "1")?;
                if next.parse::<u64>().map_err(|_| ERROR)? > 9_007_199_254_740_991 {
                    return Err(INVALID_RANGE);
                }
                let expiry = increment(now, ttl)?;
                self.row(
                    catalog::lookup("renewDesignLease", 7).ok_or(ERROR)?,
                    &[
                        Some(&next),
                        Some(&expiry),
                        Some(now),
                        Some(id),
                        Some(project),
                        Some(epoch),
                        Some(generation),
                    ],
                )?;
                if unsafe { sqlite3_changes(self.0) } != 1 {
                    return Err(CONFLICT);
                }
                out = vec![Some(next), Some(expiry)];
            }
            (13, [Some(_), Some(_), Some(_)]) => {
                self.write(catalog::lookup("closeDesignSession", 3).ok_or(ERROR)?, args)?
            }
            (14, [Some(project), Some(target)]) => {
                out.push(self.unique_live_target(project, target)?)
            }
            // Evidence insertion, revision fencing and optional live link share one transaction.
            (
                15,
                [Some(id), Some(session), Some(revision), Some(_), scene, source, build, _, _, Some(_), Some(now), Some(project), Some(epoch), Some(generation), Some(base), live],
            ) => {
                if increment(base, "1")? != *revision {
                    return Err(CONFLICT);
                }
                self.row(
                    catalog::lookup("advanceDesignRevision", 10).ok_or(ERROR)?,
                    &[
                        Some(revision),
                        *scene,
                        *source,
                        *build,
                        Some(now),
                        Some(session),
                        Some(project),
                        Some(epoch),
                        Some(generation),
                        Some(base),
                    ],
                )?;
                if unsafe { sqlite3_changes(self.0) } != 1 {
                    return Err(CONFLICT);
                }
                self.write(
                    catalog::lookup("insertEvidence", 11).ok_or(ERROR)?,
                    &args[..11],
                )?;
                if let Some(snapshot) = live {
                    self.write(
                        catalog::lookup("linkObservation", 2).ok_or(ERROR)?,
                        &[Some(id), Some(snapshot)],
                    )?;
                }
            }
            _ => return Err(ERROR),
        }
        Ok((status, out))
    }
}
/// # Safety
/// SQL connection and buffers follow the same lifetimes as faber_sql_query_v1.
/// Call only while holding a write transaction. An error must abort that transaction.
#[no_mangle]
pub unsafe extern "C" fn faber_sql_service_v1(
    db: Handle,
    op: u32,
    bytes: *const u8,
    len: usize,
    lengths: *const i32,
    count: usize,
    ctx: Handle,
    visit: Option<Cell>,
) -> u32 {
    let (Some(db), Some(visit)) = (unsafe { db.cast::<Connection>().as_ref() }, visit) else {
        return ERROR;
    };
    if count == 0
        || count > 16
        || len > isize::MAX as usize
        || lengths.is_null()
        || (len != 0 && bytes.is_null())
    {
        return ERROR;
    }
    let bytes = if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(bytes, len) }
    };
    let Ok(args) = unpack(bytes, unsafe { std::slice::from_raw_parts(lengths, count) }) else {
        return ERROR;
    };
    let (status, row) = match db.service(op, &args) {
        Ok(r) => r,
        Err(e) => return e,
    };
    for (index, cell) in row.iter().enumerate() {
        match cell {
            None => visit(ctx, index as i32, null(), -1),
            Some(s) => visit(ctx, index as i32, s.as_ptr(), s.len() as i32),
        }
    }
    status
}
/// # Safety
/// The operation name must be NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn faber_review_route_v1(op: *const c_char, automatic: u32) -> u32 {
    if op.is_null() || automatic > 1 {
        return 0;
    }
    unsafe { CStr::from_ptr(op) }
        .to_str()
        .map_or(0, |name| route(name, automatic == 1))
}

use faber_review_core::services::{advance, invariant, job_exit, provenance, schedule};

#[no_mangle]
pub extern "C" fn faber_design_advance_v1(base: i64, delta: i64) -> i64 {
    advance(base as u64, delta as u64) as i64
}
#[no_mangle]
pub extern "C" fn faber_design_schedule_v1(accepted: bool, replayed: bool, job: bool) -> bool {
    schedule(accepted, replayed, job)
}
#[no_mangle]
pub extern "C" fn faber_design_invariant_v1(
    invalid: bool,
    duplicate: bool,
    orphan: bool,
    link: bool,
) -> bool {
    invariant(invalid, duplicate, orphan, link)
}
#[no_mangle]
pub extern "C" fn faber_design_provenance_v1(
    project: bool,
    session: bool,
    now: i64,
    expiry: i64,
    captured: i64,
) -> u32 {
    if now < 0 || expiry < 0 || captured < 0 {
        return 2;
    }
    provenance(project, session, now as u64, expiry as u64, captured as u64)
}
/// # Safety
/// State must be NUL terminated.
#[no_mangle]
pub unsafe extern "C" fn faber_design_terminal_v1(state: *const c_char) -> bool {
    !state.is_null()
        && unsafe { CStr::from_ptr(state) }
            .to_str()
            .is_ok_and(terminal)
}
/// # Safety
/// State must be NUL terminated.
#[no_mangle]
pub unsafe extern "C" fn faber_design_exit_v1(state: *const c_char) -> i32 {
    if state.is_null() {
        return 5;
    }
    unsafe { CStr::from_ptr(state) }
        .to_str()
        .map_or(5, job_exit) as i32
}

use faber_review_core::services::{binding, workload, CaptureGate};
#[no_mangle]
pub extern "C" fn faber_design_workload_v1(
    project: bool,
    session: bool,
    opening: bool,
    target: bool,
    matching: bool,
) -> u32 {
    workload(project, session, opening, target, matching)
}
#[no_mangle]
pub extern "C" fn faber_design_binding_v1(present: bool, running: bool, manifest: bool) -> u32 {
    binding(present, running, manifest)
}
#[no_mangle]
pub extern "C" fn faber_design_capture_ready_v1(ready: bool, replayed: bool) -> bool {
    faber_review_core::services::capture_ready(ready, replayed)
}
#[no_mangle]
pub extern "C" fn faber_design_capture_v1(
    revision: i64,
    base: i64,
    target: bool,
    matching: bool,
    bound: bool,
    cold: bool,
    receipt: bool,
) -> u32 {
    CaptureGate {
        ready: true,
        replayed: false,
        current: revision == base,
        target,
        matching,
        bound,
        cold,
        receipt,
    }
    .decide()
}

use faber_review_core::services::{expired, live, readback, same_lease, ObservationFacts};

#[no_mangle]
pub extern "C" fn faber_design_live_v1(
    bound: bool,
    reference: bool,
    expiry: i64,
    now: i64,
) -> bool {
    live(bound, reference, expiry > now)
}
#[no_mangle]
pub extern "C" fn faber_design_observed_v1(facts: ObservationFacts) -> bool {
    facts.accepts()
}
#[no_mangle]
pub extern "C" fn faber_design_readback_v1(
    digest: bool,
    decoded: bool,
    requested: bool,
    matching: bool,
) -> u32 {
    readback(digest, decoded, requested, matching)
}

#[repr(C)]
pub struct LeaseProjection {
    pub status: u32,
    pub expired: bool,
    pub valid: bool,
}
#[no_mangle]
pub extern "C" fn faber_design_projection_v1(
    closed: bool,
    expiry: i64,
    now: i64,
    frozen: bool,
    epoch: bool,
    generation: bool,
) -> LeaseProjection {
    let elapsed = expiry <= now;
    let status = faber_evidence::faber_design_replay_v1(
        closed,
        elapsed,
        frozen,
        same_lease(epoch, generation),
    );
    LeaseProjection {
        status,
        expired: expired(closed, elapsed),
        valid: status == faber_evidence::Replay::Current as u32,
    }
}
#[no_mangle]
pub extern "C" fn faber_design_writer_v1(
    closed: bool,
    expiry: i64,
    now: i64,
    frozen: bool,
    allow_frozen: bool,
    writer: bool,
    epoch: bool,
    generation: bool,
) -> u32 {
    faber_evidence::faber_design_write_v1(
        closed,
        expiry <= now,
        frozen,
        allow_frozen,
        writer,
        same_lease(epoch, generation),
    )
}
