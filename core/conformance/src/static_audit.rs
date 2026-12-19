//! Built-in App Sandbox audit. Swift supplies file bytes, parsed literals and image dimensions.
use std::ffi::{c_char, CStr};

const BYTES: i64 = 2 * 1024 * 1024;

pub fn static_line(skip: bool, token: bool, hex: bool, apple: bool, color: bool) -> u8 {
    if skip {
        0
    } else if !token && hex && (!apple || color) {
        1
    } else {
        2
    }
}
pub fn static_platform(
    apple: bool,
    font: bool,
    kit: bool,
    web: bool,
    image: bool,
    outline: bool,
) -> u8 {
    if apple && font {
        2
    } else if apple && kit {
        3
    } else if web && image {
        4
    } else if web && outline {
        5
    } else {
        0
    }
}
pub fn static_asset(empty: bool, svg: bool, root: bool, raster: bool, decoded: bool) -> u8 {
    if empty {
        1
    } else if svg {
        if root {
            0
        } else {
            2
        }
    } else if !raster {
        0
    } else if !decoded {
        3
    } else {
        4
    }
}
pub fn static_raster(icon: bool, width: bool, height: bool, oversize: bool) -> u8 {
    u8::from(icon && !(width && height)) | (u8::from(oversize) << 1)
}
#[no_mangle]
pub extern "C" fn faber_desktop_rule_v1(
    gnome: bool,
    window: bool,
    allow: bool,
    qml: bool,
    token: bool,
    hex: bool,
) -> u8 {
    if gnome && window && !allow {
        1
    } else if !gnome && qml && !token && hex {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_desktop_path_v1(
    absolute: bool,
    parent: bool,
    ignored: bool,
    safe: bool,
    dir: bool,
) -> bool {
    !absolute && !parent && !ignored && safe && dir
}
#[no_mangle]
pub extern "C" fn faber_static_limit_v1(field: u8) -> usize {
    match field {
        0 => 800,
        1 => 400,
        2 => 80,
        3 => BYTES as usize,
        4 => 120,
        _ => 0,
    }
}

/// # Safety
/// The input must be a non-null NUL-terminated profile or platform key.
#[no_mangle]
pub unsafe extern "C" fn faber_static_catalog_v1(key: *const c_char) -> *const c_char {
    if key.is_null() {
        return c"".as_ptr();
    }
    let key = unsafe { CStr::from_ptr(key) }.to_bytes();
    match key{
        b"ignore"=>c".git .build .swiftpm .wt DerivedData node_modules dist build target .next .nuxt Pods Carthage __pycache__ .venv venv .gradle",
        b"desktop-ignore"=>c"CMakeFiles vendor testdata",
        b"images"=>c"png jpg jpeg webp heic tiff tif gif",
        b"assets"=>c"svg icns",
        b"token-paths"=>c"token theme palette metrics colors designsystem",
        b"macos"|b"ios"=>c"swift",
        b"android"=>c"kt kts xml",
        b"harmony"=>c"ets ts",
        b"windows"=>c"xaml cs cpp",
        b"linux"=>c"rs py c vala ui",
        b"web"=>c"tsx jsx ts css scss html vue svelte",
        b"gnome"=>c"go",
        b"kde"=>c"qml cpp cc",
        b"gnome-symbols"=>c"adw.NewApplicationWindow( adw.NewHeaderBar( adw.StyleManagerGetDefault(",
        b"kde-symbols"=>c"Kirigami.ApplicationWindow Kirigami.Units. Kirigami.Theme. QQmlApplicationEngine",
        b"gnome-toolkit"=>c"adw.",
        b"kde-toolkit"=>c"Kirigami.",
        _=>c"",
    }.as_ptr()
}

#[no_mangle]
pub extern "C" fn faber_static_rule_v1(
    skip: bool,
    token: bool,
    hex: bool,
    apple: bool,
    color: bool,
    web: bool,
    font: bool,
    kit: bool,
    image: bool,
    outline: bool,
) -> u8 {
    match static_line(skip, token, hex, apple, color) {
        2 => static_platform(apple, font, kit, web, image, outline),
        code => code,
    }
}

#[no_mangle]
pub extern "C" fn faber_static_asset_v1(
    bytes: i64,
    svg: bool,
    root: bool,
    raster: bool,
    decoder: bool,
    width: i64,
    height: i64,
    icon: bool,
) -> u8 {
    let decoded = width > 0 && height > 0;
    match static_asset(bytes <= 0, svg, root, raster, !decoder || decoded) {
        4 => {
            static_raster(
                icon && decoder,
                width == 1024,
                height == 1024,
                bytes > BYTES,
            ) << 2
        }
        code => code,
    }
}

#[test]
fn audit_source_precedence_and_asset_boundaries() {
    assert_eq!(
        faber_static_rule_v1(false, false, true, true, true, false, true, true, false, false),
        1
    );
    assert_eq!(
        faber_static_rule_v1(false, true, true, true, true, false, true, true, false, false),
        2
    );
    assert_eq!(
        faber_static_asset_v1(0, true, false, false, false, 0, 0, false),
        1
    );
    assert_eq!(
        faber_static_asset_v1(1, true, false, false, false, 0, 0, false),
        2
    );
    assert_eq!(
        faber_static_asset_v1(BYTES, false, false, true, true, 0, 1, true),
        3
    );
    assert_eq!(
        faber_static_asset_v1(BYTES, false, false, true, true, 1024, 1024, true),
        0
    );
    assert_eq!(
        faber_static_asset_v1(BYTES + 1, false, false, true, true, 1024, 1023, true),
        12
    );
    assert_eq!(
        faber_static_asset_v1(BYTES + 1, false, false, true, false, 0, 0, true),
        8
    );
}
