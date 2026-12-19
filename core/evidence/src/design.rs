//! Design operation capabilities and preflight. The same policies drive MCP,
//! command-line and ledger callers. Capability checks precede all host effects.
use std::ffi::{c_char, CStr};

pub fn exposed(mac: bool, portable: bool, active: bool, describe: bool) -> bool {
    (mac && active) || (portable && describe)
}
pub fn receipt_verified(verified: bool, provisional: bool, dry: bool) -> bool {
    verified && !provisional && !dry
}
pub fn value_range(n: u64, lower: u64, upper: u64) -> bool {
    (lower..=upper).contains(&n)
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct DesignFields {
    pub project: bool,
    pub operation: bool,
    pub writer: bool,
    pub session: bool,
    pub epoch: bool,
    pub generation: bool,
    pub revision: bool,
    pub owner: bool,
}
pub fn preflight(f: DesignFields) -> u8 {
    if !f.project || !f.operation || !f.writer {
        0
    } else if f.owner {
        1
    } else if !f.session || !f.epoch || !f.generation {
        0
    } else if f.revision {
        3
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_design_status_route_v1(
    invalid: bool,
    job: bool,
    session: bool,
    project: bool,
) -> u8 {
    if invalid {
        0
    } else if job {
        1
    } else if session {
        2
    } else if project {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_design_dispatch_v1(
    describe: bool,
    enabled: bool,
    dry: bool,
    daemon: bool,
    local: bool,
    online: bool,
) -> u8 {
    if describe {
        1
    } else if !enabled {
        2
    } else if dry {
        3
    } else if daemon {
        4
    } else if local {
        5
    } else if online {
        6
    } else {
        7
    }
}
unsafe fn text<'a>(p: *const c_char) -> &'a str {
    if p.is_null() {
        ""
    } else {
        unsafe { CStr::from_ptr(p) }.to_str().unwrap_or_default()
    }
}
/// # Safety
/// Operation must be a valid borrowed C string.
#[no_mangle]
pub unsafe extern "C" fn faber_design_preflight_v1(op: *const c_char, mut f: DesignFields) -> u8 {
    let op = unsafe { text(op) };
    match op {
        "describe" => 4,
        "open" | "close" | "capture" => {
            f.owner &= op == "open";
            f.session &= op != "open";
            f.revision &= op == "capture";
            let result = preflight(f);
            if result == 2 && op == "capture" {
                0
            } else {
                result
            }
        }
        "verify" | "plan" if !f.project || !f.operation => 0,
        "verify" | "plan" if f.session && !(f.writer && f.epoch && f.generation) => 6,
        "verify" | "plan" => 5,
        _ => 7,
    }
}
const MAX_COUNTER: i64 = 9007199254740991;
const MAX_TTL: i64 = 1800000;
#[no_mangle]
pub extern "C" fn faber_design_constant_v1(kind: u8) -> i64 {
    match kind {
        0 => 1,
        1 => MAX_COUNTER,
        2 => 300000,
        3 => MAX_TTL,
        4 => 600000,
        5 => 50,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_design_number_v1(n: i64, kind: u8) -> bool {
    let (lo, hi) = match kind {
        0 => (0, MAX_COUNTER),
        1 => (1, MAX_TTL),
        2 => (1, 500),
        3 => (0, i64::MAX),
        _ => return false,
    };
    n >= 0 && value_range(n as _, lo, hi as _)
}
/// # Safety
/// The input must be readable for len bytes, including any embedded NULs.
#[no_mangle]
pub unsafe extern "C" fn faber_design_bytes_v1(p: *const u8, len: usize, digest: bool) -> bool {
    if p.is_null() || !value_range(len as _, 1, 96) {
        return false;
    }
    let bytes = unsafe { std::slice::from_raw_parts(p, len) };
    if digest {
        len == 64
            && bytes
                .iter()
                .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
    } else {
        bytes[0].is_ascii_alphanumeric()
            && bytes
                .iter()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
    }
}
/// # Safety
/// Status must be a valid borrowed C string.
#[no_mangle]
pub unsafe extern "C" fn faber_design_verified_v1(
    verified: bool,
    status: *const c_char,
    dry: bool,
) -> bool {
    receipt_verified(
        verified,
        matches!(unsafe { text(status) }, "accepted" | "previewed" | "error"),
        dry,
    )
}
/// # Safety
/// Requested version must be a valid borrowed C string or null.
#[no_mangle]
pub unsafe extern "C" fn faber_design_protocol_v1(requested: *const c_char) -> *const c_char {
    match unsafe { text(requested) } {
        "2025-03-26" => c"2025-03-26",
        _ => c"2025-06-18",
    }
    .as_ptr()
}

#[repr(C)]
pub struct Descriptor {
    group: *const c_char,
    stage: *const c_char,
    sensitivity: *const c_char,
    requirements: *const c_char,
    timeout: usize,
    current: bool,
    enabled: bool,
    listed: bool,
    dry_run: bool,
    read_only: bool,
    idempotent: bool,
    destructive: bool,
    fast: bool,
}
fn requirements(op: &str) -> &'static CStr {
    match op{
"describe"=>c"",
"status"=>c"projectId or session",
"result"=>c"projectId|jobId or operationId",
"evidence"=>c"session or evidenceId",
"open"=>c"projectId|operationId|ownerId|writerId",
"capture"=>c"projectId|operationId|session|writerId|epoch|leaseGeneration|baseRevision|running manifest target bound at open or a registered session frame",
"renew"=>c"projectId|operationId|session|writerId|epoch|leaseGeneration",
"close"=>c"projectId|operationId|session|writerId|epoch|leaseGeneration",
"cancel"=>c"projectId|operationId|jobId",
"restore"=>c"active session lease|sceneDigest|WI-003 runtime enabled",
"preview"=>c"active session lease|baseRevision|binding|points|WI-003/004 enabled",
"compare"=>c"active session lease|immutable baseline and candidate captures|WI-003/004 enabled",
"discard"=>c"active session lease|WI-003/004 enabled",
"plan"=>c"active session lease|candidate revision or patch digest|WI-005 enabled",
"verify"=>c"projectId|operationId|suite or candidate patch|WI-005/008 enabled",
"apply"=>c"verified cold receipt|expectedSourceDigest|explicit project write authorization",
"revert"=>c"original apply receipt|current source digest|explicit project write authorization",
_=>c""
}
}
fn descriptor(op: &str, profile: &str) -> Descriptor {
    let mac = matches!(profile, "mac-design-enabled" | "mac-design-pilot");
    let portable = profile == "offline-portable";
    let read_only = matches!(op, "describe" | "status" | "result" | "evidence");
    let source = matches!(op, "apply" | "revert");
    let current = read_only || matches!(op, "open" | "capture" | "renew" | "close" | "cancel");
    let fast = read_only || op == "cancel";
    let stage = match op {
        _ if current => c"wi-002",
        "restore" | "preview" | "compare" | "discard" => c"wi-003",
        "plan" | "verify" => c"wi-005",
        "apply" | "revert" => c"wi-005-source",
        _ => c"",
    };
    Descriptor {
        group: if read_only {
            c"faber_design_read"
        } else if source {
            c"faber_design_source"
        } else {
            c"faber_design_run"
        }
        .as_ptr(),
        stage: stage.as_ptr(),
        sensitivity: if read_only {
            c"none"
        } else if source {
            c"source-write"
        } else {
            c"session"
        }
        .as_ptr(),
        requirements: requirements(op).as_ptr(),
        timeout: if fast || matches!(op, "renew" | "close") {
            5000
        } else if source || matches!(op, "plan" | "verify") {
            600000
        } else {
            30000
        },
        current,
        enabled: exposed(mac, portable, current, op == "describe"),
        listed: exposed(mac, portable, !stage.is_empty(), op == "describe"),
        dry_run: matches!(op, "describe" | "open" | "close" | "capture"),
        read_only,
        idempotent: fast,
        destructive: source || op == "discard",
        fast,
    }
}
/// # Safety
/// Operation and profile must be borrowed C strings.
#[no_mangle]
pub unsafe extern "C" fn faber_design_descriptor_v1(
    op: *const c_char,
    profile: *const c_char,
) -> Descriptor {
    unsafe { descriptor(text(op), text(profile)) }
}

#[repr(C)]
pub struct DesignFailure {
    retry: *const c_char,
    code: i32,
    pilot: bool,
}
/// # Safety
/// Failure must be a borrowed C string.
#[no_mangle]
pub unsafe extern "C" fn faber_design_failure_v1(failure: *const c_char) -> DesignFailure {
    let (retry, code, pilot) = match unsafe { text(failure) } {
        "STALE_BASE" => (c"refresh", 1, true),
        "OUTCOME_UNKNOWN" => (c"reconcile", 5, true),
        "SESSION_FROZEN" => (c"reconcile", 5, false),
        "BUSY" => (c"backoff", 1, true),
        "DAEMON_UNAVAILABLE" => (c"backoff", 3, false),
        "UNSUPPORTED" => (c"never", 3, true),
        "ID_CONFLICT" | "INCOMPARABLE" => (c"never", 1, true),
        "UNAUTHORIZED" | "EXPIRED_LEASE" => (c"never", 1, false),
        "MISSING_EVIDENCE" | "NOT_FOUND" => (c"never", 3, false),
        _ => (c"never", 2, false),
    };
    DesignFailure {
        retry: retry.as_ptr(),
        code,
        pilot,
    }
}

/// Capture data always takes priority. A digest alone never skips readback in production.
#[no_mangle]
pub extern "C" fn faber_design_frame_source_v1(
    payload: bool,
    requested: bool,
    synthetic: bool,
) -> u8 {
    match (payload, requested, synthetic) {
        (true, _, _) => 1,
        (false, true, false) => 2,
        (false, true, true) => 3,
        (false, false, true) => 4,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_design_evidence_allowed_v1(
    verified: bool,
    cold: bool,
    receipt: bool,
    image: bool,
    build: bool,
    scene: bool,
) -> bool {
    !verified || (cold && receipt && image && build && scene)
}
#[no_mangle]
pub extern "C" fn faber_design_query_scope_v1(provided: bool, matching: bool) -> bool {
    !provided || matching
}
#[no_mangle]
pub extern "C" fn faber_design_job_route_v1(
    explicit: bool,
    writer: bool,
    epoch: bool,
    generation: bool,
) -> u8 {
    if !explicit {
        1
    } else if writer && epoch && generation {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_design_result_route_v1(job: bool, target: bool, operation: bool) -> u8 {
    if job {
        1
    } else if target {
        2
    } else if operation {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_design_submit_v1(terminal: bool, unknown: bool) -> u8 {
    if !terminal {
        0
    } else if unknown {
        2
    } else {
        1
    }
}
/// # Safety
/// Operation must be a valid C string.
#[no_mangle]
pub unsafe extern "C" fn faber_design_next_v1(op: *const c_char, bound: bool) -> *const c_char {
    match unsafe { text(op) } {
        "open" if bound => c"capture|status|renew|close",
        "open" => c"status|renew|close",
        "capture" => c"status|evidence|capture",
        _ => c"result|status|cancel",
    }
    .as_ptr()
}

pub fn describe_gate(profile: bool, suite: bool, supported: bool) -> u8 {
    if !profile {
        1
    } else if !suite {
        0
    } else if !supported {
        2
    } else {
        3
    }
}
/// # Safety
/// Suite must be a valid borrowed C string or null.
#[no_mangle]
pub unsafe extern "C" fn faber_design_describe_v1(profile: bool, suite: *const c_char) -> u8 {
    describe_gate(
        profile,
        !suite.is_null(),
        unsafe { text(suite) }.trim() == "web-desktop",
    )
}
#[no_mangle]
pub extern "C" fn faber_design_dry_error_v1(dry: bool, supported: bool, enabled: bool) -> u8 {
    if !dry || supported {
        0
    } else if !enabled {
        2
    } else {
        1
    }
}
pub fn provenance_route(rows: bool, session: bool, project: bool) -> u8 {
    if !rows {
        0
    } else if session {
        1
    } else if project {
        2
    } else {
        3
    }
}
#[repr(C)]
pub struct ProvenanceChoice {
    index: usize,
    action: u8,
}
/// # Safety
/// Facts must be readable for n entries. Each byte contains project and session equality bits.
#[no_mangle]
pub unsafe extern "C" fn faber_design_choose_provenance_v1(
    facts: *const u8,
    n: usize,
) -> ProvenanceChoice {
    let facts = if facts.is_null() || n > isize::MAX as usize {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(facts, n) }
    };
    let matching = facts.iter().position(|v| v & 2 != 0);
    ProvenanceChoice {
        index: matching.unwrap_or(0),
        action: provenance_route(
            !facts.is_empty(),
            matching.is_some(),
            facts.iter().any(|v| v & 1 != 0),
        ),
    }
}
#[test]
fn selects_first_matching_session() {
    let facts = [1, 0, 2, 3];
    let choice = unsafe { faber_design_choose_provenance_v1(facts.as_ptr(), facts.len()) };
    assert_eq!((choice.index, choice.action), (2, 1));
    assert_eq!(
        unsafe { faber_design_choose_provenance_v1(facts.as_ptr(), 2) }.action,
        2
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn staging_is_fail_closed() {
        for profile in [
            "mac-design-disabled",
            "mac-design-pilot",
            "mac-design-enabled",
            "offline-portable",
            "",
        ] {
            for op in ["apply", "plan", "verify", "revert", "unknown"] {
                assert!(!descriptor(op, profile).enabled);
            }
        }
        assert!(descriptor("describe", "offline-portable").enabled);
        assert!(!descriptor("capture", "offline-portable").enabled);
    }
    #[test]
    fn validation_edges() {
        for (kind, start, end) in [(0, 0, MAX_COUNTER), (1, 1, MAX_TTL), (2, 1, 500)] {
            assert!(!faber_design_number_v1(start - 1, kind));
            assert!(faber_design_number_v1(start, kind));
            assert!(faber_design_number_v1(end, kind));
            assert!(!faber_design_number_v1(end + 1, kind));
        }
        for s in ["a\0b", "--a", "a/b"] {
            assert!(!unsafe { faber_design_bytes_v1(s.as_ptr(), s.len(), false) });
        }
    }
    #[test]
    fn capture_needs_revision_even_with_owner() {
        let mut f = DesignFields {
            project: true,
            operation: true,
            writer: true,
            owner: true,
            session: true,
            epoch: true,
            generation: true,
            revision: false,
        };
        assert_eq!(
            unsafe { faber_design_preflight_v1(c"capture".as_ptr(), f) },
            0
        );
        f.revision = true;
        assert_eq!(
            unsafe { faber_design_preflight_v1(c"capture".as_ptr(), f) },
            3
        );
        assert_eq!(
            unsafe { faber_design_preflight_v1(c"close".as_ptr(), f) },
            2
        );
    }
}
