//! Cache-line-isolated (`align(128)`) wait-free triple-buffered SPSC ring.
//!
//! Zero heap allocations on steady-state `begin_write`, `try_commit`, `acquire_read`,
//! and `advance_seek`. Disjoint slot ownership is enforced by Zone-1
//! `ring_commit_action` and `ring_swap_disjoint`.

use core::cell::UnsafeCell;
use core::sync::atomic::{AtomicU64, AtomicU8, Ordering};
use faber_review_core::universal::{
    ring_commit_action, ring_swap_disjoint, seek_epoch_next, RingCommitAction,
};
use review_blade_abi::{Fbm2Slot, SlotState};

const SPARE_IDX_MASK: u64 = 0b11;
const SPARE_DIRTY_BIT: u64 = 1 << 2;

#[repr(C, align(128))]
struct PaddedAtomicU8(AtomicU8);

#[repr(C, align(128))]
struct PaddedAtomicU64(AtomicU64);

/// Lock-free / wait-free triple-buffered SPSC ring with 128-byte aligned slots and atomics.
pub struct SpscRing {
    slots: [UnsafeCell<Fbm2Slot>; 3],
    producer_slot: PaddedAtomicU8,
    consumer_slot: PaddedAtomicU8,
    /// Packs `(spare_index & 0b11) | (dirty_bit << 2) | (seq << 3)`.
    spare_state: PaddedAtomicU64,
    live_epoch: PaddedAtomicU64,
    last_committed_slot: PaddedAtomicU8,
    last_committed_epoch: PaddedAtomicU64,
}

// SAFETY: `SpscRing` enforces strict disjoint slot ownership `{producer, consumer, spare} == {0, 1, 2}`
// with Acquire/Release publication edges across `spare_state`.
unsafe impl Send for SpscRing {}
unsafe impl Sync for SpscRing {}

impl Default for SpscRing {
    fn default() -> Self {
        Self::new()
    }
}

impl SpscRing {
    pub const fn new() -> Self {
        Self {
            slots: [
                UnsafeCell::new(Fbm2Slot::empty(0)),
                UnsafeCell::new(Fbm2Slot::empty(1)),
                UnsafeCell::new(Fbm2Slot::empty(2)),
            ],
            producer_slot: PaddedAtomicU8(AtomicU8::new(0)),
            consumer_slot: PaddedAtomicU8(AtomicU8::new(1)),
            spare_state: PaddedAtomicU64(AtomicU64::new(2)),
            live_epoch: PaddedAtomicU64(AtomicU64::new(0)),
            last_committed_slot: PaddedAtomicU8(AtomicU8::new(1)),
            last_committed_epoch: PaddedAtomicU64(AtomicU64::new(0)),
        }
    }

    #[inline]
    pub fn live_epoch(&self) -> u64 {
        self.live_epoch.0.load(Ordering::Acquire)
    }

    /// Monotonically advance `live_epoch` (`seek_epoch_next`), discarding stale seeks.
    /// Zero heap allocations.
    #[inline]
    pub fn advance_seek(&self, incoming_epoch: u64) -> u64 {
        let mut cur = self.live_epoch.0.load(Ordering::Acquire);
        loop {
            let next = seek_epoch_next(cur, incoming_epoch);
            if next == cur {
                return cur;
            }
            match self.live_epoch.0.compare_exchange_weak(
                cur,
                next,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => return next,
                Err(observed) => cur = observed,
            }
        }
    }

    /// Producer obtains mutable access to its exclusively owned write slot (zero alloc).
    #[inline]
    pub fn begin_write(&self) -> (u8, &mut Fbm2Slot) {
        let idx = self.producer_slot.0.load(Ordering::Relaxed);
        debug_assert!(idx <= 2);
        // SAFETY: Only the single producer accesses `slots[producer_slot]`; `producer_slot`
        // is disjoint from `consumer_slot` and `spare_state & 0b11`.
        let slot = unsafe { &mut *self.slots[idx as usize].get() };
        slot.slot_index = idx;
        slot.state = SlotState::Writing as u8;
        (idx, slot)
    }

    /// Producer attempts to publish its current slot into `spare` with fence-timeout safety.
    /// Zero heap allocations.
    #[inline]
    pub fn try_commit(
        &self,
        fence_elapsed_us: u64,
        fence_timeout_us: u64,
        frame_epoch: u64,
    ) -> RingCommitAction {
        let p = self.producer_slot.0.load(Ordering::Acquire);
        let c = self.consumer_slot.0.load(Ordering::Acquire);
        let packed_spare = self.spare_state.0.load(Ordering::Acquire);
        let s = (packed_spare & SPARE_IDX_MASK) as u8;
        let live = self.live_epoch.0.load(Ordering::Acquire);

        let decision = ring_commit_action(
            p as u64,
            c as u64,
            s as u64,
            fence_elapsed_us,
            fence_timeout_us,
            frame_epoch,
            live,
        );
        match decision {
            0 => RingCommitAction::DenyInvalidTopology,
            1 => RingCommitAction::AbortStaleEpoch,
            2 => RingCommitAction::FallbackLastCommittedTimeout,
            3 => RingCommitAction::DenyFutureEpoch,
            _ => {
                debug_assert_eq!(ring_swap_disjoint(p as u64, c as u64, s as u64, 1), 1);
                // SAFETY: `p` is still exclusively owned by producer until the swap below.
                unsafe {
                    let slot = &mut *self.slots[p as usize].get();
                    slot.state = SlotState::Committed as u8;
                    slot.view_epoch = frame_epoch;
                }
                let next_seq = (packed_spare >> 3).wrapping_add(1);
                let new_spare = (p as u64) | SPARE_DIRTY_BIT | (next_seq << 3);
                let old_spare = self.spare_state.0.swap(new_spare, Ordering::AcqRel);
                let new_p = (old_spare & SPARE_IDX_MASK) as u8;
                self.producer_slot.0.store(new_p, Ordering::Release);
                self.last_committed_slot.0.store(p, Ordering::Release);
                self.last_committed_epoch
                    .0
                    .store(frame_epoch, Ordering::Release);
                RingCommitAction::CommitSwapSpare
            }
        }
    }

    /// Consumer acquires the latest committed slot (or keeps reading its current slot).
    /// Zero heap allocations.
    #[inline]
    pub fn acquire_read(&self) -> (u8, Fbm2Slot) {
        let mut c = self.consumer_slot.0.load(Ordering::Relaxed);
        let packed = self.spare_state.0.load(Ordering::Acquire);
        if (packed & SPARE_DIRTY_BIT) != 0 {
            let next_seq = (packed >> 3).wrapping_add(1);
            let old = self
                .spare_state
                .0
                .swap((c as u64) | (next_seq << 3), Ordering::AcqRel);
            c = (old & SPARE_IDX_MASK) as u8;
            self.consumer_slot.0.store(c, Ordering::Release);
        }
        // SAFETY: `c` is exclusively owned by consumer after the Acquire swap above.
        let copy = unsafe { *self.slots[c as usize].get() };
        (c, copy)
    }

    #[inline]
    pub fn last_committed_epoch(&self) -> u64 {
        self.last_committed_epoch.0.load(Ordering::Acquire)
    }

    #[inline]
    pub fn slot_indices(&self) -> (u8, u8, u8) {
        (
            self.producer_slot.0.load(Ordering::Acquire),
            self.consumer_slot.0.load(Ordering::Acquire),
            (self.spare_state.0.load(Ordering::Acquire) & SPARE_IDX_MASK) as u8,
        )
    }
}
