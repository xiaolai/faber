//! Also built as a freestanding object for the isolated macOS guest.
//! Do not add dependencies here. The guest only needs Swift and the platform SDK.
#[no_mangle]
pub extern "C" fn faber_guest_identity_v1(
    pid: bool,
    path: bool,
    digest: bool,
    window: bool,
    required: bool,
    sheet: bool,
) -> u8 {
    if !pid {
        1
    } else if !path {
        2
    } else if !digest {
        3
    } else if !window {
        4
    } else if required && !sheet {
        5
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_guest_launch_v1(
    empty: bool,
    identity: bool,
    scene: bool,
    title: bool,
    appearance: bool,
    selection: bool,
) -> u8 {
    if empty {
        1
    } else if identity && scene && title && appearance && selection {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_guest_argv_v1(
    count: usize,
    appearance: bool,
    selection: bool,
    bytes: usize,
) -> bool {
    count == 4 + 2 * usize::from(appearance) + 2 * usize::from(selection)
        && (1..=256).contains(&bytes)
}
#[no_mangle]
pub extern "C" fn faber_guest_pid_v1(count: usize, expected: bool, alive: bool) -> u8 {
    match (count, expected, alive) {
        (0, true, true) => 1,
        (0, _, _) => 2,
        (1, _, _) => 0,
        (_, true, _) => 3,
        _ => 0,
    }
}
