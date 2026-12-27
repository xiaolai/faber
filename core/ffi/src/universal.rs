//! C-ABI bridge for Universal Artifact Reviewer (`review.v2`):
//! 8-scheme rational Anchor validator, 3-state re-anchor FSM, `ReviewAction` silent-mutation
//! gate, magic-byte capability lattice, and additive `review_v2_*` SQL statements.
use review_anchor::{
    anchor_approval_valid, anchor_reanchor_state, AnchorLocator, AnchorScheme,
};
use review_blade_abi::{dispatch_capability, CapabilityTier, GateDecision, MagicFormat};
use faber_review_core::universal::{patch_candidate_distinct, patch_op_route};
use std::ffi::c_char;
use std::slice;

fn scheme_tag(s: AnchorScheme) -> u32 {
    match s {
        AnchorScheme::Ui => 1,
        AnchorScheme::DocV1 => 2,
        AnchorScheme::Code => 3,
        AnchorScheme::Asset => 4,
        AnchorScheme::Score => 5,
        AnchorScheme::Video => 6,
        AnchorScheme::Media => 7,
        AnchorScheme::Ext => 8,
    }
}

fn tier_from_u8(v: u8) -> Option<CapabilityTier> {
    match v {
        0 => Some(CapabilityTier::T0PureData),
        1 => Some(CapabilityTier::T1SandboxMedia),
        2 => Some(CapabilityTier::T2PrivilegedHost),
        _ => None,
    }
}

fn magic_tag(m: MagicFormat) -> u32 {
    match m {
        MagicFormat::Unknown => 0,
        MagicFormat::Png => 1,
        MagicFormat::Pdf => 2,
        MagicFormat::ZipContainer => 3,
        MagicFormat::Midi => 4,
        MagicFormat::GltfBinary => 5,
        MagicFormat::GltfJson => 6,
        MagicFormat::OtioJson => 7,
        MagicFormat::MarkdownUtf8 => 8,
        MagicFormat::Polyglot => 255,
    }
}

fn gate_tag(d: GateDecision) -> u32 {
    match d {
        GateDecision::DenyMagicRejected => 0,
        GateDecision::DenyInvalidTier => 1,
        GateDecision::DenyTierInsufficient => 2,
        GateDecision::DenySandboxFailure => 3,
        GateDecision::DenyUntrustedT2 => 4,
        GateDecision::AllowRender => 5,
    }
}

/// Validates an 8-scheme Anchor URI (rational time, traversal denial, UTF-8 bounds).
/// Returns 0 if invalid, else 1..=8 corresponding to `AnchorScheme`.
#[no_mangle]
pub unsafe extern "C" fn faber_anchor_validate_v2(ptr: *const u8, len: usize) -> u32 {
    if ptr.is_null() || len == 0 || len > 1024 {
        return 0;
    }
    let bytes = slice::from_raw_parts(ptr, len);
    let Ok(uri) = core::str::from_utf8(bytes) else {
        return 0;
    };
    AnchorLocator::parse_uri(uri)
        .map(|loc| scheme_tag(loc.scheme()))
        .unwrap_or(0)
}

/// 3-state re-anchor FSM: `0=EXACT`, `1=RELOCATED_CANDIDATE`, `2=ORPHANED`.
#[no_mangle]
pub extern "C" fn faber_anchor_reanchor_v2(
    same_digest: u64,
    exact_match: u64,
    content_fp_match: u64,
    ambiguous: u64,
) -> u32 {
    anchor_reanchor_state(same_digest, exact_match, content_fp_match, ambiguous) as u32
}

/// Verifies `INV_ANCHOR_NO_PHANTOM_SIGNOFF` (human approval strictly bound to `(sha, anchor_id)`).
#[no_mangle]
pub extern "C" fn faber_anchor_approval_valid_v2(
    approved_sha: u64,
    current_sha: u64,
    approved_anchor: u64,
    current_anchor: u64,
    reanchor_state: u64,
    human_actor: u64,
) -> u32 {
    anchor_approval_valid(
        approved_sha,
        current_sha,
        approved_anchor,
        current_anchor,
        reanchor_state,
        human_actor,
    ) as u32
}

