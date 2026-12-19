//! Decisions shared across native hosts. Signature checks and file I/O stay native.
#[no_mangle]
pub extern "C" fn faber_update_destination_v1(
    enabled: bool,
    busy: bool,
    available: bool,
    download: bool,
    signed: bool,
    page: bool,
) -> u8 {
    match (enabled, busy, available, download, signed, page) {
        (false, ..) => 1,
        (_, true, ..) | (_, _, false, ..) => 0,
        (_, _, _, true, true, _) => 2,
        (_, _, _, _, _, true) => 3,
        (_, _, _, true, _, _) => 4,
        _ => 5,
    }
}
#[no_mangle]
pub extern "C" fn faber_update_checks_v1(
    enabled: bool,
    fixture: bool,
    started: bool,
    failure: bool,
    disabled: bool,
) -> u8 {
    match (enabled, fixture, started, failure, disabled) {
        (false, ..) => 0,
        (_, true, ..) => 1,
        (_, _, true, ..) => 0,
        (_, _, _, true, _) => 2,
        (_, _, _, _, true) => 0,
        _ => 3,
    }
}
pub fn construct(apple: bool, ios: bool, mac: bool, phone: bool, desktop: bool) -> bool {
    !apple || ios == mac || !(phone && mac || desktop && ios)
}
pub fn native(text: &str, apple: bool, column: u8) -> bool {
    let text = text.to_lowercase();
    let has = |words: &[&str]| words.iter().any(|s| text.contains(s));
    construct(
        apple,
        has(&["ios", "iphone", "tabview", "44pt", "44x44"]),
        has(&[
            "macos",
            "mac ",
            "navigationsplitview",
            "inspector",
            "toolbar",
            "glass",
            "hiddentitlebar",
        ]),
        column == 1,
        column == 2,
    )
}
pub fn link(href: bool, positive: bool, visible: bool, hit: bool, preferred: bool) -> u8 {
    if href && positive && visible {
        1 + u8::from(hit && preferred)
    } else {
        0
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct LinkBounds {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    pub eligible: bool,
}
impl LinkBounds {
    pub fn decision(&self, w: f64, h: f64, px: f64, py: f64, best: f64) -> u8 {
        let right = self.x + self.w;
        let bottom = self.y + self.h;
        let area = self.w * self.h;
        link(
            self.eligible,
            self.w > 0. && self.h > 0. && area.is_finite(),
            right > 0. && bottom > 0. && self.x < w && self.y < h && w > 0. && h > 0.,
            (self.x..=right).contains(&px) && (self.y..=bottom).contains(&py),
            area < best,
        )
    }
}
pub fn crop(digest: bool, root: bool, shards: bool) -> bool {
    digest && root && shards
}
pub fn after_path(path: &str, after: &str) -> Option<String> {
    let (root, suffix) = path.rsplit_once("/sha256/")?;
    let parts: Vec<_> = suffix.split('/').collect();
    let hex = |s: &str, n| s.len() == n && s.bytes().all(|b| b.is_ascii_hexdigit());
    let safe = path.starts_with('/')
        && !path.contains('\0')
        && !root.split('/').any(|part| matches!(part, "." | ".."));
    let valid = parts.len() == 3 && hex(parts[0], 2) && hex(parts[1], 2) && hex(parts[2], 64);
    if !crop(hex(after, 64), safe, valid) {
        return None;
    }
    Some(format!(
        "{root}/sha256/{}/{}/{after}",
        &after[..2],
        &after[2..4]
    ))
}
/// # Safety
/// The caller supplies a valid array for count entries and disjoint output storage
/// for count visibility flags. No pointers are retained.
#[no_mangle]
pub unsafe extern "C" fn faber_link_selection_v1(
    rects: *const LinkBounds,
    count: usize,
    w: f64,
    h: f64,
    x: f64,
    y: f64,
    visible: *mut u8,
) -> usize {
    if rects.is_null()
        || visible.is_null()
        || count > isize::MAX as usize / std::mem::size_of::<LinkBounds>()
    {
        return count;
    }
    let mut best = f64::INFINITY;
    let mut selected = count;
    for (i, r) in unsafe { std::slice::from_raw_parts(rects, count) }
        .iter()
        .enumerate()
    {
        let decision = r.decision(w, h, x * w, y * h, best);
        unsafe {
            visible.add(i).write((decision != 0).into());
        }
        if decision == 2 {
            best = r.w * r.h;
            selected = i;
        }
    }
    selected
}
/// # Safety
/// text must reference len bytes for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn faber_native_construct_v1(
    text: *const u8,
    len: usize,
    apple: bool,
    column: u8,
) -> bool {
    if len == 0 {
        return true;
    }
    if text.is_null() || len > isize::MAX as usize {
        return false;
    }
    std::str::from_utf8(unsafe { std::slice::from_raw_parts(text, len) })
        .is_ok_and(|s| native(s, apple, column))
}
/// # Safety
/// Input is a valid NUL-separated UTF-8 pair. Output is a disjoint writable buffer of capacity bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_after_crop_v1(
    input: *const u8,
    len: usize,
    output: *mut u8,
    capacity: usize,
) -> usize {
    if input.is_null() || output.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Some(result) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(input, len) })
        .ok()
        .and_then(|s| s.split_once('\0'))
        .and_then(|(path, sha)| after_path(path, sha))
    else {
        return 0;
    };
    if result.len() > capacity {
        return 0;
    }
    unsafe {
        std::ptr::copy_nonoverlapping(result.as_ptr(), output, result.len());
    }
    result.len()
}

