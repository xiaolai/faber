use faber_resources::scheduling::*;

#[no_mangle]
pub extern "C" fn faber_recover_v1(state: u8, web: u8, zero: u8, probe: u8, cancelled: u8) -> u8 {
    let Some(state) = LeaseState::decode(state) else {
        return 255;
    };
    if web | zero | cancelled > 1 {
        return 255;
    }
    let probe = match probe {
        0 => Probe::Pending,
        1 => Probe::Alive,
        2 => Probe::Unknown,
        3 => Probe::Exited,
        _ => return 255,
    };
    state
        .recover(web != 0, zero != 0, probe, cancelled != 0)
        .map_or(9, |state| state as u8)
}

#[no_mangle]
pub extern "C" fn faber_cancel_v1(state: u8) -> u8 {
    LeaseState::decode(state).map_or(255, |s| s.cancel() as u8)
}
#[no_mangle]
pub extern "C" fn faber_exit_v1(
    verified: u8,
    cancelled: u8,
    release: u8,
    queued: u8,
    occupied: u8,
) -> u8 {
    if verified | cancelled | release | queued | occupied > 1 {
        return 255;
    }
    exit_plan(
        verified != 0,
        cancelled != 0,
        release != 0,
        queued != 0,
        occupied != 0,
    ) as u8
}
#[no_mangle]
pub extern "C" fn faber_queue_v1(stage: u8, foreground: u8, blocked: u8, cancelled: u8) -> u8 {
    if foreground | blocked | cancelled > 1 {
        return 255;
    }
    let stage = match stage {
        0 => QueueStage::Waiting,
        1 => QueueStage::CapacityShortage,
        2 => QueueStage::LostClaim,
        3 => QueueStage::Contended,
        4 => QueueStage::Promoted,
        _ => return 255,
    };
    queue_plan(stage, foreground != 0, blocked != 0, cancelled != 0) as u8
}

#[no_mangle]
pub extern "C" fn faber_checkpoint_step_v1(op: u8, status: u8, completed: u8, outcome: u8) -> u8 {
    checkpoint(op, status, completed, outcome).map_or(255, |step| step as u8)
}

#[no_mangle]
pub extern "C" fn faber_occupancy_v1(state: u8) -> u8 {
    LeaseState::decode(state).map_or(7, LeaseState::occupancy)
}
