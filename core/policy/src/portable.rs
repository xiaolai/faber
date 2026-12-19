//! Offline discovery never supplies live execution evidence.
use std::ffi::{c_char, CStr};
#[no_mangle]
pub extern "C" fn faber_portable_query_v1(target: bool, product: bool, operation: bool) -> u8 {
    if target {
        1
    } else if product || operation {
        2
    } else {
        0
    }
}
pub fn portable(
    list: bool,
    describe: bool,
    apple: bool,
    mac: bool,
    daemon: bool,
    guest: bool,
) -> u8 {
    if list {
        1
    } else if describe {
        2
    } else if apple && !mac {
        3
    } else if !daemon || !guest {
        4
    } else {
        5
    }
}
fn product(t: &str) -> Option<&'static CStr> {
    Some(match t {
        "web-safari" => c"safari",
        "web-chrome" => c"chrome",
        "web-firefox" => c"firefox",
        "macos" => c"macos-native",
        "ios" => c"ios-native",
        "android" => c"android-native",
        "windows" => c"windows-native",
        "linux" => c"linux-native",
        "harmony" | "harmonyos" => c"harmony-native",
        "guidelines" => c"faber-guidelines",
        "host" => c"faber-portable-probe",
        _ => return None,
    })
}
fn classify(t: &str, p: &str, op: &str, mac: bool, daemon: bool, guest: bool) -> u8 {
    let list = op == "hig/list"
        || (op == "list"
            && matches!(
                t,
                "guidelines"
                    | "macos"
                    | "ios"
                    | "windows"
                    | "android"
                    | "linux"
                    | "web"
                    | "harmony"
                    | "harmonyos"
            ));
    let describe = matches!(op, "design/describe" | "describe")
        && matches!(t, "host" | "guidelines" | "unspecified");
    let apple = matches!(t, "macos" | "ios" | "web-safari")
        || matches!(p, "safari" | "macos-native" | "ios-native");
    portable(list, describe, apple, mac, daemon, guest)
}
#[no_mangle]
pub extern "C" fn faber_portable_catalog_v1(group: u8, index: usize) -> *const c_char {
    let operations = [c"hig/list", c"design/describe", c"list", c"describe"];
    let entries = [
        (c"guidelines", operations[0]),
        (c"host", operations[1]),
        (c"macos", c"design/open"),
        (c"web-safari", c"design/verify"),
        (c"web-chrome", c"design/verify"),
        (c"web-firefox", c"design/verify"),
    ];
    match group {
        0 => operations[..2].get(index).copied(),
        1 => operations.get(index).copied(),
        2 => entries.get(index).map(|v| v.0),
        3 => entries.get(index).map(|v| v.1),
        4 => [
            c"android",
            c"harmonyos",
            c"ios",
            c"linux",
            c"macos",
            c"web",
            c"windows",
        ]
        .get(index)
        .copied(),
        6 | 7 => portable_key(group == 7, index),
        8 => [c"hig", c"design"].get(index).copied(),
        9 => [c"faber_hig", c"faber_design_read"].get(index).copied(),
        10 => operations[2..].get(index).copied(),
        5 => [c"static", c"error", c"measured"].get(index).copied(),
        _ => None,
    }
    .map_or(std::ptr::null(), CStr::as_ptr)
}
/// # Safety
/// The target is a NUL-terminated UTF-8 C string.
#[no_mangle]
pub unsafe extern "C" fn faber_portable_product_v1(t: *const c_char) -> *const c_char {
    if t.is_null() {
        return std::ptr::null();
    }
    unsafe { CStr::from_ptr(t) }
        .to_str()
        .ok()
        .and_then(product)
        .map_or(std::ptr::null(), CStr::as_ptr)
}
/// # Safety
/// All string arguments must be valid NUL-terminated buffers.
#[no_mangle]
pub unsafe extern "C" fn faber_portable_probe_v1(
    t: *const c_char,
    p: *const c_char,
    op: *const c_char,
    mac: bool,
    daemon: bool,
    guest: bool,
) -> u8 {
    if t.is_null() || p.is_null() || op.is_null() {
        return 4;
    }
    let [Ok(t), Ok(p), Ok(op)] = [t, p, op].map(|ptr| unsafe { CStr::from_ptr(ptr) }.to_str())
    else {
        return 4;
    };
    classify(t, p, op, mac, daemon, guest)
}
#[test]
fn offline_capability_never_approves_a_live_action() {
    for t in [
        "macos",
        "host",
        "web-firefox",
        "guidelines",
        "ios",
        "android",
        "linux",
        "windows",
        "",
    ] {
        for op in ["design/open", "inspect", "act", "verify", ""] {
            assert!(classify(t, "", op, true, true, true) > 2)
        }
    }
    assert_eq!(
        classify("web-safari", "safari", "verify", false, true, true),
        3
    );
    assert_eq!(classify("macos", "", "list", false, false, false), 1);
    assert_eq!(classify("host", "", "describe", false, false, false), 2);
    assert_eq!(classify("web-safari", "", "list", false, false, false), 3);
}

