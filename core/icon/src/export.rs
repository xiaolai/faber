//! Cross-platform export decisions and ICO directory encoding.
use crate::tray::Fit;

#[no_mangle]
pub extern "C" fn faber_icon_tray_asset_v1(custom: bool, resolve: bool) -> u8 {
    match (custom, resolve) {
        (false, _) => 1,
        (true, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_variant_v1(kind: u8, available: bool, ink: bool) -> u8 {
    match kind {
        0 => available as u8,     // Obsidian or explicit dark art.
        1 => 2 + available as u8, // Foreground or tray override.
        _ => 4 + ink as u8,       // Flattened composite or unplated artwork.
    }
}

#[no_mangle]
pub extern "C" fn faber_icon_aspect_v1(w: usize, h: usize, canvas: f64, scale: f64) -> Fit {
    let size = canvas * scale.max(0.);
    let (w, h) = (w.max(1) as f64, h.max(1) as f64);
    let (w, h) = if w >= h {
        (size, size * (h / w))
    } else {
        (size * (w / h), size)
    };
    Fit {
        x: (canvas - w) * 0.5,
        y: (canvas - h) * 0.5,
        w,
        h,
        error: 0,
    }
}

/// # Safety
/// Input must contain len readable UTF-8 bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_identifier_v1(data: *const u8, len: usize) -> bool {
    if data.is_null() || len == 0 {
        return false;
    }
    std::str::from_utf8(unsafe { std::slice::from_raw_parts(data, len) })
        .is_ok_and(|id| id != "." && !id.contains("..") && !id.contains(['/', '\\', '\0']))
}

#[no_mangle]
pub extern "C" fn faber_icon_ico_dimension_v1(w: usize, h: usize) -> bool {
    w == h && (1..=256).contains(&w)
}
#[no_mangle]
pub extern "C" fn faber_icon_ico_count_v1(n: usize) -> u8 {
    match n {
        0 => 1,
        1..=65535 => 0,
        _ => 2,
    }
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct Frame {
    side: usize,
    len: usize,
}

fn directory(frames: &[Frame], out: &mut [u8]) -> bool {
    if faber_icon_ico_count_v1(frames.len()) != 0 || out.len() != 6 + 16 * frames.len() {
        return false;
    }
    out[..4].copy_from_slice(&[0, 0, 1, 0]);
    out[4..6].copy_from_slice(&(frames.len() as u16).to_le_bytes());
    let mut off = out.len() as u32;
    for (entry, frame) in out[6..].as_chunks_mut::<16>().0.iter_mut().zip(frames) {
        if !faber_icon_ico_dimension_v1(frame.side, frame.side) {
            return false;
        }
        let Ok(len) = u32::try_from(frame.len) else {
            return false;
        };
        let Some(next) = off.checked_add(len) else {
            return false;
        };
        entry[..8].copy_from_slice(&[frame.side as u8, frame.side as u8, 0, 0, 1, 0, 32, 0]);
        entry[8..12].copy_from_slice(&len.to_le_bytes());
        entry[12..].copy_from_slice(&off.to_le_bytes());
        off = next;
    }
    true
}

/// # Safety
/// Inputs are n readable frame descriptors and an independent writable buffer of len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_ico_v1(
    frames: *const Frame,
    n: usize,
    out: *mut u8,
    len: usize,
) -> bool {
    if frames.is_null() || out.is_null() || faber_icon_ico_count_v1(n) != 0 || len != 6 + 16 * n {
        return false;
    }
    unsafe {
        directory(
            std::slice::from_raw_parts(frames, n),
            std::slice::from_raw_parts_mut(out, len),
        )
    }
}
#[test]
fn ico_bounds() {
    assert!(faber_icon_ico_dimension_v1(256, 256));
    assert!(!faber_icon_ico_dimension_v1(257, 257));
    assert_eq!(faber_icon_ico_count_v1(65536), 2);
    let mut out = [0; 38];
    let a = Frame { side: 16, len: 42 };
    let b = Frame {
        side: 256,
        len: 400,
    };
    assert!(directory(&[a, b], &mut out));
    assert_eq!(&out[18..26], &[38, 0, 0, 0, 0, 0, 0, 0]);
    assert_eq!(&out[34..], &[80, 0, 0, 0]);
    assert!(!directory(
        &[
            a,
            Frame {
                len: u32::MAX as usize,
                ..b
            }
        ],
        &mut out
    ));
}
