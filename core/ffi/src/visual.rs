use faber_visual::{coverage, Canvases};

#[repr(C)]
pub struct VisualMetrics {
    evaluated: usize,
    changed: usize,
    ssim: f64,
    status: u32,
}

/// # Safety
/// Inputs remain readable for the call (width * height RGBA pixels and
/// optional mask byte per pixel). Non-null heatmap must be exclusively
/// writable for the same RGBA extent. No pointer survives the call.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_compare_v1(
    before: *const u8,
    after: *const u8,
    width: usize,
    height: usize,
    mask: *const u8,
    heatmap: *mut u8,
    tolerance: u8,
    allow_sparse: u8,
) -> VisualMetrics {
    let invalid = VisualMetrics {
        evaluated: 0,
        changed: 0,
        ssim: 0.,
        status: 3,
    };
    let Some(n) = width.checked_mul(height) else {
        return invalid;
    };
    if n == 0 || n > isize::MAX as usize / 4 || before.is_null() || after.is_null() {
        return invalid;
    }
    let pair = Canvases {
        width,
        height,
        before: unsafe { std::slice::from_raw_parts(before, n * 4) },
        after: unsafe { std::slice::from_raw_parts(after, n * 4) },
        mask: if mask.is_null() {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(mask, n) }
        },
    };
    let output =
        (!heatmap.is_null()).then(|| unsafe { std::slice::from_raw_parts_mut(heatmap, n * 4) });
    let Some(metrics) = pair.compare(tolerance, output) else {
        return invalid;
    };
    let mut status = coverage(metrics.evaluated as u64, n as u64, allow_sparse != 0) as u32;
    if status == 0 && metrics.ssim.is_none() {
        status = 1;
    }
    VisualMetrics {
        evaluated: metrics.evaluated,
        changed: metrics.changed,
        ssim: metrics.ssim.unwrap_or_default(),
        status,
    }
}

use faber_visual::visual_policy::*;
use std::ffi::{c_char, CStr, CString};
#[no_mangle]
pub extern "C" fn faber_visual_valid_v1(region: Region) -> bool {
    region.valid()
}
#[no_mangle]
pub extern "C" fn faber_visual_contains_v1(region: Region, x: i64, y: i64) -> bool {
    region.contains(x, y)
}
#[no_mangle]
pub extern "C" fn faber_visual_threshold_v1(t: f64) -> bool {
    (0.0..=1.).contains(&t)
}
#[no_mangle]
pub extern "C" fn faber_visual_directory_v1(a: bool, b: bool, da: bool, db: bool) -> bool {
    pairing(a, b) == 3 && (da || db)
}
#[no_mangle]
pub extern "C" fn faber_visual_pair_v1(a: bool, b: bool) -> u8 {
    pairing(a, b)
}
#[no_mangle]
pub extern "C" fn faber_visual_decide_v1(
    m: VisualMetrics,
    limit: f64,
    has_min: bool,
    min: f64,
    a: u64,
    b: u64,
) -> Decision {
    verdict(
        m.changed as f64 / m.evaluated as f64,
        m.ssim,
        limit,
        has_min.then_some(min),
        a,
        b,
    )
}
#[no_mangle]
pub extern "C" fn faber_visual_grid_v1(
    n: usize,
    cols: isize,
    w: isize,
    h: isize,
    title: bool,
) -> Grid {
    grid(n, cols.max(0) as usize, w, h, title).unwrap_or_default()
}

