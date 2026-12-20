//! Shared audit and pin evidence policy.
#[no_mangle]
pub extern "C" fn faber_capture_identity_v1(
    session: bool,
    snapshot: bool,
    epoch: bool,
    platform: bool,
    size: bool,
) -> bool {
    session && snapshot && epoch && platform && size
}
pub fn pin_measure(
    hit: bool,
    name: bool,
    css: bool,
    interactive: bool,
    size: bool,
    named: bool,
) -> bool {
    if hit {
        css && interactive && size
    } else {
        name && named
    }
}
/// # Safety
/// A non-null rule must point to a NUL-terminated rule identifier.
#[no_mangle]
pub unsafe extern "C" fn faber_pin_measure_v1(
    rule: *const std::ffi::c_char,
    css: bool,
    interactive: bool,
    width: f64,
    height: f64,
    named: bool,
) -> bool {
    if rule.is_null() {
        return false;
    }
    let rule = unsafe { std::ffi::CStr::from_ptr(rule) }.to_bytes();
    pin_measure(
        rule == b"web.target.hit-area",
        matches!(rule, b"a11y.name.missing" | b"windows.a11y.name"),
        css,
        interactive,
        width.is_finite() && height.is_finite() && width >= 24. && height >= 24.,
        named,
    )
}
#[no_mangle]
pub extern "C" fn faber_pin_refresh_v1(
    current: bool,
    latest: bool,
    same: bool,
    epoch: bool,
) -> bool {
    current && (!latest || (same && epoch))
}
#[no_mangle]
pub extern "C" fn faber_audit_choice_v1(
    explicit: bool,
    value: bool,
    rubric: bool,
    source: bool,
) -> bool {
    if explicit {
        value
    } else {
        !rubric && source
    }
}
#[no_mangle]
pub extern "C" fn faber_audit_capture_v1(
    files: bool,
    live: bool,
    rubric: bool,
    session: bool,
) -> u8 {
    if live || (rubric && session) {
        2
    } else {
        u8::from(files || rubric)
    }
}
#[no_mangle]
pub extern "C" fn faber_audit_region_v1(x: i64, y: i64, w: i64, h: i64) -> bool {
    x >= 0 && y >= 0 && w > 0 && h > 0 && x.checked_add(w).is_some() && y.checked_add(h).is_some()
}
#[no_mangle]
pub extern "C" fn faber_audit_limit_v1(limit: i64) -> i64 {
    limit.clamp(1, 500)
}
#[no_mangle]
pub extern "C" fn faber_pin_position_v1(x: f64, y: f64) -> bool {
    (0.0..=1.).contains(&x) && (0.0..=1.).contains(&y)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn evidence_boundaries() {
        assert!(!faber_audit_region_v1(i64::MAX, 0, 1, 1));
        assert!(!faber_pin_position_v1(f64::NAN, 0.));
        let measure = |rule: &std::ffi::CStr, w| unsafe {
            faber_pin_measure_v1(rule.as_ptr(), true, true, w, 24., false)
        };
        assert!(!measure(c"unknown", 24.));
        assert!(!measure(c"web.target.hit-area", 23.99));
        assert!(measure(c"web.target.hit-area", 24.));
        assert!(!measure(c"web.target.hit-area", f64::INFINITY));
    }
}
