//! Decisions taken at the native event boundary. Identity comparisons are
//! supplied by the host, which owns session handles and project generations.
#[no_mangle]
pub extern "C" fn faber_pin_reply_v1(
    context: bool,
    identity: bool,
    pending: bool,
    present: bool,
) -> bool {
    context && identity && pending && present
}
#[no_mangle]
pub extern "C" fn faber_preview_effect_v1(
    current: bool,
    same: bool,
    scroll: bool,
    previous: bool,
) -> u8 {
    if !current {
        0
    } else {
        1 + u8::from(same && scroll && previous)
    }
}
#[no_mangle]
pub extern "C" fn faber_rebind_v1(changed: bool, media: bool) -> u8 {
    u8::from(changed) * (1 + u8::from(media))
}
#[no_mangle]
pub extern "C" fn faber_phone_rank_v1(platform: u64) -> u8 {
    match platform {
        2 => 0,
        3 => 1,
        6 => 2,
        7 => 3,
        _ => 4,
    }
}
#[no_mangle]
pub extern "C" fn faber_remove_column_v1(count: u64, member: bool) -> bool {
    member && count > 1
}
#[no_mangle]
pub extern "C" fn faber_era_match_v1(direct: bool, apple: bool, platform: u64) -> bool {
    direct || (apple && matches!(platform, 1 | 2))
}
#[no_mangle]
pub extern "C" fn faber_workspace_mode_v1(icon: bool, atlas: bool) -> u8 {
    if icon {
        1
    } else {
        u8::from(atlas) * 2
    }
}
#[no_mangle]
pub extern "C" fn faber_focus_rank_v1(selected: bool, frame: bool, session: bool) -> u8 {
    if selected {
        0
    } else {
        2 - u8::from(frame || session)
    }
}

