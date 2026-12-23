//! Plugin-bridge design lease adapter combining `faber-evidence` policy with kernel lease primitives.
use faber_review_core::services::{expired, same_lease};

#[repr(C)]
pub struct LeaseProjection {
    pub status: u32,
    pub expired: bool,
    pub valid: bool,
}

#[no_mangle]
pub extern "C" fn faber_design_projection_v1(
    closed: bool,
    expiry: i64,
    now: i64,
    frozen: bool,
    epoch: bool,
    generation: bool,
) -> LeaseProjection {
    let elapsed = expiry <= now;
    let status = faber_evidence::faber_design_replay_v1(
        closed,
        elapsed,
        frozen,
        same_lease(epoch, generation),
    );
    LeaseProjection {
        status,
        expired: expired(closed, elapsed),
        valid: status == faber_evidence::Replay::Current as u32,
    }
}

#[no_mangle]
pub extern "C" fn faber_design_writer_v1(
    closed: bool,
    expiry: i64,
    now: i64,
    frozen: bool,
    allow_frozen: bool,
    writer: bool,
    epoch: bool,
    generation: bool,
) -> u32 {
    faber_evidence::faber_design_write_v1(
        closed,
        expiry <= now,
        frozen,
        allow_frozen,
        writer,
        same_lease(epoch, generation),
    )
}
