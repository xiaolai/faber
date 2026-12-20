/// Submit, acknowledge and refresh use different observations (see editor atlas).
/// Reserved events and stale responses must never modify the visible editor.
#[no_mangle]
pub extern "C" fn faber_editor_v1(event: u8, current: bool, available: bool, valid: bool) -> u8 {
    match (event, current, available, valid) {
        (0, true, true, true) => 1,
        (1, true, true, true) => 2,
        (2, true, true, true) => 3,
        _ => 0,
    }
}
