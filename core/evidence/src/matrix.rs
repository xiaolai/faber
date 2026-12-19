use crate::{faber_matrix_cell_v1, faber_matrix_summary_v1};

#[derive(Clone, Copy)]
#[repr(C)]
pub struct MatrixDecision {
    pub status: u8,
    pub reason: u8,
}

#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct MatrixCounts {
    pub total: usize,
    pub observed: usize,
    pub passed: usize,
    pub failed: usize,
    pub incomplete: usize,
    pub verdict: u8,
}

#[allow(clippy::too_many_arguments)]
pub fn display(
    observed: bool,
    skipped: bool,
    explicit: bool,
    before: bool,
    after: bool,
    incomplete: bool,
    blocked: bool,
    failed: bool,
    passed: bool,
) -> u8 {
    match () {
        _ if observed => 3,
        _ if skipped => 4,
        _ if explicit => {
            if incomplete {
                5
            } else {
                0
            }
        }
        _ if !before || !after => 0,
        _ if incomplete => 5,
        _ if blocked => 0,
        _ if failed || !passed => 2,
        _ => 1,
    }
}

pub fn tally(passed: bool, gap: bool, before: bool, after: bool) -> u8 {
    match (passed, gap, before, after) {
        (_, true, ..) => 0,
        (false, ..) => 2,
        (true, false, true, true) => 1,
        _ => 0,
    }
}

fn reason(before: bool, after: bool) -> u8 {
    match (before, after) {
        (false, false) => 5,
        (false, true) => 6,
        (true, false) => 7,
        _ => 8,
    }
}

#[repr(C)]
pub struct MatrixText {
    data: *const u8,
    len: usize,
}
impl MatrixText {
    unsafe fn read(&self) -> String {
        if self.len == 0 {
            return String::new();
        }
        if self.data.is_null() || self.len > isize::MAX as usize {
            return "?".into();
        }
        let bytes = unsafe { std::slice::from_raw_parts(self.data, self.len) };
        std::str::from_utf8(bytes)
            .unwrap_or("?")
            .trim()
            .to_ascii_uppercase()
    }
}

/// # Safety
/// String slices must live throughout the call. Empty slices may use null.
#[no_mangle]
pub unsafe extern "C" fn faber_matrix_display_v1(
    raw: MatrixText,
    passed: bool,
    explicit: bool,
    before: bool,
    after: bool,
) -> MatrixDecision {
    let s = unsafe { raw.read() };
    let status = display(
        s == "OBSERVED",
        s == "SKIPPED",
        explicit,
        before,
        after,
        s == "INCOMPLETE",
        !matches!(s.as_str(), "" | "PASS" | "FAIL"),
        s == "FAIL",
        passed,
    );
    let reason = match status {
        _ if explicit => 2,
        1 | 2 => 0,
        3 => 3,
        4 => 4,
        _ => reason(before, after),
    };
    MatrixDecision { status, reason }
}

/// # Safety
/// Both string slices must be valid for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn faber_matrix_assess_v1(
    capture: bool,
    raw: MatrixText,
    formal: MatrixText,
    has_formal: bool,
    legacy: u8,
    before: bool,
    after: bool,
    missing: bool,
    detail: bool,
) -> MatrixDecision {
    let s = unsafe { raw.read() };
    let v = unsafe { formal.read() };
    let observed = capture || (s == "OBSERVED" && !has_formal && legacy == 0);
    let blocked = detail
        || (has_formal && !matches!(v.as_str(), "PASS" | "FAIL"))
        || !matches!(
            s.as_str(),
            "" | "PASS" | "FAIL" | "OBSERVED" | "CAPTURED" | "COMPLETE" | "SKIPPED"
        );
    let status = faber_matrix_cell_v1(
        s == "SKIPPED",
        missing,
        observed,
        before,
        after,
        blocked,
        v == "FAIL" || legacy == 2 || s == "FAIL",
        v == "PASS" || legacy == 1,
    );
    let reason = match status {
        1 | 2 => 0,
        _ if missing => 1,
        _ if detail => 2,
        4 => 4,
        _ if observed => 3,
        _ => reason(before, after),
    };
    MatrixDecision { status, reason }
}

/// # Safety
/// Text is a borrowed UTF-8 buffer valid for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_matrix_count_v1(
    mut counts: MatrixCounts,
    raw: MatrixText,
    passed: bool,
    gap: bool,
    before: bool,
    after: bool,
    capture: bool,
) -> MatrixCounts {
    counts.total = counts.total.saturating_add(1);
    if after && unsafe { raw.read() } == "OBSERVED" {
        counts.observed = counts.observed.saturating_add(1)
    }
    let slot = match tally(passed, gap, before, after) {
        1 => &mut counts.passed,
        2 => &mut counts.failed,
        _ => &mut counts.incomplete,
    };
    *slot = slot.saturating_add(1);
    counts.verdict = faber_matrix_summary_v1(
        true,
        capture,
        counts.observed == counts.total,
        counts.failed > 0,
        counts.passed == counts.total,
    );
    counts
}

#[no_mangle]
pub extern "C" fn faber_evidence_viewport_v1(w: i64, h: i64, vw: i64, vh: i64, dpr: f64) -> bool {
    vw > 0
        && vh > 0
        && w > 0
        && h > 0
        && dpr.is_finite()
        && dpr > 0.
        && (vw as f64 * dpr).round() == w as f64
        && (vh as f64 * dpr).round() == h as f64
}
