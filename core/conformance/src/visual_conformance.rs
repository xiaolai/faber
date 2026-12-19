//! Visual evidence selection, summary metrics and gate decisions.
use crate::grading::{bits, number};

pub fn platform_check(requested: bool, declared: bool, same: bool, required: bool) -> u8 {
    if !requested {
        0
    } else if declared && !same {
        1
    } else if !declared && required {
        2
    } else {
        0
    }
}

pub fn measured_source(
    blocked: bool,
    invalid: bool,
    manifest: bool,
    cells: bool,
    states: bool,
    geometry: bool,
) -> u8 {
    if blocked || invalid {
        0
    } else if manifest {
        1
    } else if cells || states {
        2
    } else if geometry {
        3
    } else {
        0
    }
}
pub fn state_check(matrix: bool, missing: bool, touched: bool, proof: bool) -> u8 {
    if !matrix {
        1
    } else {
        2 * u8::from(missing) + 4 * u8::from(touched && !proof)
    }
}
pub fn visual_rejection(identity: bool, gallery: bool) -> bool {
    !identity || gallery
}
pub fn summary_allowed(measured: bool, supplied: bool, empty: bool, unmeasured: bool) -> bool {
    !measured && supplied && !empty && !unmeasured
}
pub fn outside_band(present: bool, below: bool, above: bool) -> bool {
    present && (below || above)
}
pub fn allow_priority(direct: bool, legacy: bool, canonical: bool, budget: bool) -> u8 {
    if direct {
        1
    } else if legacy {
        2
    } else if canonical {
        3
    } else if budget {
        4
    } else {
        0
    }
}
pub fn observed_frame(
    transform: bool,
    nodes: bool,
    image: bool,
    linux: bool,
    delta: bool,
    drift: bool,
) -> u8 {
    if !transform {
        1
    } else if !(nodes || image || linux && delta) {
        2
    } else if linux && delta && drift {
        3
    } else {
        0
    }
}
pub fn grade_status(infra: bool, unsettled: bool, passed: bool, skipped: bool) -> u8 {
    if infra || unsettled {
        3
    } else {
        u8::from(!(passed || skipped))
    }
}
fn failed(key: &str, value: &str) -> Option<bool> {
    let (min, max) = match key {
        "text" => (4.5, f64::INFINITY),
        "ui" => (3.0, f64::INFINITY),
        "entropy" => (0.5, f64::INFINITY),
        "title" | "relaunch" => (-1.0, 1.0),
        "linux-relaunch" => (-2.0, 2.0),
        "midy" => (f64::NEG_INFINITY, 1.0),
        "count" => (f64::NEG_INFINITY, 0.0),
        "square" => (0.97, 1.03),
        "keyline" => (0.62, 0.76),
        "ink" => (0.72, 0.86),
        _ => return None,
    };
    let x = if value == "none" { 0.0 } else { number(value)? };
    Some(outside_band(value != "none", x < min, x > max))
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "visual-states" if f.is_empty() => {
            r#"["multi_view","populated_scrolled","interactive","light_mode","dark_mode"]"#
                .to_owned()
        }
        "visual-identity" => {
            let [a, b] = bits(f)?;
            visual_rejection(a, b).to_string()
        }
        "visual-platform" | "visual-matrix" | "visual-summary" | "visual-allow"
        | "grade-status" => {
            let [a, b, c, d] = bits(f)?;
            match op {
                "visual-platform" => platform_check(a, b, c, d),
                "visual-matrix" => state_check(a, b, c, d),
                "visual-summary" => return Some(summary_allowed(a, b, c, d).to_string()),
                "visual-allow" => allow_priority(a, b, c, d),
                _ => grade_status(a, b, c, d),
            }
            .to_string()
        }
        "visual-source" => {
            let [a, b, c, d, e, g] = bits(f)?;
            measured_source(a, b, c, d, e, g).to_string()
        }
        "visual-frame" if f.len() == 5 => {
            let [a, b, c, d] = bits(&f[..4])?;
            observed_frame(a, b, c, d, f[4] != "none", failed("linux-relaunch", f[4])?).to_string()
        }
        "visual-limit" if f.len() == 2 => failed(f[0], f[1])?.to_string(),
        "visual-controls" => {
            let [focus, persistence, hide, cursor, adaptive, safe, hinge, parity] = bits(f)?;
            let codes = [
                ("STA-003", focus),
                ("STA-004", persistence),
                ("STA-005", hide || cursor),
                ("XPL-001", adaptive),
                ("layout.safe-area", safe || hinge),
                ("XPL-003", parity),
            ];
            format!(
                "{:?}",
                codes
                    .into_iter()
                    .filter_map(|(key, bad)| bad.then_some(key))
                    .collect::<Vec<_>>()
            )
        }
        _ => return None,
    })
}

#[test]
fn thresholds_are_inclusive() {
    for (key, low, high) in [
        ("keyline", "0.62", "0.76"),
        ("ink", "0.72", "0.86"),
        ("square", "0.97", "1.03"),
        ("linux-relaunch", "-2", "2"),
    ] {
        for n in [low, high, "none"] {
            assert_eq!(failed(key, n), Some(false));
        }
        for n in ["-3", "3"] {
            assert_eq!(failed(key, n), Some(true));
        }
        assert_eq!(failed(key, "nan"), None);
    }
}
