//! Cache-line-isolated (`align(128)`) wait-free triple-buffered SPSC ring.
//!
//! Zero heap allocations on steady-state `begin_write`, `try_commit`, `acquire_read`,
//! and `advance_seek`. Disjoint slot ownership is enforced by Zone-1
//! `ring_commit_action` and `ring_swap_disjoint`.
//!
//! Rust soundness:
//! - Single-threaded callers use `&mut SpscRing` methods (no aliased `&mut Fbm2Slot`).
//! - Cross-thread SPSC callers use [`SpscRing::split`], producing exclusive `!Sync`
//!   [`SpscProducer`] and [`SpscConsumer`] handles.
//! - `(spare_slot, dirty_bit, consumer_slot, seq)` are packed into a single atomic
//!   `u64` (`cs_state`) so producer topology validation never observes a torn
//!   `(consumer, spare)` pair during a concurrent consumer swap.

#[cfg(not(loom))]
mod sync {
    pub use core::cell::UnsafeCell;
    pub use core::sync::atomic::{AtomicU64, AtomicU8, Ordering};
}

#[cfg(loom)]
mod sync {
    pub use loom::cell::UnsafeCell;
    pub use loom::sync::atomic::{AtomicU64, AtomicU8, Ordering};
}

use core::marker::PhantomData;
use faber_review_core::universal::{
    ring_commit_action, ring_swap_disjoint, seek_epoch_next, RingCommitAction,
};
use review_blade_abi::{Fbm2Slot, SlotState};
use sync::{AtomicU64, AtomicU8, Ordering, UnsafeCell};

struct SlotCell(UnsafeCell<Fbm2Slot>);

impl SlotCell {
    #[cfg(not(loom))]
    const fn new(slot: Fbm2Slot) -> Self {
        Self(UnsafeCell::new(slot))
    }

    #[cfg(loom)]
    fn new(slot: Fbm2Slot) -> Self {
        Self(UnsafeCell::new(slot))
    }

    #[cfg(not(loom))]
    #[inline]
    fn with_raw<R>(&self, f: impl FnOnce(*const Fbm2Slot) -> R) -> R {
        f(self.0.get())
    }

    #[cfg(loom)]
    #[inline]
    fn with_raw<R>(&self, f: impl FnOnce(*const Fbm2Slot) -> R) -> R {
        self.0.with(f)
    }

    #[cfg(not(loom))]
    #[inline]
    fn with_mut_raw<R>(&self, f: impl FnOnce(*mut Fbm2Slot) -> R) -> R {
        f(self.0.get())
    }

    #[cfg(loom)]
    #[inline]
    fn with_mut_raw<R>(&self, f: impl FnOnce(*mut Fbm2Slot) -> R) -> R {
        self.0.with_mut(f)
    }
}

const IDX_MASK: u64 = 0b11;
const SPARE_DIRTY_BIT: u64 = 1 << 2;
const CONSUMER_SHIFT: u32 = 3;
const SEQ_SHIFT: u32 = 5;

#[inline]
const fn pack_cs(spare: u8, dirty: bool, consumer: u8, seq: u64) -> u64 {
    (spare as u64 & IDX_MASK)
        | (if dirty { SPARE_DIRTY_BIT } else { 0 })
        | ((consumer as u64 & IDX_MASK) << CONSUMER_SHIFT)
        | (seq << SEQ_SHIFT)
}

#[repr(C, align(128))]
struct PaddedAtomicU8(AtomicU8);

#[repr(C, align(128))]
struct PaddedAtomicU64(AtomicU64);

/// Lock-free triple-buffered SPSC ring with 128-byte aligned slots and atomics.
pub struct SpscRing {
    slots: [SlotCell; 3],
    producer_slot: PaddedAtomicU8,
    /// Atomically packs `(spare & 0b11) | (dirty << 2) | ((consumer & 0b11) << 3) | (seq << 5)`.
    cs_state: PaddedAtomicU64,
    live_epoch: PaddedAtomicU64,
    last_committed_slot: PaddedAtomicU8,
    last_committed_epoch: PaddedAtomicU64,
}

// SAFETY: `SpscRing` only exposes `&self` access to atomic fields; mutable slot access
// requires either `&mut SpscRing` or an exclusive `SpscProducer` / `SpscConsumer` pair
// produced by `split(&mut self)`.
unsafe impl Send for SpscRing {}
unsafe impl Sync for SpscRing {}

/// Exclusive producer endpoint (`Send`, `!Sync`).
pub struct SpscProducer<'a> {
    ring: &'a SpscRing,
    _not_sync: PhantomData<core::cell::UnsafeCell<()>>,
}

/// Exclusive consumer endpoint (`Send`, `!Sync`).
pub struct SpscConsumer<'a> {
    ring: &'a SpscRing,
    _not_sync: PhantomData<core::cell::UnsafeCell<()>>,
}

// SAFETY: `split(&mut SpscRing)` guarantees at most one `SpscProducer` and one
// `SpscConsumer` exist simultaneously, and each endpoint is `!Sync` and requires `&mut self`
// for slot access. Disjoint slot ownership `{producer, consumer, spare} == {0, 1, 2}` is
// preserved across `AcqRel` CAS edges on `cs_state`.
unsafe impl Send for SpscProducer<'_> {}
unsafe impl Send for SpscConsumer<'_> {}

