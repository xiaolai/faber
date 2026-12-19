//! Browser comparison request contract. Tags are stable wire values.
#[no_mangle]
pub extern "C" fn faber_parity_field_v1(op: u8, key: u8) -> u8 {
    match (op, key) {
        (0 | 1 | 12.., _) => 0,
        (2, 1 | 7) => 2,
        (2, 8..=12) => 1,
        (2, _) => 0,
        (_, 0) | (6, 13) | (8 | 9, 2 | 3) | (9, 4..=7) => 2,
        (4, 1 | 9..=12) | (4..=6, 2) => 1,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_navigation_v1(
    navigate: bool,
    address: bool,
    column: bool,
    changes: bool,
) -> u8 {
    match (navigate, address, column, changes) {
        (true, false, _, false) => 1,
        (true, _, true, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_address_v1(
    bytes: usize,
    clean: bool,
    scheme: bool,
    host: bool,
    anonymous: bool,
    valid: bool,
) -> bool {
    bytes <= 4096 && clean && scheme && host && anonymous && valid
}
#[repr(C)]
pub struct Viewport {
    pub min_width: i64,
    pub max_width: i64,
    pub min_height: i64,
    pub max_height: i64,
}
#[no_mangle]
pub extern "C" fn faber_parity_bounds_v1() -> Viewport {
    Viewport {
        min_width: 320,
        max_width: 2560,
        min_height: 240,
        max_height: 2160,
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_viewport_v1(
    has_width: bool,
    has_height: bool,
    width: i64,
    height: i64,
) -> bool {
    let b = faber_parity_bounds_v1();
    has_width == has_height
        && (!has_width
            || ((b.min_width..=b.max_width).contains(&width)
                && (b.min_height..=b.max_height).contains(&height)))
}
#[no_mangle]
pub extern "C" fn faber_parity_theme_v1(index: usize) -> *const std::ffi::c_char {
    [c"system", c"light", c"dark"]
        .get(index)
        .map_or(std::ptr::null(), |t| t.as_ptr())
}
fn locale(raw: &[u8]) -> bool {
    if raw == b"system" {
        return true;
    }
    let mut parts = raw.split(|&b| b == b'-');
    let first = parts.next().unwrap_or_default();
    (2..=3).contains(&first.len())
        && first.iter().all(u8::is_ascii_alphabetic)
        && parts.enumerate().all(|(i, part)| {
            i < 3 && (2..=8).contains(&part.len()) && part.iter().all(u8::is_ascii_alphanumeric)
        })
}
/// # Safety
/// A non-null input points to len initialized bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_parity_locale_v1(data: *const u8, len: usize) -> bool {
    !data.is_null() && len <= 30 && locale(unsafe { std::slice::from_raw_parts(data, len) })
}
#[no_mangle]
pub extern "C" fn faber_parity_note_v1(size: usize, blank: bool, nul: bool) -> bool {
    (1..=4096).contains(&size) && !blank && !nul
}
#[no_mangle]
pub extern "C" fn faber_parity_position_v1(x: f64, y: f64, scroll: f64) -> bool {
    [x, y, scroll].iter().all(|v| (0.0..=1.0).contains(v))
}
#[test]
fn strict_locales_and_bounds() {
    for s in [
        "system",
        "en",
        "es-419",
        "zh-Hant-TW",
        "abc-12345678-12345678-12345678",
    ] {
        assert!(locale(s.as_bytes()));
    }
    for s in [
        "",
        "a",
        "en-",
        "ab-c",
        "zh-漢字",
        "en-GB-GB-GB-GB",
        "en\0US",
    ] {
        assert!(!locale(s.as_bytes()));
    }
    assert!(!faber_parity_position_v1(f64::NAN, 0., 0.));
    assert!(!faber_parity_viewport_v1(true, false, 320, 240));
    assert!(faber_parity_viewport_v1(true, true, 2560, 2160));
}
