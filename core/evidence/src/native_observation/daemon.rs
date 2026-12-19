//! Native daemon input validation, preview binding and matrix evidence.
#[no_mangle]
pub extern "C" fn faber_observe_linux_recipe_v1(
    linux: bool,
    device: bool,
    app: bool,
    target: bool,
) -> bool {
    linux && device && app && target
}
#[no_mangle]
pub extern "C" fn faber_observe_linux_inputs_v1(
    command: bool,
    simple: bool,
    sources: bool,
) -> bool {
    command && simple && sources
}
#[no_mangle]
pub extern "C" fn faber_observe_linux_demo_v1(declared: bool, known: bool) -> bool {
    declared && known
}
#[no_mangle]
pub extern "C" fn faber_observe_linux_bound_v1(
    local: bool,
    device: bool,
    instance: bool,
    target: bool,
) -> bool {
    local && device && instance && target
}
#[no_mangle]
pub extern "C" fn faber_observe_linux_evidence_v1(
    project: bool,
    desktop: bool,
    scene: bool,
    theme: bool,
) -> bool {
    project && desktop && scene && theme
}
#[no_mangle]
pub extern "C" fn faber_observe_linux_running_v1(pid: bool, shell: bool, native: bool) -> bool {
    pid && shell && native
}
#[no_mangle]
pub extern "C" fn faber_observe_linux_watch_v1(
    active: bool,
    manifest: bool,
    known: bool,
    matching: bool,
) -> bool {
    active && manifest && known && matching
}
#[no_mangle]
pub extern "C" fn faber_observe_pilot_target_v1(mac: bool, bundle: bool, pairs: bool) -> bool {
    mac && bundle && pairs
}
#[no_mangle]
pub extern "C" fn faber_observe_pilot_config_v1(
    scene: bool,
    name: bool,
    appearance: bool,
    selection: bool,
) -> bool {
    scene && name && appearance && selection
}
#[no_mangle]
pub extern "C" fn faber_observe_pilot_identity_v1(
    helper: bool,
    bundle: bool,
    pid: bool,
    generation: bool,
) -> bool {
    helper && bundle && pid && generation
}
#[no_mangle]
pub extern "C" fn faber_observe_pilot_binary_v1(path: bool, hash: bool) -> bool {
    path && hash
}
#[no_mangle]
pub extern "C" fn faber_observe_pilot_launch_v1(local: bool, vz: bool, bundle: bool) -> bool {
    local && vz && bundle
}
#[no_mangle]
pub extern "C" fn faber_observe_pilot_quit_v1(pid: bool, bundle: bool, matches: bool) -> bool {
    pid && bundle && matches
}
#[no_mangle]
pub extern "C" fn faber_observe_input_linux_v1(
    local: bool,
    instance: bool,
    backend: bool,
    clean: bool,
) -> bool {
    local && instance && backend && clean
}
#[no_mangle]
pub extern "C" fn faber_observe_input_managed_v1(desktop: bool, project: bool, pid: bool) -> bool {
    desktop && project && pid
}
#[no_mangle]
pub extern "C" fn faber_observe_input_remote_v1(matching: bool, foreign: bool) -> bool {
    matching && foreign
}
#[no_mangle]
pub extern "C" fn faber_observe_input_windows_v1(remote: bool, transport: bool) -> bool {
    remote && transport
}
#[no_mangle]
pub extern "C" fn faber_observe_input_owner_v1(machine: bool, pid: bool) -> bool {
    machine && pid
}
#[no_mangle]
pub extern "C" fn faber_observe_sample_geometry_v1(size: bool, scale: bool, source: bool) -> bool {
    size && scale && source
}
#[no_mangle]
pub extern "C" fn faber_observe_sample_stable_v1(
    geometry: bool,
    semantic: bool,
    pixels: bool,
    timely: bool,
) -> bool {
    geometry && semantic && pixels && timely
}
#[no_mangle]
pub extern "C" fn faber_observe_activity_epoch_v1(
    session: bool,
    epoch: bool,
    snapshot: bool,
    platform: bool,
) -> bool {
    session && epoch && snapshot && platform
}
#[no_mangle]
pub extern "C" fn faber_observe_activity_binding_v1(
    unique: bool,
    interactive: bool,
    enabled: bool,
    visible: bool,
) -> bool {
    unique && interactive && enabled && visible
}
#[no_mangle]
pub extern "C" fn faber_observe_activity_hit_v1(
    bounds: bool,
    hit: bool,
    width: bool,
    height: bool,
) -> bool {
    bounds && hit && width && height
}
#[no_mangle]
pub extern "C" fn faber_observe_activity_inside_v1(start: bool, end: bool) -> bool {
    start && end
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_row_v1(
    unique: bool,
    run: bool,
    fixture: bool,
    viewport: bool,
) -> bool {
    unique && run && fixture && viewport
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_version_v1(browser: bool, driver: bool) -> bool {
    browser && driver
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_capture_v1(
    bundle: bool,
    capture: bool,
    fresh: bool,
) -> bool {
    bundle && capture && fresh
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_product_v1(
    product: bool,
    driver: bool,
    canonical: bool,
) -> bool {
    product && driver && canonical
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_target_v1(complete: bool, declared: bool) -> bool {
    complete && declared
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_baseline_v1(exists: bool, passed: bool) -> bool {
    exists && passed
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_attributed_v1(failure: bool, valid: bool) -> bool {
    failure && valid
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_web_origin_v1(scheme: bool, local: bool) -> bool {
    scheme && local
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_route_v1(route: bool, matches: bool) -> bool {
    route && matches
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_ready_v1(visible: bool, marker: bool) -> bool {
    visible && marker
}
#[no_mangle]
pub extern "C" fn faber_observe_input_mac_v1(
    local: bool,
    vz: bool,
    remote: bool,
    runner: bool,
) -> bool {
    if local {
        vz
    } else {
        remote && runner
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_sample_finish_v1(retry: bool, stable: bool, expired: bool) -> bool {
    !retry || stable || expired
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_gap_v1(baseline: bool, empty: bool, valid: bool) -> bool {
    !baseline || empty || !valid
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_result_v1(failure: bool, gap: bool) -> u8 {
    if failure {
        1
    } else if gap {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_exit_v1(
    rejected: bool,
    pending: bool,
    failure: bool,
    gap: bool,
) -> u8 {
    if rejected {
        2
    } else if pending {
        5
    } else if failure {
        1
    } else if gap {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_session_v1(
    missing: bool,
    ambiguous: bool,
    platform: bool,
    desktop: bool,
) -> u8 {
    if missing {
        1
    } else if ambiguous {
        2
    } else if !platform {
        3
    } else if !desktop {
        4
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_settings_v1(
    settings: bool,
    fixture: bool,
    seeded: bool,
    ready: bool,
) -> u8 {
    if settings {
        1
    } else if fixture && (seeded || !ready) {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_matrix_candidate_v1(present: bool, reused: bool) -> bool {
    present && !reused
}

#[no_mangle]
pub extern "C" fn faber_observe_position_v1(x: f64, extent: f64, step: f64, clamp: bool) -> f64 {
    if !x.is_finite() || !extent.is_finite() || extent <= 0. || !step.is_finite() || step <= 0. {
        return -1.;
    }
    if clamp {
        x.min(extent - step).max(0.)
    } else if (0.0..extent).contains(&x) {
        x
    } else {
        -1.
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_duration_v1(ms: u64, timeout: u64) -> bool {
    ms <= timeout.min(30_000)
}
#[no_mangle]
pub extern "C" fn faber_observe_near_v1(dx: f64, dy: f64, dw: f64, dh: f64) -> bool {
    [dx, dy, dw, dh].iter().all(|d| d.abs() <= 2.)
}

fn classify(text: &str, kind: u8) -> u8 {
    match kind {
        0 => {
            (!text.is_empty()
                && !text.contains("..")
                && text
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))) as u8
        }
        1 => match text.to_ascii_lowercase().as_str() {
            "web-safari" | "safari" => 1,
            "web-chrome" | "chrome" => 2,
            "web-firefox" | "firefox" => 3,
            _ => 0,
        },
        2 => matches!(
            text,
            "--design-scene"
                | "--design-fixture-app-name"
                | "--design-fixture-appearance"
                | "--design-fixture-selection"
        ) as u8,
        3 => {
            (!text.is_empty()
                && text.len() <= 256
                && text.trim() == text
                && !text.starts_with('-')
                && !text.chars().any(char::is_control)) as u8
        }
        4 => {
            (!text.starts_with("127.")
                && !matches!(
                    text,
                    "" | "local" | "localhost" | "::1" | "[::1]" | "0.0.0.0"
                )) as u8
        }
        5 => matches!(text, "localhost" | "127.0.0.1" | "[::1]") as u8,
        _ => 0,
    }
}
/// # Safety
/// Text must be NUL terminated for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_observe_classify_v1(text: *const std::ffi::c_char, kind: u8) -> u8 {
    if text.is_null() {
        return 0;
    }
    unsafe { std::ffi::CStr::from_ptr(text) }
        .to_str()
        .map(|s| classify(s, kind))
        .unwrap_or(0)
}
#[repr(C)]
pub struct Cell {
    gap: bool,
    outcome: u8,
    attributed: bool,
}
#[no_mangle]
pub extern "C" fn faber_observe_cell_v1(
    baseline: bool,
    empty: bool,
    valid: bool,
    failure: bool,
) -> Cell {
    let gap = faber_observe_matrix_gap_v1(baseline, empty, valid);
    let outcome = faber_observe_matrix_result_v1(failure, gap);
    Cell {
        gap,
        outcome,
        attributed: faber_observe_matrix_attributed_v1(outcome == 1, baseline),
    }
}
#[test]
fn stale_input_and_matrix_gaps() {
    assert!(!faber_observe_activity_binding_v1(true, true, false, true));
    assert!(!faber_observe_activity_epoch_v1(true, true, false, true));
    assert_eq!(faber_observe_position_v1(6., 6., 0.5, true), 5.5);
    assert_eq!(faber_observe_position_v1(6., 6., 0.5, false), -1.);
    assert!(!faber_observe_near_v1(2., 0., 0., -2.5));
    assert_eq!(classify("id..001", 0), 0);
    assert_eq!(classify("web-firefox", 1), 3);
    let cell = faber_observe_cell_v1(false, false, false, true);
    assert!(cell.gap && !cell.attributed);
    assert_eq!(cell.outcome, 1);
    assert_eq!(faber_observe_matrix_exit_v1(false, true, true, true), 5);
}
