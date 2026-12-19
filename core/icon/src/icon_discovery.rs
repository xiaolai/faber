//! Directory traversal and density-aware curation. Native callers supply image dimensions
//! and input order for locale-specific path tie-breaking.
use std::collections::HashSet;
use std::ffi::{c_char, CStr};

fn classify(name: &str, dir: bool) -> u8 {
    let lower = name.to_lowercase();
    if !dir {
        if !matches!(
            lower.rsplit('.').next(),
            Some("png" | "webp" | "jpg" | "jpeg")
        ) {
            return 0;
        }
        return if lower.contains("dark") || lower.contains("tinted") {
            2
        } else {
            1
        };
    }
    if matches!(
        name,
        ".git"
            | "node_modules"
            | ".build"
            | "DerivedData"
            | "dist"
            | "build"
            | ".wt"
            | "Pods"
            | ".next"
            | ".nuxt"
            | ".turbo"
            | ".cache"
            | "target"
            | "vendor"
            | ".gradle"
            | "out"
            | "coverage"
            | "__pycache__"
            | ".venv"
            | ".faber"
            | "Carthage"
            | ".swiftpm"
            | "Tests"
            | "UITests"
            | "Fixtures"
            | "fixtures"
            | "__tests__"
            | "test-results"
    ) {
        return 1;
    }
    match lower.rsplit_once('.').map(|(_, e)| e) {
        Some("icon") => 2,
        Some("appiconset") => 3,
        Some("imageset") if crate::studio::tray(&lower) => 4,
        Some("xcodeproj" | "xcworkspace" | "app") => 1,
        _ => 0,
    }
}
/// # Safety
/// name points to a NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_discover_v1(name: *const c_char, dir: bool) -> u8 {
    if name.is_null() {
        return 0;
    }
    classify(&unsafe { CStr::from_ptr(name) }.to_string_lossy(), dir)
}

fn stem(name: &str) -> String {
    let mut s = name.to_lowercase();
    for suffix in [
        "@3x", "@2x", "@1x", "-512", "_512", "-192", "_192", "-1024", "_1024", "-32x32", "-16x16",
    ] {
        if s.ends_with(suffix) {
            s.truncate(s.len() - suffix.len())
        }
    }
    s
}
pub fn keep_slot(tray: bool, count: u64, duplicate: bool) -> bool {
    !duplicate && count < if tray { 2 } else { 3 }
}
#[no_mangle]
pub extern "C" fn faber_icon_raster_rank_v1(
    score: u64,
    other: u64,
    pixels: u64,
    prior: u64,
) -> bool {
    score < other || score == other && pixels > prior
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Entry {
    score: u64,
    pixels: u64,
    end: usize,
    platform: u8,
    kind: u8,
}

fn curate(entries: &[Entry], text: &str) -> Option<Vec<usize>> {
    let none = entries.len();
    let mut start = 0;
    let mut ranked = Vec::with_capacity(none);
    for (i, e) in entries.iter().enumerate() {
        let key = stem(text.get(start..e.end)?);
        start = e.end;
        ranked.push((i, e, key));
    }
    ranked.sort_by_key(|(_, e, _)| (e.score, std::cmp::Reverse(e.pixels)));
    let mut selected = [none; 2];
    let mut buckets: [Vec<usize>; 8] = Default::default();
    let mut slots = HashSet::new();
    for (i, e, key) in ranked {
        let tray = e.platform == 7;
        let bucket = buckets.get_mut(e.platform as usize)?;
        let primary = &mut selected[tray as usize];
        if *primary == none {
            *primary = i
        }
        let duplicate = !slots.insert((e.platform, if tray { 0 } else { e.kind }, key));
        if keep_slot(tray, bucket.len() as u64, duplicate) {
            bucket.push(i)
        }
    }
    Some(
        selected
            .into_iter()
            .chain(buckets.into_iter().flatten())
            .collect(),
    )
}

/// # Safety
/// entries covers n rows, text covers len bytes, out covers n+2 independent writable slots.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_curate_v1(
    entries: *const Entry,
    n: usize,
    text: *const u8,
    len: usize,
    out: *mut usize,
) -> usize {
    if entries.is_null()
        || text.is_null()
        || out.is_null()
        || n > isize::MAX as usize / size_of::<Entry>()
        || len > isize::MAX as usize
    {
        return 0;
    }
    let rows = unsafe { std::slice::from_raw_parts(entries, n) };
    let Ok(names) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(text, len) }) else {
        return 0;
    };
    let Some(indices) = curate(rows, names) else {
        return 0;
    };
    unsafe { std::ptr::copy_nonoverlapping(indices.as_ptr(), out, indices.len()) };
    indices.len()
}

#[test]
fn preferred_density_and_curation() {
    let mut names = String::new();
    let entries: Vec<_> = [
        "tray@1x", "app-512", "app-1024", "b", "c", "d", "tray@2x", "e", "f",
    ]
    .into_iter()
    .enumerate()
    .map(|(i, s)| {
        names.push_str(s);
        Entry {
            score: 100,
            pixels: i as u64,
            platform: if i == 0 || i >= 6 { 7 } else { 0 },
            kind: 1,
            end: names.len(),
        }
    })
    .collect();
    assert_eq!(curate(&entries, &names).unwrap(), [5, 8, 5, 4, 3, 8, 7]);
    assert_eq!(stem("Image-512@2x"), "image");
    assert_eq!(classify("Tray.imageset", true), 4);
    assert_eq!(classify("Fixtures", true), 1);
}
