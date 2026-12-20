//! Reconcile one launch snapshot without granting authority to a stale probe.
#[no_mangle]
pub extern "C" fn faber_startup_recover_v1(pending: bool, unchanged: bool, exited: bool) -> u8 {
    if !pending {
        0 // Ordinary workload.
    } else if !unchanged {
        3 // The launcher or a newer recovery already changed this lease.
    } else if exited {
        2 // Confirmed dead, settle under the same write lock.
    } else {
        1 // A VM probe cannot acknowledge startup for the launcher.
    }
}

#[no_mangle]
pub extern "C" fn faber_startup_prune_v1(cached: bool, same: bool, closed: bool) -> bool {
    cached && !same && closed
}

/// Choose which committed charge survives a stale launch observation.
#[no_mangle]
pub extern "C" fn faber_startup_projection_v1(active: bool, replacement: bool, warm: bool) -> u8 {
    if active {
        1 // Keep the lease, including a cancellation or uncertain failure.
    } else if replacement {
        2 // Adopt the new foreground lease.
    } else if warm {
        3 // Only the physical guest remains.
    } else {
        0 // Neither the lease nor the guest holds resources.
    }
}