impl Default for SpscRing {
    fn default() -> Self {
        Self::new()
    }
}

impl SpscRing {
    #[cfg(not(loom))]
    pub const fn new() -> Self {
        Self {
            slots: [
                SlotCell::new(Fbm2Slot::empty(0)),
                SlotCell::new(Fbm2Slot::empty(1)),
                SlotCell::new(Fbm2Slot::empty(2)),
            ],
            producer_slot: PaddedAtomicU8(AtomicU8::new(0)),
            cs_state: PaddedAtomicU64(AtomicU64::new(pack_cs(2, false, 1, 0))),
            live_epoch: PaddedAtomicU64(AtomicU64::new(0)),
            last_committed_slot: PaddedAtomicU8(AtomicU8::new(1)),
            last_committed_epoch: PaddedAtomicU64(AtomicU64::new(0)),
        }
    }

    #[cfg(loom)]
    pub fn new() -> Self {
        Self {
            slots: [
                SlotCell::new(Fbm2Slot::empty(0)),
                SlotCell::new(Fbm2Slot::empty(1)),
                SlotCell::new(Fbm2Slot::empty(2)),
            ],
            producer_slot: PaddedAtomicU8(AtomicU8::new(0)),
            cs_state: PaddedAtomicU64(AtomicU64::new(pack_cs(2, false, 1, 0))),
            live_epoch: PaddedAtomicU64(AtomicU64::new(0)),
            last_committed_slot: PaddedAtomicU8(AtomicU8::new(1)),
            last_committed_epoch: PaddedAtomicU64(AtomicU64::new(0)),
        }
    }

