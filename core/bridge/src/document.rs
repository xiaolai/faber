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

use faber_icon::edit::{self, Change, Layer};
#[repr(C)]
pub struct Edited {
    count: usize,
    selected: usize,
}
/// # Safety
/// The host lends an exclusive buffer containing n initialized layers and one
/// extra writable slot. A rejected command leaves it unchanged.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_edit_v1(
    slots: *mut Layer,
    n: usize,
    selected: usize,
    command: u8,
    index: usize,
) -> Edited {
    let reject = Edited {
        count: usize::MAX,
        selected: usize::MAX,
    };
    if slots.is_null() || n >= isize::MAX as usize / std::mem::size_of::<Layer>() {
        return reject;
    }
    let action = match command {
        1 => Change::Insert,
        2 => Change::Replace(index),
        3 => Change::Remove(index),
        4 => Change::Toggle(index),
        5 => Change::Move(index),
        6 => Change::Visible,
        _ => return reject,
    };
    let input = unsafe { std::slice::from_raw_parts(slots, n) };
    let Some(result) = edit::edit(input, selected, action) else {
        return reject;
    };
    let count = result.layers.len();
    unsafe { std::ptr::copy_nonoverlapping(result.layers.as_ptr(), slots, count) }
    Edited {
        count,
        selected: result.selected.unwrap_or(count),
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_background_v1(
    current: u64,
    expected: u64,
    changed: bool,
    texture: bool,
    asset: bool,
) -> u8 {
    edit::background(current, expected, changed, texture, asset)
}
#[no_mangle]
pub extern "C" fn faber_icon_tray_v1(scale: f64, alpha: f64, custom: bool, available: bool) -> u8 {
    edit::tray(scale, alpha, custom, available)
}
#[no_mangle]
pub extern "C" fn faber_icon_snapshot_v1(
    live: bool,
    ctx: *mut std::ffi::c_void,
    run: Option<extern "C" fn(*mut std::ffi::c_void, u8) -> bool>,
) -> bool {
    run.is_some_and(|run| edit::snapshot(|step| run(ctx, step), live))
}

/// # Safety
/// The UTF-8 path buffer and callback context must stay valid for this
/// synchronous call. NUL separates entries, without a trailing delimiter.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_commit_v1(
    data: *const u8,
    len: usize,
    ctx: *mut std::ffi::c_void,
    run: Option<extern "C" fn(*mut std::ffi::c_void, usize, u8) -> u8>,
) -> u8 {
    use faber_icon::publication::{publish, Outcome};
    let Some(run) = run else {
        return Outcome::Failed as u8;
    };
    if data.is_null() || len > isize::MAX as usize {
        return Outcome::Failed as u8;
    }
    let Ok(text) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(data, len) }) else {
        return Outcome::Failed as u8;
    };
    let paths: Vec<_> = text.split('\0').collect();
    publish(&paths, |i, op| {
        let value = run(ctx, i, op as u8);
        (value != u8::MAX).then_some(value)
    }) as u8
}

/// # Safety
/// Input is a UTF-8 pair separated by NUL. Output is a disjoint writable buffer
/// of capacity bytes. No memory is retained.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_app_id_v1(
    input: *const u8,
    len: usize,
    output: *mut u8,
    capacity: usize,
) -> usize {
    if input.is_null() || output.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Ok(text) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(input, len) }) else {
        return 0;
    };
    let Some((explicit, name)) = text.split_once('\0') else {
        return 0;
    };
    let result = faber_icon::publication::application_id(explicit, name);
    if result.len() > capacity {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(result.as_ptr(), output, result.len()) };
    result.len()
}
