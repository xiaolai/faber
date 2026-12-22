//! `Fbm2Slot` (exact 128-byte, 128-byte-aligned slot descriptor) and `FBC2` frame header rules.
//!
//! Pure safe serialization (`to_le_bytes` / `from_le_bytes`) — zero `unsafe` transmutes.

pub const FBM2_MAGIC: [u8; 4] = *b"FBM2";
pub const FBC2_MAGIC: [u8; 4] = *b"FBC2";
pub const FBM2_VERSION: u16 = 2;
pub const FBC2_VERSION: u16 = 2;
pub const FBM2_SLOT_BYTES: usize = 128;
pub const FBC2_HEADER_BYTES: usize = 64;

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SlotState {
    Free = 0,
    Writing = 1,
    Committed = 2,
    Reading = 3,
    Quarantined = 4,
}

impl SlotState {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0 => Some(Self::Free),
            1 => Some(Self::Writing),
            2 => Some(Self::Committed),
            3 => Some(Self::Reading),
            4 => Some(Self::Quarantined),
            _ => None,
        }
    }
}

/// Cache-line-pair isolated (128-byte) shared slot descriptor for triple-buffered SPSC rings.
#[repr(C, align(128))]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Fbm2Slot {
    pub magic: [u8; 4],
    pub version: u16,
    pub slot_index: u8,
    pub state: u8,
    pub view_epoch: u64,
    pub seek_epoch: u64,
    pub fence_value: u64,
    pub artifact_sha256: [u8; 32],
    pub payload_offset: u64,
    pub payload_len: u64,
    pub width: u32,
    pub height: u32,
    pub pixel_format: u32,
    pub flags: u32,
    pub timestamp_ns: u64,
    pub reserved: [u8; 24],
}

const _: () = {
    assert!(core::mem::size_of::<Fbm2Slot>() == FBM2_SLOT_BYTES);
    assert!(core::mem::align_of::<Fbm2Slot>() == FBM2_SLOT_BYTES);
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SlotError {
    BadMagic,
    BadVersion,
    InvalidSlotIndex,
    InvalidState,
    InvalidLength,
}

impl Fbm2Slot {
    pub const fn empty(slot_index: u8) -> Self {
        Self {
            magic: FBM2_MAGIC,
            version: FBM2_VERSION,
            slot_index,
            state: SlotState::Free as u8,
            view_epoch: 0,
            seek_epoch: 0,
            fence_value: 0,
            artifact_sha256: [0; 32],
            payload_offset: 0,
            payload_len: 0,
            width: 0,
            height: 0,
            pixel_format: 0,
            flags: 0,
            timestamp_ns: 0,
            reserved: [0; 24],
        }
    }

    #[inline]
    pub fn validate(&self) -> Result<(), SlotError> {
        if self.magic != FBM2_MAGIC {
            return Err(SlotError::BadMagic);
        }
        if self.version != FBM2_VERSION {
            return Err(SlotError::BadVersion);
        }
        if self.slot_index > 2 {
            return Err(SlotError::InvalidSlotIndex);
        }
        if SlotState::from_u8(self.state).is_none() {
            return Err(SlotError::InvalidState);
        }
        Ok(())
    }

    pub fn to_bytes(&self) -> [u8; FBM2_SLOT_BYTES] {
        let mut out = [0u8; FBM2_SLOT_BYTES];
        out[0..4].copy_from_slice(&self.magic);
        out[4..6].copy_from_slice(&self.version.to_le_bytes());
        out[6] = self.slot_index;
        out[7] = self.state;
        out[8..16].copy_from_slice(&self.view_epoch.to_le_bytes());
        out[16..24].copy_from_slice(&self.seek_epoch.to_le_bytes());
        out[24..32].copy_from_slice(&self.fence_value.to_le_bytes());
        out[32..64].copy_from_slice(&self.artifact_sha256);
        out[64..72].copy_from_slice(&self.payload_offset.to_le_bytes());
        out[72..80].copy_from_slice(&self.payload_len.to_le_bytes());
        out[80..84].copy_from_slice(&self.width.to_le_bytes());
        out[84..88].copy_from_slice(&self.height.to_le_bytes());
        out[88..92].copy_from_slice(&self.pixel_format.to_le_bytes());
        out[92..96].copy_from_slice(&self.flags.to_le_bytes());
        out[96..104].copy_from_slice(&self.timestamp_ns.to_le_bytes());
        out[104..128].copy_from_slice(&self.reserved);
        out
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self, SlotError> {
        if bytes.len() < FBM2_SLOT_BYTES {
            return Err(SlotError::InvalidLength);
        }
        let mut magic = [0u8; 4];
        magic.copy_from_slice(&bytes[0..4]);
        let mut sha = [0u8; 32];
        sha.copy_from_slice(&bytes[32..64]);
        let mut reserved = [0u8; 24];
        reserved.copy_from_slice(&bytes[104..128]);
        let slot = Self {
            magic,
            version: u16::from_le_bytes([bytes[4], bytes[5]]),
            slot_index: bytes[6],
            state: bytes[7],
            view_epoch: u64::from_le_bytes(bytes[8..16].try_into().unwrap()),
            seek_epoch: u64::from_le_bytes(bytes[16..24].try_into().unwrap()),
            fence_value: u64::from_le_bytes(bytes[24..32].try_into().unwrap()),
            artifact_sha256: sha,
            payload_offset: u64::from_le_bytes(bytes[64..72].try_into().unwrap()),
            payload_len: u64::from_le_bytes(bytes[72..80].try_into().unwrap()),
            width: u32::from_le_bytes(bytes[80..84].try_into().unwrap()),
            height: u32::from_le_bytes(bytes[84..88].try_into().unwrap()),
            pixel_format: u32::from_le_bytes(bytes[88..92].try_into().unwrap()),
            flags: u32::from_le_bytes(bytes[92..96].try_into().unwrap()),
            timestamp_ns: u64::from_le_bytes(bytes[96..104].try_into().unwrap()),
            reserved,
        };
        slot.validate()?;
        Ok(slot)
    }
}

/// 64-byte `FBC2` frame header echoing canonical `artifact_sha256` and `view_epoch`.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Fbc2FrameHeader {
    pub magic: [u8; 4],
    pub version: u16,
    pub flags: u16,
    pub view_epoch: u64,
    pub seek_epoch: u64,
    pub payload_len: u64,
    pub artifact_sha256: [u8; 32],
}

const _: () = {
    assert!(core::mem::size_of::<Fbc2FrameHeader>() == FBC2_HEADER_BYTES);
};

#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FrameAcceptStatus {
    RejectZeroSha = 0,
    RejectStaleRevision = 1,
    RejectStaleEpoch = 2,
    AcceptFrame = 3,
}

