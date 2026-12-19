//! Local-first runner defaults. Platform codes follow the registry order.
#[no_mangle]
pub extern "C" fn faber_runner_source_v1(
    explicit: bool,
    local: bool,
    enabled: bool,
    compatible: bool,
    stored: bool,
) -> u8 {
    if explicit {
        u8::from(!local)
    } else if enabled && compatible && stored {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_runner_enabled_v1(
    explicit: bool,
    enabled: bool,
    ssh: bool,
    host: bool,
) -> bool {
    if explicit {
        enabled
    } else {
        !ssh || host
    }
}
pub fn default_vm(platform: u8) -> u8 {
    match platform {
        0 => 1,
        3 => 2,
        4 => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_runner_vm_v1(platform: u8) -> *const std::ffi::c_char {
    match default_vm(platform) {
        1 => c"faber-macos",
        2 => c"faber-windows",
        3 => c"faber-linux",
        _ => return std::ptr::null(),
    }
    .as_ptr()
}
