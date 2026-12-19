//! RGBA texture fitting and border-connected foreground extraction.
type Rgb = [f64; 3];
type Pixel = [u8; 4];

pub fn texture_sample(alpha: u8, close: bool) -> u8 {
    if alpha < 240 {
        0
    } else if close {
        2
    } else {
        1
    }
}
pub fn strip_inset(size: usize) -> usize {
    if size < 64 {
        0
    } else {
        2
    }
}
pub fn flood_step(near: bool, band: bool, similar: bool) -> bool {
    near || (band && similar)
}
#[no_mangle]
pub extern "C" fn faber_icon_cutout_source_v1(alpha: bool, vision: bool, ready: bool) -> u8 {
    match (alpha, vision, ready) {
        (true, _, _) => 1,
        (_, true, false) => 2,
        (_, true, true) => 3,
        _ => 4,
    }
}

fn rgb(p: Pixel) -> Rgb {
    [p[0] as f64, p[1] as f64, p[2] as f64]
}
fn luma(p: Rgb) -> f64 {
    p[0] * 0.2126 + p[1] * 0.7152 + p[2] * 0.0722
}
fn dist(a: Rgb, b: Rgb) -> f64 {
    let d = |i: usize| (a[i] - b[i]).powi(2);
    (d(0) + d(1) + d(2)).sqrt()
}
fn median(samples: impl Iterator<Item = Pixel>) -> Option<Rgb> {
    let mut hist = [[0usize; 256]; 3];
    let mut count = 0;
    for pixel in samples {
        count += 1;
        for i in 0..3 {
            hist[i][pixel[i] as usize] += 1
        }
    }
    if count == 0 {
        return None;
    }
    Some(hist.map(|bins| {
        let mut n = 0;
        bins.iter()
            .position(|frequency| {
                n += frequency;
                n > count / 2
            })
            .unwrap_or(0) as f64
    }))
}
fn valid(w: usize, h: usize, len: usize) -> bool {
    len > 0
        && len <= 4 * (crate::MAX_CANVAS as usize).pow(2)
        && w.checked_mul(h).and_then(|n| n.checked_mul(4)) == Some(len)
}
/// # Safety
/// Caller grants read access to len RGBA bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_transparent_v1(
    data: *const u8,
    len: usize,
    threshold: u8,
    fraction: f64,
) -> bool {
    if data.is_null()
        || len == 0
        || len > isize::MAX as usize
        || !len.is_multiple_of(4)
        || !fraction.is_finite()
    {
        return false;
    }
    let pixels = unsafe { std::slice::from_raw_parts(data, len) }
        .as_chunks::<4>()
        .0;
    let n = (pixels.len() as f64 * fraction).ceil().max(1.) as usize;
    pixels
        .iter()
        .filter(|p| p[3] < threshold)
        .nth(n - 1)
        .is_some()
}

fn neighbors(i: usize, w: usize, n: usize) -> impl Iterator<Item = usize> {
    [
        (!i.is_multiple_of(w)).then(|| i - 1),
        (i % w + 1 < w).then_some(i + 1),
        i.checked_sub(w),
        (i + w < n).then_some(i + w),
    ]
    .into_iter()
    .flatten()
}

fn flood(px: &mut [Pixel], w: usize, tolerance: f64, soft: f64) -> bool {
    let n = px.len();
    let tolerance = tolerance.max(1.);
    let soft = soft.max(0.);
    let border = (0..n).filter(|i| *i < w || *i >= n - w || i % w == 0 || i % w == w - 1);
    let Some(bg) = median(border.clone().map(|i| px[i])) else {
        return false;
    };
    let mut marked = vec![false; n];
    let mut queue = std::collections::VecDeque::new();
    for i in border {
        if dist(rgb(px[i]), bg) <= tolerance + soft {
            marked[i] = true;
            queue.push_back(i)
        }
    }
    while let Some(i) = queue.pop_front() {
        for j in neighbors(i, w, n) {
            if marked[j] {
                continue;
            }
            let d = dist(rgb(px[j]), bg);
            if flood_step(
                d <= tolerance,
                d <= tolerance + soft,
                dist(rgb(px[i]), rgb(px[j])) <= soft.max(10.),
            ) {
                marked[j] = true;
                queue.push_back(j);
            }
        }
    }
    let mut found = false;
    for (i, p) in px.iter_mut().enumerate() {
        if marked[i] {
            *p = [0; 4];
            continue;
        }
        if soft > 0. && neighbors(i, w, n).any(|j| marked[j]) {
            let d = dist(rgb(*p), bg);
            if d < tolerance + 2. * soft {
                let factor = ((d - tolerance) / (soft * 2.).max(1.)).clamp(0., 1.);
                *p = p.map(|c| (c as f64 * factor).round() as u8);
            }
        }
        found |= p[3] > 8;
    }
    found
}

/// # Safety
/// Caller grants exclusive access to len RGBA bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_flood_v1(
    data: *mut u8,
    len: usize,
    w: usize,
    h: usize,
    tolerance: f64,
    soft: f64,
) -> bool {
    if data.is_null() || !valid(w, h, len) {
        return false;
    }
    flood(
        unsafe { std::slice::from_raw_parts_mut(data, len) }
            .as_chunks_mut::<4>()
            .0,
        w,
        tolerance,
        soft,
    )
}

#[repr(C)]
#[derive(Default, Debug, Clone, Copy)]
pub struct Profile {
    base: Rgb,
    dx: Rgb,
    dy: Rgb,
    sigma: f64,
}

