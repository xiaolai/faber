//! Admission of desktop observations, audit findings and pin records.
#[no_mangle]
pub extern "C" fn faber_finding_v1(
    rule: bool,
    element: bool,
    line: i64,
    muted: bool,
    rubric: bool,
    advisory: bool,
) -> bool {
    rule && element && line >= 0 && muted && (!rubric || advisory)
}
pub fn pin(
    point: bool,
    viewport: bool,
    refs: bool,
    rules: bool,
    identity: bool,
    note: bool,
) -> bool {
    point && viewport && refs && rules && identity && note
}
#[repr(C)]
pub struct Pin {
    x: f64,
    y: f64,
    count: usize,
    width: i64,
    height: i64,
    node: bool,
    parent: bool,
    empty_rule: bool,
    empty_identity: bool,
    newline: bool,
}
#[no_mangle]
pub extern "C" fn faber_pin_admit_v1(p: Pin) -> bool {
    pin(
        (0.0..=1.0).contains(&p.x) && (0.0..=1.0).contains(&p.y),
        p.count == 2 && (1..=65535).contains(&p.width) && (1..=65535).contains(&p.height),
        p.node && p.parent,
        !p.empty_rule,
        !p.empty_identity,
        !p.newline,
    )
}
#[no_mangle]
pub extern "C" fn faber_pin_match_v1(
    stable: bool,
    matches: usize,
    reference: bool,
    audit: bool,
    rules: usize,
) -> u8 {
    if !stable || matches != 1 {
        0
    } else if reference && audit && rules != 0 {
        2
    } else {
        1
    }
}
pub fn toggle(positive: bool, negative: bool) -> u8 {
    match (positive, negative) {
        (true, false) => 1,
        (false, true) => 2,
        _ => 0,
    }
}
/// # Safety
/// Non-null buffers must be valid for len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_toggle_v1(data: *const u8, len: usize) -> u8 {
    if data.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Ok(raw) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(data, len) }) else {
        return 0;
    };
    let raw = raw.trim().to_ascii_lowercase();
    toggle(
        matches!(raw.as_str(), "true" | "on" | "1"),
        matches!(raw.as_str(), "false" | "off" | "0"),
    )
}
#[test]
fn unknown_is_neither_on_nor_off() {
    for (s, expected) in [
        ("ON ", 1),
        ("mixed", 0),
        ("0", 2),
        (" off\0", 0),
        ("-1", 0),
        ("2", 0),
    ] {
        assert_eq!(unsafe { faber_toggle_v1(s.as_ptr(), s.len()) }, expected)
    }
    assert_eq!(faber_pin_match_v1(true, 2, true, true, 1), 0);
    assert_eq!(faber_pin_match_v1(true, 1, true, true, 0), 1);
}