/// Pure decision function (kind 5):
/// `0=REJECT_ZERO_SHA`, `1=REJECT_STALE_REVISION`, `2=REJECT_STALE_EPOCH`, `3=ACCEPT_FRAME`.
#[inline]
pub fn frame_header_accept(
    header_sha: u64,
    expected_sha: u64,
    frame_epoch: u64,
    view_epoch: u64,
) -> u64 {
    if header_sha == 0 {
        0
    } else if expected_sha == 0 {
        0
    } else if header_sha != expected_sha {
        1
    } else if frame_epoch != view_epoch {
        2
    } else {
        3
    }
}

impl Fbc2FrameHeader {
    pub fn new(
        artifact_sha256: [u8; 32],
        view_epoch: u64,
        seek_epoch: u64,
        payload_len: u64,
        flags: u16,
    ) -> Self {
        Self {
            magic: FBC2_MAGIC,
            version: FBC2_VERSION,
            flags,
            view_epoch,
            seek_epoch,
            payload_len,
            artifact_sha256,
        }
    }

    #[inline]
    pub fn accept_for(&self, expected_sha256: &[u8; 32], live_view_epoch: u64) -> FrameAcceptStatus {
        if self.magic != FBC2_MAGIC || self.version != FBC2_VERSION {
            return FrameAcceptStatus::RejectZeroSha;
        }
        let h_nz = self.artifact_sha256.iter().any(|&b| b != 0);
        let e_nz = expected_sha256.iter().any(|&b| b != 0);
        let h_flag = u64::from(h_nz);
        let e_flag = if !e_nz {
            0
        } else if &self.artifact_sha256 == expected_sha256 {
            h_flag
        } else {
            2
        };
        match frame_header_accept(h_flag, e_flag, self.view_epoch, live_view_epoch) {
            0 => FrameAcceptStatus::RejectZeroSha,
            1 => FrameAcceptStatus::RejectStaleRevision,
            2 => FrameAcceptStatus::RejectStaleEpoch,
            _ => FrameAcceptStatus::AcceptFrame,
        }
    }

    pub fn to_bytes(&self) -> [u8; FBC2_HEADER_BYTES] {
        let mut out = [0u8; FBC2_HEADER_BYTES];
        out[0..4].copy_from_slice(&self.magic);
        out[4..6].copy_from_slice(&self.version.to_le_bytes());
        out[6..8].copy_from_slice(&self.flags.to_le_bytes());
        out[8..16].copy_from_slice(&self.view_epoch.to_le_bytes());
        out[16..24].copy_from_slice(&self.seek_epoch.to_le_bytes());
        out[24..32].copy_from_slice(&self.payload_len.to_le_bytes());
        out[32..64].copy_from_slice(&self.artifact_sha256);
        out
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self, SlotError> {
        if bytes.len() < FBC2_HEADER_BYTES {
            return Err(SlotError::InvalidLength);
        }
        let mut magic = [0u8; 4];
        magic.copy_from_slice(&bytes[0..4]);
        if magic != FBC2_MAGIC {
            return Err(SlotError::BadMagic);
        }
        let version = u16::from_le_bytes([bytes[4], bytes[5]]);
        if version != FBC2_VERSION {
            return Err(SlotError::BadVersion);
        }
        let mut sha = [0u8; 32];
        sha.copy_from_slice(&bytes[32..64]);
        Ok(Self {
            magic,
            version,
            flags: u16::from_le_bytes([bytes[6], bytes[7]]),
            view_epoch: u64::from_le_bytes(bytes[8..16].try_into().unwrap()),
            seek_epoch: u64::from_le_bytes(bytes[16..24].try_into().unwrap()),
            payload_len: u64::from_le_bytes(bytes[24..32].try_into().unwrap()),
            artifact_sha256: sha,
        })
    }
}
