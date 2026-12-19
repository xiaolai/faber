//! Live review, navigation and media recovery. Platform tags match the project ABI.
#[no_mangle]
pub extern "C" fn faber_wall_floor_v1(p: u8) -> u8 {
    match p {
        7 => 24,
        2 => 44,
        3 | 6 => 48,
        _ => 28,
    }
}
pub fn typography(truncated: bool, title: bool, named: bool, cjk: bool, short: bool) -> bool {
    truncated && !(title && named) || cjk && short
}
pub fn hit(interactive: bool, enabled: bool, narrow: bool, short: bool) -> bool {
    interactive && enabled && (narrow || short)
}
#[no_mangle]
pub extern "C" fn faber_wall_hit_v1(
    p: u8,
    interactive: bool,
    enabled: bool,
    w: f64,
    h: f64,
) -> bool {
    let floor = f64::from(faber_wall_floor_v1(p));
    hit(interactive, enabled, w < floor, h < floor)
}
#[no_mangle]
pub extern "C" fn faber_wall_text_v1(
    truncated: bool,
    title: bool,
    named: bool,
    cjk: bool,
    font: f64,
    line: f64,
) -> bool {
    typography(
        truncated,
        title,
        named,
        cjk,
        font > 0. && line / font < 1.35,
    )
}
#[no_mangle]
pub extern "C" fn faber_wall_cjk_v1(s: u32) -> bool {
    matches!(s,0x4e00..=0x9fff|0x3400..=0x4dbf|0x3040..=0x30ff|0xac00..=0xd7af)
}
#[no_mangle]
pub extern "C" fn faber_wall_backoff_v1(outage: bool, attempt: u64) -> u16 {
    match (outage, attempt) {
        (true, 0) => 250,
        (true, 1) => 1000,
        (true, 2) => 2250,
        _ => 0,
    }
}
pub fn cursor(valid: bool, after: bool, forward: bool, neighbor: bool) -> u8 {
    if !valid {
        0
    } else if after != forward {
        1
    } else {
        u8::from(neighbor) * 2
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_cursor_v1(index: u64, count: u64, after: bool, forward: bool) -> u64 {
    let neighbor = if forward {
        index.checked_add(1).filter(|n| *n < count)
    } else {
        index.checked_sub(1)
    };
    match cursor(index < count, after, forward, neighbor.is_some()) {
        1 => index,
        2 => neighbor.unwrap_or(u64::MAX),
        _ => u64::MAX,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_toggle_v1(selected: bool, count: u64) -> u8 {
    match (selected, count) {
        (false, _) => 1,
        (true, 0 | 1) => 0,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_missing_v1(
    p: u8,
    implemented: bool,
    available: bool,
    remote: bool,
) -> bool {
    implemented && !available && !remote && matches!(p, 1 | 4 | 6)
}
#[no_mangle]
pub extern "C" fn faber_wall_stale_v1(
    missing: bool,
    available: bool,
    obsolete: bool,
    local_blocked: bool,
) -> bool {
    missing || local_blocked || available && obsolete
}
#[no_mangle]
pub extern "C" fn faber_wall_error_v1(
    missing: bool,
    available: bool,
    mac: bool,
    allow: bool,
    remote: bool,
    matches: bool,
    ssh: bool,
    invalid: bool,
    denied: bool,
    capture: bool,
) -> bool {
    let obsolete = invalid || (remote && !matches && (ssh || mac && capture)) || mac && denied;
    faber_wall_stale_v1(
        missing,
        available,
        obsolete,
        mac && capture && !remote && !allow,
    )
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn cursor_bounds() {
        assert_eq!(faber_wall_cursor_v1(0, 0, false, true), u64::MAX);
        assert_eq!(faber_wall_cursor_v1(0, 2, false, true), 0);
        assert_eq!(faber_wall_cursor_v1(0, 2, true, true), 1);
        assert_eq!(faber_wall_cursor_v1(1, 2, true, true), u64::MAX);
        assert_eq!(faber_wall_cursor_v1(1, 2, false, false), 0);
        assert_eq!(faber_wall_cursor_v1(99, 2, false, false), u64::MAX);
    }
    #[test]
    fn logical_metrics() {
        assert!(faber_wall_hit_v1(2, true, true, 43.9, 50.));
        assert!(!faber_wall_hit_v1(2, true, true, 44., 44.));
        assert!(faber_wall_cjk_v1('中' as u32));
        assert!(!faber_wall_cjk_v1('a' as u32));
        assert!(!faber_wall_text_v1(true, true, true, true, 10., 13.5));
        assert!(faber_wall_text_v1(true, true, true, true, 10., 13.49));
    }
}
