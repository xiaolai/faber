//! Immutable `ReviewPacket` types and CoW epoch/snapshot reclamation table.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CheckStatus {
    Pass,
    Fail,
    Skipped,
}

impl CheckStatus {
    /// Strict failure honesty: `Skipped` never folds to `Pass`.
    pub fn aggregate(statuses: &[Self]) -> Self {
        if statuses.contains(&Self::Fail) {
            Self::Fail
        } else if statuses.is_empty() || statuses.contains(&Self::Skipped) {
            Self::Skipped
        } else {
            Self::Pass
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ArtifactRef {
    pub sha256: [u8; 32],
    pub media_type: String,
    pub bytes: u64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DerivedArtifact {
    pub role: String,
    pub sha256: [u8; 32],
    pub media_type: String,
    pub out_of_band_stream: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CheckReceipt {
    pub source: String,
    pub status: CheckStatus,
    pub blocking: u32,
    pub advisory: u32,
    pub digest: [u8; 32],
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConstraintRecord {
    pub id: String,
    pub text: String,
    pub active: bool,
}

/// Immutable, SHA-bound bundle presented for human judgment.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReviewPacket {
    pub packet_id: String,
    pub output_id: String,
    pub revision_id: String,
    pub sequence: u64,
    pub parent_revision_ids: Vec<String>,
    pub blade_id: String,
    pub slot: String,
    pub round: u64,
    pub source_ref: ArtifactRef,
    pub baseline_sha256: Option<[u8; 32]>,
    pub derived_artifacts: Vec<DerivedArtifact>,
    pub check_receipts: Vec<CheckReceipt>,
    pub constraints: Vec<ConstraintRecord>,
}

impl ReviewPacket {
    pub fn overall_check_status(&self) -> CheckStatus {
        let mut has_skip = false;
        if self.check_receipts.is_empty() {
            return CheckStatus::Skipped;
        }
        for r in &self.check_receipts {
            match r.status {
                CheckStatus::Fail => return CheckStatus::Fail,
                CheckStatus::Skipped => has_skip = true,
                CheckStatus::Pass => {}
            }
        }
        if has_skip {
            CheckStatus::Skipped
        } else {
            CheckStatus::Pass
        }
    }
}

/// Fixed-capacity Copy-on-Write epoch pinning table.
/// A snapshot epoch may be reclaimed ONLY when `epoch < live_epoch` AND `pins == 0`.
pub const MAX_COW_SLOTS: usize = 16;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct EpochSlot {
    active: bool,
    epoch: u64,
    pins: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CowEpochTable {
    live_epoch: u64,
    slots: [EpochSlot; MAX_COW_SLOTS],
}

impl CowEpochTable {
    pub const fn new(initial_epoch: u64) -> Self {
        Self {
            live_epoch: initial_epoch,
            slots: [EpochSlot {
                active: false,
                epoch: 0,
                pins: 0,
            }; MAX_COW_SLOTS],
        }
    }

    pub const fn live_epoch(&self) -> u64 {
        self.live_epoch
    }

    /// Monotonically advance `live_epoch` and register `epoch` if not already tracked.
    pub fn publish_epoch(&mut self, next_epoch: u64) -> bool {
        if next_epoch <= self.live_epoch {
            return false;
        }
        if let Some(slot) = self.slots.iter_mut().find(|s| !s.active) {
            *slot = EpochSlot {
                active: true,
                epoch: next_epoch,
                pins: 0,
            };
            self.live_epoch = next_epoch;
            true
        } else {
            false
        }
    }

    pub fn pin(&mut self, epoch: u64) -> bool {
        if let Some(slot) = self.slots.iter_mut().find(|s| s.active && s.epoch == epoch) {
            if let Some(next) = slot.pins.checked_add(1) {
                slot.pins = next;
                return true;
            }
        }
        false
    }

    pub fn unpin(&mut self, epoch: u64) -> bool {
        if let Some(slot) = self.slots.iter_mut().find(|s| s.active && s.epoch == epoch) {
            if slot.pins > 0 {
                slot.pins -= 1;
                return true;
            }
        }
        false
    }

    /// Reclaim strictly superseded epochs with zero active reader pins.
    /// Writes reclaimed epoch IDs into `out` and returns count (zero heap allocation).
    pub fn reclaim_into(&mut self, out: &mut [u64]) -> usize {
        let mut count = 0;
        for slot in &mut self.slots {
            if slot.active && slot.epoch < self.live_epoch && slot.pins == 0 {
                if count >= out.len() {
                    break;
                }
                out[count] = slot.epoch;
                count += 1;
                *slot = EpochSlot {
                    active: false,
                    epoch: 0,
                    pins: 0,
                };
            }
        }
        count
    }

    pub fn active_count(&self) -> usize {
        self.slots.iter().filter(|s| s.active).count()
    }
}
