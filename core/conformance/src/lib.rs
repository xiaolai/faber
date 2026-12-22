//! Shared conformance decisions. Callers decode findings and probe local capabilities.
pub mod audit_baseline;
pub mod audit_discovery;
pub mod audit_runner;
pub mod audit_scope;
pub mod audit_workflow;
pub mod capture;
pub mod catalog;
pub mod cli_audit;
pub mod cli_operations;
pub mod controls;
pub mod desktop_analyzer;
pub mod evidence;
pub mod grading;
pub mod guidelines;
pub use faber_icon::icon_audit;
pub mod measure;
pub mod native_geometry;
pub mod probe;
pub mod provenance;
pub mod receipts;
pub mod registry;
pub mod render_checks;
pub mod repo_init;
pub mod rules;
pub mod source_checks;
pub mod stack;
pub mod static_audit;
pub mod visual_conformance;
pub use receipts::*;

#[no_mangle]
pub extern "C" fn faber_audit_blocks_v1(measured: u8, rubric: u8, error: u8, muted: u8) -> u8 {
    u8::from(measured == 1 && rubric == 0 && error == 1 && muted == 0)
}

/// Result is also the process exit code. Infrastructure skips take precedence.
#[no_mangle]
pub extern "C" fn faber_audit_result_v1(skipped: u8, blocking: u8) -> u8 {
    if skipped != 0 {
        3
    } else {
        u8::from(blocking != 0)
    }
}

/// 0 fresh, 1 stale, 2 unavailable. Optional icon tools do not make a SDK stale.
#[no_mangle]
pub extern "C" fn faber_spec_freshness_v1(
    available: u8,
    actool: u8,
    sdk_known: u8,
    below_floor: u8,
) -> u8 {
    if available == 0 {
        2
    } else {
        u8::from(actool != 1 || sdk_known != 1 || below_floor != 0)
    }
}

/// 0 pass, 1 fail, 2 review required. Strictness changes only the exit code.
#[no_mangle]
pub extern "C" fn faber_desktop_verdict_v1(findings: u64, toolkit: u8) -> u8 {
    if findings > 0 {
        1
    } else if toolkit == 1 {
        0
    } else {
        2
    }
}

#[no_mangle]
pub extern "C" fn faber_desktop_exit_v1(verdict: u8, strict: u8) -> u8 {
    u8::from(verdict != 0 && strict == 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_measured_unsuppressed_errors_block() {
        for bits in 0..16u8 {
            let expected = u8::from(bits == 5);
            let blocking =
                faber_audit_blocks_v1(bits & 1, (bits >> 1) & 1, (bits >> 2) & 1, bits >> 3);
            assert_eq!(blocking, expected);
            assert_eq!(faber_audit_result_v1(1, blocking), 3);
            assert_eq!(faber_audit_result_v1(0, blocking), expected);
        }
    }

    #[test]
    fn required_probes_and_baseline() {
        assert_eq!(faber_spec_freshness_v1(0, 0, 0, 0), 2);
        for row in [[1, 0, 0, 0], [1, 1, 0, 0], [1, 1, 1, 1], [1, 0, 1, 0]] {
            let [a, b, c, d] = row;
            assert_eq!(faber_spec_freshness_v1(a, b, c, d), 1);
        }
        assert_eq!(faber_spec_freshness_v1(1, 1, 1, 0), 0);
    }

    #[test]
    fn desktop_evidence_and_strict_exit_are_independent() {
        for (count, toolkit, verdict) in [(0, 0, 2), (0, 1, 0), (1, 0, 1), (u64::MAX, 1, 1)] {
            assert_eq!(faber_desktop_verdict_v1(count, toolkit), verdict);
            assert_eq!(faber_desktop_exit_v1(verdict, 0), 0);
            assert_eq!(faber_desktop_exit_v1(verdict, 1), u8::from(verdict != 0));
        }
    }
}