pub fn page(limit: bool, offset: bool, remaining: bool) -> u8 {
    if !limit {
        1
    } else if !offset {
        2
    } else if remaining {
        3
    } else {
        0
    }
}
#[repr(C)]
pub struct Page {
    status: u8,
    limit: usize,
    offset: usize,
    start: usize,
    end: usize,
}
#[no_mangle]
pub extern "C" fn faber_portable_page_v1(
    has_limit: bool,
    limit: i64,
    offset: i64,
    total: usize,
) -> Page {
    let limit = if has_limit { limit } else { 50 };
    let length = limit.max(0) as usize;
    let start = total.min(offset.max(0) as usize);
    let end = total.min(start.saturating_add(length));
    Page {
        status: page((1..=500).contains(&limit), offset >= 0, end < total),
        limit: length,
        offset: offset.max(0) as usize,
        start,
        end,
    }
}
#[no_mangle]
pub extern "C" fn faber_portable_pack_v1(
    mapping: bool,
    sequence: bool,
    rule: bool,
    named: bool,
) -> u8 {
    if !mapping {
        1
    } else if !sequence {
        2
    } else if !rule || !named {
        3
    } else {
        0
    }
}
/// # Safety
/// Input must be a valid NUL-terminated string.
#[no_mangle]
pub unsafe extern "C" fn faber_portable_platform_v1(name: *const c_char) -> *const c_char {
    if name.is_null() {
        return std::ptr::null();
    }
    match unsafe { CStr::from_ptr(name) }.to_bytes() {
        b"macos" => c"macos",
        b"ios" => c"ios",
        b"linux" => c"linux",
        b"windows" => c"windows",
        b"android" => c"android",
        b"harmony" | b"harmonyos" => c"harmonyos",
        b"web" => c"web",
        _ => return std::ptr::null(),
    }
    .as_ptr()
}
#[test]
fn pages_are_bounded() {
    let p = faber_portable_page_v1(false, 0, 0, 51);
    assert_eq!((p.status, p.limit, p.start, p.end), (3, 50, 0, 50));
    let p = faber_portable_page_v1(true, 500, i64::MAX, 20);
    assert_eq!(
        (p.status, p.offset, p.start, p.end),
        (0, i64::MAX as usize, 20, 20)
    );
    assert_eq!(faber_portable_page_v1(true, 501, 0, 30).status, 1);
    assert_eq!(faber_portable_page_v1(true, 0, 0, 30).status, 1);
    assert_eq!(faber_portable_page_v1(true, 1, -1, 30).status, 2);
}

fn portable_key(design: bool, index: usize) -> Option<&'static CStr> {
    if design {
        [c"op", c"target", c"product", c"operation"]
            .get(index)
            .copied()
    } else {
        [c"op", c"platform", c"limit", c"offset", c"compact", c"full"]
            .get(index)
            .copied()
    }
}

#[no_mangle]
pub extern "C" fn faber_portable_full_v1(cli: bool, full: bool, has: bool, compact: bool) -> bool {
    if has && (cli || !compact) {
        !compact
    } else {
        full
    }
}

#[no_mangle]
pub extern "C" fn faber_portable_frame_v1(length: i64, available: usize) -> u8 {
    match usize::try_from(length) {
        Err(_) => 0,
        Ok(n) if n > available => 1,
        Ok(_) => 2,
    }
}

#[no_mangle]
pub extern "C" fn faber_portable_dispatch_v1(design: bool, list: bool, describe: bool) -> u8 {
    match (design, list, describe) {
        (false, true, _) => 1,
        (true, _, true) => 2,
        _ => 0,
    }
}
