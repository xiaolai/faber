//! Direct preview gestures, application RPC selection and Linux source observation.
#[no_mangle]
pub extern "C" fn faber_native_guest_v1(
    session: bool,
    active: bool,
    identity: bool,
    device: bool,
    host: bool,
    mode: bool,
) -> bool {
    session && active && identity && device && !host && !mode
}
pub fn gesture(op: u8, valid: bool, mobile: bool, harmony: bool, moved: bool) -> u8 {
    match op {
        _ if !valid => 0,
        2 if !mobile => 2,
        2 if !moved => 0,
        4 if harmony => 0,
        1..=5 => 1,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_linux_stamp_v1(baseline: bool, same: bool, pending: bool) -> u8 {
    if !baseline || same {
        0
    } else if pending {
        2
    } else {
        1
    }
}
pub fn source(
    link: bool,
    directory: bool,
    excluded: bool,
    file: bool,
    test: bool,
    allowed: bool,
) -> u8 {
    if link {
        0
    } else if directory {
        u8::from(!excluded)
    } else if file && !test && allowed {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_route_observed_v1(
    clean: bool,
    gradable: bool,
    present: bool,
    matches: bool,
) -> u8 {
    if !(clean && gradable && present) {
        3
    } else {
        u8::from(!matches)
    }
}
#[no_mangle]
pub extern "C" fn faber_route_request_v1(
    explicit: bool,
    launch: bool,
    home: bool,
    single: bool,
) -> u8 {
    if explicit {
        1
    } else if !launch {
        0
    } else if home {
        2
    } else if single {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_build_hook_v1(
    build: bool,
    relative: bool,
    inside: bool,
    directory: bool,
    executable: bool,
    timed: bool,
) -> u8 {
    if !build {
        1
    } else if !relative || !inside || !directory {
        2
    } else if !executable || !timed {
        3
    } else {
        0
    }
}
#[repr(C)]
pub struct Motion {
    pub op: u8,
    pub platform: u8,
    pub selector: bool,
    pub has_text: bool,
    pub has_key: bool,
    pub duration: u64,
    pub width: i64,
    pub height: i64,
    pub scale: f64,
    pub x: f64,
    pub y: f64,
    pub ex: f64,
    pub ey: f64,
}
#[repr(C)]
#[derive(Default)]
pub struct Dispatch {
    pub status: u8,
    pub op: u8,
    pub duration: u64,
    pub x: f64,
    pub y: f64,
    pub ex: f64,
    pub ey: f64,
}
#[no_mangle]
pub extern "C" fn faber_native_motion_v1(m: Motion) -> Dispatch {
    let mut result = Dispatch::default();
    if m.selector
        || !(1..=6).contains(&m.platform)
        || m.width <= 0
        || m.height <= 0
        || !m.scale.is_finite()
        || m.scale <= 0.
    {
        return result;
    }
    let w = m.width as f64;
    let h = m.height as f64;
    let valid = match m.op {
        1 | 2 => {
            (0.0..=1.).contains(&m.x)
                && (0.0..=1.).contains(&m.y)
                && (m.op != 2 || (m.ex.is_finite() && m.ey.is_finite()))
        }
        3 => {
            (0.0..w).contains(&m.x)
                && (0.0..w).contains(&m.ex)
                && (0.0..h).contains(&m.y)
                && (0.0..h).contains(&m.ey)
                && m.duration <= 30000
        }
        4 => m.has_text && m.x.is_nan() && m.y.is_nan(),
        5 => m.has_key,
        _ => false,
    };
    let scale = |x: f64, y: f64| {
        if matches!(m.op, 1 | 2) {
            ((x * w).min(w - 1.), (y * h).min(h - 1.))
        } else {
            (x.min(w - 1.), y.min(h - 1.))
        }
    };
    let (x, y) = scale(m.x, m.y);
    let (ex, ey) = if m.op == 2 {
        ((x - m.ex).clamp(0., w - 1.), (y - m.ey).clamp(0., h - 1.))
    } else {
        scale(m.ex, m.ey)
    };
    result.status = gesture(
        m.op,
        valid,
        matches!(m.platform, 2 | 3 | 6),
        m.platform == 6,
        x != ex || y != ey,
    );
    if result.status != 1 {
        return result;
    }
    result.op = if m.op == 2 { 3 } else { m.op };
    result.duration = if m.op == 2 { 250 } else { m.duration };
    if m.op <= 3 {
        result.x = x / m.scale;
        result.y = y / m.scale;
        result.ex = ex / m.scale;
        result.ey = ey / m.scale;
        if ![result.x, result.y, result.ex, result.ey]
            .iter()
            .all(|v| v.is_finite())
        {
            return Dispatch::default();
        }
    }
    result
}

/// # Safety
/// Name must point at a valid buffer of len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_linux_source_v1(
    data: *const u8,
    len: usize,
    link: bool,
    directory: bool,
    file: bool,
) -> u8 {
    if data.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Ok(name) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(data, len) }) else {
        return 0;
    };
    let skip = matches!(name, "build" | "testdata" | "node_modules" | "vendor");
    let allowed = matches!(
        name,
        "go.mod" | "go.sum" | "version.json" | "Makefile" | "CMakeLists.txt"
    ) || matches!(name.rsplit_once('.'), Some((_, "go" | "cpp" | "h" | "qml")));
    source(
        link,
        directory,
        skip,
        file,
        name.ends_with("_test.go"),
        allowed,
    )
}
#[no_mangle]
pub extern "C" fn faber_linux_scene_v1(index: usize) -> *const std::ffi::c_char {
    [
        c"populated",
        c"empty",
        c"error",
        c"offline",
        c"prefs",
        c"narrow",
    ]
    .get(index)
    .map_or(std::ptr::null(), |s| s.as_ptr())
}
#[no_mangle]
pub extern "C" fn faber_linux_refresh_v1(
    changed: bool,
    resumed: bool,
    missing: bool,
    prior: bool,
) -> u8 {
    if missing {
        if prior {
            0
        } else {
            2
        }
    } else {
        u8::from(changed || resumed)
    }
}

/// Zero synthesizes an unregistered session only when no peer exists.
#[no_mangle]
pub extern "C" fn faber_session_select_v1(matches: usize, explicit: bool, platform: bool) -> u8 {
    match matches {
        0 if explicit || platform => 2,
        0 => 0,
        1 => 1,
        _ => 3,
    }
}
#[no_mangle]
pub extern "C" fn faber_session_update_v1(exact: bool, known: bool, insert: bool) -> u8 {
    if exact {
        1
    } else if !known && insert {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_session_precedence_v1(requested: bool, existing: bool) -> u8 {
    if requested {
        1
    } else if existing {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_session_owner_v1(platform: bool, identified: bool, matching: bool) -> bool {
    platform && (!identified || matching)
}
#[no_mangle]
pub extern "C" fn faber_session_workspace_v1(
    studio: bool,
    requested: bool,
    available: bool,
    same: bool,
) -> u8 {
    if studio {
        0
    } else if requested {
        1
    } else if available {
        2
    } else if same {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_session_limit_v1(port: bool, value: i64) -> bool {
    if port {
        (1..=65535).contains(&value)
    } else {
        (0..=30000).contains(&value)
    }
}
#[test]
fn never_revive_an_existing_or_ambiguous_session() {
    assert_eq!(faber_session_select_v1(2, false, true), 3);
    assert_eq!(faber_session_select_v1(0, true, false), 2);
    assert_eq!(faber_session_select_v1(0, false, true), 2);
    assert_eq!(faber_session_update_v1(false, true, true), 0);
    assert!(!faber_session_owner_v1(false, false, false));
}
