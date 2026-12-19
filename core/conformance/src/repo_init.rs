//! Repository initialization policy. Hosts provide parsed package keys, source
//! paths, manifest names and scheme candidates, then serialize the result.
use std::ffi::{c_char, CStr};

const DIRECTORIES: &[&str] = &[
    ".git",
    ".wt",
    "worktrees",
    "node_modules",
    ".build",
    ".swiftpm",
    ".next",
    ".nuxt",
    ".svelte-kit",
    ".gradle",
    "DerivedData",
    "Pods",
    "Carthage",
    "vendor",
    "third_party",
    "target",
    "bin",
    "obj",
    "dist",
    "build",
    "out",
    ".cache",
    "coverage",
    "__pycache__",
    ".venv",
    "venv",
    ".idea",
    ".vscode",
    ".turbo",
];
const EXTENSIONS: &[&str] = &[
    "app",
    "framework",
    "xcframework",
    "xcassets",
    "dsym",
    "bundle",
];
const PREFIXES: &[&str] = &[
    "tw",
    "webkit",
    "moz",
    "ms",
    "o",
    "bs",
    "chakra",
    "mantine",
    "mui",
    "ant",
    "radix",
    "shadcn",
    "next",
    "vite",
    "sb",
    "storybook",
    "fa",
    "swiper",
    "toastify",
    "color",
    "font",
    "spacing",
    "space",
    "size",
    "radius",
    "shadow",
    "border",
    "bg",
    "fg",
    "text",
    "surface",
    "accent",
    "primary",
    "secondary",
    "neutral",
    "gray",
    "grey",
    "slate",
    "zinc",
    "red",
    "blue",
    "green",
    "yellow",
    "orange",
    "purple",
    "pink",
    "white",
    "black",
    "z",
    "transition",
    "duration",
    "ease",
    "opacity",
    "width",
    "height",
    "padding",
    "margin",
    "gap",
    "grid",
    "flex",
    "line",
    "letter",
    "icon",
    "btn",
    "button",
    "input",
    "card",
    "modal",
    "nav",
    "header",
    "footer",
    "sidebar",
    "table",
    "list",
    "badge",
    "tag",
    "tooltip",
    "focus",
    "hover",
    "active",
    "disabled",
    "error",
    "warning",
    "success",
    "info",
    "dark",
    "light",
    "theme",
    "brand",
    "app",
    "ui",
    "sys",
    "ref",
    "comp",
    "md",
    "mat",
    "fluent",
    "win",
    "apple",
    "ios",
    "macos",
    "android",
    "harmony",
    "muted",
    "danger",
    "destructive",
    "chart",
    "layout",
    "touch",
    "terminal",
    "popover",
    "ring",
    "foreground",
    "background",
    "container",
    "section",
    "content",
    "panel",
    "drawer",
    "dialog",
    "sheet",
    "menu",
    "tab",
    "tabs",
    "pill",
    "chip",
    "avatar",
    "spinner",
    "skeleton",
    "progress",
    "slider",
    "switch",
    "checkbox",
    "radio",
    "select",
    "textarea",
    "label",
    "form",
    "field",
    "link",
    "code",
    "kbd",
    "prose",
    "scroll",
    "scrollbar",
    "backdrop",
    "overlay",
    "elevated",
    "subtle",
    "strong",
    "inverse",
    "status",
    "positive",
    "negative",
    "caution",
    "critical",
];
const SCHEMES: &[&str] = &[
    "http",
    "https",
    "file",
    "about",
    "data",
    "mailto",
    "tel",
    "sms",
    "geo",
    "javascript",
    "ws",
    "wss",
    "content",
    "market",
    "package",
];
const WEB_DEPS: &[&str] = &[
    "vite",
    "next",
    "nuxt",
    "svelte",
    "@sveltejs/kit",
    "astro",
    "react",
    "react-dom",
    "vue",
    "@angular/core",
    "solid-js",
    "preact",
    "webpack",
    "parcel",
];
const WEB_SCRIPTS: &[&str] = &[
    "vite",
    "next ",
    "nuxt",
    "svelte-kit",
    "astro",
    "react-scripts",
    "webpack",
    "ng serve",
];

