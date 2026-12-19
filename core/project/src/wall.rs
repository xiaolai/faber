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

#[no_mangle]
pub extern "C" fn faber_wall_replace_v1(current: u64, next: u64) -> bool {
    next >= current
}

#[no_mangle]
pub extern "C" fn faber_wall_pin_v1(op: u8, same: bool, handled: bool) -> u8 {
    match (op, same, handled) {
        (1, true, false) => 1,
        (2, true, _) | (3, _, _) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_visible_v1(platform: bool, route: bool) -> bool {
    platform && route
}

pub fn navigation(error: bool, duplicate: bool, loading: bool, transient: bool) -> u8 {
    match (error, duplicate, loading, transient) {
        (true, false, _, _) => 1,
        (false, _, false, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_bundle_v1(platform: u8, custom: bool) -> u8 {
    match platform {
        1 if custom => 2,
        1..=4 | 6 => 1,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_restore_v1(error: bool, path: bool) -> u8 {
    if error {
        1
    } else if path {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_attach_v1(platform: u8) -> bool {
    matches!(platform, 1 | 5)
}
pub fn note(explicit: bool, empty: bool) -> u8 {
    if empty {
        2
    } else {
        u8::from(!explicit)
    }
}

#[repr(C)]
pub struct WallString {
    pub data: *const u8,
    pub count: usize,
}
impl WallString {
    pub(crate) unsafe fn text(&self) -> Option<&str> {
        if self.count == 0 {
            return Some("");
        }
        if self.data.is_null() || self.count > isize::MAX as usize {
            return None;
        }
        std::str::from_utf8(unsafe { std::slice::from_raw_parts(self.data, self.count) }).ok()
    }
}
/// # Safety
/// Both strings must reference readable UTF-8 storage for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_wall_navigation_v1(
    error: WallString,
    current: WallString,
    loading: bool,
    previous: bool,
) -> u8 {
    let (Some(error), Some(current)) = (unsafe { error.text() }, unsafe { current.text() }) else {
        return 0;
    };
    navigation(
        !error.is_empty(),
        error == current,
        loading,
        previous || current.starts_with("HTTP ") || current.to_lowercase().contains("connect"),
    )
}
/// # Safety
/// Both strings must reference readable UTF-8 storage for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_wall_stale_message_v1(
    message: WallString,
    host: WallString,
    missing: bool,
    available: bool,
    mac: bool,
    allow: bool,
) -> bool {
    let (Some(message), Some(host)) = (unsafe { message.text() }, unsafe { host.text() }) else {
        return false;
    };
    let message = message.to_lowercase();
    let host = host.trim().to_lowercase();
    faber_wall_error_v1(
        missing,
        available,
        mac,
        allow,
        !host.is_empty() && host != "local",
        message.contains(&host),
        message.contains("/usr/bin/ssh"),
        message.contains("nonexistent.invalid"),
        message.contains("not authorized to send apple events to system events")
            || message.contains("(-1743)"),
        message.contains("/usr/sbin/screencapture"),
    )
}
/// # Safety
/// The string must reference readable UTF-8 storage for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_wall_string_v1(kind: u8, s: WallString) -> bool {
    let Some(s) = (unsafe { s.text() }) else {
        return false;
    };
    match kind {
        0 => {
            let role = s.to_lowercase();
            role.contains("heading") || role.contains("navigation")
        }
        1 => !s.is_empty() && s != "local",
        2 => s.eq_ignore_ascii_case("json"),
        4 => s.trim().split_once("://").is_some_and(|(scheme, _)| {
            scheme.eq_ignore_ascii_case("http") || scheme.eq_ignore_ascii_case("https")
        }),
        5 => !s.trim().is_empty(),
        3 => s.contains("/usr/sbin/screencapture") || s.contains("No local macOS VM provisioned"),
        _ => false,
    }
}
/// # Safety
/// The two inputs must be readable and the output must be writable for capacity bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_wall_note_v1(
    explicit: bool,
    value: WallString,
    title: WallString,
    output: *mut u8,
    capacity: usize,
) -> usize {
    let (Some(value), Some(title)) = (unsafe { value.text() }, unsafe { title.text() }) else {
        return 0;
    };
    let trimmed = value.trim();
    let fallback;
    let text = if note(explicit, trimmed.is_empty()) == 2 {
        fallback = format!("Visual issue pinned on {title}");
        fallback.as_str()
    } else {
        trimmed
    };
    if text.len() > capacity || output.is_null() {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(text.as_ptr(), output, text.len()) }
    text.len()
}

pub fn recovery(active: bool, outage: bool, count: u64, delayed: bool) -> u64 {
    if !active {
        0
    } else if outage && count < 3 && delayed {
        2
    } else {
        1
    }
}
#[repr(C)]
pub struct RecoveryPlan {
    pub action: u8,
    pub delay: u16,
    pub count: u64,
}
#[no_mangle]
pub extern "C" fn faber_wall_recovery_v1(active: bool, outage: bool, count: u64) -> RecoveryPlan {
    let delay = faber_wall_backoff_v1(outage, count);
    let action = recovery(active, outage, count, delay != 0) as u8;
    RecoveryPlan {
        action,
        delay,
        count: if action == 2 { count + 1 } else { count },
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_advance_v1(current: u64, incoming: u64) -> u64 {
    current.max(incoming)
}

#[no_mangle]
pub extern "C" fn faber_wall_plan_v1(p: u8, missing: bool) -> u8 {
    if missing {
        return 0;
    }
    1 | (u8::from(p == 7) << 1)
        | (u8::from(matches!(p, 1 | 4 | 7)) << 2)
        | (u8::from(faber_wall_attach_v1(p)) << 3)
}
#[no_mangle]
pub extern "C" fn faber_wall_edit_present_v1(exists: bool, op: u8) -> bool {
    exists || op == 3
}
#[no_mangle]
pub extern "C" fn faber_wall_export_v1(explicit: bool, json: bool, preferred: bool) -> bool {
    if explicit {
        json
    } else {
        preferred
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_refresh_v1(op: u8, success: bool) -> bool {
    success && matches!(op, 1..=3)
}

/// # Safety
/// Each input flag must be a writable byte indicating whether a pin matches
/// the requested UUID. Output bytes identify retain/update/drop operations.
#[no_mangle]
pub unsafe extern "C" fn faber_wall_edits_v1(op: u8, flags: *mut u8, count: usize) -> bool {
    if count > isize::MAX as usize || flags.is_null() || !(1..=3).contains(&op) {
        return false;
    }
    let mut handled = false;
    for row in unsafe { std::slice::from_raw_parts_mut(flags, count) } {
        *row = faber_wall_pin_v1(op, *row == 1, handled);
        handled |= *row == 1;
    }
    true
}

#[no_mangle]
pub extern "C" fn faber_wall_selection_v1(explicit: bool, valid: bool, fallback: bool) -> u8 {
    if explicit {
        u8::from(valid)
    } else {
        2 * u8::from(fallback)
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_draft_v1(explicit: bool, route: bool) -> u8 {
    u8::from(!explicit) | (u8::from(!route) << 1)
}
#[no_mangle]
pub extern "C" fn faber_wall_flow_v1(ok: bool, shot: bool, error: bool) -> u8 {
    u8::from(ok) | (u8::from(shot) << 1) | (u8::from(!ok && !error) << 2)
}

#[no_mangle]
pub extern "C" fn faber_wall_snapshot_v1(changed: bool, attempted: bool, loaded: bool) -> u8 {
    match (changed, attempted, loaded) {
        (true, false, _) => 1,
        (true, true, false) => 0,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_sync_v1(force: bool, present: bool, changed: bool) -> bool {
    force || present && changed
}
#[no_mangle]
pub extern "C" fn faber_wall_banner_v1(structured: bool, legacy: bool, action: bool) -> u8 {
    if structured {
        1
    } else if legacy {
        2
    } else if action {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_metadata_v1(p: u8, web: bool, mac: bool) -> u8 {
    match p {
        7 if !web => 1,
        1 if !mac => 2,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_wall_launch_v1(explicit: bool, synced: bool, restored: bool) -> u8 {
    if explicit {
        0
    } else if synced || restored {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_base_v1(p: u8, custom: bool, session: bool) -> u8 {
    match (p, custom, session) {
        (7, true, _) => 1,
        (7, _, true) => 2,
        (7, _, _) => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_clamp_v1(index: u64, count: u64) -> u64 {
    index.min(count.saturating_sub(1))
}

#[no_mangle]
pub extern "C" fn faber_wall_commit_v1(current: bool, success: bool, action: bool) -> u8 {
    match (current, success, action) {
        (false, _, _) => 0,
        (_, false, _) => 1,
        (_, _, false) => 2,
        _ => 3,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_clear_error_v1(cleared: bool, remaining: bool, failed: bool) -> bool {
    cleared && !remaining && !failed
}
#[no_mangle]
pub extern "C" fn faber_wall_tap_v1(direct: bool, x: bool, y: bool) -> bool {
    direct && x && y
}

#[no_mangle]
pub extern "C" fn faber_wall_capability_v1(
    platform: u8,
    implemented: bool,
    available: bool,
    empty: bool,
    remote: bool,
) -> u8 {
    if !implemented {
        0
    } else if available {
        1 + u8::from(platform == 6 && empty)
    } else if remote {
        3
    } else if faber_wall_missing_v1(platform, implemented, available, remote) {
        4
    } else {
        5
    }
}

#[no_mangle]
pub extern "C" fn faber_wall_pin_write_v1(bound: bool, same: bool) -> bool {
    !bound || same
}

#[no_mangle]
pub extern "C" fn faber_wall_pin_receipt_v1(saved: bool, matched: bool, draft: bool) -> u8 {
    u8::from(saved && matched) * (1 + u8::from(draft))
}

#[no_mangle]
pub extern "C" fn faber_wall_incoming_v1(current: bool, same: bool, newer: bool) -> bool {
    current && (!same || newer)
}

#[no_mangle]
pub extern "C" fn faber_wall_read_v1(absent: bool, decoded: bool, supported: bool) -> u8 {
    if absent {
        0
    } else if decoded && supported {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_errors_v1(platforms: u64, banner: bool, legacy: bool) -> u64 {
    platforms.max(u64::from(banner || legacy))
}

#[no_mangle]
pub extern "C" fn faber_wall_reservation_v1(p: u8, browser: bool, local: bool, vm: bool) -> u8 {
    match (local, p, browser, vm) {
        (false, _, _, _) => 0,
        (true, 7, false, _) => 1,
        (true, _, _, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_runner_status_v1(
    previous: bool,
    enabled: bool,
    available: bool,
) -> bool {
    previous && (!enabled || available)
}
#[no_mangle]
pub extern "C" fn faber_wall_matches_v1(filtered: bool, same: bool) -> bool {
    !filtered || same
}
#[no_mangle]
pub extern "C" fn faber_wall_clear_frame_v1(
    failed: bool,
    path: bool,
    bytes: u64,
    explicit: bool,
) -> u8 {
    if !failed && !explicit {
        0
    } else if path && bytes > 0 {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_wall_dismiss_v1(
    filtered: bool,
    structured: bool,
    same: bool,
    empty: bool,
    prefix: bool,
) -> bool {
    !filtered || if structured { same } else { empty || prefix }
}
#[no_mangle]
pub extern "C" fn faber_wall_record_v1(message: bool, platform: bool, frame: bool) -> u8 {
    u8::from(message) * (1 + u8::from(platform && frame))
}
#[no_mangle]
pub extern "C" fn faber_wall_history_v1(count: u64) -> u64 {
    count.min(20)
}

#[no_mangle]
pub extern "C" fn faber_wall_begin_action_v1(op: u8, busy: bool, missing: bool) -> bool {
    !busy && (1..=6).contains(&op) && (!missing || op == 4)
}

#[no_mangle]
pub extern "C" fn faber_wall_receipt_v1(
    ok: bool,
    identity: bool,
    capture: bool,
    bytes: u64,
    path: bool,
) -> bool {
    ok && identity && (!capture || (bytes > 0 && path))
}

/// 0 drops a stale callback, 255 reports failure. Successful operations
/// carry their primary mutation and any required persistence or capture.
#[no_mangle]
pub extern "C" fn faber_wall_operation_v1(op: u8, current: bool, valid: bool) -> u8 {
    const PERSIST: u8 = 2;
    const CAPTURE: u8 = 4;
    let primary = match op {
        1 => 1 | PERSIST,
        2 => 8 | PERSIST,
        3 => 16,
        4 => 32,
        5 => 64,
        6 => 128,
        _ => 0,
    };
    match faber_wall_commit_v1(
        current,
        valid && primary != 0,
        faber_wall_refresh_v1(op, valid),
    ) {
        0 => 0,
        2 => primary,
        3 => primary | CAPTURE,
        _ => u8::MAX,
    }
}

#[no_mangle]
pub extern "C" fn faber_wall_session_read_v1(failed: bool, duplicate: bool, prior: bool) -> u8 {
    if failed {
        2 + u8::from(duplicate)
    } else if prior {
        4
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_wall_install_v1(repo: bool, defaults: bool, web: bool, bundle: bool) -> u8 {
    if !repo {
        return 0;
    }
    1 | (u8::from(defaults && web) << 1) | (u8::from(defaults && bundle) << 2)
}

#[no_mangle]
pub extern "C" fn faber_wall_pick_v1(flow: bool, found: bool, has_step: bool) -> u8 {
    if !found {
        0
    } else if flow {
        2 + u8::from(has_step)
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_wall_publish_v1(
    deliberate: bool,
    bound: bool,
    local: bool,
    same: bool,
) -> bool {
    deliberate || (bound == local && faber_wall_pin_write_v1(bound, same))
}
#[no_mangle]
pub extern "C" fn faber_wall_cursor_face_v1(valid: bool, after: bool) -> u8 {
    u8::from(valid) * (1 + u8::from(!after))
}

#[no_mangle]
pub extern "C" fn faber_wall_refresh_reply_v1(
    ticket: bool,
    project: bool,
    host: bool,
    failed: bool,
) -> u8 {
    if !ticket {
        0
    } else if !project || !host {
        1
    } else {
        2 + u8::from(failed)
    }
}

#[no_mangle]
pub extern "C" fn faber_wall_capture_reply_v1(
    project: bool,
    scene: bool,
    runner: bool,
    session: bool,
) -> bool {
    project && scene && runner && session
}

#[no_mangle]
pub extern "C" fn faber_wall_continue_v1(current: bool, cancelled: bool, pending: bool) -> bool {
    current && !cancelled && pending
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
