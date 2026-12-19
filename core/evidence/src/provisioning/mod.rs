//! Provisioning and guest lifecycle decisions. The host supplies observations,
//! runs native tools, and reports results before the next decision.
pub mod desktop;
pub mod mobile;
pub mod windows;

#[no_mangle]
pub extern "C" fn faber_provision_vm_signal_v1(
    gone: bool,
    live: bool,
    owned: bool,
    same: bool,
) -> u8 {
    match (gone, live && owned && same) {
        (true, _) => 1,
        (false, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_pid_cleanup_v1(missing: bool, same: bool) -> u8 {
    if missing {
        1
    } else if same {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_guest_setup_v1(
    checkpoint: bool,
    qemu: bool,
    measured: bool,
    equal: bool,
) -> u8 {
    if checkpoint && (!qemu || !measured) {
        1
    } else if measured && !equal {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_template_v1(
    existing: bool,
    desktop: bool,
    custom: bool,
) -> u8 {
    match (existing, desktop, custom) {
        (true, _, _) => 0,
        (_, true, true) => 1,
        (_, true, false) => 2,
        (_, false, true) => 3,
        _ => 4,
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_backend_v1(
    tart: bool,
    lima: bool,
    qemu: bool,
    resolve: bool,
    fetch: bool,
) -> u8 {
    if tart {
        1
    } else if lima {
        2
    } else if !qemu {
        0
    } else if resolve && !fetch {
        4
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_linux_isolation_v1(
    placeholder: bool,
    marker: bool,
    mounts: bool,
    agent: bool,
) -> bool {
    placeholder && marker && mounts && agent
}
#[no_mangle]
pub extern "C" fn faber_provision_origin_v1(secure: bool, exact: bool, suffix: bool) -> bool {
    secure && (exact || suffix)
}
#[no_mangle]
pub extern "C" fn faber_provision_portable_file_v1(
    regular: bool,
    folder: bool,
    clean: bool,
) -> bool {
    clean && (regular || folder)
}
#[no_mangle]
pub extern "C" fn faber_provision_digest_check_v1(
    present: bool,
    valid: bool,
    matches: bool,
    required: bool,
    sidecar: bool,
) -> u8 {
    match (present, valid && matches, required || sidecar) {
        (true, true, _) => 1,
        (true, false, _) => 2,
        (false, _, true) => 3,
        _ => 1,
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_mobile_input_v1(stable: bool, local: bool, valid: bool) -> bool {
    stable && local && valid
}
#[no_mangle]
pub extern "C" fn faber_provision_android_image_v1(
    version: bool,
    abi: bool,
    tag: bool,
    payload: bool,
) -> bool {
    version && abi && tag && payload
}
#[no_mangle]
pub extern "C" fn faber_provision_android_device_v1(
    image: bool,
    abi: bool,
    profile: bool,
    hinge: bool,
) -> bool {
    image && abi && profile && hinge
}
#[no_mangle]
pub extern "C" fn faber_provision_ios_pin_v1(
    identifier: bool,
    version: bool,
    available: bool,
) -> bool {
    identifier && version && available
}
#[no_mangle]
pub extern "C" fn faber_provision_wda_cache_v1(plan: bool, exists: bool) -> u8 {
    if plan {
        1
    } else if exists {
        2
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_harmony_candidate_v1(
    image: bool,
    explicit: bool,
    checksum: bool,
) -> bool {
    image && (explicit || checksum)
}
#[no_mangle]
pub extern "C" fn faber_provision_harmony_portal_v1(path: bool, execute: bool) -> u8 {
    match (path, execute) {
        (true, true) => 1,
        (true, false) => 2,
        (false, true) => 3,
        (false, false) => 4,
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_installation_v1(
    same: bool,
    mobile: bool,
    runtime: bool,
    sdk: bool,
    paths: bool,
) -> bool {
    same && mobile && runtime && sdk && paths
}
#[no_mangle]
pub extern "C" fn faber_provision_lan_golden_v1(
    host: bool,
    file: bool,
    digest: bool,
    matches: bool,
) -> u8 {
    [host, file, digest, matches]
        .iter()
        .position(|v| !*v)
        .map_or(0, |i| i as u8 + 1)
}
#[no_mangle]
pub extern "C" fn faber_provision_windows_import_v1(
    symlink: bool,
    intel: bool,
    arch: bool,
    magic: bool,
) -> u8 {
    faber_provision_lan_golden_v1(!symlink, !intel, arch, magic)
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_source_v1(cache: bool, download: bool, lan: bool) -> u8 {
    if cache {
        1
    } else if download {
        2
    } else if lan {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_inventory_v1(
    existing: bool,
    paused: bool,
    running: bool,
) -> u8 {
    if !existing {
        1
    } else if paused {
        2
    } else if running {
        3
    } else {
        4
    }
}

unsafe fn text<'a>(ptr: *const std::ffi::c_char) -> &'a str {
    if ptr.is_null() {
        ""
    } else {
        unsafe { std::ffi::CStr::from_ptr(ptr) }
            .to_str()
            .unwrap_or_default()
    }
}
fn owned(s: Option<String>) -> *mut std::ffi::c_char {
    s.and_then(|s| std::ffi::CString::new(s).ok())
        .map_or(std::ptr::null_mut(), std::ffi::CString::into_raw)
}
/// # Safety
/// Pass each string allocated by this module exactly once.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_release_v1(p: *mut std::ffi::c_char) {
    if !p.is_null() {
        drop(unsafe { std::ffi::CString::from_raw(p) })
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_sim_action_v1(present: bool, multiple: bool) -> u8 {
    if multiple {
        0
    } else if present {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_mobile_device_v1(
    exists: bool,
    execute: bool,
    preferred: bool,
    fallback: bool,
) -> u8 {
    if exists {
        1
    } else if !execute || preferred {
        2
    } else if fallback {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_runtime_format_v1(
    ios: bool,
    regular: bool,
    directory: bool,
    dmg: bool,
    bundle: bool,
) -> u8 {
    if !ios {
        0
    } else if regular && dmg {
        1
    } else if directory && bundle {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_harmony_source_v1(
    tools: bool,
    installer: bool,
    provided: bool,
) -> u8 {
    if !tools && !installer {
        1
    } else if provided {
        2
    } else if tools {
        3
    } else {
        4
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_harmony_cli_v1(
    supported: bool,
    list: bool,
    start: bool,
    create: bool,
) -> bool {
    supported && list && start && create
}
#[no_mangle]
pub extern "C" fn faber_provision_harmony_verify_v1(app: bool) -> u8 {
    if app {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_iso_v1(resolve: bool, local: bool, fetch: bool) -> u8 {
    match (resolve, local, fetch) {
        (true, true, _) => 1,
        (true, false, _) => 2,
        (false, true, _) => 3,
        (false, false, true) => 4,
        _ => 5,
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_qualification_v1(
    tool: bool,
    installed: bool,
    image: bool,
    required: bool,
) -> u8 {
    if !tool {
        0
    } else if installed {
        1
    } else if required && !image {
        0
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_proof_v1(success: bool, fingerprint: bool) -> bool {
    success && fingerprint
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_catalog_v1(
    arm: bool,
    windows: bool,
    secure: bool,
    approved: bool,
) -> u8 {
    if !arm || !windows {
        0
    } else if !secure || !approved {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_watcher_v1(images: bool, image: bool, checksum: bool) -> bool {
    images == image && (!image || checksum)
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_required_v1(
    shared: bool,
    gnome: bool,
    kde: bool,
    native: bool,
) -> bool {
    shared && (!(gnome || kde) || native)
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_checkpoint_v1(
    checkpoint: bool,
    supported: bool,
    name: bool,
    local: bool,
) -> u8 {
    if !checkpoint {
        1
    } else if !supported {
        0
    } else if name && local {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_vm_can_start_v1(
    existing: bool,
    running: bool,
    paused: bool,
) -> bool {
    !existing || !(running || paused)
}

// Windows image import and staging
#[no_mangle]
pub extern "C" fn faber_provision_image_kind_v1(
    directory: bool,
    packed: bool,
    raw: bool,
    optical: bool,
) -> u8 {
    if directory {
        1
    } else if packed {
        2
    } else if raw {
        3
    } else if optical {
        4
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_image_stage_v1(
    install: bool,
    download: bool,
    packed: bool,
    raw: bool,
    execute: bool,
) -> u8 {
    if install && download {
        1
    } else if install {
        2
    } else if packed {
        3
    } else if raw && execute {
        4
    } else {
        5
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_image_unattend_v1(
    tpm: bool,
    online: bool,
    account: bool,
) -> bool {
    tpm && online && account
}
#[no_mangle]
pub extern "C" fn faber_provision_image_produced_v1(execute: bool, exists: bool) -> bool {
    !execute || exists
}
#[no_mangle]
pub extern "C" fn faber_provision_image_golden_v1(link: bool, sidecar: bool, agrees: bool) -> u8 {
    if link {
        1
    } else if !sidecar {
        2
    } else if !agrees {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_image_copy_v1(same: bool, present: bool) -> u8 {
    if same {
        0
    } else if present {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_disk_admit_v1(equal: bool, greater: bool) -> bool {
    equal || greater
}
