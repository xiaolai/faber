use super::{owned, text};
use std::ffi::c_char;
fn candidate(name: &str) -> u8 {
    let name = name.to_ascii_lowercase();
    if ["x64", "amd64", "x86", "intel", "windows", "linux"]
        .iter()
        .any(|s| name.contains(s))
    {
        return 0;
    }
    let zip = name.ends_with(".zip");
    if (name.starts_with("devecostudio-") || name.starts_with("deveco-studio-"))
        && (name.ends_with(".dmg") || zip)
    {
        1
    } else if zip && name.starts_with("commandline-tools-") {
        2
    } else if zip && name.starts_with("system-image-") {
        3
    } else {
        0
    }
}
/// # Safety
/// Input must be a NUL terminated file name.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_harmony_kind_v1(name: *const c_char) -> u8 {
    candidate(unsafe { text(name) })
}
fn valid(s: &str, kind: u8) -> bool {
    match kind {
        0 => {
            (1..=55).contains(&s.len())
                && s.as_bytes()[0].is_ascii_alphanumeric()
                && s.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
        }
        1 | 2 => {
            s.len() == 64
                && s.bytes()
                    .all(|b| b.is_ascii_hexdigit() && (kind == 1 || !b.is_ascii_uppercase()))
        }
        3 => s.starts_with('/'),
        4 => {
            let mut lines = s.lines().peekable();
            lines.peek().is_some()
                && lines.all(|l| !l.starts_with('/') && !l.split('/').any(|c| c == ".."))
        }
        5 => {
            s.starts_with("WebDriverAgentRunner")
                && s.ends_with(".xctestrun")
                && s.to_ascii_lowercase().contains("iphonesimulator")
        }
        6 => s.starts_with("Xcode ") && s.contains("Build version "),
        7 => {
            s.contains("WebDriverAgentRunner.xctest")
                && ![
                    "PBXShellScriptBuildPhase",
                    "PBXBuildRule",
                    "SwiftPackageReference",
                    "shellScript",
                    "scriptText",
                    "ExecutionAction",
                    "PreActions",
                    "PostActions",
                ]
                .iter()
                .any(|v| s.contains(v))
        }
        8 => matches!(s, "arm" | "arm64" | "arm64-v8a"),
        9 => s.contains("WebDriverAgentRunner.xctest"),
        10 => s.starts_with("com.apple.CoreSimulator.SimDeviceType.iPhone-"),
        11 => matches!(s, "phone_arm" | "phone_arm64"),
        12 => s == "arm64-v8a",
        13 => s == "google_apis",
        _ => false,
    }
}
/// # Safety
/// Data must be readable for n bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_mobile_text_v1(
    data: *const u8,
    n: usize,
    kind: u8,
) -> bool {
    if data.is_null() || n == 0 || n > isize::MAX as usize {
        return false;
    }
    let data = unsafe { std::slice::from_raw_parts(data, n) };
    !data.contains(&0) && std::str::from_utf8(data).is_ok_and(|s| valid(s, kind))
}
#[no_mangle]
pub extern "C" fn faber_provision_regular_v1(
    regular: bool,
    clean: bool,
    size: isize,
    checksum: bool,
) -> bool {
    regular && clean && size > 0 && (!checksum || size <= 4096)
}
#[no_mangle]
pub extern "C" fn faber_provision_harmony_api_v1(api: isize) -> bool {
    (13..=24).contains(&api)
}
#[no_mangle]
pub extern "C" fn faber_provision_harmony_less_v1(
    a: isize,
    b: isize,
    preferred: isize,
    earlier: bool,
) -> bool {
    match (a == preferred, b == preferred) {
        (true, false) => false,
        (false, true) => true,
        _ => a < b || (a == b && earlier),
    }
}
/// # Safety
/// Input must be a NUL terminated name. Free output with faber_provision_release_v1.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_hvd_v1(input: *const c_char) -> *mut c_char {
    let name = unsafe { text(input) };
    owned(Some(if name.is_empty() {
        "faber_harmony".to_string()
    } else {
        name.chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
            .collect()
    }))
}
#[test]
fn admission() {
    assert_eq!(candidate("System-Image-ARM64.ZIP"), 3);
    assert_eq!(candidate("deveco-studio-intel.dmg"), 0);
    assert!(!valid("tmp/../tmp", 4));
    assert!(valid("tools/a\nb", 4));
    assert!(!valid("-ios", 0));
    assert!(!valid("WebDriverAgentRunner.xctest PBXBuildRule", 7));
    assert!(faber_provision_harmony_less_v1(20, 17, 17, false));
}