/// Enforces `INV_ZERO_SILENT_MUTATION` routing for `review.v2` actions.
/// Returns `0=ALLOW_READ_ONLY`, `1=DENY_SILENT_WRITE`, `2=DENY_NO_EDIT_CAP`,
/// `3=DENY_STALE_BASE`, `4=STAGE_CAS_DRY_RUN`, `5=COMMIT_NEW_CAS_CANDIDATE`,
/// `6=DENY_MISSING_CONFIRM`, `7=DENY_INVALID_OP`.
#[no_mangle]
pub extern "C" fn faber_review_v2_patch_route(
    op: u64,
    blade_has_edit_cap: u64,
    source_write_requested: u64,
    dry_run: u64,
    base_sha_flag: u64,
    live_sha_flag: u64,
    explicit_human_commit: u64,
) -> u64 {
    patch_op_route(
        op,
        blade_has_edit_cap,
        source_write_requested,
        dry_run,
        base_sha_flag,
        live_sha_flag,
        explicit_human_commit,
    )
}

/// Enforces distinct non-zero CAS candidate digest on commit (`INV_ZERO_SILENT_MUTATION`).
#[no_mangle]
pub extern "C" fn faber_review_v2_candidate_distinct(
    base_sha_flag: u64,
    candidate_sha_flag: u64,
    committed: u64,
) -> u64 {
    patch_candidate_distinct(base_sha_flag, candidate_sha_flag, committed)
}

/// Sniffs magic bytes and gates capability lattice (`INV_CAPABILITY_FAIL_CLOSED`).
/// Packs `(magic_tag << 8) | gate_decision_tag`.
#[no_mangle]
pub unsafe extern "C" fn faber_blade_magic_gate_v2(
    ptr: *const u8,
    len: usize,
    declared_tier: u8,
    max_tier: u8,
    sandbox_ok: u8,
    trusted_t2: u8,
) -> u32 {
    let bytes = if ptr.is_null() || len == 0 {
        &[]
    } else {
        slice::from_raw_parts(ptr, len.min(4096))
    };
    let (Some(req), Some(cap)) = (tier_from_u8(declared_tier), tier_from_u8(max_tier)) else {
        return (magic_tag(MagicFormat::Unknown) << 8) | gate_tag(GateDecision::DenyInvalidTier);
    };
    let (magic, decision) = dispatch_capability(
        bytes,
        req,
        cap,
        sandbox_ok != 0,
        trusted_t2 != 0,
    );
    (magic_tag(magic) << 8) | gate_tag(decision)
}

/// Access class for `review.v2` operations (preserving 18-tool polymorphic MCP mapping):
/// `0=local-only`, `1=faber_review_read`, `2=faber_review_run`, `255=invalid`.
///
/// Tags:
/// - `0..=7`: v1 read ops (`describe..export`)
/// - `8..=19`: v1 write/local ops (`open..observe`)
/// - `20`: `blades` (read)
/// - `21`: `packet` (read)
/// - `22`: `patchPreview` (read)
/// - `23`: `approve` (local-only human decision!)
/// - `24`: `requestChanges` (local-only human decision!)
/// - `25`: `prefer` (local-only human preference!)
/// - `26`: `patch` (write; dryRun=true default, human commit via local or explicit flag)
/// - `27`: `promoteScar` (local-only human scar promotion!)
/// - `28`: `attention` (read; exceptions-only founder Attention Queue)
/// - `29`: `trace` (read; 1-Operation-ID trace timeline)
#[no_mangle]
pub extern "C" fn faber_review_v2_op_access(op_tag: u8) -> u8 {
    match op_tag {
        0..=7 | 20..=22 | 28..=29 => 1,
        8 | 12 | 23..=25 | 27 => 0,
        9..=11 | 13..=19 | 26 => 2,
        _ => 255,
    }
}

