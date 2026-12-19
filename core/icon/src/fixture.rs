//! Studio eligibility and fixture isolation. A fixture may preview the
//! ordinary enabled state but must never acquire filesystem access.
#[no_mangle]
pub extern "C" fn faber_icon_authorize_v1(
    fixture: bool,
    picker: bool,
    count: u64,
    busy: bool,
) -> u8 {
    match (fixture, busy, picker, count) {
        (true, ..) => 1,
        (_, true, ..) => 2,
        (_, _, false, 0) => 3,
        _ => 0,
    }
}

pub fn launch(scene: bool, appearance: bool, targets: bool) -> u8 {
    match (scene, appearance, targets) {
        (_, _, false) => 3,
        (false, ..) => 1,
        (_, false, _) => 2,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_icon_timing_v1(
    runs: u64,
    pairs: u64,
    percent: u64,
    disabled: bool,
    metrics: bool,
) -> u8 {
    match (runs, pairs, disabled, metrics, percent) {
        (0..=4, ..) | (_, 0, ..) => 1,
        (_, _, false, ..) => 2,
        (_, _, _, false, _) | (_, _, _, _, 0..=29) => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_safety_v1(picker: bool, write: bool, isolated: bool) -> u8 {
    match (picker, write, isolated) {
        (true, ..) => 1,
        (_, true, _) => 2,
        (_, _, false) => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_fresh_v1(previous: u64, now: u64) -> bool {
    previous == now
}
#[no_mangle]
pub extern "C" fn faber_icon_spacing_v1(points: u64) -> bool {
    matches!(points, 4 | 8 | 12)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(C)]
pub struct Launch {
    pub status: u8,
    pub active: bool,
    pub appearance: u8,
    pub selection: u8,
}

pub(crate) const TARGETS: [&str; 6] = ["apple", "android", "windows", "linux", "harmony", "web"];
fn selection(raw: Option<&str>) -> Option<u8> {
    match raw {
        None => Some(63),
        Some("none") => Some(0),
        Some(value) => value.split(',').try_fold(0u8, |mask, name| {
            let bit = 1 << TARGETS.iter().position(|t| *t == name)?;
            (mask & bit == 0).then_some(mask | bit)
        }),
    }
}
pub fn config(scene: &str, appearance: &str, targets: Option<&str>) -> Launch {
    let known = matches!(
        scene,
        "" | "icon-studio.export-sheet" | "studio.export-sheet" | "export-sheet"
    );
    let style = match appearance {
        "" | "default-light" | "light" => Some(0),
        "dark" => Some(1),
        "clear" => Some(2),
        "tinted" => Some(3),
        _ => None,
    };
    let selected = selection(targets);
    let status = launch(known, style.is_some(), selected.is_some());
    Launch {
        status,
        active: status == 0 && !scene.is_empty(),
        appearance: style.unwrap_or_default(),
        selection: selected.unwrap_or_default(),
    }
}

/// # Safety
/// All non-null arguments must be valid NUL-terminated strings for the duration
/// of the call. The caller normalizes case and whitespace before encoding.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_launch_v1(
    scene: *const std::ffi::c_char,
    appearance: *const std::ffi::c_char,
    targets: *const std::ffi::c_char,
) -> Launch {
    if scene.is_null() || appearance.is_null() {
        return config("invalid", "", None);
    }
    let scene = unsafe { std::ffi::CStr::from_ptr(scene) }.to_string_lossy();
    let appearance = unsafe { std::ffi::CStr::from_ptr(appearance) }.to_string_lossy();
    let targets = (!targets.is_null())
        .then(|| unsafe { std::ffi::CStr::from_ptr(targets) }.to_string_lossy());
    config(&scene, &appearance, targets.as_deref())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fixture_must_be_explicit_and_isolated() {
        assert!(!config("", "dark", None).active);
        assert_eq!(
            config("export-sheet", "tinted", Some("web,linux")),
            Launch {
                status: 0,
                active: true,
                appearance: 3,
                selection: 40
            }
        );
        assert_eq!(config("export-sheet", "", Some("web,web")).status, 3);
        assert_eq!(config("export-sheet", "", Some("none")).selection, 0);
        assert_eq!(config("unrecognized", "", None).status, 1);
        assert_eq!(config("export-sheet", "unknown", None).status, 2);
        for count in 0..=6 {
            for picking in [true, false] {
                assert_eq!(faber_icon_authorize_v1(true, picking, count, false), 1);
            }
        }
    }
}
