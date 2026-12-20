/// Guest launch, guest handoff, explicit physical endpoint and transient relay.
/// See verification/desktop/atlas.html for the facts bound to each event.
#[no_mangle]
pub extern "C" fn faber_desktop_v1(event: u8, bound: bool, ready: bool, safe: bool) -> u8 {
    match (event, bound, ready, safe) {
        (0, true, true, true) => 1,
        (1, true, true, true) => 2,
        (2, true, true, true) => 3,
        (3, true, true, true) => 4,
        _ => 0,
    }
}
