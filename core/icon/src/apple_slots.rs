//! Platform-ordered Apple asset catalog rows.
use crate::rendition::{faber_icon_rendition_v1, SIZES};
use std::ffi::{c_char, CStr};
#[repr(C)]
pub struct AppleSlot {
    pub pixels: u16,
    pub scale: u16,
    pub opaque: bool,
    pub label: *const c_char,
    pub prefix: *const c_char,
    pub idiom: *const c_char,
    pub platform: *const c_char,
}

pub fn apple_family(family: u8, slot: usize) -> u8 {
    match family {
        1 if slot < SIZES[13].len() => 1,
        2 if slot == 0 => 2,
        2 if slot <= SIZES[14].len() => 3,
        3 if slot < SIZES[15].len() => 4,
        4 if slot == 0 => 5,
        _ => 0,
    }
}

#[no_mangle]
pub extern "C" fn faber_icon_apple_slot_v1(family: u8, slot: usize) -> AppleSlot {
    let (catalog, i, prefix, idiom, platform) = match apple_family(family, slot) {
        1 => (13, slot, c"mac", c"mac", c""),
        2 => (0, 0, c"ios", c"universal", c"ios"),
        3 => (14, slot - 1, c"ios", c"iphone", c""),
        4 => (15, slot, c"ipad", c"ipad", c""),
        5 => (0, 0, c"watchos", c"universal", c"watchos"),
        _ => (255, 0, c"", c"", c""),
    };
    let row = faber_icon_rendition_v1(catalog, i);
    AppleSlot {
        pixels: if catalog == 0 { 1024 } else { row.pixels },
        scale: if catalog == 0 { 0 } else { row.scale },
        opaque: family != 1,
        label: if catalog == 0 {
            c"1024x1024".as_ptr()
        } else {
            row.label
        },
        prefix: prefix.as_ptr(),
        idiom: idiom.as_ptr(),
        platform: platform.as_ptr(),
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_apple_label_v1(id: u8) -> *const c_char {
    let value: &CStr = match id {
        1 => c"Dark",
        2 => c"ClearLight",
        3 => c"TintedDark",
        4 => c"template",
        5 => c"original",
        _ => c"Default",
    };
    value.as_ptr()
}
#[no_mangle]
pub extern "C" fn faber_icon_apple_pixels_v1(w: i64, h: i64, scale: i64) -> usize {
    let n = w.max(h).max(0).saturating_mul(scale.max(1)).max(1);
    if n > crate::MAX_CANVAS as i64 {
        0
    } else {
        n as usize
    }
}
#[test]
fn complete_catalog() {
    let counts: [usize; 4] = std::array::from_fn(|i| {
        (0..12)
            .take_while(|&j| faber_icon_apple_slot_v1(i as u8 + 1, j).pixels != 0)
            .count()
    });
    assert_eq!(counts, [10, 9, 9, 1]);
    assert_eq!(faber_icon_apple_slot_v1(3, 8).pixels, 167);
    assert_eq!(faber_icon_apple_pixels_v1(i64::MAX, 1, 2), 0);
}
