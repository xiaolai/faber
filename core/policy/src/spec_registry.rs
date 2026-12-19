//! Shared platform defaults and registry admission. Host codecs supply wire values.
#[repr(C)]
pub struct Defaults {
    pub token: u8,
    pub menu: bool,
    pub canvas: usize,
}
#[no_mangle]
pub extern "C" fn faber_platform_defaults_v1(id: u8) -> Defaults {
    let (token, canvas) = match id {
        0 | 1 => (1, 1024),
        2 => (3, 432),
        3 => (4, 512),
        4 => (5, 512),
        5 => (7, 1024),
        6 => (2, 512),
        _ => (0, 0),
    };
    Defaults {
        token,
        menu: id == 0,
        canvas,
    }
}
#[no_mangle]
pub extern "C" fn faber_token_filename_v1(token: u8) -> *const std::ffi::c_char {
    match token {
        1 => c"DS.swift",
        2 => c"tokens.css",
        3 => c"DSTokens.kt",
        4 => c"DSResources.xaml",
        5 => c"ds_tokens.rs",
        6 => c"gtk-tokens.css",
        7 => c"DSTokens.ets",
        _ => return std::ptr::null(),
    }
    .as_ptr()
}
#[no_mangle]
pub extern "C" fn faber_registry_release_v1(
    schema: i64,
    named: bool,
    previous: i64,
    same: bool,
) -> bool {
    schema == 2 && named && (previous == -1 || previous > 0) && !same
}
#[no_mangle]
pub extern "C" fn faber_registry_stack_v1(
    schema: bool,
    platform: u8,
    expected: u8,
    sdk: usize,
    compiler: usize,
    runtime: usize,
) -> bool {
    schema && platform == expected && expected < 7 && sdk > 0 && compiler > 0 && runtime > 0
}
pub fn registry(
    icons: bool,
    ui: bool,
    masks: bool,
    canvas: bool,
    aligned: bool,
    exponent: bool,
) -> bool {
    icons && ui && masks && canvas && aligned && exponent
}
#[repr(C)]
pub struct IconEntry {
    pub platform: u8,
    pub canvas: i64,
    pub exponent: bool,
}
#[repr(C)]
pub struct MaskEntry {
    pub owner: u8,
    pub platform: u8,
    pub id: usize,
}
fn complete(ids: impl Iterator<Item = u8>) -> bool {
    let mut bits = 0u8;
    for id in ids {
        if id >= 7 || bits & (1 << id) != 0 {
            return false;
        }
        bits |= 1 << id;
    }
    bits == 127
}
/// # Safety
/// Three borrowed arrays must contain the corresponding number of initialized entries.
#[no_mangle]
pub unsafe extern "C" fn faber_registry_records_v1(
    icons: *const IconEntry,
    n: usize,
    ui: *const u8,
    m: usize,
    masks: *const MaskEntry,
    k: usize,
) -> bool {
    if n != 7
        || m != 7
        || icons.is_null()
        || ui.is_null()
        || masks.is_null()
        || k == 0
        || k > isize::MAX as usize / std::mem::size_of::<MaskEntry>()
    {
        return false;
    }
    let (icons, ui, masks) = unsafe {
        (
            std::slice::from_raw_parts(icons, n),
            std::slice::from_raw_parts(ui, m),
            std::slice::from_raw_parts(masks, k),
        )
    };
    let mut ids = std::collections::HashSet::new();
    registry(
        complete(icons.iter().map(|i| i.platform)),
        complete(ui.iter().copied()),
        masks.iter().all(|i| ids.insert(i.id)),
        icons.iter().all(|i| i.canvas > 0),
        masks
            .iter()
            .all(|i| i.owner == i.platform && i.platform < 7),
        icons.iter().any(|i| i.platform == 0 && i.exponent),
    )
}
#[no_mangle]
pub extern "C" fn faber_sdk_below_v1(version: f64, floor: f64) -> bool {
    version < floor
}
#[no_mangle]
pub extern "C" fn faber_baseline_year_v1(year: u32) -> bool {
    year.to_le_bytes().iter().all(u8::is_ascii_digit)
}
#[test]
fn platform_permutations_and_failures() {
    assert!(complete((0..7).rev()));
    assert!(!complete(0..6));
    assert!(!complete([0, 1, 2, 3, 4, 5, 5].into_iter()));
    assert!(!complete(0..8));
    assert!(faber_baseline_year_v1(u32::from_le_bytes(*b"2026")));
    assert!(!faber_baseline_year_v1(u32::from_le_bytes(*b"20a6")));
}

#[no_mangle]
pub extern "C" fn faber_registry_archive_v1(valid: bool, bundled: bool, exists: bool) -> u8 {
    match (valid, bundled, exists) {
        (false, _, _) => 0,
        (true, true, _) => 1,
        (true, false, true) => 2,
        _ => 3,
    }
}
#[no_mangle]
pub extern "C" fn faber_registry_binding_v1(
    expected: bool,
    release: bool,
    digest: bool,
    records: bool,
) -> u8 {
    if expected && !(release && digest) {
        1
    } else if !records {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_registry_artifact_v1(
    stack: bool,
    declared: bool,
    present: bool,
    matching: bool,
) -> bool {
    stack && declared == present && (!declared || matching)
}
/// # Safety
/// A non-null buffer must be readable for len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_registry_digest_v1(data: *const u8, len: usize) -> bool {
    if data.is_null() || len != 64 {
        return false;
    }
    valid_digest(unsafe { std::slice::from_raw_parts(data, len) })
}
pub(crate) fn valid_digest(b: &[u8]) -> bool {
    b.len() == 64
        && b.iter()
            .all(|v| v.is_ascii_hexdigit() && !v.is_ascii_uppercase())
}
