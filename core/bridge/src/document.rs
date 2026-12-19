use faber_icon::document::{deletion, plan, publish};

#[no_mangle]
pub extern "C" fn faber_icon_deletion_v1(n: u64, selected: u64, removed: u64) -> u64 {
    deletion(n, selected, removed)
}
#[no_mangle]
pub extern "C" fn faber_icon_publish_v1(required: u8, car_failed: u8, failed: u8) -> u8 {
    u8::from(publish(required != 0, car_failed != 0, failed != 0))
}
#[no_mangle]
pub extern "C" fn faber_icon_export_plan_v1(mut platforms: u64, previews: u8) -> u64 {
    let mut ids = Vec::new();
    while platforms != 0 {
        ids.push((platforms & 15) as u8);
        platforms >>= 4;
    }
    let Some(steps) = plan(&ids, previews != 0) else {
        return u64::MAX;
    };
    steps
        .into_iter()
        .rev()
        .fold(0, |code, e| (code << 4) | e as u64)
}

#[repr(C)]
pub struct FaberIconTransform {
    scale: f64,
    x: f64,
    y: f64,
    rotation: f64,
    opacity: f64,
}

#[no_mangle]
pub extern "C" fn faber_icon_reset_v1() -> FaberIconTransform {
    let [scale, x, y, rotation, opacity] = faber_icon::document::RESET;
    FaberIconTransform {
        scale,
        x,
        y,
        rotation,
        opacity,
    }
}

#[no_mangle]
pub extern "C" fn faber_icon_transform_issues_v1(t: FaberIconTransform) -> u8 {
    faber_icon::document::issues([t.scale, t.x, t.y, t.rotation, t.opacity])
}

#[no_mangle]
pub extern "C" fn faber_icon_draw_v1(
    t: FaberIconTransform,
    canvas: u32,
    width: u32,
    height: u32,
) -> faber_icon::document::Draw {
    faber_icon::document::draw(
        [t.scale, t.x, t.y, t.rotation, t.opacity],
        canvas,
        width,
        height,
    )
    .unwrap_or_default()
}

#[no_mangle]
pub extern "C" fn faber_icon_save_v1(recovery: u8, exporting: u8, exists: u8) -> u8 {
    faber_icon::document::save(recovery != 0, exporting != 0, exists != 0) as u8
}
#[no_mangle]
pub extern "C" fn faber_icon_restore_v1(same: u8, allow: u8) -> u8 {
    faber_icon::document::restore(same != 0, allow != 0) as u8
}
#[no_mangle]
pub extern "C" fn faber_icon_undo_v1(background: u8, mode: u8) -> u8 {
    u8::from(faber_icon::document::undo(background != 0, mode != 0))
}

use faber_icon::studio;
#[no_mangle]
pub extern "C" fn faber_icon_link_v1(
    available: bool,
    changed: bool,
    force: bool,
    active: bool,
    name: bool,
    bundle: bool,
    identifier: bool,
) -> studio::Link {
    studio::link(available, changed, force, active, name, bundle, identifier)
}
#[no_mangle]
pub extern "C" fn faber_icon_refine_v1(
    current: bool,
    enabled: bool,
    overridden: bool,
    result: u8,
) -> u8 {
    studio::refinement(current, enabled, overridden, result) as u8
}
#[no_mangle]
pub extern "C" fn faber_icon_subject_v1(alpha: u64) -> bool {
    studio::perimeter(alpha.to_le_bytes())
}
/// # Safety
/// The caller lends a NUL-terminated UTF-8 relative path only during this call.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_candidate_v1(
    path: *const std::ffi::c_char,
    size: u32,
) -> studio::Candidate {
    if path.is_null() {
        return studio::Candidate::default();
    }
    unsafe { std::ffi::CStr::from_ptr(path) }
        .to_str()
        .ok()
        .and_then(|s| studio::candidate(s, size))
        .unwrap_or_default()
}
