//! Ordered document validation. Hosts provide path and channel facts and render the diagnostics.
use crate::document_host::{faber_icon_metadata_v1, faber_icon_valid_v1};

pub fn spec_check(kind: u8, first: bool, second: bool) -> u8 {
    match kind {
        1 => u8::from(!first),
        2 => u8::from(!first) | (u8::from(!second) << 1),
        3 => u8::from(!first) << 2,
        _ => 0,
    }
}
pub fn tray_issue(asset: bool, scale: bool, alpha: bool) -> u8 {
    u8::from(!asset) | (u8::from(!scale) << 1) | (u8::from(!alpha) << 2)
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Check {
    pub scale: f64,
    pub x: f64,
    pub y: f64,
    pub angle: f64,
    pub opacity: f64,
    pub kind: u8,
    pub first: bool,
    pub second: bool,
}
impl Check {
    fn issues(self) -> u8 {
        match self.kind {
            0..=3 => {
                spec_check(self.kind, self.first, self.second)
                    | if self.kind == 2 && !self.angle.is_finite() {
                        8
                    } else {
                        0
                    }
            }
            4 => {
                faber_icon_metadata_v1(self.first, self.second)
                    | (crate::document::issues([
                        self.scale,
                        self.x,
                        self.y,
                        self.angle,
                        self.opacity,
                    ]) << 2)
            }
            5 => tray_issue(
                self.first,
                faber_icon_valid_v1(2, self.scale),
                faber_icon_valid_v1(3, self.opacity),
            ),
            _ => u8::MAX,
        }
    }
}
/// # Safety
/// Input contains count checks. Output is distinct writable storage for count bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_check_project_v1(
    input: *const Check,
    count: usize,
    output: *mut u8,
) -> bool {
    if count == 0
        || input.is_null()
        || output.is_null()
        || count > isize::MAX as usize / std::mem::size_of::<Check>()
    {
        return false;
    }
    let inputs = unsafe { std::slice::from_raw_parts(input, count) };
    let results = unsafe { std::slice::from_raw_parts_mut(output, count) };
    for (spec, result) in inputs.iter().zip(results) {
        *result = spec.issues()
    }
    true
}
#[test]
fn aggregates_all_errors() {
    let check = Check {
        scale: -1.,
        x: 0.,
        y: 0.,
        angle: f64::NAN,
        opacity: 1.1,
        kind: 4,
        first: false,
        second: false,
    };
    assert_eq!(check.issues(), 31);
    assert_eq!(Check { kind: 5, ..check }.issues(), 7);
    assert_eq!(Check { kind: 2, ..check }.issues(), 11);
    assert_eq!(Check { kind: 3, ..check }.issues(), 4);
}
