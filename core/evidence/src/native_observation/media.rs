use super::*;

#[derive(Default)]
#[repr(C)]
pub struct Packet {
    status: u8,
    begin: usize,
    end: usize,
    searched: usize,
    width: usize,
    height: usize,
    serial: u32,
}

fn next(bytes: &[u8], format: u8, sequence: u32, searched: usize) -> Packet {
    let mut out = Packet::default();
    if bytes.len() > 40 * 1024 * 1024 {
        out.status = 5;
        return out;
    }
    if format == 2 {
        if bytes.len() < 16 {
            return out;
        }
        let word =
            |i: usize| u32::from_be_bytes([bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]]);
        out.width = word(4) as usize;
        out.height = word(8) as usize;
        out.serial = word(12);
        let pixels = out.width.saturating_mul(out.height);
        out.begin = 16;
        out.end = pixels.saturating_mul(4).saturating_add(16);
        let valid = (1..=8192).contains(&out.width)
            && (1..=8192).contains(&out.height)
            && pixels <= 8_388_608;
        out.status = faber_observe_rgba_frame_v1(
            bytes.starts_with(b"FSC1"),
            valid,
            out.serial > sequence,
            bytes.len() >= out.end,
        );
        return out;
    }
    let (start, end): (&[u8], &[u8]) = if format == 0 {
        (&[255, 216], &[255, 217])
    } else {
        (b"\x89PNG\r\n\x1a\n", b"IEND\xaeB\x60\x82")
    };
    let begin = bytes.windows(start.len()).position(|w| w == start);
    let finish = begin.and_then(|offset| {
        let scan = (offset + start.len()).max(searched).min(bytes.len());
        bytes[scan..]
            .windows(end.len())
            .position(|w| w == end)
            .map(|i| i + scan + end.len())
    });
    out.status = match faber_observe_compressed_frame_v1(
        begin.is_some(),
        bytes.len() > 8192,
        finish.is_some(),
    ) {
        1 => 4,
        2 => 3,
        _ => 0,
    };
    out.begin = begin.unwrap_or(0);
    out.end = finish.unwrap_or(0);
    if begin.is_some() && finish.is_none() {
        out.searched = bytes.len().saturating_sub(end.len() - 1);
    }
    out
}

/// # Safety
/// The buffer must remain readable during the call.
#[no_mangle]
pub unsafe extern "C" fn faber_observe_packet_v1(
    data: *const u8,
    len: usize,
    format: u8,
    sequence: u32,
    searched: usize,
) -> Packet {
    if data.is_null() || len > isize::MAX as usize {
        return Packet::default();
    }
    next(
        unsafe { std::slice::from_raw_parts(data, len) },
        format,
        sequence,
        searched,
    )
}
#[no_mangle]
pub extern "C" fn faber_observe_decoded_v1(width: isize, height: isize, bytes: usize) -> bool {
    bytes <= 32 * 1024 * 1024
        && (1..=65535).contains(&width)
        && (1..=65535).contains(&height)
        && width.saturating_mul(height) <= 33_554_432
}
#[no_mangle]
pub extern "C" fn faber_observe_density_v1(density: f64) -> f64 {
    if (60.0..=1600.).contains(&density) {
        density / 160.
    } else {
        0.
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_coord_v1(point: f64, scale: f64) -> f64 {
    let px = point * scale;
    if (0.0..=65535.).contains(&px) {
        px
    } else {
        -1.
    }
}
#[no_mangle]
pub extern "C" fn faber_observe_viewport_v1(
    width: f64,
    height: f64,
    image_width: isize,
    image_height: isize,
) -> f64 {
    let scale = image_width as f64 / width;
    if (0.1..=8.).contains(&scale) && (height * scale - image_height as f64).abs() <= 3. {
        scale
    } else {
        0.
    }
}
#[repr(C)]
#[derive(Default)]
pub struct Rect {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
    valid: bool,
}
#[no_mangle]
pub extern "C" fn faber_observe_fold_v1(
    left: f64,
    top: f64,
    right: f64,
    bottom: f64,
    width: f64,
    height: f64,
    rotation: isize,
    scale: f64,
) -> Rect {
    if !faber_observe_fold_valid_v1(
        (0.0..=65535.).contains(&width) && (0.0..=65535.).contains(&height),
        0. <= left
            && left <= right
            && right <= width
            && 0. <= top
            && top <= bottom
            && bottom <= height,
        right > left || bottom > top,
        scale > 0. && scale.is_finite(),
    ) {
        return Rect::default();
    }
    let (w, h) = (right - left, bottom - top);
    let (x, y, w, h) = match rotation {
        0 => (left, top, w, h),
        1 => (top, width - right, h, w),
        2 => (width - right, height - bottom, w, h),
        3 => (height - bottom, left, h, w),
        _ => return Rect::default(),
    };
    Rect {
        x: x / scale,
        y: y / scale,
        w: w / scale,
        h: h / scale,
        valid: true,
    }
}
#[test]
fn split_and_stale_frames() {
    let bytes = b"header\xff\xd8x\xff\xd9\xff\xd8y\xff\xd9";
    let before = next(&bytes[..10], 0, 0, 0);
    assert_eq!(before.status, 0);
    let after = next(bytes, 0, 0, before.searched);
    assert_eq!((after.status, after.begin, after.end), (3, 6, 11));
    assert_eq!(next(&bytes[after.end..], 0, 0, 0).end, 5);
    let mut rgba = *b"FSC1\0\0\0\x01\0\0\0\x01\0\0\0\x02abcd";
    assert_eq!(next(&rgba, 2, 1, 0).status, 3);
    assert_eq!(next(&rgba, 2, 2, 0).status, 2);
    rgba[4..12].fill(255);
    assert_eq!(next(&rgba, 2, 1, 0).status, 2);
    rgba[0] = 0;
    assert_eq!(next(&rgba, 2, 1, 0).status, 1);
}
#[test]
fn fold_coordinates() {
    let r = faber_observe_fold_v1(2., 3., 5., 6., 20., 30., 1, 2.);
    assert!(r.valid);
    assert_eq!((r.x, r.y, r.w, r.h), (1.5, 7.5, 1.5, 1.5));
    assert!(!faber_observe_fold_v1(2., 3., 5., 6., 20., 30., 1, f64::NAN).valid);
    assert_eq!(faber_observe_coord_v1(65536., 1.), -1.);
    assert_eq!(faber_observe_viewport_v1(8., 10., 16, 24), 0.);
}
