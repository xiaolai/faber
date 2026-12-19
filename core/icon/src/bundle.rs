//! Manifest geometry, validation and case-insensitive collision policy.
#[no_mangle]
pub extern "C" fn faber_icon_gradient_errors_v1(start: bool, end: bool, angle: f64) -> u8 {
    u8::from(!start) + 2 * u8::from(!end) + 4 * u8::from(!angle.is_finite())
}
#[no_mangle]
pub extern "C" fn faber_icon_manifest_size_v1(w: u64, h: u64) -> u8 {
    if w == 0 || h == 0 {
        1
    } else if w != h {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_reserve_v1(preset: bool, foreground: bool, existing: bool) -> u8 {
    if foreground {
        2
    } else if !existing {
        1
    } else if preset {
        0
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_bake_v1(degrees: f64) -> bool {
    degrees.abs() > 0.001
}
#[repr(C)]
pub struct Rotation {
    pub size: usize,
    pub scale: f64,
    pub radians: f64,
}
#[no_mangle]
pub extern "C" fn faber_icon_rotation_v1(w: usize, h: usize, degrees: f64, scale: f64) -> Rotation {
    let orig = w.max(h);
    let radians = -degrees * std::f64::consts::PI / 180.;
    if orig == 0 || orig > crate::MAX_CANVAS as usize || !radians.is_finite() {
        return Rotation {
            size: 0,
            scale: 0.,
            radians: 0.,
        };
    }
    let (s, c) = (radians.sin().abs(), radians.cos().abs());
    let (w, h) = (w as f64, h as f64);
    let size = ((w * c + h * s).max(w * s + h * c).ceil() as usize)
        .clamp(orig, crate::MAX_CANVAS as usize);
    Rotation {
        size,
        scale: (scale * (size as f64 / orig as f64)).min(1.5),
        radians,
    }
}

fn unique(preferred: &str, names: &str) -> String {
    let existing: std::collections::HashSet<_> = names
        .split_terminator('\0')
        .map(str::to_lowercase)
        .collect();
    if !existing.contains(&preferred.to_lowercase()) {
        return preferred.to_owned();
    }
    let (base, ext) = preferred
        .rfind('.')
        .filter(|i| *i > 0)
        .map_or((preferred, ""), |i| preferred.split_at(i));
    let mut suffix = 2usize;
    loop {
        let next = format!("{base}_{suffix}{ext}");
        if !existing.contains(&next.to_lowercase()) {
            return next;
        }
        suffix += 1;
    }
}
/// # Safety
/// Input buffers hold n and len UTF-8 bytes respectively. The optional independent output
/// buffer holds cap writable bytes. The return value is the required count.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_unique_v1(
    preferred: *const u8,
    n: usize,
    names: *const u8,
    len: usize,
    out: *mut u8,
    cap: usize,
) -> usize {
    if preferred.is_null()
        || n == 0
        || n > isize::MAX as usize
        || len > isize::MAX as usize
        || (len != 0 && names.is_null())
    {
        return 0;
    }
    let Ok(name) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(preferred, n) }) else {
        return 0;
    };
    let bytes = if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(names, len) }
    };
    let Ok(others) = std::str::from_utf8(bytes) else {
        return 0;
    };
    let result = unique(name, others);
    if !out.is_null() && cap >= result.len() {
        unsafe { std::ptr::copy_nonoverlapping(result.as_ptr(), out, result.len()) }
    }
    result.len()
}
#[test]
fn collisions_and_rotation() {
    assert_eq!(unique("bg.png", "Bg.png\0BG_2.PNG\0"), "bg_3.png");
    assert_eq!(faber_icon_rotation_v1(100, 100, 45., 1.).size, 142);
    assert_eq!(faber_icon_rotation_v1(4096, 4096, 45., 1.).size, 4096);
    assert_eq!(faber_icon_gradient_errors_v1(false, true, f64::NAN), 5);
}
