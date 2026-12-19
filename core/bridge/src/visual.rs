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
