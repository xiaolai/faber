//! Triple-buffered SPSC ring state machine & sealed slab read guards
//! (`INV_SHM_RING_NO_TEAR_NO_SIGBUS`).

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RingCommitAction {
    DenyInvalidTopology = 0,
    AbortStaleEpoch = 1,
    FallbackLastCommittedTimeout = 2,
    DenyFutureEpoch = 3,
    CommitSwapSpare = 4,
}

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SlabAccessDecision {
    DenyUnsealedSlab = 0,
    DenyEmptySlab = 1,
    DenyOutOfBounds = 2,
    AllowMmapRead = 3,
}

/// Pure decision function (kind 6):
/// Triple-buffered SPSC slot indices `{0, 1, 2}` must remain strictly pairwise disjoint.
#[inline]
pub fn ring_commit_action(
    producer_slot: u64,
    consumer_slot: u64,
    spare_slot: u64,
    fence_elapsed_us: u64,
    fence_timeout_us: u64,
    frame_epoch: u64,
    live_epoch: u64,
) -> u64 {
    if producer_slot > 2 {
        0
    } else if consumer_slot > 2 {
        0
    } else if spare_slot > 2 {
        0
    } else if producer_slot == consumer_slot {
        0
    } else if producer_slot == spare_slot {
        0
    } else if consumer_slot == spare_slot {
        0
    } else if frame_epoch < live_epoch {
        1
    } else if fence_timeout_us == 0 {
        2
    } else if fence_elapsed_us >= fence_timeout_us {
        2
    } else if frame_epoch > live_epoch {
        3
    } else {
        4
    }
}

/// Pure decision function (kind 7):
/// Verify atomic producer <-> spare swap preserves triple-buffer slot disjointness.
#[inline]
pub fn ring_swap_disjoint(
    producer_slot: u64,
    consumer_slot: u64,
    spare_slot: u64,
    do_swap: u64,
) -> u64 {
    if producer_slot > 2 {
        0
    } else if consumer_slot > 2 {
        0
    } else if spare_slot > 2 {
        0
    } else if producer_slot == consumer_slot {
        0
    } else if producer_slot == spare_slot {
        0
    } else if consumer_slot == spare_slot {
        0
    } else {
        let next_p = if do_swap == 1 {
            spare_slot
        } else {
            producer_slot
        };
        let next_s = if do_swap == 1 {
            producer_slot
        } else {
            spare_slot
        };
        if (next_p != consumer_slot) & (next_p != next_s) & (next_s != consumer_slot) {
            1
        } else {
            0
        }
    }
}

/// Pure decision function (kind 8): monotonic non-wrapping seek/view epoch progression.
#[inline]
pub fn seek_epoch_next(current_epoch: u64, incoming_epoch: u64) -> u64 {
    if incoming_epoch > current_epoch {
        incoming_epoch
    } else {
        current_epoch
    }
}

/// Pure decision function (kind 9): sealed fixed-size slab mmap read guard.
#[inline]
pub fn slab_bounds_safe(
    shrink_sealed: u64,
    grow_sealed: u64,
    slab_size: u64,
    offset: u64,
    length: u64,
) -> u64 {
    if shrink_sealed != 1 {
        0
    } else if grow_sealed != 1 {
        0
    } else if slab_size == 0 {
        1
    } else if offset > slab_size {
        2
    } else if length > slab_size - offset {
        2
    } else {
        3
    }
}

/// Zero-allocation Copy triple-buffered SPSC state machine.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TripleBufferState {
    pub producer: u8,
    pub consumer: u8,
    pub spare: u8,
    pub live_epoch: u64,
    pub last_committed_slot: u8,
    pub last_committed_epoch: u64,
    pub spare_ready: bool,
}

impl Default for TripleBufferState {
    fn default() -> Self {
        Self::new()
    }
}

impl TripleBufferState {
    pub const fn new() -> Self {
        Self {
            producer: 0,
            consumer: 1,
            spare: 2,
            live_epoch: 0,
            last_committed_slot: 1,
            last_committed_epoch: 0,
            spare_ready: false,
        }
    }

    #[inline]
    pub fn is_disjoint(&self) -> bool {
        ring_swap_disjoint(
            self.producer as u64,
            self.consumer as u64,
            self.spare as u64,
            0,
        ) == 1
    }

    /// Monotonically advance `live_epoch`; stale incoming epochs are ignored.
    #[inline]
    pub fn advance_seek(&mut self, incoming_epoch: u64) -> u64 {
        let next = seek_epoch_next(self.live_epoch, incoming_epoch);
        if next > self.live_epoch {
            self.live_epoch = next;
            self.spare_ready = false;
        }
        self.live_epoch
    }

    /// Attempt to commit `producer` slot into `spare`.
    #[inline]
    pub fn try_commit(
        &mut self,
        fence_elapsed_us: u64,
        fence_timeout_us: u64,
        frame_epoch: u64,
    ) -> RingCommitAction {
        let action = ring_commit_action(
            self.producer as u64,
            self.consumer as u64,
            self.spare as u64,
            fence_elapsed_us,
            fence_timeout_us,
            frame_epoch,
            self.live_epoch,
        );
        match action {
            0 => RingCommitAction::DenyInvalidTopology,
            1 => RingCommitAction::AbortStaleEpoch,
            2 => RingCommitAction::FallbackLastCommittedTimeout,
            3 => RingCommitAction::DenyFutureEpoch,
            _ => {
                debug_assert_eq!(
                    ring_swap_disjoint(
                        self.producer as u64,
                        self.consumer as u64,
                        self.spare as u64,
                        1,
                    ),
                    1
                );
                let committed = self.producer;
                core::mem::swap(&mut self.producer, &mut self.spare);
                self.last_committed_slot = committed;
                self.last_committed_epoch = frame_epoch;
                self.spare_ready = true;
                RingCommitAction::CommitSwapSpare
            }
        }
    }

    /// Consumer swaps `consumer` with `spare` when a fresh frame is ready.
    /// Returns the slot index the consumer should read from.
    #[inline]
    pub fn consume_latest(&mut self) -> u8 {
        if self.spare_ready && self.is_disjoint() {
            core::mem::swap(&mut self.consumer, &mut self.spare);
            self.spare_ready = false;
        }
        self.consumer
    }

    #[inline]
    pub fn check_slab_read(
        shrink_sealed: bool,
        grow_sealed: bool,
        slab_size: u64,
        offset: u64,
        length: u64,
    ) -> SlabAccessDecision {
        match slab_bounds_safe(
            u64::from(shrink_sealed),
            u64::from(grow_sealed),
            slab_size,
            offset,
            length,
        ) {
            0 => SlabAccessDecision::DenyUnsealedSlab,
            1 => SlabAccessDecision::DenyEmptySlab,
            2 => SlabAccessDecision::DenyOutOfBounds,
            _ => SlabAccessDecision::AllowMmapRead,
        }
    }
}