    /// Split into compile-time exclusive `(producer, consumer)` handles for two-thread SPSC use.
    #[inline]
    pub fn split(&mut self) -> (SpscProducer<'_>, SpscConsumer<'_>) {
        (
            SpscProducer {
                ring: self,
                _not_sync: PhantomData,
            },
            SpscConsumer {
                ring: self,
                _not_sync: PhantomData,
            },
        )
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

    /// Single-threaded producer helper; borrow of `&mut self` prevents aliased `&mut Fbm2Slot`.
    #[cfg(not(loom))]
    #[inline]
    pub fn begin_write(&mut self) -> (u8, &mut Fbm2Slot) {
        self.begin_write_unchecked()
    }

    /// Scoped producer slot mutation (tracks causal access under `loom::cell::UnsafeCell`).
    #[inline]
    pub fn with_write_slot<R>(&mut self, f: impl FnOnce(u8, &mut Fbm2Slot) -> R) -> R {
        self.with_write_slot_unchecked(f)
    }

    /// Single-threaded commit helper; cannot run while a `&mut Fbm2Slot` borrow is live.
    #[inline]
    pub fn try_commit(
        &mut self,
        fence_elapsed_us: u64,
        fence_timeout_us: u64,
        frame_epoch: u64,
    ) -> RingCommitAction {
        self.try_commit_unchecked(fence_elapsed_us, fence_timeout_us, frame_epoch)
    }

    /// Single-threaded consumer helper.
    #[inline]
    pub fn acquire_read(&mut self) -> (u8, Fbm2Slot) {
        self.acquire_read_unchecked()
    }

    #[inline]
    pub fn last_committed_epoch(&self) -> u64 {
        self.last_committed_epoch.0.load(Ordering::Acquire)
    }

    /// Returns a snapshot of `(producer, consumer, spare)` slot indices.
    /// Callers must synchronize externally (e.g., `&mut self` or after thread join)
    /// to guarantee a linearizable triple snapshot.
    #[inline]
    pub fn slot_indices(&self) -> (u8, u8, u8) {
        let p = self.producer_slot.0.load(Ordering::Acquire);
        let cs = self.cs_state.0.load(Ordering::Acquire);
        let s = (cs & IDX_MASK) as u8;
        let c = ((cs >> CONSUMER_SHIFT) & IDX_MASK) as u8;
        (p, c, s)
    }

    /// Internal: caller must guarantee sole producer access and no live `&mut Fbm2Slot`.
    #[cfg(not(loom))]
    #[inline]
    fn begin_write_unchecked(&self) -> (u8, &mut Fbm2Slot) {
        let idx = self.producer_slot.0.load(Ordering::Relaxed);
        debug_assert!(idx <= 2);
        // SAFETY: Sole producer exclusively owns `slots[producer_slot]`; `producer_slot`
        // is disjoint from both `consumer` and `spare` stored in `cs_state`.
        let slot = unsafe { &mut *self.slots[idx as usize].0.get() };
        slot.slot_index = idx;
        slot.state = SlotState::Writing as u8;
        (idx, slot)
    }

    /// Internal: scoped mutable access so `loom::cell::UnsafeCell` tracks exact causality.
    #[inline]
    fn with_write_slot_unchecked<R>(&self, f: impl FnOnce(u8, &mut Fbm2Slot) -> R) -> R {
        let idx = self.producer_slot.0.load(Ordering::Relaxed);
        debug_assert!(idx <= 2);
        self.slots[idx as usize].with_mut_raw(|ptr| {
            // SAFETY: Sole producer exclusively owns `slots[producer_slot]`; `producer_slot`
            // is disjoint from both `consumer` and `spare` stored in `cs_state`.
            let slot = unsafe { &mut *ptr };
            slot.slot_index = idx;
            slot.state = SlotState::Writing as u8;
            f(idx, slot)
        })
    }

    /// Internal: caller must guarantee sole producer access and no live `&mut Fbm2Slot`.
    #[inline]
    fn try_commit_unchecked(
        &self,
        fence_elapsed_us: u64,
        fence_timeout_us: u64,
        frame_epoch: u64,
    ) -> RingCommitAction {
        let p = self.producer_slot.0.load(Ordering::Relaxed);
        let mut cs = self.cs_state.0.load(Ordering::Acquire);
        let s = (cs & IDX_MASK) as u8;
        let c = ((cs >> CONSUMER_SHIFT) & IDX_MASK) as u8;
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
                self.slots[p as usize].with_mut_raw(|ptr| {
                    // SAFETY: `p` is still exclusively owned by producer until the CAS below succeeds.
                    unsafe {
                        let slot = &mut *ptr;
                        slot.state = SlotState::Committed as u8;
                        slot.view_epoch = frame_epoch;
                    }
                });
                loop {
                    let cur_s = (cs & IDX_MASK) as u8;
                    let cur_c = ((cs >> CONSUMER_SHIFT) & IDX_MASK) as u8;
                    if ring_swap_disjoint(p as u64, cur_c as u64, cur_s as u64, 1) != 1 {
                        return RingCommitAction::DenyInvalidTopology;
                    }
                    let next_seq = (cs >> SEQ_SHIFT).wrapping_add(1);
                    let new_cs = pack_cs(p, true, cur_c, next_seq);
                    match self.cs_state.0.compare_exchange_weak(
                        cs,
                        new_cs,
                        Ordering::AcqRel,
                        Ordering::Acquire,
                    ) {
                        Ok(_) => {
                            self.producer_slot.0.store(cur_s, Ordering::Release);
                            self.last_committed_slot.0.store(p, Ordering::Release);
                            self.last_committed_epoch
                                .0
                                .store(frame_epoch, Ordering::Release);
                            return RingCommitAction::CommitSwapSpare;
                        }
                        Err(observed) => cs = observed,
                    }
                }
            }
        }
    }

    /// Internal: caller must guarantee sole consumer access.
    #[inline]
    fn acquire_read_unchecked(&self) -> (u8, Fbm2Slot) {
        let mut cur = self.cs_state.0.load(Ordering::Acquire);
        let c = loop {
            let cur_s = (cur & IDX_MASK) as u8;
            let cur_c = ((cur >> CONSUMER_SHIFT) & IDX_MASK) as u8;
            if (cur & SPARE_DIRTY_BIT) == 0 {
                break cur_c;
            }
            let next_seq = (cur >> SEQ_SHIFT).wrapping_add(1);
            let new_cs = pack_cs(cur_c, false, cur_s, next_seq);
            match self.cs_state.0.compare_exchange_weak(
                cur,
                new_cs,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => break cur_s,
                Err(observed) => cur = observed,
            }
        };
        debug_assert!(c <= 2);
        let copy = self.slots[c as usize].with_raw(|ptr| {
            // SAFETY: `c` is exclusively owned by consumer after the Acquire edge above.
            unsafe { *ptr }
        });
        (c, copy)
    }
}

impl SpscProducer<'_> {
    #[inline]
    pub fn advance_seek(&self, incoming_epoch: u64) -> u64 {
        self.ring.advance_seek(incoming_epoch)
    }

    #[inline]
    pub fn live_epoch(&self) -> u64 {
        self.ring.live_epoch()
    }

    #[cfg(not(loom))]
    #[inline]
    pub fn begin_write(&mut self) -> (u8, &mut Fbm2Slot) {
        self.ring.begin_write_unchecked()
    }

    #[inline]
    pub fn with_write_slot<R>(&mut self, f: impl FnOnce(u8, &mut Fbm2Slot) -> R) -> R {
        self.ring.with_write_slot_unchecked(f)
    }

    #[inline]
    pub fn try_commit(
        &mut self,
        fence_elapsed_us: u64,
        fence_timeout_us: u64,
        frame_epoch: u64,
    ) -> RingCommitAction {
        self.ring
            .try_commit_unchecked(fence_elapsed_us, fence_timeout_us, frame_epoch)
    }
}

impl SpscConsumer<'_> {
    #[inline]
    pub fn advance_seek(&self, incoming_epoch: u64) -> u64 {
        self.ring.advance_seek(incoming_epoch)
    }

    #[inline]
    pub fn live_epoch(&self) -> u64 {
        self.ring.live_epoch()
    }

    #[inline]
    pub fn acquire_read(&mut self) -> (u8, Fbm2Slot) {
        self.ring.acquire_read_unchecked()
    }
}
