//! Zone 1 Pure Kernel: 8-scheme composite content-bound anchor URI codec,
//! zero-float rational time (`i128` intermediates), and 3-state re-anchor FSM.
#![forbid(unsafe_code)]

pub mod rational;
pub mod reanchor;
pub mod uri;

pub use rational::{hit_test_time_range, RationalError, RationalTime};
pub use reanchor::{
    anchor_approval_valid, anchor_reanchor_state, anchor_remap_decision, reanchor_composite,
    ApprovalBinding, ReanchorState, RemapDecision,
};
pub use uri::{AnchorError, AnchorLocator, AnchorScheme, CompositeAnchor, NormRectPpm, PPM_ONE};

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_all_eight_anchor_schemes_and_rejects_traversal() {
        let valid = [
            "ui:macos:exportSheet@0.30,0.70,0.18,0.06#@e14",
            "doc.v1:sec-3/p-2#9f3a1c/12..48",
            "code:Sources/Foo.swift:42-58:3-19@a1b2c3d",
            "asset:macos:dark:fg-logo@0.1,0.1,0.8,0.8",
            "score:part=piano:m12:b3/4:v2..m14:b1/1",
            "video:v1:intro:3003/1000..6006/1000@30000/1001#0.1,0.2,0.5,0.5",
            "media:a1:14200..15800@48000Hz#s681600..s758400",
            "ext:acme.cad:assy-2/bolt-7",
        ];
        for s in valid {
            let parsed = AnchorLocator::parse_uri(s).expect(s);
            let formatted = parsed.to_string();
            let reparsed = AnchorLocator::parse_uri(&formatted).expect(&formatted);
            assert_eq!(parsed, reparsed, "round-trip failed for {s}");
        }

        // Reject traversal, control bytes, unknown scheme, zero den, float video time.
        let invalid = [
            "code:../secret.rs:1@abcdef0",
            "code:/etc/passwd:1@abcdef0",
            "doc.v1:sec/../bad#abcd",
            "video:v1:c1:1.5..2.0",
            "video:v1:c1:1/0..2/1",
            "video:v1:c1:5/1..2/1",
            "score:m0:b1/4",
            "ui:macos:main@1.2,0.0",
            "ext:blade:bad\0key",
            "ftp:foo:bar",
        ];
        for s in invalid {
            assert!(AnchorLocator::parse_uri(s).is_err(), "expected error for {s}");
        }
    }

    #[test]
    fn rational_arithmetic_zero_float_exact() {
        let a = RationalTime::new(1, 3).unwrap();
        let b = RationalTime::new(1, 6).unwrap();
        let sum = a.checked_add(b).unwrap();
        assert_eq!(sum, RationalTime::new(1, 2).unwrap());
        assert_eq!(sum.to_sample_index(48_000).unwrap(), 24_000);
        let fps = RationalTime::new(30_000, 1_001).unwrap();
        let t = RationalTime::new(1_001, 1_000).unwrap();
        assert_eq!(t.to_frame_index(fps).unwrap(), 30);
    }

    #[test]
    fn reanchor_rejects_ambiguous_and_blocks_phantom_signoff() {
        assert_eq!(anchor_reanchor_state(1, 1, 1, 2), 2);
        let mk = |sha: u8, path: &str, fp: u8| CompositeAnchor {
            artifact_sha256: [sha; 32],
            domain: AnchorScheme::DocV1,
            structural_path: path.to_string(),
            exact_span_or_id: "0..10".to_string(),
            content_fp: [fp; 32],
            prefix_fp: [1; 32],
            suffix_fp: [2; 32],
            semantic_key: "p-1".to_string(),
        };
        let base = mk(1, "sec/p1", 9);
        let dup1 = mk(2, "sec/p1", 9);
        let dup2 = mk(2, "sec/p9", 9);
        assert_eq!(
            reanchor_composite(&base, &[2; 32], &[&dup1, &dup2]),
            (ReanchorState::Orphaned, None)
        );
        assert_eq!(
            reanchor_composite(&base, &[2; 32], &[&dup2]),
            (ReanchorState::RelocatedCandidate, Some(0))
        );
        let approval = ApprovalBinding {
            artifact_sha256: [1; 32],
            anchor_id: 7,
            human_actor: true,
        };
        assert!(approval.is_valid_for(&[1; 32], 7, ReanchorState::Exact));
        assert!(!approval.is_valid_for(&[2; 32], 7, ReanchorState::RelocatedCandidate));
        assert!(!approval.is_valid_for(&[2; 32], 7, ReanchorState::Exact));
    }
}