pub fn choose(candidates: [bool; 6]) -> u8 {
    candidates.iter().position(|&p| p).unwrap_or(6) as u8
}
#[no_mangle]
pub extern "C" fn faber_repo_choose_v1(a: bool, b: bool, c: bool, d: bool, e: bool, f: bool) -> u8 {
    choose([a, b, c, d, e, f])
}
pub fn prefix(three: bool, two: bool, tokens: bool) -> bool {
    three || two && tokens
}
#[no_mangle]
pub extern "C" fn faber_repo_prefix_v1(count: usize, tokens: bool) -> bool {
    prefix(count >= 3, count >= 2, tokens)
}
pub fn url(explicit: bool, local: bool, host: bool) -> u8 {
    if explicit {
        0
    } else if local {
        1
    } else {
        u8::from(host) * 2
    }
}
#[no_mangle]
pub extern "C" fn faber_repo_apple_v1(known: bool, ios: bool) -> u8 {
    if known {
        0
    } else if ios {
        2
    } else {
        1
    }
}
pub fn scheme(reserved: bool, alpha: bool, valid: bool) -> bool {
    !reserved && alpha && valid
}
pub fn web(dependency: bool, script: bool, next: bool) -> u8 {
    if next {
        2
    } else {
        u8::from(dependency || script)
    }
}
pub fn linux(gtk: bool, qt: bool) -> u8 {
    if qt {
        1 + u8::from(gtk)
    } else {
        0
    }
}
fn inspect(mode: u8, value: &str) -> u8 {
    match mode {
        0 => DIRECTORIES.contains(&value).into(),
        1 => EXTENSIONS.contains(&value).into(),
        2 => PREFIXES.contains(&value).into(),
        3 => scheme(
            SCHEMES.contains(&value),
            value.as_bytes().first().is_some_and(u8::is_ascii_lowercase),
            value
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"+.-".contains(&b)),
        )
        .into(),
        4 => web(WEB_DEPS.contains(&value), false, value == "next"),
        5 => web(
            false,
            WEB_SCRIPTS.iter().any(|t| value.contains(t)),
            value.contains("next "),
        ),
        6 => url(
            value.contains("://"),
            ["localhost", "127.0.0.1", "[::1]"]
                .iter()
                .any(|s| value.starts_with(s)),
            value.contains(['.', ':']),
        ),
        7 => matches!(value, "ios" | "android" | "harmony").into(),
        _ => 0,
    }
}
/// # Safety
/// Input must be a readable NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn faber_repo_inspect_v1(mode: u8, value: *const c_char) -> u8 {
    if value.is_null() {
        return 0;
    }
    unsafe { CStr::from_ptr(value) }
        .to_str()
        .map_or(0, |s| inspect(mode, s))
}
/// # Safety
/// Platform must be a readable NUL-terminated UTF-8 string. The returned
/// era is a borrowed static string that callers must never free.
#[no_mangle]
pub unsafe extern "C" fn faber_repo_era_v1(
    platform: *const c_char,
    gtk: bool,
    qt: bool,
) -> *const c_char {
    if platform.is_null() {
        return c"{}".as_ptr();
    }
    let era = match unsafe { CStr::from_ptr(platform) }.to_bytes() {
        b"macos" | b"ios" => cr#"{minOS: "26.0", targetOS: "26.0"}"#,
        b"android" => cr#"{minSdk: 34, targetSdk: 36, compileSdk: 36, material: "1.4"}"#,
        b"windows" => cr#"{minOS: "10.0.19041", targetOS: "10.0.26100", winAppSDK: "1.8"}"#,
        b"harmony" => cr#"{compatible: "6.0.0(20)", target: "6.0.0(20)", compile: "6.0.0(20)"}"#,
        b"linux" => match linux(gtk, qt) {
            2 => cr#"{gtk: "4.16", libadwaita: "1.7", qt: "6.6", kirigami: "6.0"}"#,
            1 => cr#"{qt: "6.6", kirigami: "6.0"}"#,
            _ => cr#"{gtk: "4.16", libadwaita: "1.7"}"#,
        },
        b"web" => cr#"{baseline: "2026", wcag: "2.2"}"#,
        _ => c"{}",
    };
    era.as_ptr()
}
fn slug(s: &str) -> String {
    let slug = s
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("-")
        .to_ascii_lowercase();
    if slug.is_empty() {
        "app".to_owned()
    } else {
        slug
    }
}
/// # Safety
/// Input must be NUL-terminated. Output must be writable for capacity bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_repo_slug_v1(
    value: *const c_char,
    output: *mut u8,
    capacity: usize,
) -> usize {
    if value.is_null() || output.is_null() {
        return 0;
    }
    let result = slug(
        unsafe { CStr::from_ptr(value) }
            .to_str()
            .unwrap_or_default(),
    );
    if result.len() > capacity {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(result.as_ptr(), output, result.len()) };
    result.len()
}
#[test]
fn package_names_urls_and_schemes() {
    assert_eq!(inspect(3, "app+abc.v2"), 1);
    for value in ["https", "javascript", "9bad", "foo:", "a b", ""] {
        assert_eq!(inspect(3, value), 0)
    }
    assert_eq!(inspect(4, "next"), 2);
    assert_eq!(inspect(5, "yarn vite dev"), 1);
    assert_eq!(inspect(6, "localhost:1234"), 1);
    assert_eq!(inspect(6, "example.org"), 2);
    assert_eq!(inspect(6, "https://example.org"), 0);
    assert_eq!(slug(" ###Hello---World!"), "hello-world");
    assert_eq!(slug("项目"), "app");
    assert!(!faber_repo_prefix_v1(2, false));
    assert!(faber_repo_prefix_v1(2, true));
}
