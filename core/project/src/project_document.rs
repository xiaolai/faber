//! Host-independent manifest selection and platform-era rules.
#[no_mangle]
pub extern "C" fn faber_project_desktop_v1(
    linux: bool,
    profile: bool,
    tool: bool,
    matching: bool,
) -> u8 {
    if !linux && (profile || tool) {
        1
    } else if tool && (!profile || !matching) {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_project_command_v1(
    executable: bool,
    invalid: bool,
    blank: bool,
    timed: bool,
) -> bool {
    executable && !invalid && !blank && timed
}
#[no_mangle]
pub extern "C" fn faber_project_location_v1(directory: bool, legacy: bool, contracts: bool) -> u8 {
    if directory {
        0
    } else if legacy && contracts {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_project_publish_v1(matches: bool, parsed: bool, current: bool) -> bool {
    matches && parsed && current
}
#[no_mangle]
pub extern "C" fn faber_project_pairs_v1(
    gtk: bool,
    adwaita: bool,
    qt: bool,
    kirigami: bool,
) -> bool {
    (gtk || qt) && gtk == adwaita && qt == kirigami
}
pub fn window(ordered: bool, since: bool, until: bool) -> u8 {
    if !ordered {
        2
    } else {
        u8::from(since && until)
    }
}
#[no_mangle]
pub extern "C" fn faber_project_scope_v1(
    web: bool,
    desktop: bool,
    custom: bool,
    manifest: bool,
) -> u8 {
    if web {
        1
    } else if desktop {
        2
    } else if custom {
        3
    } else if manifest {
        4
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_era_source_v1(
    platform: u8,
    desktop: u8,
    mac: bool,
    ios: bool,
    gtk: bool,
) -> u8 {
    match platform {
        1 if !mac => 0,
        2 if !ios => 0,
        5 if desktop == 2 || (desktop == 0 && !gtk) => 8,
        1..=7 => platform,
        _ => 255,
    }
}
#[no_mangle]
pub extern "C" fn faber_era_sdk_v1(min: i64, target: i64, compile: i64) -> bool {
    min > 0 && min <= target && target <= compile
}
#[no_mangle]
pub extern "C" fn faber_era_apple_v1(shared: bool, mac: bool, ios: bool) -> bool {
    !shared || (!mac && !ios)
}
fn version(text: &str, harmony: bool) -> Option<(Vec<u64>, u64)> {
    if !crate::era::valid(text) {
        return None;
    }
    let (main, api) = match text.split_once('(') {
        None => (text, 0),
        Some((main, level)) if harmony => (main, level.strip_suffix(')')?.parse().ok()?),
        _ => return None,
    };
    let mut components: Vec<u64> = main
        .split('.')
        .map(str::parse)
        .collect::<Result<_, _>>()
        .ok()?;
    while components.last() == Some(&0) {
        components.pop();
    }
    Some((components, api))
}
pub fn range(target: &str, since: &str, until: Option<&str>, harmony: bool) -> u8 {
    let Some(t) = version(target, harmony) else {
        return 3;
    };
    let Some(first) = version(since, harmony) else {
        return 4;
    };
    match until {
        None => window(true, first <= t, true),
        Some(value) => {
            let Some(last) = version(value, harmony) else {
                return 5;
            };
            window(first <= last, first <= t, t <= last)
        }
    }
}
/// # Safety
/// All non-null strings must be readable NUL-terminated UTF-8 during this call.
#[no_mangle]
pub unsafe extern "C" fn faber_era_range_v1(
    target: *const std::ffi::c_char,
    since: *const std::ffi::c_char,
    until: *const std::ffi::c_char,
    harmony: bool,
) -> u8 {
    let read = |p: *const std::ffi::c_char| {
        if p.is_null() {
            ""
        } else {
            unsafe { std::ffi::CStr::from_ptr(p) }
                .to_str()
                .unwrap_or("")
        }
    };
    range(
        read(target),
        read(since),
        (!until.is_null()).then(|| read(until)),
        harmony,
    )
}
#[no_mangle]
pub extern "C" fn faber_project_starter_v1() -> *const std::ffi::c_char {
    cr#"version: 1
project:
  id: starter
  name: Faber Starter
targets:
  webDesktop:
    platform: web
    app: "http://127.0.0.1:4173"
    posture: desktop
    viewport: [1440, 900]
  macosMain:
    platform: macos
    app: "com.example.starter"
    posture: desktop
    viewport: [1280, 800]
  windowsMain:
    platform: windows
    app: "Starter.exe"
    posture: desktop
    viewport: [1280, 800]
  linuxMain:
    platform: linux
    app: "starter"
    posture: desktop
    viewport: [1280, 800]
  webPhone:
    platform: web
    app: "http://127.0.0.1:4173"
    posture: phone
    viewport: [390, 844]
  iosMain:
    platform: ios
    app: "com.example.starter.ios"
    posture: phone
    viewport: [393, 852]
  androidFold:
    platform: android
    app: "com.example.starter.android"
    posture: unfolded
    viewport: [841, 701]
  harmonyPhone:
    platform: harmony
    app: "com.example.starter.harmony"
    posture: phone
    viewport: [390, 844]
fixtures:
  typical:
    webDesktop: { ready: "inbox-list" }
    macosMain: { ready: "inbox-list" }
    androidFold: { ready: "inbox-list" }
routes:
  inbox:
    title: "Inbox Workspace"
    webDesktop: { open: "/inbox", ready: "inbox-list" }
    macosMain: { open: "starter://inbox" }
    windowsMain: { open: "starter://inbox" }
    linuxMain: { open: "starter://inbox" }
    webPhone: { open: "/inbox" }
    iosMain: { open: "starter://inbox" }
    androidFold: { open: "starter://inbox" }
    harmonyPhone: { open: "starter://inbox" }
  settings:
    title: "Preferences"
    webDesktop: { open: "/settings" }
    macosMain: { open: "starter://settings" }
    iosMain: { open: "starter://settings" }
    androidFold: { open: "starter://settings" }
matrix:
  webDesktopTypicalLight:
    target: webDesktop
    route: inbox
    fixture: typical
    theme: light
    contrast: normal
    locale: en-US
    textScale: 1.0
  webDesktopTypicalDark:
    target: webDesktop
    route: inbox
    fixture: typical
    theme: dark
    contrast: normal
    locale: en-US
    textScale: 1.0"#
        .as_ptr()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn numeric_versions_and_harmony_api() {
        assert_eq!(range("10.0.10", "10.0.9", None, false), 1);
        assert_eq!(range("6.0(22)", "6(21)", Some("6.0.0(22)"), true), 1);
        assert_eq!(range("6.0(22)", "6(21)", Some("6(20)"), true), 2);
        assert_eq!(range("6(22)", "6", None, false), 3);
        assert_eq!(range("6", "18446744073709551616", None, false), 4);
        assert_eq!(range("6", "5", Some("6."), false), 5);
    }
}

/// A missing primary file is the only path to the legacy document.
#[no_mangle]
pub extern "C" fn faber_project_manifest_v1(loaded: bool, missing: bool, legacy: bool) -> u8 {
    match (loaded, missing, legacy) {
        (true, _, false) => 1,
        (true, _, true) => 2,
        (false, true, false) => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_project_editable_v1(yaml: bool, yml: bool, exists: bool) -> bool {
    exists && (yaml || yml)
}
#[no_mangle]
pub extern "C" fn faber_project_toolkit_v1(gnome: bool) -> *const std::ffi::c_char {
    if gnome {
        c"gtk4".as_ptr()
    } else {
        c"kirigami".as_ptr()
    }
}
/// The layout decides which fields can accompany a target change.
#[no_mangle]
pub extern "C" fn faber_project_selection_v1(
    web: bool,
    desktop: bool,
    route: bool,
    valid: bool,
) -> u8 {
    if !web && desktop {
        if !valid {
            0
        } else if route {
            1
        } else {
            2
        }
    } else if route {
        3
    } else {
        4
    }
}
#[test]
fn manifest_read_failures_are_terminal() {
    assert_eq!(faber_project_manifest_v1(false, false, false), 0);
    assert_eq!(faber_project_manifest_v1(false, true, true), 0);
    assert_eq!(faber_project_manifest_v1(false, true, false), 3);
    assert_eq!(faber_project_manifest_v1(true, false, false), 1);
}
