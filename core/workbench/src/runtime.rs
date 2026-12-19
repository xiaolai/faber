//! Runtime policy for WebDriver evidence, desktop qualification and helper calls.
//! Native adapters supply platform observations and perform the returned effects.
fn first_fault(checks: [bool; 4]) -> u8 {
    checks.iter().position(|ok| !ok).map_or(0, |i| i as u8 + 1)
}
#[no_mangle]
pub extern "C" fn faber_web_admit_v1(web: bool, id: bool, url: bool, viewport: bool) -> u8 {
    if !web {
        0
    } else {
        1 + u8::from(id && url && viewport)
    }
}
#[no_mangle]
pub extern "C" fn faber_web_join_v1(absolute: bool, path: bool, base: bool) -> u8 {
    match (absolute, path && base) {
        (true, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_selector_v1(operation: bool, latest: bool, direct: bool) -> u8 {
    match (operation, latest, direct) {
        (true, true, _) => 2,
        (_, _, true) => 1,
        (_, true, _) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_result_v1(expected: bool, observed: bool, same: bool) -> u8 {
    match (expected, observed, same) {
        (false, _, _) => 1,
        (_, false, _) => 0,
        (_, _, true) => 1,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_action_v1(
    point: bool,
    end: bool,
    budget: bool,
    scroll: bool,
    located: bool,
) -> u8 {
    if point && end && budget {
        1 + u8::from(scroll && !located)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_web_route_v1(fragment: bool, path: bool) -> u8 {
    match (fragment, path) {
        (true, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_probe_v1(driver: bool, permission: bool) -> u8 {
    if !driver {
        1
    } else {
        2 * u8::from(!permission)
    }
}
#[no_mangle]
pub extern "C" fn faber_web_identity_v1(
    preview: bool,
    driver: bool,
    browser: bool,
    bundle: bool,
) -> u8 {
    first_fault([!preview, driver, browser, bundle])
}
#[no_mangle]
pub extern "C" fn faber_web_revision_v1(
    browser: bool,
    driver: bool,
    browser_match: bool,
    driver_match: bool,
) -> u8 {
    first_fault([browser, driver, browser_match, driver_match])
}
#[no_mangle]
pub extern "C" fn faber_web_capability_v1(
    screenshot: bool,
    video: bool,
    dom: bool,
    system: bool,
) -> u8 {
    match (screenshot && video, dom && system) {
        (true, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_desktop_v1(capture: bool, tree: bool) -> u8 {
    u8::from(!capture) | (u8::from(!tree) << 1)
}
#[no_mangle]
pub extern "C" fn faber_web_helper_v1(
    busy: bool,
    running: bool,
    known: bool,
    opening: bool,
    closing: bool,
) -> u8 {
    match (busy, opening, running, known, closing) {
        (true, ..) => 0,
        (_, true, true, ..) => 3,
        (_, true, false, ..) => 4,
        (_, _, true, true, _) => 5,
        (_, _, _, _, true) => 1,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_reply_v1(success: bool, stale: bool, unknown: bool) -> u8 {
    match (success, stale || unknown) {
        (true, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_current_v1(
    known: bool,
    epoch: bool,
    generation: bool,
    latest: bool,
) -> bool {
    known && epoch && generation && latest
}
#[no_mangle]
pub extern "C" fn faber_web_snapshot_v1(
    stable: bool,
    location: bool,
    identity: bool,
    ready: bool,
    geometry: bool,
) -> bool {
    stable && location && identity && ready && geometry
}
#[no_mangle]
pub extern "C" fn faber_web_resize_v1(valid: bool, matched: bool, attempts: bool) -> u8 {
    match (valid, matched, attempts) {
        (false, ..) => 0,
        (_, true, _) => 1,
        (_, _, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_outer_v1(target: u64, inner: u64, outer: u64) -> u64 {
    if target == 0 || inner == 0 {
        return 0;
    }
    let next = target.saturating_add(outer.saturating_sub(inner));
    if next > i64::MAX as u64 {
        0
    } else {
        next
    }
}
#[no_mangle]
pub extern "C" fn faber_web_record_v1(present: bool, matching: bool, receipt: bool) -> u8 {
    match (present, matching, receipt) {
        (false, ..) => 0,
        (_, false, _) => 1,
        (_, _, true) => 2,
        _ => 3,
    }
}
#[no_mangle]
pub extern "C" fn faber_web_frame_v1(width: bool, height: bool, area: bool, scale: bool) -> bool {
    width && height && area && scale
}
#[no_mangle]
pub extern "C" fn faber_web_shape_v1(width: u64, height: u64, scale: f64) -> bool {
    faber_web_frame_v1(
        (1..=65535).contains(&width),
        (1..=65535).contains(&height),
        width.saturating_mul(height) <= 33554432,
        scale.is_finite() && scale > 0.0,
    )
}
#[no_mangle]
pub extern "C" fn faber_web_settle_v1(frames: u64) -> bool {
    frames >= 2
}
#[no_mangle]
pub extern "C" fn faber_web_epoch_v1(current: u64, supplied: bool) -> u8 {
    if supplied {
        1
    } else {
        2 * u8::from(current != u64::MAX)
    }
}
#[no_mangle]
pub extern "C" fn faber_web_epoch_binding_v1(
    present: bool,
    snapshot: bool,
    epoch: bool,
    fresh: bool,
    ready: bool,
) -> bool {
    present && snapshot && epoch && fresh && ready
}
#[no_mangle]
pub extern "C" fn faber_web_grid_v1(
    selected: bool,
    scenario: bool,
    filtered: bool,
    target: bool,
) -> bool {
    (!selected || scenario) && (!filtered || target)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_and_overflowed_metrics_never_reach_driver() {
        assert_eq!(faber_web_outer_v1(1440, 1240, 1260), 1460);
        assert_eq!(faber_web_outer_v1(u64::MAX, 1, 2), 0);
        assert_eq!(faber_web_outer_v1(100, 0, 100), 0);
        assert!(!faber_web_shape_v1(u64::MAX, 2, 1.0));
        assert!(!faber_web_shape_v1(10, 10, f64::NAN));
        assert!(faber_web_shape_v1(8192, 4096, 1.0));
        assert!(!faber_web_shape_v1(8193, 4096, 1.0));
    }
}