/// Per-blade quota check preventing silent overflow (`used + bytes <= max_folder_bytes`).
#[no_mangle]
pub extern "C" fn faber_review_v2_quota_fits(
    used_bytes: u64,
    new_bytes: u64,
    max_folder_bytes: u64,
) -> u32 {
    if new_bytes == 0 || max_folder_bytes == 0 {
        return 0;
    }
    match used_bytes.checked_add(new_bytes) {
        Some(total) if total <= max_folder_bytes => 1,
        _ => 0,
    }
}

/// Additive SQLite statements for `review_v2_*` extension tables (never breaks `review.v1` v1 schema).
#[no_mangle]
pub extern "C" fn faber_review_v2_sql(id: u32) -> *const c_char {
    let sql: &'static [u8] = match id {
        1 => b"CREATE TABLE IF NOT EXISTS review_v2_packets (packet_id TEXT PRIMARY KEY, output_id TEXT NOT NULL, revision_id TEXT NOT NULL, sequence INTEGER NOT NULL, blade_id TEXT NOT NULL, slot TEXT NOT NULL, round INTEGER NOT NULL, source_sha256 TEXT NOT NULL, media_type TEXT NOT NULL, payload_json TEXT NOT NULL, created_at_ms INTEGER NOT NULL)\0",
        2 => b"CREATE TABLE IF NOT EXISTS review_v2_anchors (anchor_id TEXT PRIMARY KEY, output_id TEXT NOT NULL, packet_id TEXT NOT NULL, revision_id TEXT NOT NULL, scheme TEXT NOT NULL, uri TEXT NOT NULL, note TEXT NOT NULL, kind TEXT NOT NULL, status TEXT NOT NULL, created_at_ms INTEGER NOT NULL)\0",
        3 => b"CREATE TABLE IF NOT EXISTS review_v2_decisions (decision_id TEXT PRIMARY KEY, output_id TEXT NOT NULL, packet_id TEXT NOT NULL, revision_id TEXT NOT NULL, action TEXT NOT NULL, actor TEXT NOT NULL, note TEXT NOT NULL, round INTEGER NOT NULL, payload_json TEXT NOT NULL, created_at_ms INTEGER NOT NULL)\0",
        4 => b"CREATE TABLE IF NOT EXISTS review_v2_patches (patch_id TEXT PRIMARY KEY, output_id TEXT NOT NULL, base_revision_id TEXT NOT NULL, base_digest TEXT NOT NULL, candidate_digest TEXT, anchor_uri TEXT NOT NULL, op_name TEXT NOT NULL, committed INTEGER NOT NULL, payload_json TEXT NOT NULL, created_at_ms INTEGER NOT NULL)\0",
        5 => b"CREATE TABLE IF NOT EXISTS review_v2_scars (scar_id TEXT PRIMARY KEY, output_id TEXT NOT NULL, blade_id TEXT NOT NULL, issue_id TEXT NOT NULL, rule_tier TEXT NOT NULL, status TEXT NOT NULL, applied_to TEXT, payload_json TEXT NOT NULL, created_at_ms INTEGER NOT NULL)\0",
        6 => b"CREATE TABLE IF NOT EXISTS review_v2_derived (digest TEXT NOT NULL, output_id TEXT NOT NULL, packet_id TEXT NOT NULL, role TEXT NOT NULL, media_type TEXT NOT NULL, bytes INTEGER NOT NULL, last_accessed_ms INTEGER NOT NULL, PRIMARY KEY (digest, packet_id))\0",
        7 => b"CREATE TABLE IF NOT EXISTS review_v2_patch_ops (operation_id TEXT NOT NULL, output_id TEXT NOT NULL, input_digest TEXT NOT NULL, state INTEGER NOT NULL, patch_id TEXT, response_json TEXT, created_at_ms INTEGER NOT NULL, PRIMARY KEY (operation_id, output_id))\0",
        10 => b"INSERT OR REPLACE INTO review_v2_packets (packet_id, output_id, revision_id, sequence, blade_id, slot, round, source_sha256, media_type, payload_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)\0",
        11 => b"SELECT payload_json FROM review_v2_packets WHERE output_id = ?1 ORDER BY sequence DESC LIMIT 1\0",
        12 => b"SELECT payload_json FROM review_v2_packets WHERE output_id = ?1 ORDER BY sequence DESC LIMIT ?2\0",
        13 => b"SELECT payload_json FROM review_v2_packets WHERE packet_id = ?1\0",
        14 => b"SELECT COUNT(*) FROM review_v2_packets WHERE output_id = ?1\0",
        15 => b"INSERT OR REPLACE INTO review_v2_anchors (anchor_id, output_id, packet_id, revision_id, scheme, uri, note, kind, status, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)\0",
        16 => b"SELECT anchor_id, output_id, packet_id, revision_id, scheme, uri, note, kind, status, created_at_ms FROM review_v2_anchors WHERE output_id = ?1 ORDER BY created_at_ms ASC\0",
        17 => b"INSERT INTO review_v2_decisions (decision_id, output_id, packet_id, revision_id, action, actor, note, round, payload_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)\0",
        18 => b"SELECT payload_json FROM review_v2_decisions WHERE output_id = ?1 ORDER BY created_at_ms DESC LIMIT ?2\0",
        19 => b"INSERT OR REPLACE INTO review_v2_patches (patch_id, output_id, base_revision_id, base_digest, candidate_digest, anchor_uri, op_name, committed, payload_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)\0",
        20 => b"SELECT payload_json FROM review_v2_patches WHERE output_id = ?1 ORDER BY created_at_ms DESC LIMIT ?2\0",
        21 => b"INSERT OR REPLACE INTO review_v2_scars (scar_id, output_id, blade_id, issue_id, rule_tier, status, applied_to, payload_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)\0",
        22 => b"SELECT payload_json FROM review_v2_scars WHERE output_id = ?1 ORDER BY created_at_ms DESC LIMIT ?2\0",
        23 => b"INSERT OR REPLACE INTO review_v2_derived (digest, output_id, packet_id, role, media_type, bytes, last_accessed_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)\0",
        24 => b"SELECT COALESCE(SUM(bytes), 0) FROM review_v2_derived WHERE output_id = ?1\0",
        25 => b"SELECT digest, packet_id, bytes FROM review_v2_derived WHERE output_id = ?1 ORDER BY last_accessed_ms ASC LIMIT ?2\0",
        26 => b"DELETE FROM review_v2_derived WHERE digest = ?1 AND packet_id = ?2\0",
        27 => b"SELECT packet_id, output_id, blade_id, source_sha256, media_type, payload_json FROM review_v2_packets ORDER BY created_at_ms DESC LIMIT ?1\0",
        28 => b"SELECT COALESCE(SUM(CASE WHEN action = 'approve' THEN 1 ELSE 0 END), 0), COUNT(*) FROM review_v2_decisions WHERE output_id = ?1 AND revision_id = ?2\0",
        29 => b"SELECT input_digest, state, response_json FROM review_v2_patch_ops WHERE operation_id = ?1 AND output_id = ?2\0",
        30 => b"INSERT OR REPLACE INTO review_v2_patch_ops (operation_id, output_id, input_digest, state, patch_id, response_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)\0",
        31 => b"SELECT payload_json, created_at_ms FROM review_v2_packets ORDER BY created_at_ms DESC, sequence DESC\0",
        32 => b"SELECT payload_json, created_at_ms FROM review_v2_packets WHERE revision_id = ?1 ORDER BY sequence DESC, created_at_ms DESC\0",
        33 => b"SELECT payload_json, created_at_ms FROM review_v2_packets WHERE output_id = ?1 ORDER BY sequence ASC, created_at_ms ASC\0",
        34 => b"SELECT payload_json FROM review_v2_decisions WHERE output_id = ?1 ORDER BY created_at_ms ASC\0",
        35 => b"SELECT payload_json FROM review_v2_patches WHERE output_id = ?1 ORDER BY created_at_ms ASC\0",
        36 => b"SELECT payload_json FROM review_v2_scars WHERE output_id = ?1 ORDER BY created_at_ms ASC\0",
        37 => b"SELECT output_id, COUNT(*) FROM review_v2_anchors WHERE status = 'open' GROUP BY output_id\0",
        38 => b"SELECT output_id, revision_id FROM review_v2_decisions WHERE action = 'approve'\0",
        39 => b"SELECT payload_json, created_at_ms FROM review_v2_packets WHERE packet_id = ?1 LIMIT 1\0",
        40 => b"SELECT output_id, patch_id, state, response_json, created_at_ms FROM review_v2_patch_ops WHERE operation_id = ?1 ORDER BY created_at_ms DESC\0",
        _ => return core::ptr::null(),
    };
    sql.as_ptr() as *const c_char
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn anchor_bridge_validates_all_eight_schemes_and_rejects_bad() {
        let cases = [
            ("ui:macos:main@0.1,0.2,0.3,0.4#@e1", 1),
            ("doc.v1:sec-1/p-1#abcd12/0..10", 2),
            ("code:Sources/App.swift:10-20@deadbeef", 3),
            ("asset:macos:dark:fg@0.1,0.1,0.8,0.8", 4),
            ("score:part=piano:m12:b3/4:v2..m14:b1/1", 5),
            ("video:v1:intro:3003/1000..6006/1000@30000/1001", 6),
            ("media:a1:100..200@48000Hz#s4800..s9600", 7),
            ("ext:acme.cad:assy-2/bolt-7", 8),
            ("code:../secret.rs:1@deadbeef", 0),
            ("video:v1:c1:1.5..2.0", 0),
        ];
        for (uri, expected) in cases {
            let got = unsafe { faber_anchor_validate_v2(uri.as_ptr(), uri.len()) };
            assert_eq!(got, expected, "uri={uri}");
        }
    }

    #[test]
    fn patch_route_and_magic_gate_fail_closed() {
        // Default dry-run patch stages CAS dry run (4).
        assert_eq!(faber_review_v2_patch_route(4, 1, 0, 1, 1, 1, 0), 4);
        // Silent source write always denied (1).
        assert_eq!(faber_review_v2_patch_route(4, 1, 1, 0, 1, 1, 1), 1);
        // Polyglot PNG+PDF rejected (`DenyMagicRejected` = 0).
        let poly = b"\x89PNG\r\n\x1a\n%PDF-1.7";
        let packed = unsafe { faber_blade_magic_gate_v2(poly.as_ptr(), poly.len(), 0, 2, 1, 1) };
        assert_eq!(packed >> 8, 255);
        assert_eq!(packed & 0xff, 0);
        // Valid PDF under T1 sandbox passes (`AllowRender` = 5).
        let pdf = b"%PDF-1.7\n";
        let ok = unsafe { faber_blade_magic_gate_v2(pdf.as_ptr(), pdf.len(), 1, 1, 1, 0) };
        assert_eq!(ok >> 8, 2);
        assert_eq!(ok & 0xff, 5);
        // SQL table statements non-null.
        assert!(!faber_review_v2_sql(1).is_null());
        assert!(!faber_review_v2_sql(7).is_null());
        assert!(!faber_review_v2_sql(27).is_null());
        assert!(!faber_review_v2_sql(28).is_null());
        assert!(!faber_review_v2_sql(29).is_null());
        assert!(!faber_review_v2_sql(30).is_null());
        assert!(!faber_review_v2_sql(31).is_null());
        assert!(!faber_review_v2_sql(39).is_null());
        assert!(!faber_review_v2_sql(40).is_null());
        assert!(faber_review_v2_sql(999).is_null());
        assert_eq!(faber_review_v2_op_access(28), 1);
        assert_eq!(faber_review_v2_op_access(29), 1);
    }
}