#[no_mangle]
pub extern "C" fn faber_construct_fallback_v1(apple: bool, matched: bool, notes: bool) -> u8 {
    match (apple, matched, notes) {
        (true, false, true) => 2,
        (true, false, false) => 1,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_update_manual_v1(
    enabled: bool,
    fixture: bool,
    requested: bool,
    disabled: bool,
) -> u8 {
    match (enabled, fixture, requested, disabled) {
        (true, false, true, false) => 2,
        (true, false, _, _) => 1,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_update_recover_v1(snapshot: bool, failed: bool, logged: bool) -> u8 {
    match (snapshot, failed, logged) {
        (false, _, _) => 0,
        (true, false, false) => 2,
        _ => 1,
    }
}

#[no_mangle]
pub extern "C" fn faber_frame_reuse_v1(board: bool, digest: bool, image: bool) -> bool {
    board && digest && image
}

pub fn preview(surface: bool, op: u8, norm: bool, xy: bool, bounded: bool) -> u8 {
    if !surface {
        return 1;
    }
    let accepted = match op {
        1 => norm,
        2 => norm && bounded,
        3 => xy && bounded,
        4 => !xy && !norm && bounded,
        5 => bounded,
        _ => false,
    };
    if accepted {
        0
    } else {
        2
    }
}

#[repr(C)]
pub struct SurfaceInput {
    pub session: bool,
    pub selector: bool,
    pub norm: bool,
    pub xy: bool,
    pub op: u8,
    pub width: i64,
    pub height: i64,
    pub duration: u64,
    pub text: usize,
    pub key: usize,
    pub x: f64,
    pub y: f64,
    pub end_x: f64,
    pub end_y: f64,
    pub dx: f64,
    pub dy: f64,
}

#[no_mangle]
pub extern "C" fn faber_surface_input_v1(i: SurfaceInput) -> u8 {
    let surface = i.session
        && !i.selector
        && (1..=65535).contains(&i.width)
        && (1..=65535).contains(&i.height);
    let inside = |x, y| (0.0..i.width as f64).contains(&x) && (0.0..i.height as f64).contains(&y);
    let bounded = match i.op {
        2 => i.dx.abs() <= 65535. && i.dy.abs() <= 65535. && (i.dx != 0. || i.dy != 0.),
        3 => inside(i.x, i.y) && inside(i.end_x, i.end_y) && i.duration <= 5000,
        4 => (1..=4096).contains(&i.text),
        5 => (1..=64).contains(&i.key),
        _ => false,
    };
    preview(surface, i.op, i.norm, i.xy, bounded)
}

/// A session binding alone cannot attest provision of a named desktop.
/// 0 leaves capability state untouched, 1 unknown, 2 provisioned.
#[no_mangle]
pub extern "C" fn faber_named_ready_v1(
    desktop: bool,
    receipt: bool,
    success: bool,
    ready: bool,
    provisioned: bool,
    matched: bool,
) -> u8 {
    if !desktop || !receipt {
        0
    } else if success && matched && (ready || provisioned) {
        2
    } else {
        1
    }
}

#[no_mangle]
pub extern "C" fn faber_scene_status_v1(
    named: bool,
    running: bool,
    live: bool,
    asleep: bool,
    paused: bool,
) -> u8 {
    if asleep || paused {
        2
    } else if named && (running || live) {
        1
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn crop_is_scoped_to_the_store() {
        let before = format!("/cache/sha256/ab/cd/{}", "a".repeat(64));
        let sha = "0123".repeat(16);
        assert_eq!(
            after_path(&before, &sha),
            Some(format!("/cache/sha256/01/23/{sha}"))
        );
        assert_eq!(after_path(&before.replace("ab", ".."), &sha), None);
        assert_eq!(
            after_path(&before.replace("/cache", "/cache/.."), &sha),
            None
        );
        assert_eq!(after_path(&before, &"z".repeat(64)), None);
    }
    #[test]
    fn hit_order_is_stable() {
        let r = LinkBounds {
            x: -1.,
            y: 0.,
            w: 4.,
            h: 3.,
            eligible: true,
        };
        assert_eq!(r.decision(8., 6., 3., 2., 13.), 2);
        assert_eq!(r.decision(8., 6., 3., 2., 12.), 1);
        assert_eq!(r.decision(8., 6., 4., 2., 13.), 1);
        assert_eq!(LinkBounds { x: 8., ..r }.decision(8., 6., 8., 2., 13.), 0);
    }
    #[test]
    fn platform_hints() {
        assert!(!native("NavigationSplitView", true, 1));
        assert!(native("iOS and macOS", true, 1));
        assert!(native("TabView", false, 2));
    }
}
