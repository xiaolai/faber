//! Studio decisions. Only the caller owns images, filesystem handles and clocks.
#[derive(Clone, Copy, Debug, PartialEq)]
#[repr(u8)]
pub enum Action {
    Discard,
    Stop,
    Compile,
    ShowFallback,
    ShowNative,
}
pub fn refinement(current: bool, enabled: bool, overridden: bool, result: u8) -> Action {
    use Action::*;
    if !current {
        return Discard;
    }
    if !enabled || overridden {
        return Stop;
    }
    match result {
        0 => Compile,
        1 => ShowFallback,
        2 => ShowNative,
        _ => Stop,
    }
}

/// The host passes URL equality, never absolute paths.
#[repr(C)]
#[derive(Debug, PartialEq)]
pub struct Link {
    pub reset: bool,
    pub name: bool,
    pub bundle: bool,
    pub scan: bool,
}
pub fn link(
    available: bool,
    changed: bool,
    force: bool,
    active: bool,
    name_override: bool,
    bundle_override: bool,
    identifier: bool,
) -> Link {
    let reset = available && changed;
    Link {
        reset,
        name: reset || !name_override,
        bundle: identifier && (reset || !bundle_override),
        scan: available && (changed || force || !active),
    }
}
pub fn perimeter(alpha: [u8; 8]) -> bool {
    alpha_subject(alpha.iter().filter(|&&a| a < 245).count() as u64)
}

#[derive(Clone, Copy, Debug, PartialEq, Default)]
#[repr(C)]
pub struct Candidate {
    pub platform: u8,
    pub score: i32,
}
fn has(s: &str, keys: &[&str]) -> bool {
    keys.iter().any(|k| s.contains(k))
}
pub fn tray(name: &str) -> bool {
    has(
        name,
        &[
            "tray",
            "menubar",
            "menu_bar",
            "menu-bar",
            "statusbar",
            "status_icon",
        ],
    )
}
fn platform(path: &str) -> u8 {
    if has(path, &["apple/", "macos/", "ios/", "xcassets/"]) {
        1
    } else if has(path, &["android/", "mipmap-", "ic_launcher"]) {
        2
    } else if has(
        path,
        &[
            "windows/",
            "msix/",
            "square150x150",
            "square44x44",
            "storelogo",
        ],
    ) {
        3
    } else if has(path, &["harmony/", "harmonyos/", "appscope/"]) {
        4
    } else if has(path, &["linux/", "hicolor/", "freedesktop/"]) {
        5
    } else if has(
        path,
        &["web/", "public/", "favicon", "apple-touch-icon", "pwa/"],
    ) {
        6
    } else {
        7
    }
}
pub fn candidate(relative: &str, size: u32) -> Option<Candidate> {
    let path = relative.to_lowercase();
    let path = path.as_str();
    let file = path.rsplit('/').next()?;
    let (s, ext) = file.rsplit_once('.')?;
    let size = size.min(1024) as i32;
    let fixed = match ext {
        "icon" => Some((1, if s.contains("appicon") { 95 } else { 100 })),
        "icns" => Some((1, 400 - size / 32)),
        "appiconset" => Some((1, 220 - size / 32)),
        "imageset" if tray(file) => Some((8, 150 - size.min(512) / 16)),
        "svg" | "png" | "jpg" | "jpeg" | "webp" => None,
        _ => return None,
    };
    if let Some((platform, score)) = fixed {
        return Some(Candidate { platform, score });
    }
    let svg = ext == "svg";
    if tray(file) || path.split('/').any(|s| matches!(s, "tray" | "menubar")) {
        if !svg && size < 16 {
            return None;
        }
        let score = 200
            - size.min(512) / 32
            - 30 * i32::from(file.contains("template"))
            - 25 * i32::from(svg)
            - if file.contains("@3x") {
                20
            } else if file.contains("@2x") {
                10
            } else {
                0
            };
        return Some(Candidate { platform: 8, score });
    }
    if (!svg && size < 32)
        || has(
            s,
            &[
                "background",
                "splash",
                "banner",
                "screenshot",
                "wallpaper",
                "badge",
            ],
        )
    {
        return None;
    }
    let square = s.contains("square") && s.contains("logo");
    let eligible = has(s, &["appicon", "app_icon", "app-icon"])
        || matches!(
            s,
            "ic_launcher" | "ic_launcher_round" | "ic_launcher_foreground"
        )
        || (has(path, &["windows/", "msix/"])
            && (square || s == "storelogo" || s.contains("icon")))
        || (has(path, &["harmony/", "harmonyos/"]) && has(s, &["icon", "logo"]))
        || (has(
            path,
            &["public/", "assets/", "brand/", "icons/", "resources/"],
        ) && (s.contains("icon") || s == "logo"))
        || ((svg || ext == "png")
            && (matches!(s, "icon" | "logo") || s.starts_with("icon-") || s.starts_with("icon_")));
    if !eligible {
        return None;
    }
    let mut score = 340;
    score += if s.contains("appicon")
        || matches!(s, "app_icon_512" | "app_icon" | "icon-1024" | "icon_1024")
    {
        -40
    } else if matches!(s, "icon-512" | "icon_512" | "icon" | "logo") {
        -30
    } else if s.contains("ic_launcher") {
        -22 - 4 * i32::from(s == "ic_launcher")
            - if path.contains("xxxhdpi") {
                12
            } else if path.contains("xxhdpi") {
                8
            } else if path.contains("xhdpi") {
                4
            } else {
                0
            }
    } else if square {
        -18
    } else if s.contains("apple-touch-icon") {
        -14
    } else if s.contains("favicon") {
        15
    } else {
        0
    };
    score += 6 * i32::from(s.contains("maskable")) + 4 * i32::from(s.contains("foreground"));
    score += if svg {
        -12
    } else {
        match size {
            1024 => -24,
            512.. => -18,
            192.. => -10,
            128.. => -4,
            _ => 12,
        }
    };
    Some(Candidate {
        platform: platform(path),
        score,
    })
}
pub fn alpha_subject(low: u64) -> bool {
    low >= 4
}

