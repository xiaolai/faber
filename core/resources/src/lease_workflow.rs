//! Recovery and authorization policies. Host facts are read under the lease lock.
#[no_mangle]
pub extern "C" fn faber_resource_resume_claim_v1(
    suspended: bool,
    unchanged: bool,
    generation: bool,
) -> bool {
    suspended && unchanged && generation
}
#[no_mangle]
pub extern "C" fn faber_resource_lease_fields_v1(
    host: bool,
    guest: bool,
    job: bool,
    lease: bool,
) -> bool {
    host && guest && job && lease
}
#[no_mangle]
pub extern "C" fn faber_resource_foreground_claim_v1(exclusive: bool, foreground: bool) -> bool {
    exclusive && foreground
}
#[no_mangle]
pub extern "C" fn faber_resource_synchronize_v1(held: bool, generation: bool) -> bool {
    held && generation
}
#[no_mangle]
pub extern "C" fn faber_resource_stop_claim_v1(
    same: bool,
    generation: bool,
    held: bool,
    outgoing: bool,
) -> bool {
    same && generation && held && outgoing
}
#[no_mangle]
pub extern "C" fn faber_resource_stop_owner_v1(identity: bool, unique: bool) -> bool {
    identity && unique
}
#[no_mangle]
pub extern "C" fn faber_resource_settle_claim_v1(
    host: bool,
    guest: bool,
    identity: bool,
    process: bool,
) -> bool {
    host && guest && identity && process
}
#[no_mangle]
pub extern "C" fn faber_resource_promote_claim_v1(
    queued: bool,
    allowed: bool,
    generation: bool,
) -> bool {
    queued && allowed && generation
}
#[no_mangle]
pub extern "C" fn faber_resource_instance_fields_v1(
    platform: bool,
    configured: bool,
    ram: bool,
    disk: bool,
) -> bool {
    platform && configured && ram && disk
}
#[no_mangle]
pub extern "C" fn faber_resource_release_fenced_v1(released: bool, held: bool) -> bool {
    released && held
}
#[no_mangle]
pub extern "C" fn faber_resource_repair_match_v1(job: bool, platform: bool, unused: bool) -> bool {
    job && platform && unused
}
#[no_mangle]
pub extern "C" fn faber_resource_repair_unique_v1(target: bool, reservation: bool) -> bool {
    target && reservation
}
#[no_mangle]
pub extern "C" fn faber_resource_guest_orphan_v1(missing: bool, unbound: bool) -> bool {
    missing && unbound
}
#[no_mangle]
pub extern "C" fn faber_resource_stop_receipt_v1(
    success: bool,
    stop: bool,
    identity: bool,
) -> bool {
    success && stop && identity
}
#[no_mangle]
pub extern "C" fn faber_resource_checkpoint_tag_v1(prefix: bool, distinct: bool) -> bool {
    prefix && distinct
}
#[no_mangle]
pub extern "C" fn faber_resource_checkpoint_name_v1(valid: bool, local: bool) -> bool {
    valid && local
}
#[no_mangle]
pub extern "C" fn faber_resource_tart_state_v1(known: bool, consistent: bool) -> bool {
    known && consistent
}
#[no_mangle]
pub extern "C" fn faber_resource_tart_ready_v1(matches: bool, alive: bool) -> bool {
    matches && alive
}
#[no_mangle]
pub extern "C" fn faber_resource_tart_discard_v1(known: bool, idle: bool) -> bool {
    known && idle
}
#[no_mangle]
pub extern "C" fn faber_resource_lima_state_v1(guest: bool, known: bool) -> bool {
    guest && known
}
#[no_mangle]
pub extern "C" fn faber_resource_lima_snapshot_v1(unique: bool, named: bool) -> bool {
    unique && named
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_ios_v1(valid: bool, runtime: bool, device: bool) -> bool {
    valid && runtime && device
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_pair_v1(
    distinct: bool,
    phone: bool,
    fold: bool,
    runtime: bool,
) -> bool {
    distinct && phone && fold && runtime
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_frame_v1(
    source: bool,
    scale: bool,
    raster: bool,
    tree: bool,
) -> bool {
    source && scale && raster && tree
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_idle_v1(disconnected: bool, exited: bool) -> bool {
    disconnected && exited
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_browser_v1(
    readable: bool,
    absolute: bool,
    executable: bool,
) -> bool {
    readable && absolute && executable
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_boot_v1(connected: bool, ready: bool) -> bool {
    connected && ready
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_bound_v1(mobile: bool, matching: bool) -> bool {
    mobile && matching
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_child_v1(stopped: bool, failed: bool) -> bool {
    stopped && failed
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_match_v1(
    platform: bool,
    instance: bool,
    isolated: bool,
) -> bool {
    platform && instance && isolated
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_memory_v1(browser: bool, memory: bool) -> bool {
    browser && memory
}
#[no_mangle]
pub extern "C" fn faber_resource_preflight_queue_v1(temporary: bool, enqueue: bool) -> bool {
    temporary && enqueue
}
#[no_mangle]
pub extern "C" fn faber_resource_queue_owner_v1(requested: bool, active: bool) -> bool {
    requested && active
}
#[no_mangle]
pub extern "C" fn faber_resource_restore_owner_v1(exclusive: bool, running: bool) -> bool {
    exclusive && running
}
#[no_mangle]
pub extern "C" fn faber_resource_settle_target_v1(present: bool, unchanged: bool) -> bool {
    present && unchanged
}
/// A job-only receipt can release a host only when the job owns it.
/// Examples include a standalone browser and a refused cold reservation.
/// A pre-existing VM needs a separate confirmed stop.
#[no_mangle]
pub extern "C" fn faber_resource_release_idle_v1(
    verified: bool,
    job_only: bool,
    owns_host: bool,
) -> bool {
    verified && (!job_only || owns_host)
}

#[no_mangle]
pub extern "C" fn faber_resource_linux_preview_v1(managed: bool, remote: bool) -> bool {
    managed || remote
}

#[no_mangle]
pub extern "C" fn faber_resource_stop_peer_v1(detached: bool, native: bool) -> bool {
    detached && native
}
#[no_mangle]
pub extern "C" fn faber_resource_launch_match_v1(platform: bool, driver: bool) -> bool {
    platform && driver
}
#[no_mangle]
pub extern "C" fn faber_resource_sync_instance_v1(retain: bool, release: bool) -> u8 {
    if retain {
        1
    } else if release {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_os_probe_v1(exists: bool, permission: bool, gone: bool) -> u8 {
    if exists || permission {
        1
    } else if gone {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_vm_probe_v1(
    gone: bool,
    alive: bool,
    stopped: bool,
    registered: bool,
) -> u8 {
    if alive {
        1
    } else if !gone && !stopped {
        0
    } else if registered {
        2
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_host_probe_v1(
    runtime: bool,
    running: bool,
    eligible: bool,
    fallback: bool,
) -> bool {
    if runtime {
        running
    } else {
        eligible && fallback
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_checkpoint_backend_v1(mac: bool, linux: bool) -> u8 {
    if mac {
        1
    } else if linux {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_lima_action_v1(
    resume: bool,
    stopped: bool,
    qemu: bool,
    running: bool,
) -> u8 {
    if resume && !stopped {
        1
    } else if !qemu {
        2
    } else if !resume && !running {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_checkpoint_verb_v1(
    snapshot: bool,
    suspend: bool,
    resume: bool,
    restore: bool,
) -> u8 {
    if snapshot {
        1
    } else if suspend {
        2
    } else if resume {
        3
    } else if restore {
        4
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_source_v1(
    mobile: bool,
    browser: bool,
    linux: bool,
    observed: bool,
) -> u8 {
    if mobile {
        1
    } else if browser {
        2
    } else if linux && observed {
        3
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_status_v1(success: bool, incompatible: bool) -> u8 {
    if success {
        0
    } else if incompatible {
        5
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_tart_resume_v1(known: bool, running: bool, suspended: bool) -> u8 {
    if !known || running {
        1
    } else if !suspended {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_resource_canary_driver_v1(
    mobile: bool,
    candidate: bool,
    installed: bool,
) -> u8 {
    if !mobile {
        0
    } else if candidate {
        1
    } else if installed {
        2
    } else {
        0
    }
}

/// A driver registration can contradict an exited PID, but cannot establish
/// the identity of a replacement process. Exit requires unambiguous evidence.
#[repr(C)]
#[derive(Default, Clone, Copy)]
pub struct ProbeSnapshot {
    pub process: u8,
    pub runtime: bool,
    pub alive: bool,
    pub stopped: bool,
    pub registered: bool,
    pub running: bool,
    pub eligible: bool,
    pub fallback: bool,
}
#[no_mangle]
pub extern "C" fn faber_resource_probe_v1(snapshot: ProbeSnapshot) -> u8 {
    let p = snapshot;
    if p.process == 1 {
        return 1;
    }
    let vm = faber_resource_vm_probe_v1(
        p.process == 2,
        p.alive,
        p.runtime && p.stopped,
        p.registered,
    );
    if vm != 0 {
        return vm;
    }
    if faber_resource_host_probe_v1(p.runtime, p.running, p.eligible, p.fallback) {
        1
    } else {
        2
    }
}
#[test]
fn stale_registration_prevents_refund() {
    let mut p = ProbeSnapshot {
        process: 2,
        registered: true,
        runtime: true,
        ..Default::default()
    };
    assert_eq!(faber_resource_probe_v1(p), 2);
    p.alive = true;
    assert_eq!(faber_resource_probe_v1(p), 1);
    p.alive = false;
    p.registered = false;
    assert_eq!(faber_resource_probe_v1(p), 3);
    p.process = 0;
    p.fallback = true;
    p.eligible = true;
    assert_eq!(faber_resource_probe_v1(p), 2);
    p.runtime = false;
    assert_eq!(faber_resource_probe_v1(p), 1);
}
#[test]
fn checkpoint_and_queue_guards() {
    assert_eq!(faber_resource_lima_action_v1(true, false, true, true), 1);
    assert_eq!(faber_resource_lima_action_v1(false, false, false, true), 2);
    assert!(!faber_resource_promote_claim_v1(true, false, true));
    assert!(!faber_resource_resume_claim_v1(true, true, false));
    assert_eq!(faber_resource_sync_instance_v1(true, true), 1);
}
