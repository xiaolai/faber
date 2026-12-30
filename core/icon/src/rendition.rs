//! Pixel and density catalog shared by CLI and Studio renderers.
//! Zero pixels terminates each family. Returned strings live for the process lifetime.
use std::ffi::{c_char, CStr};
pub static SIZES: [&[u16]; 17] = [
    &[108, 162, 216, 324, 432],
    &[24, 48, 72],
    &[16, 24, 32, 48, 64, 128, 256, 512],
    &[16, 22, 24, 32, 44],
    &[16, 32, 48],
    &[16, 32],
    &[180, 192, 512],
    &[192, 512],
    &[16, 24, 32, 48, 64, 128, 256],
    &[16, 24, 32],
    &[16, 24, 32, 48, 256],
    &[24, 30, 36, 48, 96],
    &[44, 150, 50],
    &[16, 32, 32, 64, 128, 256, 256, 512, 512, 1024],
    &[40, 60, 58, 87, 80, 120, 120, 180],
    &[20, 40, 29, 58, 40, 80, 76, 152, 167],
    &[18, 36, 54],
];
#[repr(C)]
pub struct Slot {
    pub pixels: u16,
    pub scale: u16,
    pub legacy: u16,
    pub notify: u16,
    pub label: *const c_char,
    pub filename: *const c_char,
    pub chunk: *const c_char,
}
fn label(family: u8, i: usize) -> &'static CStr {
    match family {
        0 => [c"mdpi", c"hdpi", c"xhdpi", c"xxhdpi", c"xxxhdpi"][i],
        13 => [c"16x16", c"32x32", c"128x128", c"256x256", c"512x512"][i / 2],
        14 => [c"20x20", c"29x29", c"40x40", c"60x60"][i / 2],
        15 => [c"20x20", c"29x29", c"40x40", c"76x76", c"83.5x83.5"][i / 2],
        _ => c"",
    }
}
fn filename(family: u8, i: usize) -> &'static CStr {
    match family {
        1 => [
            c"ic_notification_24.png",
            c"ic_notification_48.png",
            c"ic_notification.png",
        ][i],
        6 => [c"apple-touch-icon.png", c"icon-192.png", c"icon-512.png"][i],
        12 => [
            c"Square44x44Logo.png",
            c"Square150x150Logo.png",
            c"StoreLogo.png",
        ][i],
        13 => [
            c"icon_16x16.png",
            c"icon_16x16@2x.png",
            c"icon_32x32.png",
            c"icon_32x32@2x.png",
            c"icon_128x128.png",
            c"icon_128x128@2x.png",
            c"icon_256x256.png",
            c"icon_256x256@2x.png",
            c"icon_512x512.png",
            c"icon_512x512@2x.png",
        ][i],
        16 => [
            c"MenuBarIconTemplate.png",
            c"MenuBarIconTemplate@2x.png",
            c"MenuBarIconTemplate@3x.png",
        ][i],
        _ => c"",
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_rendition_v1(family: u8, i: usize) -> Slot {
    let mut slot = Slot {
        pixels: 0,
        scale: 0,
        legacy: 0,
        notify: 0,
        label: c"".as_ptr(),
        filename: c"".as_ptr(),
        chunk: c"".as_ptr(),
    };
    let Some(&px) = SIZES.get(family as usize).and_then(|s| s.get(i)) else {
        return slot;
    };
    slot.pixels = px;
    slot.label = label(family, i).as_ptr();
    slot.filename = filename(family, i).as_ptr();
    slot.scale = match family {
        11 => px * 100 / 24,
        13 | 15 if i != 8 || family == 13 => 1 + (i as u16 % 2),
        14 => 2 + (i as u16 % 2),
        15 => 2,
        16 => 1 + i as u16,
        _ => 0,
    };
    if family == 0 {
        slot.legacy = px * 48 / 108;
        slot.notify = px * 24 / 108;
    }
    if family == 13 {
        slot.chunk = [
            c"icp4", c"icp5", c"ic11", c"ic12", c"ic07", c"ic13", c"ic08", c"ic14", c"ic09",
            c"ic10",
        ][i]
            .as_ptr();
    }
    slot
}
#[no_mangle]
pub extern "C" fn faber_icon_fit_v1(kind: u8, weight: f64, scale: f64) -> f64 {
    const SAFE: f64 = 66. / 108.;
    match kind {
        0 => SAFE,
        1 => (SAFE * 0.88 * weight).min(SAFE * 0.98),
        2 => (scale.clamp(0.66, 0.76) * weight).min(0.80),
        3 => (0.76 * weight).min(0.84),
        4 => 0.56 + (0.66 - 0.56) * ((weight - 1.) / 0.08).clamp(0., 1.),
        5 => 0.84,
        6 => 0.88,
        7 => 0.56,
        8 => 0.66,
        9 => (104. / 128. * weight).min(0.84),
        10 => (16. / 22. * weight).min(0.75),
        _ => 0.,
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn catalog_bounds() {
        for (id, row) in SIZES.iter().enumerate() {
            for (i, px) in row.iter().enumerate() {
                assert_eq!(faber_icon_rendition_v1(id as u8, i).pixels, *px);
            }
            assert_eq!(faber_icon_rendition_v1(id as u8, row.len()).pixels, 0);
        }
        assert_eq!(faber_icon_rendition_v1(255, usize::MAX).pixels, 0);
        assert_eq!(faber_icon_rendition_v1(0, 4).notify, 96);
        assert_eq!(faber_icon_rendition_v1(15, 8).scale, 2);
        assert_eq!(faber_icon_fit_v1(4, 1.08, 0.), 0.66);
        assert!(faber_icon_fit_v1(1, 5., 0.) < 66. / 108.);
        assert_eq!(faber_icon_fit_v1(9, 1., 0.), 104. / 128.);
        assert_eq!(faber_icon_fit_v1(9, 5., 0.), 0.84);
        assert_eq!(faber_icon_fit_v1(10, 1., 0.), 16. / 22.);
        assert_eq!(faber_icon_fit_v1(10, 5., 0.), 0.75);
    }
}
