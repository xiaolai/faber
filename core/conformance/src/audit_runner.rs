//! Portable audit runner transitions. Native adapters execute a phase's platform effects.
use crate::grading::bits;

pub fn lease(supported: bool, mac: bool, ios: bool, remote: bool, headless: bool) -> u8 {
    if !supported {
        1
    } else if !remote && (mac || ios && !headless) {
        2
    } else {
        0
    }
}
pub fn preflight(mac: bool, exists: bool, ready: bool, valid: bool, linux: bool, font: bool) -> u8 {
    if mac {
        if !ready {
            1
        } else if !valid {
            2
        } else {
            0
        }
    } else if !exists {
        3
    } else if linux && !font {
        4
    } else if !ready {
        5
    } else {
        0
    }
}
pub fn step(
    aborted: bool,
    collect: bool,
    reset: bool,
    mac: bool,
    remote: bool,
    leased: bool,
) -> u8 {
    if reset {
        2 + u8::from(mac && remote && leased)
    } else {
        u8::from(!aborted || collect)
    }
}
pub fn evidence(pulled: bool, png: bool, tree: bool, nodes: bool, duplicate: bool) -> u8 {
    if !pulled {
        1
    } else if !(png && tree && nodes) {
        2
    } else if duplicate {
        3
    } else {
        0
    }
}
pub fn commit(aborted: bool, manifest: bool, ok: bool) -> bool {
    !aborted && manifest && ok
}
pub fn device(passed: bool, skipped: bool, failed: bool, review: bool, evidence: bool) -> u8 {
    if skipped {
        1
    } else if failed {
        2
    } else if review {
        3
    } else if passed && evidence {
        0
    } else {
        4
    }
}
const TARGETS: [&str; 7] = [
    "macos",
    "web",
    "linux",
    "ios",
    "android",
    "windows",
    "harmonyos",
];
const PHASES: [&str; 10] = [
    "LEASE",
    "PREFLIGHT",
    "BUILD",
    "INSTALL",
    "DRIVE",
    "SETTLE",
    "CAPTURE",
    "ASSERT",
    "COLLECT",
    "RESET",
];
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "runner-targets" if f.is_empty() => format!("{TARGETS:?}"),
        "runner-phases" if f.is_empty() => format!("{PHASES:?}"),
        "runner-lease" if f.len() == 3 => {
            let [remote, headless] = bits(&f[1..])?;
            let result = lease(
                TARGETS.contains(&f[0]),
                f[0] == "macos",
                f[0] == "ios",
                remote,
                headless,
            );
            format!(
                "{:?}",
                ["", "UNSUPPORTED_TARGET", "REMOTE_HOST_REQUIRED"][result as usize]
            )
        }
        "runner-probe" => {
            let [mac, exists, ready, valid, linux, font] = bits(f)?;
            let index = preflight(mac, exists, ready, valid, linux, font);
            let reason = [
                "",
                "PREFLIGHT_FAILED",
                "INVALID_CONSOLE_UID",
                "SPIKE_DIR_MISSING",
                "linux.font.cjk-missing",
                "UNSUPPORTED_ENV",
            ][index as usize];
            let verdict = match index {
                0 => "PASS",
                5 => "SKIPPED",
                _ => "INFRA_ERROR",
            };
            format!(r#"["{verdict}","{reason}"]"#)
        }
        "runner-step" if f.len() == 5 && PHASES.contains(&f[0]) => {
            let [aborted, mac, remote, leased] = bits(&f[1..])?;
            step(
                aborted,
                f[0] == "COLLECT",
                f[0] == "RESET",
                mac,
                remote,
                leased,
            )
            .to_string()
        }
        "runner-evidence" => {
            let [pulled, png, tree, nodes, duplicate] = bits(f)?;
            let index = evidence(pulled, png, tree, nodes, duplicate);
            format!(
                "{:?}",
                ["", "SCP_PULL_FAILED", "INVALID_EVIDENCE", "REPEATED_FRAME"][index as usize]
            )
        }
        "runner-commit" => {
            let [a, b, c] = bits(f)?;
            commit(a, b, c).to_string()
        }
        "runner-device" => {
            let [a, b, c, d, e] = bits(f)?;
            format!(
                "{:?}",
                ["PASS", "SKIPPED", "FAIL", "REVIEW_REQUIRED", "INFRA_ERROR"]
                    [device(a, b, c, d, e) as usize]
            )
        }
        _ => return None,
    })
}
#[test]
fn cleanup_and_collection() {
    assert_eq!(
        decide("runner-step", &["RESET", "1", "1", "1", "1"]).as_deref(),
        Some("3")
    );
    assert_eq!(
        decide("runner-step", &["CAPTURE", "1", "1", "1", "1"]).as_deref(),
        Some("0")
    );
    assert_eq!(
        decide("runner-step", &["COLLECT", "1", "1", "1", "1"]).as_deref(),
        Some("1")
    );
    assert!(!commit(true, true, true));
    assert_eq!(device(true, false, false, false, false), 4);
}
