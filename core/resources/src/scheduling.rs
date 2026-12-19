//! Crash recovery and dispatch under a host-owned inventory lock.
//! Plans contain no OS handles or identifiers. Adapters must publish the
//! resulting lease only after their durable compare-and-swap succeeds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum LeaseState {
    Queued,
    Reserving,
    Running,
    Paused,
    Suspended,
    Unverified,
    Reprobe,
    Cancelled,
    Released,
}

impl LeaseState {
    pub fn decode(value: u8) -> Option<Self> {
        use LeaseState::*;
        [
            Queued, Reserving, Running, Paused, Suspended, Unverified, Reprobe, Cancelled, Released,
        ]
        .get(value as usize)
        .copied()
    }
    /// Flags for an outstanding record, a charged guest, and the foreground fence.
    pub fn occupancy(self) -> u8 {
        use LeaseState::*;
        match self {
            Cancelled | Released => 0,
            Queued => 1,
            Suspended => 3,
            Reserving | Running | Paused | Unverified | Reprobe => 7,
        }
    }

    pub fn cancel(self) -> Cancellation {
        match self {
            Self::Queued => Cancellation::Withdraw,
            Self::Cancelled | Self::Released => Cancellation::Terminal,
            _ => Cancellation::Request,
        }
    }
    pub fn recover(self, web: bool, zero: bool, probe: Probe, cancelled: bool) -> Option<Self> {
        use LeaseState::*;
        match self {
            Queued | Cancelled | Released => Some(self),
            _ if web && (zero || self == Reprobe) => Some(Reprobe),
            Paused | Suspended => Some(self),
            _ => match probe {
                Probe::Pending => None,
                Probe::Alive => Some(Running),
                Probe::Unknown => Some(Unverified),
                Probe::Exited if cancelled => Some(Cancelled),
                Probe::Exited => Some(Released),
            },
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Probe {
    Pending,
    Alive,
    Unknown,
    Exited,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Cancellation {
    Terminal,
    Withdraw,
    Request,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum ExitPlan {
    Retain,
    Release,
    Cancel,
    ReleaseHost,
    CancelHost,
}
pub fn exit_plan(
    verified: bool,
    cancelled: bool,
    release_idle: bool,
    queued: bool,
    occupied: bool,
) -> ExitPlan {
    use ExitPlan::*;
    if !verified {
        return Retain;
    }
    match (cancelled, release_idle && !(queued || occupied)) {
        (false, false) => Release,
        (true, false) => Cancel,
        (false, true) => ReleaseHost,
        (true, true) => CancelHost,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum QueueStage {
    Waiting,
    CapacityShortage,
    LostClaim,
    Contended,
    Promoted,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum QueuePlan {
    Skip,
    Attempt,
    Fence,
    Discard,
    Admit,
    AdmitAndFence,
}
pub fn queue_plan(
    stage: QueueStage,
    foreground: bool,
    blocked: bool,
    cancelled: bool,
) -> QueuePlan {
    use QueuePlan::*;
    match stage {
        QueueStage::Waiting if cancelled || (blocked && foreground) => Skip,
        QueueStage::Waiting => Attempt,
        QueueStage::CapacityShortage if !foreground => Skip,
        QueueStage::CapacityShortage | QueueStage::Contended => Fence,
        QueueStage::LostClaim => Discard,
        QueueStage::Promoted if foreground => AdmitAndFence,
        QueueStage::Promoted => Admit,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_confirmed_exit_can_refund() {
        for cancelled in [false, true] {
            for queued in [false, true] {
                for occupied in [false, true] {
                    assert_eq!(
                        exit_plan(false, cancelled, true, queued, occupied),
                        ExitPlan::Retain
                    );
                    assert_eq!(
                        matches!(
                            exit_plan(true, cancelled, true, queued, occupied),
                            ExitPlan::ReleaseHost | ExitPlan::CancelHost
                        ),
                        !queued && !occupied
                    );
                }
            }
        }
    }
    #[test]
    fn crash_during_launch_needs_probe_before_refund() {
        let recover = |probe| LeaseState::Reserving.recover(false, false, probe, true);
        assert_eq!(recover(Probe::Pending), None);
        assert_eq!(recover(Probe::Unknown), Some(LeaseState::Unverified));
        assert_eq!(recover(Probe::Alive), Some(LeaseState::Running));
        assert_eq!(recover(Probe::Exited), Some(LeaseState::Cancelled));
    }
    #[test]
    fn foreground_fence_allows_background_only() {
        assert_eq!(
            queue_plan(QueueStage::CapacityShortage, true, false, false),
            QueuePlan::Fence
        );
        assert_eq!(
            queue_plan(QueueStage::Waiting, true, true, false),
            QueuePlan::Skip
        );
        assert_eq!(
            queue_plan(QueueStage::Waiting, false, true, false),
            QueuePlan::Attempt
        );
        assert_eq!(
            queue_plan(QueueStage::LostClaim, true, false, false),
            QueuePlan::Discard
        );
    }
}

/// The host executes one effect at a time, then reports its outcome. Only
/// confirmed resume failure permits rolling back RAM after invoking the driver.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Checkpoint {
    Start,
    Disk,
    Invalidate,
    Invoke,
    Suspend,
    ReserveRam,
    ReserveLease,
    BeginResume,
    ConfirmLaunch,
    FinishResume,
    UndoLedger,
    UndoLease,
    UndoRam,
    Done,
    Failed,
    Unverified,
    InvalidState,
}

pub fn checkpoint(op: u8, status: u8, completed: u8, outcome: u8) -> Option<Checkpoint> {
    use Checkpoint::*;
    const EFFECTS: [Checkpoint; 13] = [
        Start,
        Disk,
        Invalidate,
        Invoke,
        Suspend,
        ReserveRam,
        ReserveLease,
        BeginResume,
        ConfirmLaunch,
        FinishResume,
        UndoLedger,
        UndoLease,
        UndoRam,
    ];
    let step = *EFFECTS.get(usize::from(completed))?;
    if op > 3 || status > 2 || outcome > 2 {
        return None;
    }
    if status != u8::from(op == 3) {
        return Some(InvalidState);
    }
    Some(match (op, step, outcome) {
        (3, Invoke, 2) => Unverified,
        (3, Invoke, 1) => UndoLedger,
        (3, BeginResume, 1 | 2) => UndoLease,
        (3, ReserveLease, 1 | 2) => UndoRam,
        (_, _, 1 | 2) => Failed,

        (3, Start, _) => ReserveRam,
        (3, ReserveRam, _) => ReserveLease,
        (3, ReserveLease, _) => BeginResume,
        (3, BeginResume, _) => Invoke,
        (3, Invoke, _) => ConfirmLaunch,
        (3, ConfirmLaunch, _) => FinishResume,
        (3, FinishResume, _) => Done,
        (3, UndoLedger, _) => UndoLease,
        (3, UndoLease, _) => UndoRam,
        (3, _, _) => Failed,

        (_, Start, _) => Disk,
        (0, Disk, _) => Invoke,
        (_, Disk, _) => Invalidate,
        (1 | 2, Invalidate, _) => Invoke,
        (2, Invoke, _) => Suspend,
        (2, Suspend, _) | (_, Invoke, _) => Done,
        _ => Failed,
    })
}

#[test]
fn checkpoint_rejects_invalid_inputs() {
    for facts in [(4, 0, 0, 0), (1, 3, 0, 0), (0, 0, 13, 0), (3, 1, 3, 3)] {
        assert_eq!(checkpoint(facts.0, facts.1, facts.2, facts.3), None);
    }
}

/// A failed acknowledgement after launch is never proof of guest exit.
/// 0 retain, 1 record running, 2 release, 3 require recovery probe.
#[no_mangle]
pub extern "C" fn faber_vm_reservation_v1(phase: u8, durable: u8, flag: u8, kind: u8) -> u8 {
    match phase {
        0 if flag == 1 => 2,
        0 if durable == 1 && flag == 0 => 1,
        1 if kind <= 8 => 2,
        1 if durable == 1 => 3,
        2 => 3,
        3 if flag == 1 && kind == 1 => 2,
        _ => 0,
    }
}

#[test]
fn launch_ack_failure_cannot_refund() {
    for kind in 0..=u8::MAX {
        assert_eq!(faber_vm_reservation_v1(2, 1, 0, kind), 3);
        assert_eq!(
            faber_vm_reservation_v1(1, 1, 0, kind),
            if kind <= 8 { 2 } else { 3 }
        );
        assert_eq!(faber_vm_reservation_v1(3, 1, 0, kind), 0);
    }
}
