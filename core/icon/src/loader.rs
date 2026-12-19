//! Project loader policy. The host supplies file metadata and ImageIO results.
use std::collections::HashSet;

#[no_mangle]
pub extern "C" fn faber_icon_loader_kind_v1(
    directory: bool,
    icon: bool,
    project: bool,
    legacy: bool,
) -> u8 {
    if icon {
        1
    } else if !directory {
        2
    } else if project {
        3
    } else if legacy {
        4
    } else {
        0
    }
}
pub fn loader_asset(tray: bool, required: bool, safe: bool, seen: bool) -> bool {
    (!tray || required) && safe && !seen
}
#[no_mangle]
pub extern "C" fn faber_icon_loader_svg_v1(empty: bool, svg: bool, valid: bool) -> u8 {
    if empty {
        1
    } else if !svg {
        2
    } else if valid {
        0
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_loader_raster_v1(
    size: bool,
    positive: bool,
    square: bool,
    decoded: bool,
) -> u8 {
    if !size {
        1
    } else if !positive {
        2
    } else if !square {
        3
    } else if !decoded {
        4
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_loader_label_v1(empty: bool) -> bool {
    empty
}
pub fn loader_layer(scale: bool, opacity: bool) -> u8 {
    u8::from(scale) + 2 * u8::from(opacity)
}
pub fn loader_offset(horizontal: bool, vertical: bool) -> u8 {
    if !horizontal {
        0
    } else if vertical {
        2
    } else {
        1
    }
}

#[repr(C)]
pub struct AssetRef {
    key: usize,
    tray: bool,
    safe: bool,
}
/// # Safety
/// The input and output buffers are nonoverlapping and valid for count items.
/// Keys are host-interned to preserve Swift's Unicode canonical equality.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_loader_references_v1(
    data: *const AssetRef,
    count: usize,
    required: bool,
    output: *mut usize,
) -> usize {
    if data.is_null()
        || output.is_null()
        || count > isize::MAX as usize / std::mem::size_of::<AssetRef>()
    {
        return 0;
    }
    let mut keys = HashSet::new();
    let mut used = 0;
    for (i, asset) in unsafe { std::slice::from_raw_parts(data, count) }
        .iter()
        .enumerate()
    {
        if loader_asset(asset.tray, required, asset.safe, keys.contains(&asset.key)) {
            keys.insert(asset.key);
            unsafe { output.add(used).write(i) };
            used += 1;
        }
    }
    used
}
#[repr(C)]
pub struct Pose {
    x: f64,
    y: f64,
    scale: f64,
    opacity: f64,
}
#[no_mangle]
pub extern "C" fn faber_icon_loader_pose_v1(
    count: usize,
    x: f64,
    y: f64,
    has_scale: bool,
    scale: f64,
    has_opacity: bool,
    opacity: f64,
) -> Pose {
    let flags = loader_layer(has_scale, has_opacity);
    let offsets = loader_offset(count > 0, count > 1);
    Pose {
        x: if offsets >= 1 { x } else { 0. },
        y: if offsets >= 2 { y } else { 0. },
        scale: if flags & 1 == 1 { scale } else { 1. },
        opacity: if flags & 2 == 2 { opacity } else { 1. },
    }
}
#[test]
fn preserve_order_and_defaults() {
    let make = |key, tray, safe| AssetRef { key, tray, safe };
    let assets = [
        make(5, true, true),
        make(9, false, false),
        make(7, false, true),
        make(5, false, true),
        make(7, false, true),
    ];
    let mut output = [0; 5];
    let n = unsafe {
        faber_icon_loader_references_v1(assets.as_ptr(), assets.len(), false, output.as_mut_ptr())
    };
    assert_eq!(&output[..n], &[2, 3]);
    let n = unsafe {
        faber_icon_loader_references_v1(assets.as_ptr(), assets.len(), true, output.as_mut_ptr())
    };
    assert_eq!(&output[..n], &[0, 2]);
    let pose = faber_icon_loader_pose_v1(1, -3., 8., false, 0., true, 0.);
    assert_eq!(
        (pose.x, pose.y, pose.scale, pose.opacity),
        (-3., 0., 1., 0.)
    );
}

/// # Safety
/// Name must be NUL terminated during use. The returned pointer borrows
/// the input or a static string, and must never be freed.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_loader_name_v1(
    name: *const std::ffi::c_char,
) -> *const std::ffi::c_char {
    let empty = name.is_null() || unsafe { *name == 0 };
    if faber_icon_loader_label_v1(empty) {
        c"AppIcon".as_ptr()
    } else {
        name
    }
}
