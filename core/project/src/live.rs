//! Live observations. Missing files, mismatched targets, partial matrix results
//! and empty flows must not produce successful verification receipts.
#[no_mangle]
pub extern "C" fn faber_live_frame_v1(
    ok: bool,
    bytes: u64,
    file: bool,
    identity: bool,
    grade: bool,
) -> bool {
    ok && bytes > 0 && file && identity && grade
}
#[no_mangle]
pub extern "C" fn faber_live_finish_v1(
    planned: u64,
    received: u64,
    problems: u64,
    valid: bool,
) -> bool {
    planned != 0 && received == planned && problems == 0 && valid
}
#[no_mangle]
pub extern "C" fn faber_live_step_v1(phase: u8, success: bool, first: bool) -> u8 {
    match phase {
        0 if first => 1,
        0 => 2,
        1..=4 if success => phase + 1,
        _ => 0,
    }
}
/// Only measurements from the exact stable snapshot can settle a requested setting.
#[no_mangle]
pub extern "C" fn faber_live_confirmed_v1(
    identity: bool,
    stable: bool,
    observed: bool,
    matches: bool,
) -> bool {
    identity && stable && observed && matches
}
#[repr(C)]
#[derive(Default)]
pub struct Expression {
    pub start: usize,
    pub length: usize,
    pub op: u8,
    pub visual: u8,
    pub accessibility: u8,
}
pub(crate) fn assertion_key(key: &str) -> u8 {
    match key {
        "route" | "currentroute" | "observedroute" => 1,
        "fromroute" => 2,
        "toroute" => 3,
        "platform" => 4,
        "action" => 5,
        "posture" => 6,
        "layout" => 7,
        "theme" | "appearance" => 8,
        "bytes" | "capture.bytes" | "screenshot.bytes" => 9,
        "screenshot.exists" | "capture.exists" => 10,
        "screenshot.nonempty" | "capture.nonempty" => 11,
        "visual.verdict" | "visual.grade" => 12,
        "visual.entropy" | "entropy" => 13,
        "visual.findingcount" => 14,
        _ => 0,
    }
}
pub fn expression(s: &str) -> Expression {
    let ops = ["==", "!=", ">=", "<=", ">", "<", " contains "];
    let Some((start, i, op)) = ops
        .iter()
        .enumerate()
        .filter_map(|(i, op)| s.find(op).map(|start| (start, i, op)))
        .min()
    else {
        return Expression::default();
    };
    let key = s[..start].trim().to_lowercase();
    let visual = key.starts_with("visual.") || key == "entropy";
    let builtin = assertion_key(&key) != 0;
    if key.is_empty() {
        return Expression::default();
    }
    Expression {
        start,
        length: op.len(),
        op: i as u8 + 1,
        visual: visual as u8,
        accessibility: (!visual && !builtin) as u8,
    }
}
#[no_mangle]
pub extern "C" fn faber_live_compare_v1(
    op: u8,
    equal: bool,
    contains: bool,
    actual: f64,
    expected: f64,
) -> u8 {
    (match op {
        1 => equal,
        2 => !equal,
        7 => contains,
        3..=6 if !actual.is_finite() || !expected.is_finite() => return 2,
        3 => actual >= expected,
        4 => actual <= expected,
        5 => actual > expected,
        6 => actual < expected,
        _ => false,
    }) as u8
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn expression_boundaries() {
        for (input, op) in [
            ("role contains 'a==b'", 7),
            ("a<=b", 4),
            ("😀 >= 5", 3),
            ("label!=", 2),
            (" == 1", 0),
        ] {
            assert_eq!(expression(input).op, op)
        }
        assert_eq!(faber_live_compare_v1(3, false, false, f64::INFINITY, 1.), 2);
        assert_eq!(expression("visual.grade == good").visual, 1);
        assert_eq!(expression("AX.item == a").accessibility, 1);
    }
    #[test]
    fn refuse_false_green() {
        assert!(!faber_live_finish_v1(2, 1, 0, true));
        assert!(!faber_live_finish_v1(0, 0, 0, true));
        assert!(!faber_live_frame_v1(true, 1, false, true, true));
        assert!(!faber_live_frame_v1(true, 1, true, false, true));
        assert_eq!(faber_live_step_v1(3, false, false), 0);
    }
}
