//! Per-window editor generations. Native tasks hold immutable completion tickets.
pub fn clock_effect(action: u8) -> u8 {
    match action {
        1 => 3,
        2 => 2,
        _ => 0,
    }
}
pub fn async_job(current: bool, kind: u8, ok: bool) -> u8 {
    if !current {
        0
    } else if !ok {
        4
    } else if kind < 4 {
        kind
    } else {
        0
    }
}
#[derive(Default)]
pub struct Generations {
    flags: [bool; 3],
    document: u64,
    render: u64,
}

#[no_mangle]
pub extern "C" fn faber_icon_generations_v1() -> *mut Generations {
    Box::into_raw(Box::default())
}
/// # Safety
/// A live handle returned by faber_icon_generations_v1 must be released exactly once.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_generations_free_v1(ptr: *mut Generations) {
    if !ptr.is_null() {
        drop(unsafe { Box::from_raw(ptr) })
    }
}
/// # Safety
/// ptr is a live handle exclusively accessed on the editor thread.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_generation_v1(ptr: *mut Generations, action: u8) -> u64 {
    let Some(clock) = (unsafe { ptr.as_mut() }) else {
        return 0;
    };
    let effect = clock_effect(action);
    if effect & 1 != 0 {
        clock.document = clock.document.wrapping_add(1)
    }
    if effect & 2 != 0 {
        clock.render = clock.render.wrapping_add(1)
    }
    if effect == 2 {
        clock.render
    } else {
        clock.document
    }
}
/// # Safety
/// ptr is a live handle read on the editor thread.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_job_v1(
    ptr: *const Generations,
    ticket: u64,
    kind: u8,
    ok: bool,
) -> u8 {
    let Some(clock) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    async_job(ticket == clock.document, kind, ok)
}
/// # Safety
/// ptr is a live handle read on the editor thread.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_completion_v1(
    ptr: *const Generations,
    ticket: u64,
    cancelled: bool,
    same: bool,
    result: u8,
) -> u8 {
    let Some(clock) = (unsafe { ptr.as_ref() }) else {
        return 0;
    };
    let fresh =
        crate::artwork::faber_icon_render_current_v1(cancelled, ticket == clock.render, same);
    crate::studio::refinement(fresh, true, false, result) as u8
}
#[test]
fn obsolete_completions() {
    unsafe {
        let clock = faber_icon_generations_v1();
        let doc = faber_icon_generation_v1(clock, 0);
        let first = faber_icon_generation_v1(clock, 2);
        let next = faber_icon_generation_v1(clock, 2);
        assert_eq!(faber_icon_completion_v1(clock, first, false, true, 2), 0);
        assert_eq!(faber_icon_completion_v1(clock, next, false, true, 2), 4);
        assert_eq!(faber_icon_job_v1(clock, doc, 1, true), 1);
        faber_icon_generation_v1(clock, 1);
        assert_eq!(faber_icon_job_v1(clock, doc, 1, true), 0);
        assert_eq!(faber_icon_completion_v1(clock, next, false, true, 2), 0);
        faber_icon_generations_free_v1(clock)
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_admit_layer_v1(payload: bool, valid: bool, duplicate: bool) -> bool {
    payload && valid && !duplicate
}
pub fn workspace_flag(flag: bool, reset: bool, standalone: bool) -> bool {
    flag && !reset && !standalone
}
/// # Safety
/// ptr must be a live editor handle used exclusively on its owning thread.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_mode_v1(ptr: *mut Generations, reset: bool, standalone: bool) {
    if let Some(state) = unsafe { ptr.as_mut() } {
        state.flags[0] = standalone;
        for flag in &mut state.flags[1..] {
            *flag = workspace_flag(*flag, reset, standalone)
        }
    }
}
/// # Safety
/// ptr must be a live editor handle used exclusively on its owning thread.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_flag_v1(ptr: *mut Generations, index: u8, action: u8) -> bool {
    let Some(flag) = unsafe { ptr.as_mut() }.and_then(|s| s.flags.get_mut(index as usize)) else {
        return false;
    };
    match action {
        1 => *flag = false,
        2 => *flag = true,
        _ => {}
    }
    *flag
}
#[test]
fn detached_metadata() {
    unsafe {
        let ptr = faber_icon_generations_v1();
        assert!(faber_icon_flag_v1(ptr, 1, 2));
        faber_icon_mode_v1(ptr, false, false);
        assert!(faber_icon_flag_v1(ptr, 1, 0));
        faber_icon_mode_v1(ptr, false, true);
        assert!(!faber_icon_flag_v1(ptr, 1, 0));
        assert!(faber_icon_flag_v1(ptr, 0, 0));
        faber_icon_generations_free_v1(ptr)
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_document_slot_v1(kind: u8, first: bool, tray: bool) -> u8 {
    match kind {
        1 | 2 => 1 + u8::from(first),
        3 if tray => 3,
        3 => 4,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_restore_asset_v1(full: bool, custom: bool) -> u8 {
    u8::from(full) | (u8::from(custom) << 1)
}
