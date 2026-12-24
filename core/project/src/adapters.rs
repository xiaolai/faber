//! Shared live platform adapter transitions.
#[no_mangle]
pub extern "C" fn faber_adapter_probe_status_v1(probe: bool, fast: bool, remote: bool) -> u8 {
    if !probe {
        0
    } else {
        2 - u8::from(fast && remote)
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_profile_status_v1(
    enabled: bool,
    ssh: bool,
    host: bool,
    probe: bool,
) -> u8 {
    if enabled && (!ssh || host) {
        1 + u8::from(probe)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_profile_config_v1(
    declared: bool,
    ssh: bool,
    enabled: bool,
) -> bool {
    declared || (!ssh && enabled)
}
#[no_mangle]
pub extern "C" fn faber_adapter_session_match_v1(
    platform: bool,
    identity: bool,
    host: bool,
    device: bool,
) -> bool {
    platform && identity && host && device
}
#[no_mangle]
pub extern "C" fn faber_adapter_registration_v1(
    platform: bool,
    identity: bool,
    duplicate: bool,
) -> u8 {
    if platform && identity {
        2 - u8::from(duplicate)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_stop_lane_v1(owned: bool, explicit: bool) -> u8 {
    match (owned, explicit) {
        (false, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_stop_result_v1(owner: bool, ok: bool, studio: bool) -> u8 {
    if owner {
        2 + 2 * u8::from(ok) - u8::from(studio)
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_stop_target_v1(
    shared: bool,
    identified: bool,
    permitted: bool,
) -> bool {
    !shared && identified && permitted
}
#[no_mangle]
pub extern "C" fn faber_adapter_manage_windows_v1(
    windows: bool,
    remote: bool,
    owner: bool,
) -> bool {
    windows && !remote && owner
}
#[no_mangle]
pub extern "C" fn faber_adapter_source_choice_v1(
    bound: bool,
    matches: bool,
    saved: bool,
    exists: bool,
) -> u8 {
    match (bound, matches, saved && exists) {
        (true, true, _) => 1,
        (true, false, _) => 0,
        (_, _, true) => 2,
        _ => 3,
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_connected_device_v1(
    specified: bool,
    present: bool,
    emulator: bool,
    physical: bool,
) -> u8 {
    if specified {
        present as u8
    } else if emulator {
        2
    } else if physical {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_device_inventory_v1(success: bool, header: bool) -> bool {
    success && header
}
#[no_mangle]
pub extern "C" fn faber_adapter_simulator_rank_v1(family: bool, booted: bool) -> u8 {
    2 * family as u8 + booted as u8
}
#[no_mangle]
pub extern "C" fn faber_adapter_simulator_start_v1(
    specified: bool,
    known: bool,
    ready: bool,
) -> u8 {
    if known {
        2 - ready as u8
    } else {
        3 * specified as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_mac_target_v1(remote: bool, permitted: bool) -> u8 {
    if remote {
        1
    } else {
        2 * permitted as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_start_v1(
    provisioned: bool,
    running: bool,
    allow_create: bool,
) -> u8 {
    if provisioned {
        2 - running as u8
    } else {
        2 * allow_create as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_ack_v1(success: bool, already: bool) -> bool {
    success || already
}
#[no_mangle]
pub extern "C" fn faber_adapter_preview_engine_v1(
    blank: bool,
    chromium: bool,
    webkit: bool,
    branded: bool,
) -> u8 {
    if branded {
        4
    } else if blank {
        1
    } else if chromium {
        2
    } else {
        3 * webkit as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_mobile_start_v1(
    specified: bool,
    managed: bool,
    present: bool,
    emulator: bool,
) -> u8 {
    if managed {
        3
    } else if specified {
        present as u8
    } else {
        2 * emulator as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_boot_capability_v1(
    tool: bool,
    emulator: bool,
    headless: bool,
) -> u8 {
    if emulator && !headless {
        1
    } else if !tool {
        0
    } else {
        2 + emulator as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_identity_v1(
    emulator: bool,
    bound: bool,
    matches: bool,
) -> bool {
    !emulator || !bound || matches
}
#[no_mangle]
pub extern "C" fn faber_adapter_daemon_stop_v1(
    local: bool,
    persistent: bool,
    stored: bool,
    alive: bool,
) -> u8 {
    if local && persistent && stored {
        1 + alive as u8
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_daemon_confirm_v1(ack: bool, retired: bool) -> bool {
    ack && retired
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_ax_tier_v1(
    identifier: bool,
    name: bool,
    partial_id: bool,
    partial_name: bool,
) -> u8 {
    if identifier {
        4
    } else if name {
        3
    } else if partial_id {
        2
    } else {
        partial_name as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_input_path_v1(
    targeted: bool,
    typing: bool,
    direct: bool,
    coordinates: bool,
) -> u8 {
    if !targeted || direct || coordinates {
        0
    } else {
        1 + typing as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_log_header_v1(prefix: bool, ios: bool, dashes: bool) -> bool {
    prefix || (ios && dashes)
}
#[no_mangle]
pub extern "C" fn faber_adapter_linux_preview_v1(scene: bool, theme: bool, viewport: bool) -> bool {
    scene && theme && viewport
}
#[no_mangle]
pub extern "C" fn faber_adapter_linux_shell_v1(native: bool, gnome: bool) -> u8 {
    if native {
        2 - gnome as u8
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_linux_identity_v1(
    desktop: bool,
    toolkit: bool,
    process: bool,
    shell: bool,
) -> bool {
    desktop && toolkit && process && shell
}
#[no_mangle]
pub extern "C" fn faber_adapter_linux_matches_v1(
    project: bool,
    scene: bool,
    theme: bool,
    size: bool,
) -> bool {
    project && scene && theme && size
}
#[no_mangle]
pub extern "C" fn faber_adapter_flow_evidence_v1(verify: bool, visual: bool, ax: bool) -> u8 {
    u8::from(verify || visual) + 2 * ax as u8
}

// Platform codes match ProjectTargetPolicy. Capability mask, low bit first:
// points, checkpointable, direct tap, direct type, native installation.
#[no_mangle]
pub extern "C" fn faber_adapter_live_tier_v1(tag: u8) -> u16 {
    [0, 2, 1, 1, 3, 1, 3, 1]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_order_v1(tag: u8) -> u16 {
    [0, 7, 2, 3, 6, 1, 5, 4]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_backend_v1(tag: u8) -> u16 {
    [0, 1, 0, 0, 3, 2, 0, 0]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_family_v1(tag: u8) -> u16 {
    [0, 1, 2, 2, 1, 1, 2, 3]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_capabilities_v1(tag: u8) -> u16 {
    [0, 17, 17, 16, 12, 19, 24, 13]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_width_v1(tag: u8) -> u16 {
    [0, 1920, 390, 1024, 390, 841, 673, 0]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_height_v1(tag: u8) -> u16 {
    [0, 1080, 844, 1366, 844, 841, 841, 0]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_android_v1(tag: u8) -> u16 {
    [0, 0, 1, 0, 1, 3, 2, 0]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_panes_v1(tag: u8) -> u16 {
    [0, 2, 1, 2, 1, 2, 2, 0]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_ax_bonus_v1(visible: bool, enabled: bool, depth: u64) -> u8 {
    if !visible {
        0
    } else {
        1 + 20 * enabled as u8 + depth.min(15) as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_live_ax_score_v1(
    identifier: bool,
    name: bool,
    partial_id: bool,
    partial_name: bool,
    visible: bool,
    enabled: bool,
    depth: u64,
) -> u16 {
    let tier = faber_adapter_live_ax_tier_v1(identifier, name, partial_id, partial_name);
    let bonus = faber_adapter_live_ax_bonus_v1(visible, enabled, depth);
    if tier == 0 || bonus == 0 {
        0
    } else {
        100 * u16::from(tier) + u16::from(bonus)
    }
}

#[no_mangle]
pub extern "C" fn faber_adapter_label_v1(tag: u8, field: u8) -> *const std::ffi::c_char {
    let name = match (field, tag) {
        (0, 1) => c"macos",
        (0, 2) => c"ios",
        (0, 3) => c"android",
        (0, 4) => c"windows",
        (0, 5) => c"linux",
        (0, 6) => c"harmony",
        (0, 7) => c"web",
        (1, 1) => c"desktop",
        (1, 2) => c"phone",
        (1, 3) => c"tablet",
        (1, 4) => c"folded",
        (1, 5) => c"unfolded",
        (1, 6) => c"half-open",
        (2, 3) => c"KEYCODE_BACK",
        (2, 4) => c"BrowserBack",
        (2, 5) => c"XF86Back",
        (2, 6) => c"Back",
        (2, 1 | 2 | 7) => c"back",
        (3, 2) => c"ios-root",
        (3, 3) => c"android-root",
        (3, 5) => c"linux-desktop",
        (4, 1) => c"faber target provision macos",
        (4, 2) => c"xcode-select --install",
        (4, 3) => c"faber target provision android",
        (4, 4) => c"faber target provision windows",
        (4, 5) => c"faber target provision linux",
        (4, 6) => c"faber target provision harmony",
        (4, 7) => c"npm i -D playwright",
        (5, 2) => c"Filtering the log data using ",
        (6, 2) => c"Skipping info and debug messages",
        (7, 2) => c"Timestamp ",
        (8, 2) => c"Timestamp\t",
        (9, 2) => c"Log      - ",
        (10, 2) => c"Activity - ",
        (5, 3) => c"--------- beginning of ",
        (6, 3) => c"--------- switch to ",
        (11, 1) => c"tart",
        (11, 2) => c"lima",
        (11, 3) => c"qemu-hvf",
        (12, 1) => c"desktop",
        (12, 2) => c"mobile",
        (12, 3) => c"web",
        (13, 0) => c"sway",
        (13, 1) => c"gnome-shell",
        (13, 2) => c"plasma",
        (14, 0) => c"build",
        (14, 1) => c"build-dev",
        _ => return std::ptr::null(),
    };
    name.as_ptr()
}

fn live_tag(kind: u8, s: &str) -> u8 {
    let normalized = s.trim().to_ascii_lowercase();
    match kind {
        0 => match normalized.as_str() {
            "macos" => 1,
            "ios" | "ipados" => 2,
            "android" => 3,
            "windows" | "win" | "win11" | "windows11" => 4,
            "linux" => 5,
            "harmony" | "harmonyos" | "harmony-os" | "openharmony" => 6,
            "web" => 7,
            _ => 0,
        },
        1 => match normalized.replace('_', "-").as_str() {
            "desktop" => 1,
            "phone" => 2,
            "tablet" => 3,
            "closed" | "folded" => 4,
            "unfolded" | "open" | "flat" => 5,
            "half-open" | "halfopen" | "tent" | "tabletop" => 6,
            _ => 0,
        },
        2 => match normalized.replace('_', "-").as_str() {
            "closed" | "folded" => 4,
            "opened" | "open" | "flat" | "unfolded" => 5,
            "half-opened" | "half-open" | "tent" | "tabletop" => 6,
            _ => 0,
        },
        3 => crate::live::assertion_key(&normalized),
        4 => match normalized.as_str() {
            "visible" => 1,
            "enabled" => 2,
            "name" | "title" | "text" => 3,
            "controltype" | "role" => 4,
            _ => 0,
        },
        _ => 0,
    }
}
/// # Safety
/// The caller retains the bytes in value for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_adapter_tag_v1(kind: u8, value: crate::wall::WallString) -> u8 {
    unsafe { value.text() }.map_or(0, |s| live_tag(kind, s))
}

#[no_mangle]
pub extern "C" fn faber_adapter_daemon_reservation_v1(
    formal: bool,
    remote: bool,
    desktop: bool,
) -> u8 {
    if formal {
        3
    } else if remote {
        2
    } else {
        desktop as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_checkpoint_peer_v1(
    same: bool,
    named: bool,
    windows: bool,
    host: bool,
) -> bool {
    !same && (named || (windows && host))
}
#[no_mangle]
pub extern "C" fn faber_adapter_isolated_guest_v1(
    local: bool,
    opted: bool,
    matching: bool,
) -> bool {
    local && !opted && matching
}
#[no_mangle]
pub extern "C" fn faber_adapter_shutdown_lane_v1(
    mobile: bool,
    windows: bool,
    suspended: bool,
    web: bool,
) -> u8 {
    if mobile {
        1
    } else if windows {
        3 - suspended as u8
    } else {
        4 * web as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_shutdown_v1(remote: bool, managed: bool, shared: bool) -> u8 {
    if remote {
        1
    } else if !managed {
        0
    } else {
        3 - shared as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_baseline_v1(contrast: bool, scale: bool, locale: bool) -> bool {
    contrast && scale && locale
}
#[no_mangle]
pub extern "C" fn faber_adapter_target_lane_v1(
    linux: bool,
    web: bool,
    valid: bool,
    route: bool,
) -> u8 {
    if !valid {
        0
    } else if linux {
        1
    } else if web {
        2
    } else {
        4 - route as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_guest_match_v1(
    present: bool,
    matching: bool,
    suspended: bool,
) -> bool {
    present && matching && !suspended
}
#[no_mangle]
pub extern "C" fn faber_adapter_restore_driver_v1(
    driver: bool,
    bundle: bool,
    browser: bool,
    revision: bool,
) -> bool {
    driver && bundle && browser && revision
}
#[no_mangle]
pub extern "C" fn faber_adapter_effect_proof_v1(
    changed: bool,
    matched: bool,
    gradable: bool,
    consistent: bool,
) -> bool {
    changed && matched && gradable && consistent
}
#[no_mangle]
pub extern "C" fn faber_adapter_effect_change_v1(
    route: bool,
    focus: bool,
    inputs: bool,
    nodes: bool,
) -> bool {
    route || focus || inputs || nodes
}
#[no_mangle]
pub extern "C" fn faber_adapter_preview_reply_v1(
    closed: bool,
    engine: bool,
    version: bool,
    geometry: bool,
) -> u8 {
    if closed {
        1
    } else {
        2 * u8::from(engine && version && geometry)
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_preview_delta_v1(same: bool, changed: bool, warning: bool) -> u8 {
    if same {
        1 + changed as u8 + 2 * warning as u8
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_driver_owner_v1(verified: bool, exists: bool, same: bool) -> u8 {
    if !verified {
        0
    } else if !exists {
        1
    } else {
        2 * same as u8
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_matrix_ready_v1(
    stable: bool,
    gradable: bool,
    identity: bool,
    route: bool,
) -> bool {
    stable && gradable && identity && route
}
#[no_mangle]
pub extern "C" fn faber_adapter_bridge_geometry_v1(
    width: bool,
    height: bool,
    positive: bool,
    scale: bool,
) -> u8 {
    if width && height && positive {
        2
    } else {
        u8::from(!width && !height && scale)
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_driver_context_v1(
    known: bool,
    matching: bool,
    observed: bool,
    ready: bool,
) -> bool {
    known && matching && observed && ready
}

/// Grace polls, forced-stop polls, poll milliseconds, binding TTL seconds,
/// maximum DOM depth and allowed raster rounding error.
#[no_mangle]
pub extern "C" fn faber_adapter_driver_limit_v1(tag: u8) -> u16 {
    [0, 50, 10, 100, 30, 128, 1, 0]
        .get(tag as usize)
        .copied()
        .unwrap_or(0)
}

#[no_mangle]
pub extern "C" fn faber_adapter_driver_scale_v1(width: f64, height: f64, px: u64, py: u64) -> f64 {
    let scale = px as f64 / width;
    if !scale.is_finite()
        || scale <= 0.0
        || !height.is_finite()
        || height <= 0.0
        || py == 0
        || (scale * height - py as f64).abs() > f64::from(faber_adapter_driver_limit_v1(6))
    {
        0.0
    } else {
        scale
    }
}

#[no_mangle]
pub extern "C" fn faber_adapter_manifest_match_v1(
    root: bool,
    saved: bool,
    exact: bool,
    standard: bool,
) -> bool {
    root && if saved { exact } else { standard }
}
#[no_mangle]
pub extern "C" fn faber_adapter_manifest_bind_v1(provided: bool, direct: bool, same: bool) -> u8 {
    if !provided {
        0
    } else if direct {
        1
    } else {
        2 * u8::from(!same)
    }
}
#[no_mangle]
pub extern "C" fn faber_adapter_effect_status_v1(ok: bool, studio: bool) -> u8 {
    1 + 2 * ok as u8 - studio as u8
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn platform_and_posture_round_trip() {
        for (kind, last) in [(0, 7), (1, 6)] {
            for tag in 1..=last {
                let label = faber_adapter_label_v1(tag, kind);
                assert!(!label.is_null());
                // SAFETY: the labels above are static NUL-terminated strings.
                let name = unsafe { std::ffi::CStr::from_ptr(label) }.to_str().unwrap();
                assert_eq!(live_tag(kind, name), tag);
            }
        }
        assert_eq!(live_tag(0, " Windows11 "), 4);
        assert_eq!(live_tag(2, "half_opened"), 6);
        assert_eq!(live_tag(3, "visual.grade"), 12);
        assert_eq!(live_tag(4, "role"), 4);
        assert_eq!(live_tag(2, "desktop"), 0);
    }
    #[test]
    fn ax_visibility_precedes_matching_and_depth_cannot_override_tier() {
        let score = faber_adapter_live_ax_score_v1;
        assert_eq!(score(true, true, true, true, false, true, 55), 0);
        assert!(
            score(false, true, false, true, true, false, 0)
                > score(false, false, true, false, true, true, u64::MAX)
        );
        assert_eq!(score(false, false, false, false, true, true, 1), 0);
    }
    #[test]
    fn custom_manifest_is_not_a_directory_default() {
        assert!(!faber_adapter_manifest_match_v1(true, false, false, false));
        assert!(!faber_adapter_manifest_match_v1(true, true, false, true));
        assert!(faber_adapter_manifest_match_v1(true, true, true, false));
        assert!(faber_adapter_manifest_match_v1(true, false, false, true));
    }
}
