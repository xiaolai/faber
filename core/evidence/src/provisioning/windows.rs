use super::{faber_provision_origin_v1, text};
use std::ffi::c_char;

fn microsoft(host: &str, kind: u8, secure: bool) -> bool {
    let h = host.to_ascii_lowercase();
    let exact = match kind {
        0 => matches!(
            h.as_str(),
            "dl.delivery.mp.microsoft.com" | "download.prss.microsoft.com"
        ),
        1 => h == "download.microsoft.com",
        2 => h == "go.microsoft.com",
        _ => return false,
    };
    let suffix = kind < 2
        && h.ends_with(".download.prss.microsoft.com")
        && h.split('.')
            .all(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'));
    faber_provision_origin_v1(secure, exact, suffix)
}
/// # Safety
/// Host must be a NUL terminated hostname.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_microsoft_v1(
    host: *const c_char,
    kind: u8,
    secure: bool,
) -> bool {
    microsoft(unsafe { text(host) }, kind, secure)
}
fn windows_name(name: &str, kind: u8) -> bool {
    let lower = name.to_ascii_lowercase();
    let has = |items: &[&str]| items.iter().any(|item| lower.contains(item));
    let intel = has(&["x86_64", "amd64", "x64"]);
    let arm = has(&["arm64", "aarch64"]);
    match kind {
        0 => intel,
        1 => arm,
        2 => !intel && arm && has(&["win11", "windows11", "windows-11"]),
        4 => has(&["windows", "win11", ".esd", ".iso"]),
        3 => arm && has(&["windows", "win11", ".esd", ".iso"]),
        _ => false,
    }
}
/// # Safety
/// Name must be a NUL terminated string.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_windows_name_v1(name: *const c_char, kind: u8) -> bool {
    windows_name(unsafe { text(name) }, kind)
}
#[no_mangle]
pub extern "C" fn faber_provision_http_v1(code: isize, discovery: bool) -> bool {
    if discovery {
        code == 200
    } else {
        (200..=299).contains(&code)
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_cached_iso_v1(size: i64, expected: i64) -> bool {
    if expected > 0 {
        size == expected
    } else {
        size > 0
    }
}
#[test]
fn catalog_origins() {
    assert!(microsoft("software.download.prss.microsoft.com", 1, true));
    assert!(!microsoft("download.microsoft.com.example", 1, true));
    assert!(!microsoft("download.microsoft.com", 1, false));
    assert!(!microsoft("software.download.prss.microsoft.com", 2, true));
    assert!(windows_name("Win11_ARM64.iso", 2));
    assert!(!windows_name("win11_arm64_x64.iso", 2));
}
