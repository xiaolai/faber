//! Evidence must identify all three columns before a board may report success.
pub fn availability(full: bool, unique: bool, frames: bool, issues: bool, warnings: bool) -> bool {
    full && unique && frames && !issues && !warnings
}
#[no_mangle]
pub extern "C" fn faber_parity_available_v1(
    columns: usize,
    browsers: usize,
    frames: usize,
    issues: bool,
    warnings: bool,
) -> bool {
    availability(
        columns == 3,
        browsers == columns,
        frames == columns,
        issues,
        warnings,
    )
}
#[no_mangle]
pub extern "C" fn faber_parity_mark_v1(
    prior: bool,
    same: bool,
    current: bool,
    frame: bool,
    source: bool,
    notes: usize,
) -> u8 {
    match (prior, same, current && frame && source, notes) {
        (true, true, _, _) => 1,
        (true, false, _, _) => 2,
        (_, _, false, _) => 3,
        (_, _, _, 128..) => 4,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_peer_v1(
    origin: bool,
    unique: bool,
    same: bool,
    matches: usize,
) -> u8 {
    if origin {
        1
    } else if unique && same && matches == 1 {
        2
    } else {
        0
    }
}
pub fn sample(
    viewport: bool,
    version: bool,
    address: bool,
    scroll: bool,
    budget: bool,
    pixels: bool,
) -> bool {
    viewport && version && address && scroll && budget && pixels
}
#[no_mangle]
pub extern "C" fn faber_parity_budget_v1(bytes: usize, maximum: usize) -> bool {
    let encoded = bytes.div_ceil(3).saturating_mul(4).saturating_add(2);
    bytes > 0 && bytes <= 8 * 1024 * 1024 && encoded < maximum.saturating_sub(8192)
}
#[repr(C)]
pub struct Surface {
    width: i64,
    height: i64,
    expected_width: i64,
    expected_height: i64,
    png_width: i64,
    png_height: i64,
    scroll: f64,
    version: bool,
    address: bool,
    budget: bool,
    verify: bool,
}
#[no_mangle]
pub extern "C" fn faber_parity_sample_v1(s: Surface) -> bool {
    let expected = (s.expected_width, s.expected_height);
    sample(
        expected == (s.width, s.height),
        s.version,
        s.address,
        (0.0..=1.0).contains(&s.scroll),
        s.budget,
        s.png_width > 0
            && s.png_height > 0
            && (s.verify || expected == (s.png_width, s.png_height)),
    )
}
#[repr(C)]
pub struct Box2D {
    x: f64,
    y: f64,
    w: f64,
    h: f64,
}
/// # Safety
/// Pointer addresses count initialized rectangles for this call only.
#[no_mangle]
pub unsafe extern "C" fn faber_parity_hit_v1(
    rects: *const Box2D,
    count: usize,
    x: f64,
    y: f64,
    width: i64,
    height: i64,
) -> usize {
    if rects.is_null() || count > isize::MAX as usize / std::mem::size_of::<Box2D>() {
        return count;
    }
    let (px, py) = (x * width as f64, y * height as f64);
    let mut best = (count, f64::INFINITY);
    for (i, b) in unsafe { std::slice::from_raw_parts(rects, count) }
        .iter()
        .enumerate()
    {
        let area = b.w * b.h;
        if b.w > 0.
            && b.h > 0.
            && b.x <= px
            && px <= b.x + b.w
            && b.y <= py
            && py <= b.y + b.h
            && area < best.1
        {
            best = (i, area)
        }
    }
    best.0
}
#[no_mangle]
pub extern "C" fn faber_parity_limit_v1(kind: u8) -> usize {
    match kind {
        0 => 150,
        1 => 8,
        2 => 24,
        _ => 0,
    }
}
#[test]
fn sparse_and_duplicate_boards_never_pass() {
    for args in [(0, 0, 0), (2, 2, 2), (3, 2, 3), (3, 3, 2)] {
        assert!(!faber_parity_available_v1(
            args.0, args.1, args.2, false, false
        ));
    }
    assert!(faber_parity_available_v1(3, 3, 3, false, false));
    assert!(!faber_parity_budget_v1(usize::MAX, usize::MAX));
    assert!(!faber_parity_budget_v1(1024, 1024));
    assert_eq!(
        faber_parity_mark_v1(true, true, false, false, false, 128),
        1
    );
    assert_eq!(faber_parity_mark_v1(false, false, true, true, true, 128), 4);
    let boxes = [
        Box2D {
            x: 0.,
            y: 0.,
            w: 100.,
            h: 100.,
        },
        Box2D {
            x: 40.,
            y: 40.,
            w: 12.,
            h: 12.,
        },
    ];
    assert_eq!(
        unsafe { faber_parity_hit_v1(boxes.as_ptr(), 2, 0.5, 0.5, 100, 100) },
        1
    );
}

/// 0 discard, 1 align, 2 skip ambiguous key, 3 compare.
#[no_mangle]
pub extern "C" fn faber_parity_group_v1(
    digest: bool,
    warned: bool,
    url: bool,
    aligned: bool,
    max_count: usize,
    present: bool,
) -> u8 {
    if !digest || warned {
        0
    } else if !url || !aligned {
        1
    } else if max_count > 1 || !present {
        2
    } else {
        3
    }
}
/// # Safety
/// The tag points to len readable bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_parity_control_v1(tag: *const u8, len: usize) -> bool {
    if tag.is_null() || !(1..=8).contains(&len) {
        return false;
    }
    matches!(
        unsafe { std::slice::from_raw_parts(tag, len) },
        b"a" | b"button" | b"input" | b"select" | b"textarea"
    )
}
pub fn style_change(distinct: bool, pixels: bool, spread: bool) -> bool {
    distinct && (!pixels || spread)
}
/// # Safety
/// The byte buffer must contain len readable bytes. Each present UTF-8
/// value starts with 1, each missing value with 0. Lengths include that byte.
#[no_mangle]
pub unsafe extern "C" fn faber_parity_css_v1(
    data: *const u8,
    len: usize,
    sizes: *const usize,
    count: usize,
) -> bool {
    if data.is_null() || sizes.is_null() || count < 2 || count > len {
        return false;
    }
    let mut rest = unsafe { std::slice::from_raw_parts(data, len) };
    let mut first = None;
    let (mut different, mut pixels) = (false, true);
    let (mut min, mut max) = (f64::INFINITY, f64::NEG_INFINITY);
    for &size in unsafe { std::slice::from_raw_parts(sizes, count) } {
        let Some((value, tail)) = rest.split_at_checked(size) else {
            return false;
        };
        rest = tail;
        different |= *first.get_or_insert(value) != value;
        let number = value
            .strip_prefix(&[1])
            .and_then(|s| std::str::from_utf8(s).ok())
            .and_then(|s| s.strip_suffix("px"))
            .and_then(|s| s.parse::<f64>().ok())
            .filter(|n| n.is_finite());
        if let Some(n) = number {
            min = min.min(n);
            max = max.max(n)
        } else {
            pixels = false
        }
    }
    rest.is_empty() && style_change(different, pixels, crate::faber_parity_style_v1(max - min))
}

#[no_mangle]
pub extern "C" fn faber_parity_lane_v1(op: u8) -> u8 {
    match op {
        2 | 8 | 10 => 0,
        11 => 1,
        3 => 2,
        9 => 3,
        _ => 4,
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_lifecycle_v1(image: bool, capture: bool) -> u8 {
    if image {
        1
    } else if capture {
        0
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_resize_v1(url: bool, verify: bool, same: bool) -> bool {
    !url && (verify || same)
}
#[no_mangle]
pub extern "C" fn faber_parity_difference_v1(prior: bool, changed: bool) -> bool {
    !prior && changed
}
#[no_mangle]
pub extern "C" fn faber_parity_frame_source_v1(
    browser: bool,
    known: bool,
    revision: bool,
    bytes: bool,
    digest: bool,
) -> u8 {
    if !browser || !known || !revision || !bytes {
        0
    } else if !digest {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_parity_dimension_v1(height: bool, requested: usize) -> usize {
    match (requested, height) {
        (0, true) => 800,
        (0, false) => 1280,
        _ => requested,
    }
}
