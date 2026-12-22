//! Zone 1 Pure Kernel: `Fbm2Slot` 128-byte aligned layout, `FBC2` frame header rules,
//! magic-byte capability sniffing, and T0 < T1 < T2 lattice fail-closed gating.
#![forbid(unsafe_code)]

pub mod capability;
pub mod slot;

pub use capability::{
    capability_gate, dispatch_capability, magic_classify, sniff_magic, BladeDescriptor, BladeVerb,
    CapabilityTier, GateDecision, MagicFormat, MagicProbe,
};
pub use slot::{
    frame_header_accept, Fbc2FrameHeader, Fbm2Slot, FrameAcceptStatus, SlotError, SlotState,
    FBC2_HEADER_BYTES, FBC2_MAGIC, FBC2_VERSION, FBM2_MAGIC, FBM2_SLOT_BYTES, FBM2_VERSION,
};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fbm2_slot_layout_and_roundtrip() {
        assert_eq!(core::mem::size_of::<Fbm2Slot>(), 128);
        assert_eq!(core::mem::align_of::<Fbm2Slot>(), 128);
        let mut slot = Fbm2Slot::empty(2);
        slot.view_epoch = 42;
        slot.seek_epoch = 99;
        slot.artifact_sha256 = [0xAB; 32];
        slot.state = SlotState::Committed as u8;
        let bytes = slot.to_bytes();
        let decoded = Fbm2Slot::from_bytes(&bytes).expect("valid slot");
        assert_eq!(decoded, slot);
    }

    #[test]
    fn fbc2_frame_header_rejects_stale_sha_and_epoch() {
        let hdr = Fbc2FrameHeader::new([7; 32], 5, 10, 4096, 0);
        let bytes = hdr.to_bytes();
        let back = Fbc2FrameHeader::from_bytes(&bytes).unwrap();
        assert_eq!(back.accept_for(&[7; 32], 5), FrameAcceptStatus::AcceptFrame);
        assert_eq!(
            back.accept_for(&[8; 32], 5),
            FrameAcceptStatus::RejectStaleRevision
        );
        assert_eq!(
            back.accept_for(&[7; 32], 6),
            FrameAcceptStatus::RejectStaleEpoch
        );
        assert_eq!(
            back.accept_for(&[0; 32], 5),
            FrameAcceptStatus::RejectZeroSha
        );
    }

    #[test]
    fn magic_sniff_and_capability_lattice_fail_closed() {
        assert_eq!(
            dispatch_capability(
                b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR",
                CapabilityTier::T0PureData,
                CapabilityTier::T0PureData,
                true,
                false,
            ),
            (MagicFormat::Png, GateDecision::AllowRender)
        );
        // Polyglot PNG + %PDF- rejected fail-closed!
        assert_eq!(
            dispatch_capability(
                b"\x89PNG\r\n\x1a\n%PDF-1.7",
                CapabilityTier::T0PureData,
                CapabilityTier::T2PrivilegedHost,
                true,
                true,
            ),
            (MagicFormat::Polyglot, GateDecision::DenyMagicRejected)
        );
        // T2 requires producer trust pin.
        assert_eq!(
            dispatch_capability(
                b"%PDF-1.7\n",
                CapabilityTier::T2PrivilegedHost,
                CapabilityTier::T2PrivilegedHost,
                true,
                false,
            ),
            (MagicFormat::Pdf, GateDecision::DenyUntrustedT2)
        );
        // Sandbox failure always denies.
        assert_eq!(
            dispatch_capability(
                b"%PDF-1.7\n",
                CapabilityTier::T1SandboxMedia,
                CapabilityTier::T1SandboxMedia,
                false,
                true,
            ),
            (MagicFormat::Pdf, GateDecision::DenySandboxFailure)
        );
        // Extension cannot save unknown/executable bytes.
        assert_eq!(
            magic_classify(0, 0, 1),
            0
        );
        assert_eq!(
            dispatch_capability(
                b"\x7fELF\x02\x01\x01\x00",
                CapabilityTier::T0PureData,
                CapabilityTier::T2PrivilegedHost,
                true,
                true,
            ),
            (MagicFormat::Unknown, GateDecision::DenyMagicRejected)
        );
    }
}