unsafe fn borrowed<'a, T>(p: *const T, n: usize) -> &'a [T] {
    let elem = std::mem::size_of::<T>();
    if n == 0 || p.is_null() || (elem > 0 && n > isize::MAX as usize / elem) {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(p, n) }
    }
}
/// # Safety
/// Mask must be exclusively writable for w*h bytes, regions readable for n entries.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_mask_v1(
    mask: *mut u8,
    w: usize,
    h: usize,
    regions: *const Region,
    n: usize,
) {
    let Some(size) = w.checked_mul(h).filter(|&s| s <= isize::MAX as usize) else {
        return;
    };
    if mask.is_null() {
        return;
    }
    let bytes = unsafe { std::slice::from_raw_parts_mut(mask, size) };
    bytes.fill(0);
    for r in unsafe { borrowed(regions, n) } {
        r.paint(w, h, bytes)
    }
}
/// # Safety
/// Readable input regions and distinct output space for n+m regions.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_merge_v1(
    base: *const Region,
    n: usize,
    extra: *const Region,
    m: usize,
    out: *mut Region,
) -> usize {
    if out.is_null() {
        return 0;
    }
    let v = merge_regions(unsafe { borrowed(base, n) }, unsafe { borrowed(extra, m) });
    unsafe { std::ptr::copy_nonoverlapping(v.as_ptr(), out, v.len()) }
    v.len()
}
/// # Safety
/// Gray must contain 72 readable bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_dhash_v1(gray: *const [u8; 72]) -> u64 {
    unsafe { gray.as_ref() }.map_or(0, dhash)
}
/// # Safety
/// Items must contain n readable decisions.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_summary_v1(
    items: *const Decision,
    n: usize,
    total: usize,
) -> Summary {
    summarize(unsafe { borrowed(items, n) }, total)
}
/// # Safety
/// Frames must contain n readable entries in before/after pairs.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_movement_v1(frames: *const Frame, n: usize) -> Movement {
    movement(unsafe { borrowed(frames, n) })
}
unsafe fn string<'a>(p: *const c_char) -> &'a str {
    if p.is_null() {
        ""
    } else {
        unsafe { CStr::from_ptr(p) }.to_str().unwrap_or_default()
    }
}
fn owned(s: Option<String>) -> *mut c_char {
    s.and_then(|s| CString::new(s).ok())
        .map_or(std::ptr::null_mut(), CString::into_raw)
}
/// # Safety
/// Input must be a valid C string.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_png_v1(name: *const c_char, sheet: bool) -> bool {
    png(unsafe { string(name) }, sheet)
}
/// # Safety
/// Input must be a valid C string.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_platform_v1(name: *const c_char) -> *mut c_char {
    owned(platform(unsafe { string(name) }).map(String::from))
}
/// # Safety
/// Input must be a valid C string.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_component_v1(name: *const c_char) -> *mut c_char {
    owned(component(unsafe { string(name) }))
}
/// # Safety
/// Inputs must be valid C strings.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_baseline_v1(
    p: *const c_char,
    n: *const c_char,
    t: *const c_char,
    pos: *const c_char,
    kind: u8,
) -> *mut c_char {
    owned(unsafe { baseline(string(p), string(n), string(t), string(pos), kind) })
}
/// # Safety
/// Accepts a previously unreleased pointer returned by this module.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_release_v1(p: *mut c_char) {
    if !p.is_null() {
        drop(unsafe { CString::from_raw(p) })
    }
}
/// # Safety
/// Borrowed bytes and lengths must hold len and count elements. Output must
/// be distinct and writable for count pairs.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_align_v1(
    bytes: *const u8,
    len: usize,
    lengths: *const usize,
    count: usize,
    split: usize,
    output: *mut Pair,
) -> usize {
    if count == 0
        || split > count
        || lengths.is_null()
        || output.is_null()
        || len > isize::MAX as usize
        || count > isize::MAX as usize / std::mem::size_of::<Pair>()
    {
        return 0;
    }
    let mut bytes = unsafe { borrowed(bytes, len) };
    let mut names = Vec::with_capacity(count);
    for &size in unsafe { borrowed(lengths, count) } {
        let Some((name, rest)) = bytes.split_at_checked(size) else {
            return 0;
        };
        names.push(name);
        bytes = rest;
    }
    if !bytes.is_empty() {
        return 0;
    }
    let pairs = align(&names, split);
    unsafe { std::ptr::copy_nonoverlapping(pairs.as_ptr(), output, pairs.len()) }
    pairs.len()
}
/// # Safety
/// Both arguments must be valid borrowed C strings or null.
#[no_mangle]
pub unsafe extern "C" fn faber_visual_label_v1(
    path: *const c_char,
    parent: *const c_char,
) -> *mut c_char {
    owned(unsafe { label(string(path), string(parent)) })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn borrowed_rejects_null_and_oversized_lengths() {
        let data = [1u32, 2, 3];
        assert_eq!(unsafe { borrowed(data.as_ptr(), data.len()) }, &data);
        assert_eq!(unsafe { borrowed::<u32>(std::ptr::null(), 2) }, &[]);
        assert_eq!(unsafe { borrowed(data.as_ptr(), 0) }, &[]);
        let over_u32 = isize::MAX as usize / std::mem::size_of::<u32>() + 1;
        assert_eq!(unsafe { borrowed(data.as_ptr(), over_u32) }, &[]);
        assert_eq!(unsafe { borrowed(data.as_ptr(), usize::MAX) }, &[]);

        // Entrypoints delegating to borrowed<T> treat oversized counts as empty slices.
        let mut mask = [1u8; 4];
        let region = Region {
            x: 0,
            y: 0,
            width: 2,
            height: 2,
        };
        let over_region = isize::MAX as usize / std::mem::size_of::<Region>() + 1;
        unsafe { faber_visual_mask_v1(mask.as_mut_ptr(), 2, 2, &region, over_region) };
        assert_eq!(mask, [0; 4]);

        let mut merged = [region; 1];
        assert_eq!(
            unsafe {
                faber_visual_merge_v1(
                    &region,
                    over_region,
                    std::ptr::null(),
                    0,
                    merged.as_mut_ptr(),
                )
            },
            0
        );
    }
}
