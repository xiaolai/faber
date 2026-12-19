//! Update selection and version policy. Native adapters own network, trust and installer I/O.

/// # Safety
/// The caller supplies a readable UTF-8 buffer for the duration of this call.
unsafe fn text<'a>(raw: *const u8, len: usize) -> Option<&'a str> {
    if raw.is_null() || len == 0 || len > isize::MAX as usize {
        return None;
    }
    std::str::from_utf8(unsafe { std::slice::from_raw_parts(raw, len) }).ok()
}
fn version(raw: &str) -> Option<[i64; 3]> {
    let s = raw.trim();
    let s = s.strip_prefix(['v', 'V']).unwrap_or(s);
    let core = s.split(['+', '-']).next()?;
    let mut parts = core.split('.');
    let major = parts.next()?.parse().ok()?;
    let minor = parts.next()?.parse().ok()?;
    let patch = parts.next().unwrap_or("0").parse().ok()?;
    parts.next().is_none().then_some([major, minor, patch])
}
/// # Safety
/// raw points to len readable bytes, output to three writable i64 components.
#[no_mangle]
pub unsafe extern "C" fn faber_update_version_v1(
    raw: *const u8,
    len: usize,
    output: *mut i64,
) -> bool {
    if output.is_null() {
        return false;
    }
    let Some(value) = unsafe { text(raw, len) }.and_then(version) else {
        return false;
    };
    unsafe { std::ptr::copy_nonoverlapping(value.as_ptr(), output, 3) };
    true
}
#[no_mangle]
pub extern "C" fn faber_update_less_v1(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64) -> bool {
    [a, b, c] < [d, e, f]
}
#[no_mangle]
pub extern "C" fn faber_update_newer_v1(
    parsed: bool,
    equal: bool,
    higher: bool,
    left: bool,
    right: bool,
    build: bool,
) -> bool {
    if parsed && !equal {
        higher
    } else {
        left && right && build
    }
}
pub fn rank(macos: bool, excluded: bool, dmg: bool, zip: bool, arch: bool, platform: bool) -> u8 {
    if !macos || excluded {
        0
    } else if dmg && arch {
        5
    } else if dmg && platform {
        4
    } else if zip && arch && platform {
        3
    } else if dmg {
        2
    } else if zip && platform {
        1
    } else {
        0
    }
}
/// # Safety
/// raw points to len readable bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_update_asset_rank_v1(macos: bool, raw: *const u8, len: usize) -> u8 {
    let Some(name) = (unsafe { text(raw, len) }) else {
        return 0;
    };
    let lower = name.to_ascii_lowercase();
    let any = |names: &[&str]| names.iter().any(|word| lower.contains(word));
    let excluded = any(&[
        "linux", "windows", "win32", "win64", "ubuntu", "debian", "fedora", "x86_64", "x86-64",
        "x64", "amd64", "amd-64", "intel",
    ]);
    rank(
        macos,
        excluded,
        lower.ends_with(".dmg"),
        lower.ends_with(".zip"),
        any(&["arm64", "universal"]),
        any(&["macos", "darwin", "mac"]),
    )
}
#[no_mangle]
pub extern "C" fn faber_update_feed_v1(
    manifest: bool,
    release: bool,
    draft: bool,
    prerelease: bool,
) -> u8 {
    if manifest {
        1
    } else if release && !draft && !prerelease {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_update_start_v1(
    busy: bool,
    discovery: bool,
    manual: bool,
    etag: bool,
) -> u8 {
    if busy {
        0
    } else if discovery {
        1
    } else if !manual && etag {
        3
    } else {
        2
    }
}
pub fn response(current: bool, cached: bool, success: bool, available: bool) -> u8 {
    if !current {
        0
    } else if cached {
        if available {
            1
        } else {
            2
        }
    } else if success {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_update_response_v1(current: bool, status: i64, available: bool) -> u8 {
    response(
        current,
        status == 304,
        (200..300).contains(&status),
        available,
    )
}
#[no_mangle]
pub extern "C" fn faber_update_staged_v1(
    expect: bool,
    valid: bool,
    number: bool,
    same: bool,
    installed: bool,
    newer: bool,
) -> u8 {
    if expect && !valid {
        1
    } else if number && !same {
        2
    } else if installed && !newer {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_update_busy_v1(fixture: bool, installing: bool, active: bool) -> bool {
    fixture || installing || active
}
#[no_mangle]
pub extern "C" fn faber_update_archive_v1(dmg: bool, zip: bool, magic: bool) -> u8 {
    if !dmg && (zip || magic) {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_update_interval_v1(seconds: f64) -> f64 {
    if seconds.is_finite() {
        seconds.max(60.)
    } else {
        14400.
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn semantic_version_grammar() {
        assert_eq!(version(" V01.02.03-rc.1+1 "), Some([1, 2, 3]));
        assert_eq!(version("2.3"), Some([2, 3, 0]));
        for bad in [
            "V1.2.",
            "1.2.3.4",
            "1.2.999999999999999999999",
            "v1..2",
            "1.2\0.0",
        ] {
            assert_eq!(version(bad), None);
        }
    }
    #[test]
    fn release_assets_prefer_native_disk_images() {
        for (file, expected) in [
            ("Faber-arm64.DMG", 5),
            ("Faber-mac.dmg", 4),
            ("Faber-Darwin-universal.zip", 3),
            ("Faber.dmg", 2),
            ("Faber-macOS.zip", 1),
            ("Faber-linux-arm64.dmg", 0),
            ("Faber-mac-Intel.zip", 0),
            ("archive.zip", 0),
        ] {
            assert_eq!(
                unsafe { faber_update_asset_rank_v1(true, file.as_ptr(), file.len()) },
                expected
            );
            assert_eq!(
                unsafe { faber_update_asset_rank_v1(false, file.as_ptr(), file.len()) },
                0
            );
        }
    }
}
