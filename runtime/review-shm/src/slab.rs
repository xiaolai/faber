//! Immutable sealed slab `mmap` wrapper guarded by Zone-1 `slab_bounds_safe`.

use faber_review_core::universal::{slab_bounds_safe, SlabAccessDecision};
use memmap2::Mmap;
use std::fs::File;
use std::io;
use std::path::Path;

#[derive(Debug)]
pub enum SlabError {
    Io(io::Error),
    Unsealed,
    Empty,
    OutOfBounds,
}

impl From<io::Error> for SlabError {
    fn from(value: io::Error) -> Self {
        Self::Io(value)
    }
}

/// Read-only memory-mapped slab that refuses reads unless shrink/grow seals and bounds hold.
pub struct SealedSlab {
    mmap: Mmap,
    len: u64,
    shrink_sealed: bool,
    grow_sealed: bool,
}

impl SealedSlab {
    /// Open an immutable CAS object read-only. Callers must only pass files inside
    /// an append-only immutable store (`CasStore`).
    pub fn open_immutable(path: &Path) -> Result<Self, SlabError> {
        let file = File::open(path)?;
        let len = file.metadata()?.len();
        if len == 0 {
            return Err(SlabError::Empty);
        }
        // SAFETY: File resides in immutable CAS; read-only map cannot mutate backing bytes.
        let mmap = unsafe { Mmap::map(&file)? };
        Ok(Self {
            mmap,
            len,
            shrink_sealed: true,
            grow_sealed: true,
        })
    }

    pub fn len(&self) -> u64 {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    pub fn is_sealed(&self) -> bool {
        self.shrink_sealed && self.grow_sealed
    }

    /// Bounded read checked via Zone-1 `slab_bounds_safe` prior to slicing (zero overflow wrap).
    pub fn read_slice(&self, offset: u64, length: u64) -> Result<&[u8], SlabError> {
        match slab_bounds_safe(
            u64::from(self.shrink_sealed),
            u64::from(self.grow_sealed),
            self.len,
            offset,
            length,
        ) {
            0 => Err(SlabError::Unsealed),
            1 => Err(SlabError::Empty),
            2 => Err(SlabError::OutOfBounds),
            _ => {
                let start = offset as usize;
                let end = start + (length as usize);
                Ok(&self.mmap[start..end])
            }
        }
    }

    pub fn decision_for(&self, offset: u64, length: u64) -> SlabAccessDecision {
        match slab_bounds_safe(
            u64::from(self.shrink_sealed),
            u64::from(self.grow_sealed),
            self.len,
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
