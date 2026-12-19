//! Observation decisions consume a consistent snapshot. Native drivers own
//! the OS process, image decoder, accessibility API and transport handles.
pub mod daemon;
pub mod media;

#[no_mangle]
pub extern "C" fn faber_observe_ax_keep_v1(within: bool, filter: bool, interact: bool) -> bool {
    within && (!filter || interact)
}
#[no_mangle]
pub extern "C" fn faber_observe_ax_continue_v1(budget: bool, old: bool, equal: bool) -> bool {
    budget && old && equal
}
#[no_mangle]
pub extern "C" fn faber_observe_guest_launch_v1(local: bool, handle: bool) -> bool {
    local && handle
}
#[no_mangle]
pub extern "C" fn faber_observe_guest_rollback_v1(registered: bool, stopped: bool) -> bool {
    registered && !stopped
}
#[no_mangle]
pub extern "C" fn faber_observe_rgba_frame_v1(
    valid: bool,
    dimensions: bool,
    fresh: bool,
    complete: bool,
) -> u8 {
    if !valid {
        1
    } else if !dimensions || !fresh {
        2
    } else if complete {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_compressed_frame_v1(
    header: bool,
    oversize: bool,
    complete: bool,
) -> u8 {
    if !header && oversize {
        1
    } else if header && complete {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_wda_url_v1(
    http: bool,
    local: bool,
    clean: bool,
    port: bool,
) -> bool {
    http && local && clean && port
}
#[no_mangle]
pub extern "C" fn faber_observe_wda_ready_v1(ready: bool, version: bool) -> bool {
    ready && version
}
#[no_mangle]
pub extern "C" fn faber_observe_fold_valid_v1(
    viewport: bool,
    ordered: bool,
    size: bool,
    scale: bool,
) -> bool {
    viewport && ordered && size && scale
}
#[no_mangle]
pub extern "C" fn faber_observe_tree_available_v1(
    populated: bool,
    visible: bool,
    children: bool,
) -> bool {
    populated && (visible || children)
}
#[no_mangle]
pub extern "C" fn faber_observe_identity_required_v1(
    mac: bool,
    observe: bool,
    remote: bool,
    enforce: bool,
) -> bool {
    mac && observe && (!remote || enforce)
}
#[no_mangle]
pub extern "C" fn faber_observe_identity_pid_v1(
    multiple: bool,
    valid: bool,
    exact: bool,
    reused: bool,
) -> u8 {
    match (multiple, valid, exact, reused) {
        (true, ..) => 1,
        (_, false, ..) => 2,
        (_, _, false, _) => 1,
        (_, _, _, true) => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_foreground_v1(front: bool, owner: bool, known: bool) -> bool {
    front && owner && known
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_sheet_v1(required: bool, active: bool, owner: bool) -> bool {
    !required || (active && owner)
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_selection_v1(
    unknown: bool,
    covered: bool,
    exact: bool,
) -> u8 {
    if unknown || !covered {
        0
    } else if exact {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_verdict_v1(missing: bool, failure: bool) -> u8 {
    if missing {
        0
    } else if failure {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_frame_v1(stable: bool, unstable: bool) -> bool {
    stable && !unstable
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_marker_v1(route: bool, fixture: bool, value: bool) -> u8 {
    if !value {
        0
    } else if route {
        1
    } else if fixture {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_save_v1(studio: bool, created: bool, url: bool) -> u8 {
    if studio {
        0
    } else if created && !url {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_valid_v1(success: bool, bytes: bool) -> bool {
    success && bytes
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_origin_v1(web: bool, http: bool, https: bool) -> bool {
    web && (http || https)
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_occlusion_v1(
    occluded: bool,
    explicit: bool,
    verified: bool,
    clear: bool,
) -> u8 {
    if occluded {
        1
    } else if !explicit {
        2
    } else if verified && clear {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_snapshot_v1(unique: bool, present: bool) -> bool {
    unique && present
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_window_v1(owner: bool, title: bool) -> bool {
    owner && title
}
#[no_mangle]
pub extern "C" fn faber_observe_desktop_mac_v1(host: bool, local: bool) -> bool {
    !(host || local)
}
#[no_mangle]
pub extern "C" fn faber_observe_video_live_v1(
    harmony: bool,
    sampled: bool,
    enabled: bool,
    fallback: bool,
) -> bool {
    !harmony || (!sampled && enabled && !fallback)
}
#[no_mangle]
pub extern "C" fn faber_observe_video_recovery_v1(
    android: bool,
    existing: bool,
    harmony: bool,
) -> u8 {
    if android && existing {
        1
    } else if harmony {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_video_wait_v1(frame: bool, finished: bool) -> u8 {
    if finished {
        0
    } else if frame {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_device_bound_v1(
    local: bool,
    valid: bool,
    matching: bool,
    named: bool,
) -> bool {
    local && valid && matching && named
}
#[no_mangle]
pub extern "C" fn faber_observe_avd_verified_v1(matches: bool, booted: bool) -> bool {
    matches && booted
}
#[no_mangle]
pub extern "C" fn faber_observe_scene_enforce_v1(primary: bool, mode: bool) -> bool {
    primary || mode
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_count_v1(platform: bool, route: bool, theme: bool) -> bool {
    platform && route && theme
}

fn role(text: &str) -> bool {
    let clean: String = text
        .to_lowercase()
        .chars()
        .filter(|c| c.is_alphabetic())
        .collect();
    matches!(
        clean.strip_prefix("ax").unwrap_or(&clean),
        "checkbox" | "switch" | "togglebutton" | "toggle" | "radiobutton"
    )
}
/// # Safety
/// The text pointer must be NUL terminated.
#[no_mangle]
pub unsafe extern "C" fn faber_observe_text_v1(data: *const std::ffi::c_char, kind: u8) -> u8 {
    if data.is_null() {
        return 0;
    }
    let Ok(text) = (unsafe { std::ffi::CStr::from_ptr(data) }).to_str() else {
        return 0;
    };
    match kind {
        0 => role(text) as u8,
        1 => faber_observe_scene_marker_v1(
            matches!(text, "faber.route" | "route.observed"),
            matches!(text, "faber.fixture" | "export.subtitle"),
            true,
        ),
        2 => matches!(
            text.trim().to_ascii_lowercase().as_str(),
            "1" | "true" | "yes" | "required"
        ) as u8,
        3 => matches!(
            text.trim().to_ascii_lowercase().as_str(),
            "mandatory" | "required" | "strict"
        ) as u8,
        4 => (text.len() == 64 && text.bytes().all(|b| b.is_ascii_hexdigit())) as u8,
        5 => faber_observe_capture_origin_v1(
            true,
            text.starts_with("http://"),
            text.starts_with("https://"),
        ) as u8,
        _ => 0,
    }
}
#[test]
fn toggle_roles() {
    assert!(role("AXCheckBox"));
    assert!(role("toggle-button"));
    assert!(!role("toggle-row"));
}

#[no_mangle]
pub extern "C" fn faber_observe_ax_path_v1(reachable: bool, matching: bool, parent: bool) -> u8 {
    if !reachable || !matching {
        0
    } else if parent {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_ax_step_v1(root: bool, parent: bool, included: bool) -> u8 {
    if !included {
        0
    } else if root {
        1
    } else if parent {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_ax_toggle_v1(known: bool, toggle: bool) -> u8 {
    if known {
        1
    } else if toggle {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_selection_item_v1(
    found: bool,
    duplicate: bool,
    checked: bool,
    off_state: bool,
) -> u8 {
    if !found || duplicate {
        0
    } else if checked {
        1
    } else if off_state {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_cell_v1(allowed: bool, themes: bool, capacity: bool) -> u8 {
    if !allowed {
        0
    } else if themes && capacity {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_status_v1(valid: bool, visual: bool, failed: bool) -> bool {
    valid && (!visual || !failed)
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_target_v1(all: bool, matched: bool) -> u8 {
    if all {
        1
    } else if matched {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_capture_session_v1(save: bool, created: bool, url: bool) -> u8 {
    if !save {
        0
    } else if !created {
        1
    } else if url {
        2
    } else {
        0
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct CaptureCell {
    route: usize,
    theme: usize,
}

/// # Safety
/// The route flags and output cells are disjoint, readable and writable,
/// respectively, for the supplied element counts.
#[no_mangle]
pub unsafe extern "C" fn faber_observe_plan_v1(
    flags: *const u8,
    routes: usize,
    themes: usize,
    out: *mut CaptureCell,
    capacity: usize,
) -> isize {
    if routes == 0 {
        return 0;
    }
    if flags.is_null()
        || routes > isize::MAX as usize
        || capacity > isize::MAX as usize / std::mem::size_of::<CaptureCell>()
    {
        return -1;
    }
    let flags = unsafe { std::slice::from_raw_parts(flags, routes) };
    let mut cursor = 0usize;
    for (route, flag) in flags.iter().enumerate() {
        match faber_observe_capture_cell_v1(*flag != 0, themes != 0, capacity - cursor >= themes) {
            0 => continue,
            1 if !out.is_null() => {}
            _ => return -1,
        }
        for theme in 0..themes {
            unsafe {
                out.add(cursor).write(CaptureCell { route, theme });
            }
            cursor += 1;
        }
    }
    cursor as isize
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct AXLink {
    parent: usize,
    matching: bool,
}
/// # Safety
/// Each entry represents an authenticated identity comparison. Parent indices
/// are one-based. A missing or out-of-range entry cannot authenticate.
#[no_mangle]
pub unsafe extern "C" fn faber_observe_path_v1(
    entries: *const AXLink,
    count: usize,
    mut cursor: usize,
) -> bool {
    if entries.is_null() || count > isize::MAX as usize / std::mem::size_of::<AXLink>() {
        return false;
    }
    let entries = unsafe { std::slice::from_raw_parts(entries, count) };
    for remaining in (1..=count).rev() {
        let link = entries.get(cursor.wrapping_sub(1));
        let reachable = faber_observe_ax_continue_v1(remaining > 0, link.is_some(), cursor != 0);
        let Some(l) = link else {
            return false;
        };
        match faber_observe_ax_path_v1(reachable, l.matching, l.parent != 0) {
            1 => return true,
            2 => cursor = l.parent,
            _ => return false,
        }
    }
    false
}
#[test]
fn cycles_and_missing_parents_fail_closed() {
    let mut entries = [
        AXLink {
            parent: 2,
            matching: true,
        },
        AXLink {
            parent: 1,
            matching: true,
        },
    ];
    assert!(!unsafe { faber_observe_path_v1(entries.as_ptr(), 2, 1) });
    entries[1].parent = 3;
    assert!(!unsafe { faber_observe_path_v1(entries.as_ptr(), 2, 1) });
    entries[1].parent = 0;
    assert!(unsafe { faber_observe_path_v1(entries.as_ptr(), 2, 1) });
    entries[1].matching = false;
    assert!(!unsafe { faber_observe_path_v1(entries.as_ptr(), 2, 1) });
}
#[test]
fn planned_route_order() {
    let flags = [0, 1, 0, 1];
    let mut out = [CaptureCell::default(); 4];
    assert_eq!(
        unsafe { faber_observe_plan_v1(flags.as_ptr(), 4, 2, out.as_mut_ptr(), 4) },
        4
    );
    assert_eq!(
        out.map(|c| (c.route, c.theme)),
        [(1, 0), (1, 1), (3, 0), (3, 1)]
    );
    assert_eq!(
        unsafe { faber_observe_plan_v1(flags.as_ptr(), 4, 2, out.as_mut_ptr(), 3) },
        -1
    );
}
