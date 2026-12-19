//! Bounds, layer placement and in-place tray pixel operations.
pub fn layer(canvas: bool, source: bool) -> u8 {
    match (canvas, source) {
        (false, _) => 1,
        (true, false) => 2,
        _ => 0,
    }
}
#[repr(C)]
pub struct Fit {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    pub error: u8,
}
#[no_mangle]
pub extern "C" fn faber_icon_layer_v1(
    width: usize,
    height: usize,
    target: i64,
    bleed: bool,
) -> Fit {
    let limit = crate::MAX_CANVAS as usize;
    let error = layer(
        target > 0 && target <= crate::MAX_CANVAS as i64,
        width
            .checked_mul(height)
            .is_some_and(|n| n > 0 && n <= limit * limit),
    );
    if error != 0 {
        return Fit {
            x: 0.,
            y: 0.,
            w: 0.,
            h: 0.,
            error,
        };
    }
    let t = target as f64;
    let (w, h) = (width as f64, height as f64);
    if bleed {
        let scale = (t / w).max(t / h);
        let (w, h) = (w * scale, h * scale);
        Fit {
            x: (t - w) / 2.,
            y: (t - h) / 2.,
            w,
            h,
            error,
        }
    } else {
        let (w, h) = if w >= h {
            (t, (h * t / w).round().max(1.))
        } else {
            ((w * t / h).round().max(1.), t)
        };
        Fit {
            x: ((t - w) / 2.).floor(),
            y: ((t - h) / 2.).floor(),
            w,
            h,
            error,
        }
    }
}
pub fn tray_style(template: bool, style: u8) -> u8 {
    match (template, style) {
        (false, _) => 0,
        (_, 2 | 3) => style,
        _ => 1,
    }
}
pub fn work_size(size: u64, style: u8) -> u64 {
    if matches!(style, 2 | 3) {
        size.max(64)
    } else {
        size
    }
}
pub fn edge_width(size: u64) -> usize {
    if size <= 24 {
        2
    } else {
        1
    }
}
pub fn cutout(opaque: u64, ratio: bool, size: u64, width: u64) -> u8 {
    if opaque < 16 || !ratio {
        0
    } else if size <= 24 && width >= 48 {
        2
    } else {
        1
    }
}
#[repr(C)]
pub struct TrayPlan {
    size: usize,
    scale: f64,
    threshold: f64,
    mode: u8,
}
#[no_mangle]
pub extern "C" fn faber_icon_tray_plan_v1(
    template: bool,
    style: u8,
    target: usize,
    scale: f64,
    threshold: f64,
) -> TrayPlan {
    let mode = tray_style(template, style);
    TrayPlan {
        mode,
        size: work_size(target as u64, mode) as usize,
        scale: crate::document_host::faber_icon_clamp_v1(2, scale),
        threshold: if mode == 3 {
            threshold.min(0.12)
        } else {
            threshold
        },
    }
}
#[repr(C)]
pub struct Dot {
    x: f64,
    y: f64,
    d: f64,
    halo: f64,
}
#[no_mangle]
pub extern "C" fn faber_icon_dot_v1(width: usize, height: usize) -> Dot {
    let dim = width.min(height) as f64;
    let d = (dim * 0.28).round().max(4.);
    let halo = (dim * 0.06).round().max(1.);
    let y = (dim * 0.04).round().max(0.5);
    Dot {
        x: width as f64 - d - y,
        y,
        d,
        halo,
    }
}
fn light(p: &[u8; 4]) -> f64 {
    let alpha = f64::from(p[3]) / 255.;
    let c = |i: usize| (f64::from(p[i]) / 255. / alpha).min(1.);
    0.2126 * c(0) + 0.7152 * c(1) + 0.0722 * c(2)
}
fn interior(w: usize, h: usize, r: usize, mut visit: impl FnMut(usize)) {
    for y in r..h.saturating_sub(r) {
        for x in r..w.saturating_sub(r) {
            visit(y * w + x)
        }
    }
}
fn detail(px: &mut [[u8; 4]], w: usize, h: usize, size: u64) {
    let opaque = |i: usize| px[i][3] >= 128;
    let mut samples: Vec<_> = px.iter().filter(|p| p[3] >= 128).map(light).collect();
    if samples.is_empty() {
        return;
    }
    let n = samples.len();
    let body = *samples.select_nth_unstable_by(n / 2, f64::total_cmp).1;
    let mut raw = vec![0.; px.len()];
    let mut count = 0;
    interior(w, h, 1, |i| {
        if ![i, i - 1, i + 1, i - w, i + w].into_iter().all(opaque) {
            return;
        }
        let d = (light(&px[i]) - body).abs();
        if d >= 0.20 {
            count += 1;
        }
        let t = ((d - 0.15) / 0.13).clamp(0., 1.);
        raw[i] = t * t * (3. - 2. * t);
    });
    let ratio = count as f64 / n as f64;
    let action = cutout(n as u64, (0.003..=0.45).contains(&ratio), size, w as u64);
    if action == 0 {
        return;
    }
    let mut cuts = raw.clone();
    if action == 2 {
        interior(w, h, 1, |i| {
            if !opaque(i) {
                return;
            }
            let max = raw[i - 1].max(raw[i + 1]).max(raw[i - w]).max(raw[i + w]);
            if max > 0.65 {
                cuts[i] = cuts[i].max(0.85 * max)
            }
        });
    }
    for (p, cut) in px.iter_mut().zip(cuts) {
        if cut > 0. {
            for v in p {
                *v = (f64::from(*v) * (1. - cut)).round() as u8;
            }
        }
    }
}
fn outline(px: &mut [[u8; 4]], w: usize, h: usize, size: u64) {
    let mut edges = vec![0.; px.len()];
    let a = |i: usize| f64::from(px[i][3]) / 255.;
    interior(w, h, 1, |i| {
        let alpha = (a(i + 1) - a(i - 1)).hypot(a(i + w) - a(i - w));
        let luma = if [i, i - 1, i + 1, i - w, i + w]
            .into_iter()
            .all(|j| a(j) > 0.5)
        {
            (light(&px[i + 1]) - light(&px[i - 1])).hypot(light(&px[i + w]) - light(&px[i - w]))
                * 1.4
        } else {
            0.
        };
        edges[i] = alpha.max(luma).min(1.);
    });
    let r = edge_width(size);
    let mut thick = edges.clone();
    interior(w, h, r, |i| {
        for row in 0..=2 * r {
            let start = i - r * w - r + row * w;
            for val in &edges[start..=start + 2 * r] {
                thick[i] = thick[i].max(*val);
            }
        }
    });
    for (p, e) in px.iter_mut().zip(thick) {
        *p = [(e * 255.).round() as u8; 4];
    }
}
#[repr(C)]
pub struct Mask {
    w: usize,
    h: usize,
    target: usize,
    threshold: f64,
    r: f64,
    g: f64,
    b: f64,
    mode: u8,
}
/// # Safety
/// The caller grants exclusive access to n bytes of tightly packed RGBA data.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_mask_v1(p: *mut u8, n: usize, m: Mask) -> bool {
    if p.is_null()
        || n == 0
        || n > isize::MAX as usize
        || m.w.checked_mul(m.h).and_then(|v| v.checked_mul(4)) != Some(n)
    {
        return false;
    }
    let px = unsafe { std::slice::from_raw_parts_mut(p, n) }
        .as_chunks_mut::<4>()
        .0;
    match m.mode {
        1 | 4 => {
            let cut =
                (crate::document_host::faber_icon_clamp_v1(3, m.threshold) * 255.).round() as u8;
            for p in px {
                let a = if m.mode == 4 {
                    p[3]
                } else {
                    crate::optics::faber_icon_alpha_v1(p[3], cut, 28)
                };
                let c = |v: f64| {
                    (crate::document_host::faber_icon_clamp_v1(0, v) * f64::from(a)).round() as u8
                };
                *p = [c(m.r), c(m.g), c(m.b), a];
            }
        }
        2 => detail(px, m.w, m.h, m.target as u64),
        3 => outline(px, m.w, m.h, m.target as u64),
        _ => return false,
    }
    true
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fit_bounds() {
        assert_eq!(faber_icon_layer_v1(8, 4, 32, false).y, 8.);
        assert_eq!(faber_icon_layer_v1(8, 4, 32, true).x, -16.);
        assert_ne!(faber_icon_layer_v1(8, 4, 4097, true).error, 0);
        assert_ne!(faber_icon_layer_v1(usize::MAX, 4, 32, false).error, 0);
    }
    #[test]
    fn cutout_preserves_boundary() {
        let mut px = [[255; 4]; 64];
        px[0] = [0, 0, 0, 255];
        px[35] = [0, 0, 0, 255];
        detail(&mut px, 8, 8, 8);
        assert_eq!(px[35][3], 0);
        assert_eq!(px[0][3], 255);
        outline(&mut px, 8, 8, 8);
        assert_eq!(px[35][3], 255);
    }
}
