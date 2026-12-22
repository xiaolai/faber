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

fn check_file_seals(file: &File, meta: &std::fs::Metadata) -> (bool, bool) {
    #[cfg(target_os = "linux")]
    {
        use std::os::fd::AsRawFd;
        // SAFETY: `file` owns a valid open descriptor.
        let seals = unsafe { libc::fcntl(file.as_raw_fd(), libc::F_GET_SEALS) };
        if seals >= 0 {
            let shrink = (seals & libc::F_SEAL_SHRINK) != 0;
            let grow = (seals & libc::F_SEAL_GROW) != 0;
            if shrink && grow {
                return (true, true);
            }
        }
    }
    let _ = file;
    let ro = meta.permissions().readonly();
    (ro, ro)
}

/// Read-only memory-mapped slab that refuses opens/reads unless shrink/grow seals and bounds hold.
pub struct SealedSlab {
    mmap: Mmap,
    len: u64,
    shrink_sealed: bool,
    grow_sealed: bool,
}

impl SealedSlab {
    /// Open an immutable CAS object read-only. Verifies Linux memfd seals (`F_SEAL_SHRINK | F_SEAL_GROW`)
    /// or POSIX read-only permissions (`0o444`) before mapping.
    pub fn open_immutable(path: &Path) -> Result<Self, SlabError> {
        let file = File::open(path)?;
        let meta = file.metadata()?;
        if !meta.is_file() {
            return Err(SlabError::Unsealed);
        }
        let len = meta.len();
        if len == 0 {
            return Err(SlabError::Empty);
        }
        let (shrink_sealed, grow_sealed) = check_file_seals(&file, &meta);
        if !shrink_sealed || !grow_sealed {
            return Err(SlabError::Unsealed);
        }
        // SAFETY: Backing file is verified read-only or shrink/grow-sealed immutable CAS object.
        let mmap = unsafe { Mmap::map(&file)? };
        Ok(Self {
            mmap,
            len,
            shrink_sealed,
            grow_sealed,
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
                let start = usize::try_from(offset).map_err(|_| SlabError::OutOfBounds)?;
                let len = usize::try_from(length).map_err(|_| SlabError::OutOfBounds)?;
                let end = start.checked_add(len).ok_or(SlabError::OutOfBounds)?;
                self.mmap.get(start..end).ok_or(SlabError::OutOfBounds)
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