fn analyze(px: &[Pixel], w: usize, h: usize) -> Option<Profile> {
    let size = w.min(h);
    let inset = strip_inset(size);
    let depth = (size / 10).max(2);
    let skip = depth.min(size / 5);
    let regions = [
        (skip..w - skip, inset..depth),
        (skip..w - skip, h - depth..h - inset),
        (inset..depth, skip..h - skip),
        (w - depth..w - inset, skip..h - skip),
    ];
    let strip = |(xs, ys): (std::ops::Range<usize>, std::ops::Range<usize>)| {
        ys.flat_map(move |y| xs.clone().map(move |x| y * w + x))
            .filter(|&i| texture_sample(px[i][3], false) > 0)
    };
    let reference = median(regions.clone().into_iter().flat_map(&strip).map(|i| px[i]))?;
    let mut retained = 0;
    let [top, bottom, left, right] = regions.clone().map(|region| {
        let mut distances: Vec<f64> = strip(region.clone())
            .map(|i| dist(rgb(px[i]), reference))
            .collect();
        let limit = if distances.len() < 4 {
            f64::INFINITY
        } else {
            let mid = distances.len() / 2;
            let median = *distances.select_nth_unstable_by(mid, f64::total_cmp).1;
            (median * 2.5 + 12.).max(24.)
        };
        let mut sum = [0.; 3];
        let mut count = 0;
        for i in strip(region) {
            let sample = rgb(px[i]);
            if dist(sample, reference) <= limit {
                for j in 0..3 {
                    sum[j] += sample[j]
                }
                count += 1;
            }
        }
        retained += count;
        if count == 0 {
            reference
        } else {
            sum.map(|s| s * (1. / count as f64))
        }
    });
    let inv = 1. / (1. - (inset + depth) as f64 / size as f64).max(0.25);
    let base = std::array::from_fn(|i| (top[i] + bottom[i] + left[i] + right[i]) * 0.25);
    let dx = std::array::from_fn(|i| (right[i] - left[i]) * inv);
    let dy = std::array::from_fn(|i| (bottom[i] - top[i]) * inv);
    let mut ss = 0.;
    let mut count = 0;
    for i in regions.into_iter().flat_map(strip) {
        let sample = rgb(px[i]);
        if texture_sample(px[i][3], dist(sample, reference) <= 48.) != 2 {
            continue;
        }
        let x = (i % w) as f64 / (w - 1) as f64 - 0.5;
        let y = (i / w) as f64 / (h - 1) as f64 - 0.5;
        let prediction = std::array::from_fn(|j| base[j] + dx[j] * x + dy[j] * y);
        ss += (luma(sample) - luma(prediction)).powi(2);
        count += 1;
    }
    let sigma = if retained > 1 && count > 1 {
        (ss / count as f64).sqrt().min(18.)
    } else {
        0.
    };
    Some(Profile {
        base,
        dx,
        dy,
        sigma,
    })
}

/// # Safety
/// Data is readable for len bytes and out is an independent writable profile.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_texture_v1(
    data: *const u8,
    len: usize,
    w: usize,
    h: usize,
    out: *mut Profile,
) -> bool {
    if data.is_null() || out.is_null() || w.min(h) < 4 || !valid(w, h, len) {
        return false;
    }
    let px = unsafe { std::slice::from_raw_parts(data, len) }
        .as_chunks::<4>()
        .0;
    let Some(profile) = analyze(px, w, h) else {
        return false;
    };
    unsafe { out.write(profile) };
    true
}

fn grain(x: u64, y: u64) -> f64 {
    let mut a = x.wrapping_mul(0x9E3779B97F4A7C15) ^ y.wrapping_mul(0xBF58476D1CE4E5B9);
    a = (a ^ (a >> 30)).wrapping_mul(0xBF58476D1CE4E5B9);
    a = (a ^ (a >> 27)).wrapping_mul(0x94D049BB133111EB);
    a ^= a >> 31;
    let mut b = a ^ 0xD6E8FEB86659FD93;
    b = (b ^ (b >> 30)).wrapping_mul(0x94D049BB133111EB);
    b ^= b >> 29;
    (a & 0xffff) as f64 / 65535. - (b & 0xffff) as f64 / 65535.
}

/// # Safety
/// Caller grants exclusive access to len RGBA bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_texture_fill_v1(
    data: *mut u8,
    len: usize,
    size: usize,
    p: Profile,
    strength: f64,
) -> bool {
    if data.is_null() || !valid(size, size, len) {
        return false;
    }
    let px = unsafe { std::slice::from_raw_parts_mut(data, len) }
        .as_chunks_mut::<4>()
        .0;
    let sigma = (p.sigma.max(1.8) * strength.max(0.)).min(16.);
    let denom = (size - 1).max(1) as f64;
    for (i, pixel) in px.iter_mut().enumerate() {
        let (x, y) = (i % size, i / size);
        let noise = if sigma > 0. {
            grain(x as u64, y as u64) * sigma
        } else {
            0.
        };
        let (u, v) = (x as f64 / denom - 0.5, y as f64 / denom - 0.5);
        for (j, c) in pixel[..3].iter_mut().enumerate() {
            *c = (p.base[j] + p.dy[j] * v + p.dx[j] * u + noise).round() as u8
        }
        pixel[3] = 255;
    }
    true
}
#[test]
fn border_and_texture() {
    let mut px = [[52, 75, 63, 255]; 100];
    px[55] = [255; 4];
    let profile = analyze(&px, 10, 10).unwrap();
    assert_eq!(profile.base, [52., 75., 63.]);
    assert_eq!(profile.sigma, 0.);
    assert!(flood(&mut px, 10, 36., 14.));
    assert_eq!(px[55], [255; 4]);
    assert_eq!(px[54], [0; 4]);
    assert!(analyze(&px, 10, 10).is_none());
    assert!(!flood(&mut [[32; 4]; 4], 2, 36., 14.));
}
