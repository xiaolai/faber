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
