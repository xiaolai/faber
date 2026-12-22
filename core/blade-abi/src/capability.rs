//! Capability lattice (`T0_PURE_DATA < T1_SANDBOX_MEDIA < T2_PRIVILEGED_HOST`),
//! magic-byte-only sniffing, and fail-closed dispatch (`INV_CAPABILITY_FAIL_CLOSED`).

/// Ordered trust tier lattice: `T0_PURE_DATA < T1_SANDBOX_MEDIA < T2_PRIVILEGED_HOST`.
#[repr(u64)]
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum CapabilityTier {
    T0PureData = 0,
    T1SandboxMedia = 1,
    T2PrivilegedHost = 2,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum MagicFormat {
    Png,
    Pdf,
    ZipContainer,
    Midi,
    GltfBinary,
    GltfJson,
    OtioJson,
    MarkdownUtf8,
    Unknown,
    Polyglot,
}

/// Pure decision function (kind 12):
/// `0 = DENY_UNKNOWN`, `1 = DENY_POLYGLOT`, `2 = CLASSIFIED_MAGIC_ONLY`.
/// `ext_matches` is intentionally ignored: extension never grants trust.
#[inline]
pub fn magic_classify(magic_known: u64, polyglot_flag: u64, _ext_matches: u64) -> u64 {
    if magic_known != 1 {
        0
    } else if polyglot_flag != 0 {
        1
    } else {
        2
    }
}

/// Pure decision function (kind 13):
/// `0=DENY_MAGIC_REJECTED`, `1=DENY_INVALID_TIER`, `2=DENY_TIER_INSUFFICIENT`,
/// `3=DENY_SANDBOX_FAILURE`, `4=DENY_UNTRUSTED_T2`, `5=ALLOW_RENDER`.
#[inline]
pub fn capability_gate(
    magic_class: u64,
    required_tier: u64,
    granted_tier: u64,
    sandbox_ok: u64,
    producer_trust_pin: u64,
) -> u64 {
    if magic_class != 2 {
        0
    } else if required_tier > 2 {
        1
    } else if granted_tier > 2 {
        1
    } else if granted_tier < required_tier {
        2
    } else if sandbox_ok != 1 {
        3
    } else if (required_tier == 2) & (producer_trust_pin != 1) {
        4
    } else {
        5
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MagicProbe {
    pub format: MagicFormat,
    pub magic_known: u64,
    pub polyglot_flag: u64,
}

fn contains_bytes(haystack: &[u8], needle: &[u8]) -> bool {
    haystack
        .windows(needle.len())
        .any(|window| window == needle)
}

/// Magic-byte sniffing only. Detects polyglot hybrids (e.g., PNG/PDF, PDF/ZIP, executable headers).
/// Never inspects filenames or extensions.
pub fn sniff_magic(bytes: &[u8]) -> MagicProbe {
    if bytes.is_empty() {
        return MagicProbe {
            format: MagicFormat::Unknown,
            magic_known: 0,
            polyglot_flag: 0,
        };
    }

    let head = &bytes[..bytes.len().min(4096)];

    // Executable/script headers fail closed immediately.
    if head.starts_with(b"\x7fELF")
        || head.starts_with(b"\xfe\xed\xfa\xce")
        || head.starts_with(b"\xfe\xed\xfa\xcf")
        || head.starts_with(b"\xcf\xfa\xed\xfe")
        || head.starts_with(b"\xca\xfe\xba\xbe")
        || head.starts_with(b"MZ")
        || head.starts_with(b"#!")
    {
        return MagicProbe {
            format: MagicFormat::Unknown,
            magic_known: 0,
            polyglot_flag: 0,
        };
    }

    let is_png = head.starts_with(b"\x89PNG\r\n\x1a\n");
    let is_pdf = head.starts_with(b"%PDF-");
    let is_zip = head.starts_with(b"PK\x03\x04");
    let is_midi = head.starts_with(b"MThd");
    let is_glb = head.starts_with(b"glTF");

    let has_pdf_anywhere = contains_bytes(head, b"%PDF-");
    let has_zip_anywhere = contains_bytes(head, b"PK\x03\x04");
    let has_html_script = contains_bytes(head, b"<script") || contains_bytes(head, b"<SCRIPT");

    // Count conflicting structural magic signatures in header window.
    let mut polyglot = false;
    let format = if is_png {
        if has_pdf_anywhere || has_zip_anywhere {
            polyglot = true;
        }
        MagicFormat::Png
    } else if is_pdf {
        if has_zip_anywhere || contains_bytes(head, b"MZ") && bytes.len() > 2 {
            // PDFs with embedded ZIP signatures in header window are treated as polyglot.
            if has_zip_anywhere {
                polyglot = true;
            }
        }
        MagicFormat::Pdf
    } else if is_zip {
        if has_pdf_anywhere {
            polyglot = true;
        }
        MagicFormat::ZipContainer
    } else if is_midi {
        if has_pdf_anywhere || has_zip_anywhere {
            polyglot = true;
        }
        MagicFormat::Midi
    } else if is_glb {
        if has_pdf_anywhere || has_zip_anywhere {
            polyglot = true;
        }
        MagicFormat::GltfBinary
    } else if let Ok(text) = core::str::from_utf8(head) {
        let trimmed = text.trim_start();
        if has_pdf_anywhere || has_zip_anywhere || has_html_script {
            return MagicProbe {
                format: MagicFormat::Polyglot,
                magic_known: 1,
                polyglot_flag: 1,
            };
        }
        if trimmed.starts_with('{') && trimmed.contains("\"asset\"") && trimmed.contains("\"version\"") {
            MagicFormat::GltfJson
        } else if trimmed.starts_with('{') && trimmed.contains("\"OTIO_SCHEMA\"") {
            MagicFormat::OtioJson
        } else if trimmed.starts_with('#') || trimmed.starts_with("---") || trimmed.contains("\n# ") {
            MagicFormat::MarkdownUtf8
        } else {
            return MagicProbe {
                format: MagicFormat::Unknown,
                magic_known: 0,
                polyglot_flag: 0,
            };
        }
    } else {
        return MagicProbe {
            format: MagicFormat::Unknown,
            magic_known: 0,
            polyglot_flag: 0,
        };
    };

    if polyglot {
        MagicProbe {
            format: MagicFormat::Polyglot,
            magic_known: 1,
            polyglot_flag: 1,
        }
    } else {
        MagicProbe {
            format,
            magic_known: 1,
            polyglot_flag: 0,
        }
    }
}

/// The 5 verbs of the Universal Reviewer Blade ABI.
#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BladeVerb {
    Match = 0,
    Inspect = 1,
    IngestOrRender = 2,
    PickAnchor = 3,
    Patch = 4,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BladeDescriptor {
    pub id: String,
    pub required_tier: CapabilityTier,
    pub supports_edit: bool,
    pub trusted_slab_mode: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum GateDecision {
    DenyMagicRejected,
    DenyInvalidTier,
    DenyTierInsufficient,
    DenySandboxFailure,
    DenyUntrustedT2,
    AllowRender,
}

/// Fail-closed magic-byte + capability-lattice dispatch gate.
pub fn dispatch_capability(
    header_bytes: &[u8],
    required_tier: CapabilityTier,
    granted_tier: CapabilityTier,
    sandbox_ok: bool,
    producer_trust_pin: bool,
) -> (MagicFormat, GateDecision) {
    let probe = sniff_magic(header_bytes);
    let magic_class = magic_classify(probe.magic_known, probe.polyglot_flag, 0);
    let decision = match capability_gate(
        magic_class,
        required_tier as u64,
        granted_tier as u64,
        u64::from(sandbox_ok),
        u64::from(producer_trust_pin),
    ) {
        0 => GateDecision::DenyMagicRejected,
        1 => GateDecision::DenyInvalidTier,
        2 => GateDecision::DenyTierInsufficient,
        3 => GateDecision::DenySandboxFailure,
        4 => GateDecision::DenyUntrustedT2,
        _ => GateDecision::AllowRender,
    };
    (probe.format, decision)
}