#[no_mangle]
pub extern "C" fn faber_workbench_key_v1(
    blocked: bool,
    key: bool,
    text: bool,
    restricted: bool,
) -> u8 {
    match (blocked, key, text, restricted) {
        (false, true, _, _) => 1,
        (false, false, true, false) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_scalar_v1(s: u32) -> bool {
    matches!(s, 0xf700..=0xf8ff)
}
pub fn preview_dispatch(
    current: bool,
    same: bool,
    scroll: bool,
    previous: bool,
    bounded: bool,
    count: u64,
) -> u8 {
    let merge = faber_preview_effect_v1(current, same, scroll, previous) == 2 && bounded;
    crate::faber_input_queue_v1(current, merge, count)
}
#[repr(C)]
pub struct ScrollPlan {
    pub operation: u8,
    pub x: f64,
    pub y: f64,
}
#[no_mangle]
pub extern "C" fn faber_workbench_dispatch_v1(
    current: bool,
    same: bool,
    scroll: bool,
    previous: bool,
    count: u64,
    x: f64,
    y: f64,
    dx: f64,
    dy: f64,
) -> ScrollPlan {
    let (x, y) = (x + dx, y + dy);
    let bounded = x.abs() <= 65535. && y.abs() <= 65535.;
    ScrollPlan {
        operation: preview_dispatch(current, same, scroll, previous, bounded, count),
        x,
        y,
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_reopen_v1(
    local: bool,
    file: bool,
    png: bool,
    replace: bool,
) -> bool {
    local && file && png && replace
}
#[no_mangle]
pub extern "C" fn faber_workbench_running_v1(bound: bool, asleep: bool) -> bool {
    bound && !asleep
}
#[no_mangle]
pub extern "C" fn faber_workbench_resubscribe_v1(
    media: bool,
    same: bool,
    other: bool,
    sampled: bool,
) -> u8 {
    if !media || (!same && other) {
        0
    } else {
        1 + u8::from(sampled)
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_order_v1(
    diff: bool,
    less: bool,
    classes: bool,
    desktop: bool,
    name: bool,
) -> bool {
    if diff {
        less
    } else if classes {
        desktop
    } else {
        name
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_duration_v1(seconds: f64) -> u64 {
    ((seconds * 1000.) as u64).clamp(80, 1500)
}
#[no_mangle]
pub extern "C" fn faber_workbench_pixel_v1(position: f64, size: u64) -> f64 {
    (position * size as f64)
        .max(0.)
        .min(size.saturating_sub(1) as f64)
}
#[no_mangle]
pub extern "C" fn faber_workbench_tap_v1(x: f64, y: f64) -> bool {
    x.hypot(y) < 4.
}

#[no_mangle]
pub extern "C" fn faber_workbench_drain_v1(
    failure: bool,
    same: bool,
    current: bool,
    head: bool,
) -> u8 {
    match (failure, same, current, head) {
        (true, true, _, _) => 1,
        (false, _, true, true) => 2,
        (false, _, false, true) => 1,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_verify_pin_v1(
    context: bool,
    unchanged: bool,
    remote: bool,
    valid: bool,
) -> u8 {
    match (context, unchanged, remote, valid) {
        (true, true, false, _) => 1,
        (true, true, true, true) => 2,
        _ => 0,
    }
}
pub fn target_flags(unknown: bool, incompatible: bool) -> bool {
    unknown || incompatible
}
/// # Safety
/// The status buffer must contain count initialized bytes and remain valid during this call.
#[no_mangle]
pub unsafe extern "C" fn faber_workbench_provision_v1(data: *const u8, count: usize) -> bool {
    if data.is_null() || count > isize::MAX as usize {
        return false;
    }
    let status = unsafe { std::slice::from_raw_parts(data, count) };
    target_flags(status == b"UNKNOWN", status == b"INCOMPATIBLE")
}

pub fn projection(operation: u64, last: bool) -> bool {
    operation != 3 && !(operation == 2 && last)
}
#[no_mangle]
pub extern "C" fn faber_queue_invalidate_v1(context: bool, held: bool, pin: bool) -> bool {
    context || held || pin
}
/// # Safety
/// The buffer holds count mutable bytes. For a failure these are source
/// equality flags. On return they indicate which payloads must survive.
#[no_mangle]
pub unsafe extern "C" fn faber_queue_project_v1(
    operation: u8,
    flags: *mut u8,
    count: usize,
) -> bool {
    if operation > 5 || count > 128 || flags.is_null() {
        return false;
    }
    let rows = unsafe { std::slice::from_raw_parts_mut(flags, count) };
    for (i, row) in rows.iter_mut().enumerate() {
        *row = u8::from(match operation {
            4 => faber_workbench_drain_v1(true, *row == 1, false, false) == 0,
            5 => faber_workbench_drain_v1(false, false, false, i == 0) == 0,
            _ => projection(u64::from(operation), i + 1 == count),
        });
    }
    true
}

/// A changed session invalidates the media ticket, scene, observations,
/// in-flight settings and epoch. Preserve unrelated host diagnostics.
#[no_mangle]
pub extern "C" fn faber_workbench_reset_v1(changed: bool, media: bool) -> u8 {
    match faber_rebind_v1(changed, media) {
        1 => 31,
        2 => 63,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_summary_v1(count: u64) -> bool {
    count > 0
}

pub fn browser_product(safari: bool, chrome: bool, firefox: bool) -> u8 {
    if safari {
        1
    } else if chrome {
        2
    } else if firefox {
        3
    } else {
        0
    }
}
/// # Safety
/// The target buffer must be readable for count bytes during this call.
#[no_mangle]
pub unsafe extern "C" fn faber_workbench_browser_v1(data: *const u8, count: usize) -> u8 {
    if data.is_null() || count > isize::MAX as usize {
        return 0;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data, count) };
    let lower = bytes.to_ascii_lowercase();
    let key = lower.strip_prefix(b"web-").unwrap_or(&lower);
    browser_product(key == b"safari", key == b"chrome", key == b"firefox")
}

#[no_mangle]
pub extern "C" fn faber_pin_screen_v1(applied: bool, selected: bool, first: bool) -> u8 {
    match (applied, selected, first) {
        (true, _, _) => 1,
        (_, true, _) => 2,
        (_, _, true) => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_pin_save_v1(connected: bool, session: bool, resolved: bool) -> u8 {
    match (connected, session, resolved) {
        (true, _, true) => 3,
        (true, true, _) => 2,
        _ => 1,
    }
}
#[no_mangle]
pub extern "C" fn faber_pin_response_v1(
    context: bool,
    pending: bool,
    identity: bool,
    present: bool,
    selected: bool,
) -> u8 {
    u8::from(faber_pin_reply_v1(context, identity, pending, present)) * (1 + u8::from(selected))
}

#[no_mangle]
pub extern "C" fn faber_workbench_cells_v1(existing: bool, declared: bool, count: u64) -> u8 {
    if existing {
        0
    } else if declared {
        5
    } else {
        count.min(4) as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_restore_v1(saved: bool, available: bool) -> bool {
    saved && available
}
#[no_mangle]
pub extern "C" fn faber_workbench_project_v1(targets: bool, posture: bool) -> u8 {
    31 | (u8::from(targets) << 5) | (u8::from(targets && posture) << 6)
}

#[repr(C)]
pub struct ReviewDefaults {
    pub fixture: *const std::ffi::c_char,
    pub route: *const std::ffi::c_char,
    pub status: *const std::ffi::c_char,
}
#[no_mangle]
pub extern "C" fn faber_workbench_review_defaults_v1() -> ReviewDefaults {
    ReviewDefaults {
        fixture: c"Typical".as_ptr(),
        route: c"inbox".as_ptr(),
        status: c"INCOMPARABLE".as_ptr(),
    }
}

pub fn app_rank(p: u64, valid: bool) -> u8 {
    if !valid {
        return 0;
    }
    match p {
        1..=3 => p as u8,
        6 => 4,
        _ => 0,
    }
}
/// # Safety
/// The text must be readable during the call for count bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_app_rank_v1(platform: u8, data: *const u8, count: usize) -> u8 {
    if data.is_null() || count > isize::MAX as usize {
        return 0;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data, count) };
    let Ok(value) = std::str::from_utf8(bytes) else {
        return 0;
    };
    let value = value.trim();
    app_rank(
        u64::from(platform),
        value.contains('.')
            && !value.contains("://")
            && !value.to_ascii_lowercase().ends_with(".exe"),
    )
}
#[no_mangle]
pub extern "C" fn faber_workbench_linux_pair_v1(gnome: bool, kde: bool, valid: bool) -> u8 {
    if !gnome || !kde {
        0
    } else if valid {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_viewport_v1(chosen: bool, current: bool) -> u8 {
    if chosen {
        1
    } else if current {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_option_v1(nonempty: bool, duplicate: bool) -> bool {
    nonempty && !duplicate
}

#[no_mangle]
pub extern "C" fn faber_workbench_frame_status_v1(
    applying: bool,
    error: bool,
    failed: bool,
    sampled: bool,
    unverified: bool,
) -> u8 {
    if applying || error {
        0
    } else if failed {
        3
    } else if sampled || unverified {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_external_v1(
    context: bool,
    epoch: bool,
    applying: bool,
    matched: bool,
    error: bool,
) -> u8 {
    if !context || !epoch || applying {
        0
    } else if !matched {
        1
    } else if error {
        2
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_observed_v1(route: bool, desktop: bool, focused: bool) -> u8 {
    if !route {
        0
    } else if desktop {
        1
    } else if focused {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_workbench_outcome_v1(remote: bool, transport: bool, ambiguous: bool) -> u8 {
    if remote {
        0
    } else if transport || ambiguous {
        2
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_pin_verify_remote_v1(connected: bool, pending: bool) -> bool {
    connected && !pending
}

#[no_mangle]
pub extern "C" fn faber_pin_identity_v1(
    project: bool,
    target: bool,
    id: bool,
    screen: bool,
    state: bool,
) -> bool {
    project && target && id && screen && state
}

#[no_mangle]
pub extern "C" fn faber_pin_ack_v1(
    context: bool,
    present: bool,
    expected: bool,
    valid: bool,
) -> u8 {
    if !context || !present || !expected {
        0
    } else if valid {
        2
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_pin_stage_v1(
    resolve: bool,
    present: bool,
    pending: bool,
    connected: bool,
    session: bool,
) -> u8 {
    if resolve != present {
        return 0;
    }
    faber_pin_save_v1(connected && !(resolve && pending), session, resolve)
}
#[no_mangle]
pub extern "C" fn faber_pin_rebase_v1(
    current: bool,
    pending: bool,
    valid: bool,
    resolved: bool,
    verified: bool,
) -> u8 {
    match faber_pin_ack_v1(current, true, pending, valid) {
        2 => 2 + 2 * u8::from(resolved) + u8::from(verified),
        other => other,
    }
}
#[no_mangle]
pub extern "C" fn faber_pin_projection_v1(project: bool, filtered: bool, same: bool) -> bool {
    project && (!filtered || same)
}

pub fn column_limit(count: u64, cross: bool) -> u8 {
    if cross {
        (crate::COLUMNS + 1) as u8
    } else {
        count.min(crate::COLUMNS) as u8
    }
}

pub fn comparison(phone: bool, requested: bool, platform: u64) -> u8 {
    if phone != requested {
        0
    } else if phone {
        1 + faber_phone_rank_v1(platform)
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_workbench_sampled_v1(platform: u64) -> bool {
    platform == 6
}

#[no_mangle]
pub extern "C" fn faber_workbench_initial_v1(explicit: bool, saved: bool, available: bool) -> bool {
    !explicit && faber_workbench_restore_v1(saved, available)
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct CompareItem {
    pub index: usize,
    pub platform: u8,
    pub phone: bool,
    pub selected: bool,
    pub frame: bool,
    pub session: bool,
}

#[repr(C)]
pub struct ComparePlan {
    pub matched: usize,
    pub focus: usize,
    pub columns: u8,
}

fn comparison_plan(items: &mut [CompareItem], phone: bool, cross: bool) -> ComparePlan {
    // Stable sorting preserves the manifest order within each OS and on desktop.
    let rank = |row: &CompareItem| comparison(row.phone, phone, row.platform.into());
    items.sort_by_key(|row| rank(row).wrapping_sub(1));
    let matched = items.partition_point(|row| rank(row) != 0);
    let focus = items[..matched]
        .iter()
        .min_by_key(|row| faber_focus_rank_v1(row.selected, row.frame, row.session))
        .map_or(items.len(), |row| row.index);
    ComparePlan {
        matched,
        focus,
        columns: column_limit(matched as u64, cross),
    }
}

/// # Safety
/// When nonempty, items must point at count exclusive, initialized records for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_workbench_compare_v1(
    items: *mut CompareItem,
    count: usize,
    phone: bool,
    cross: bool,
) -> ComparePlan {
    if items.is_null() || count > isize::MAX as usize / std::mem::size_of::<CompareItem>() {
        return comparison_plan(&mut [], phone, cross);
    }
    comparison_plan(
        unsafe { std::slice::from_raw_parts_mut(items, count) },
        phone,
        cross,
    )
}

pub fn change_status(failed: bool, settled: bool, sampled: bool) -> u8 {
    if failed {
        0
    } else if sampled {
        2
    } else {
        u8::from(settled)
    }
}

/// # Safety
/// The status buffer must be readable for count bytes and remain valid until return.
#[no_mangle]
pub unsafe extern "C" fn faber_workbench_change_status_v1(
    data: *const u8,
    count: usize,
    failed: bool,
) -> u8 {
    if data.is_null() || count > isize::MAX as usize {
        return 0;
    }
    let status = unsafe { std::slice::from_raw_parts(data, count) };
    change_status(
        failed,
        status.eq_ignore_ascii_case(b"settled"),
        status.eq_ignore_ascii_case(b"sampled"),
    )
}

#[no_mangle]
pub extern "C" fn faber_workbench_sync_reply_v1(
    current: bool,
    ticket: bool,
    failed: bool,
    preserve: bool,
) -> u8 {
    if !current || !ticket {
        0
    } else if !failed {
        1
    } else if preserve {
        2
    } else {
        3
    }
}

#[no_mangle]
pub extern "C" fn faber_workbench_idle_v1(asleep: bool, frame: bool, error: bool) -> u8 {
    if error {
        3
    } else if asleep {
        2
    } else {
        u8::from(frame)
    }
}

#[no_mangle]
pub extern "C" fn faber_workbench_dismiss_v1(
    draft: bool,
    pin: bool,
    overlay: bool,
    diff: bool,
) -> u8 {
    if draft {
        1
    } else if pin {
        2
    } else if overlay {
        3
    } else if diff {
        4
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn faber_workbench_diff_v1(found: bool, inline: bool, target: bool) -> u8 {
    if !found {
        0
    } else if inline || !target {
        1
    } else {
        2
    }
}

#[no_mangle]
pub extern "C" fn faber_workbench_restart_v1(present: bool, busy: bool, session: bool) -> u8 {
    if !present || busy {
        0
    } else {
        1 + u8::from(session)
    }
}

#[no_mangle]
pub extern "C" fn faber_workbench_draft_v1(
    draft: bool,
    target: bool,
    valid: bool,
    scenario: bool,
) -> u8 {
    if !draft {
        0
    } else {
        1 + u8::from(target && valid && scenario)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_or_removed_pin_is_not_resurrected() {
        for mask in 0..16 {
            assert_eq!(
                faber_pin_reply_v1(mask & 1 != 0, mask & 2 != 0, mask & 4 != 0, mask & 8 != 0),
                mask == 15
            );
        }
    }
    #[test]
    fn stale_input_cannot_coalesce() {
        assert_eq!(faber_preview_effect_v1(false, true, true, true), 0);
        assert_eq!(faber_preview_effect_v1(true, false, true, true), 1);
        assert_eq!(faber_preview_effect_v1(true, true, true, true), 2);
    }
}
