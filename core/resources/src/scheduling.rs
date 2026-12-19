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