#[no_mangle]
pub extern "C" fn faber_icon_import_kind_v1(bundle: bool, icns: bool, svg: bool) -> u8 {
    match (bundle, icns, svg) {
        (true, ..) => 1,
        (_, true, _) => 2,
        (_, _, true) => 3,
        _ => 4,
    }
}

#[no_mangle]
pub extern "C" fn faber_icon_tray_merge_v1(preserved: bool, collision: bool, custom: bool) -> bool {
    preserved && !collision && custom
}

/// # Safety
/// Readable, tightly packed RGBA buffer of len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_perimeter_v1(
    data: *const u8,
    len: usize,
    w: usize,
    h: usize,
) -> bool {
    if data.is_null()
        || len == 0
        || len > isize::MAX as usize
        || w.checked_mul(h).and_then(|n| n.checked_mul(4)) != Some(len)
    {
        return false;
    }
    let bytes = unsafe { std::slice::from_raw_parts(data, len) };
    let points = [
        (0, 0),
        (w - 1, 0),
        (0, h - 1),
        (w - 1, h - 1),
        (w / 2, 0),
        (w / 2, h - 1),
        (0, h / 2),
        (w - 1, h / 2),
    ];
    perimeter(points.map(|(x, y)| bytes[(y * w + x) * 4 + 3]))
}

#[repr(C)]
pub struct ImportPlan {
    pub size: usize,
    pub scale: f64,
    pub glass: bool,
    pub contact: bool,
    pub prefix: *const std::ffi::c_char,
    pub ext: *const std::ffi::c_char,
}
#[no_mangle]
pub extern "C" fn faber_icon_import_plan_v1(kind: u8, transparent: bool, svg: bool) -> ImportPlan {
    let prefix = match kind {
        0 => c"project_icon_",
        1 => c"tray_project_",
        2 => c"bg_sampled_",
        3 => c"fg_",
        _ => c"tray_",
    };
    let subject = transparent || kind == 3;
    ImportPlan {
        size: if kind == 4 { 256 } else { 1024 },
        scale: if subject {
            crate::document::RESET[0]
        } else {
            1.
        },
        glass: subject,
        contact: subject,
        prefix: prefix.as_ptr(),
        ext: if svg { c"svg" } else { c"png" }.as_ptr(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_results_never_publish() {
        for enabled in [true, false] {
            for overridden in [true, false] {
                for r in 0..=4 {
                    assert_eq!(refinement(false, enabled, overridden, r), Action::Discard)
                }
            }
        }
    }
    #[test]
    fn rescan_and_reset() {
        assert_eq!(
            link(true, true, false, true, true, true, true),
            Link {
                reset: true,
                name: true,
                bundle: true,
                scan: true
            }
        );
        assert!(!link(false, true, true, false, false, false, true).scan)
    }
    #[test]
    fn assets() {
        assert_eq!(candidate("AppIcon.icon", 1024).unwrap().score, 95);
        assert_eq!(candidate("AppIcon.appiconset", 1024).unwrap().score, 188);
        assert_eq!(
            candidate("android/mipmap-xxxhdpi/ic_launcher.png", 192).unwrap(),
            Candidate {
                platform: 2,
                score: 292
            }
        );
        assert_eq!(candidate("tray/foo.png", 16).unwrap().platform, 8);
        assert_eq!(candidate("Logo.svg", 1024).unwrap().score, 298);
        assert_eq!(candidate("public/background_icon.png", 1024), None);
        assert_eq!(candidate("public/icon.png", 31), None);
        assert!(!perimeter([245; 8]));
        assert!(perimeter([244, 244, 244, 244, 255, 255, 255, 255]));
    }
}
