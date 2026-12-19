//! Capture preflight, receipt and CLI exit decisions.
use crate::grading::bits;
const STATES: [&str; 6] = [
    "multi_view",
    "populated_scrolled",
    "interactive",
    "light_mode",
    "dark_mode",
    "toggle_on",
];

pub fn fixture(platform: bool, filtered: bool, wanted: bool) -> bool {
    platform && (!filtered || wanted)
}
pub fn capture_plan(ios: bool, dry: bool, ready: bool, check: bool, complete: bool) -> u8 {
    if !ios && dry {
        1
    } else if !ready {
        2
    } else if check {
        3
    } else if dry {
        1
    } else if !complete {
        4
    } else {
        5
    }
}
pub fn capture_exit(failure: bool, skip: bool, strict: bool) -> u8 {
    if failure {
        1
    } else if skip && strict {
        2
    } else {
        0
    }
}
pub fn capture_result(skip: bool, ready: bool, ok: bool, complete: bool, missing: bool) -> u8 {
    if skip {
        0
    } else if ready || (ok && complete) {
        1
    } else if ok || missing {
        2
    } else {
        3
    }
}
pub fn tree_valid(success: bool, ok: bool, viewport: bool, elements: bool) -> bool {
    success && ok && viewport && elements
}
pub fn capture_state(previous: bool, matched: bool, frame: bool, tree: bool) -> bool {
    previous || (matched && frame && tree)
}

fn cells(platform: &[&str]) -> Option<String> {
    Some(match platform{
        ["macos"] => concat!(
            "[",
            r#"{"id":"cell_01_light_default","appearance":"light","state":"multi_view","fixture":"default"},"#,
            r#"{"id":"cell_02_dark_default","appearance":"dark","state":"multi_view","fixture":"default"},"#,
            r#"{"id":"cell_03_light_populated","appearance":"light","state":"populated_scrolled","fixture":"populated"},"#,
            r#"{"id":"cell_04_dark_populated","appearance":"dark","state":"populated_scrolled","fixture":"populated"},"#,
            r#"{"id":"cell_05_light_interactive","appearance":"light","state":"interactive","fixture":"interactive"},"#,
            r#"{"id":"cell_06_dark_interactive","appearance":"dark","state":"interactive","fixture":"interactive"},"#,
            r#"{"id":"cell_07_light_cjk_dense","appearance":"light","state":"cjk_dense","fixture":"cjk_dense"},"#,
            r#"{"id":"cell_08_dark_toggle_on","appearance":"dark","state":"toggle_on","fixture":"toggle_on"}"#,
            "]",
        ),
        ["web"] => concat!(
            "[",
            r#"{"id":"cell_01_light_desktop","colorScheme":"light","viewport":{"width":1280,"height":800},"state":"multi_view"},"#,
            r#"{"id":"cell_02_dark_desktop","colorScheme":"dark","viewport":{"width":1280,"height":800},"state":"multi_view"},"#,
            r#"{"id":"cell_03_light_scrolled","colorScheme":"light","viewport":{"width":1280,"height":800},"state":"populated_scrolled"},"#,
            r#"{"id":"cell_04_dark_scrolled","colorScheme":"dark","viewport":{"width":1280,"height":800},"state":"populated_scrolled"},"#,
            r#"{"id":"cell_05_light_interactive","colorScheme":"light","viewport":{"width":1280,"height":800},"state":"interactive"},"#,
            r#"{"id":"cell_06_dark_interactive","colorScheme":"dark","viewport":{"width":1280,"height":800},"state":"interactive"},"#,
            r#"{"id":"cell_07_light_compact","colorScheme":"light","viewport":{"width":412,"height":915},"state":"cjk_dense"},"#,
            r#"{"id":"cell_08_dark_toggle_on","colorScheme":"dark","viewport":{"width":1280,"height":800},"state":"toggle_on"}"#,
            "]",
        ),
        _=>return None,
 }.into())
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "capture-cells" => return cells(f),
        "fixture" => {
            let [a, b, c] = bits(f)?;
            fixture(a, b, c).to_string()
        }
        "capture-plan" => {
            let (&platform, flags) = f.split_first()?;
            let [dry, ready, check, any, matched, unique] = bits(flags)?;
            capture_plan(
                platform == "ios",
                dry,
                ready,
                check,
                any && matched && unique,
            )
            .to_string()
        }
        "capture-result" => {
            let [status, want, got] = f else { return None };
            let count = want.parse::<usize>().ok()?;
            let complete = count > 0 && count == got.parse::<usize>().ok()?;
            let code = capture_result(
                matches!(*status, "UNSUPPORTED_ENV" | "DRY_RUN" | "SKIPPED"),
                *status == "READY",
                *status == "OK",
                complete,
                matches!(*status, "MISSING_PNG" | "NO_MATCHING_FIXTURES"),
            );
            let verdict = ["SKIPPED", "PASS", "FAIL", "INFRA_ERROR"][code as usize];
            let status = if *status == "OK" && !complete {
                "INCOMPLETE_CAPTURE"
            } else {
                *status
            };
            if !status.bytes().all(|c| c.is_ascii_uppercase() || c == b'_') {
                return None;
            }
            format!(r#"{{"status":"{status}","verdict":"{verdict}"}}"#)
        }
        "capture-exit" => {
            let (&value, flags) = f.split_first()?;
            let [strict] = bits(flags)?;
            capture_exit(
                !matches!(value, "OK" | "PASS" | "SKIPPED"),
                value == "SKIPPED",
                strict,
            )
            .to_string()
        }
        "capture-tree" => {
            let [a, b, c, d] = bits(f)?;
            tree_valid(a, b, c, d).to_string()
        }
        "capture-host" => {
            let [remote, idle] = bits(f)?;
            (remote || idle).to_string()
        }
        "capture-states" if f.is_empty() => format!("{STATES:?}"),
        "capture-state" => {
            let [theme, state, flags @ ..] = f else {
                return None;
            };
            let [frame, tree, previous @ ..] = bits::<8>(flags)?;
            let states = std::array::from_fn::<_, 6, _>(|i| {
                let matched = STATES[i] == *state
                    || matches!(
                        (*theme, STATES[i]),
                        ("light", "light_mode") | ("dark", "dark_mode")
                    );
                capture_state(previous[i], matched, frame, tree)
            });
            format!("[{},{states:?}]", frame && tree)
        }
        _ => return None,
    })
}

#[test]
fn only_complete_live_evidence_can_pass() {
    for (expected, got, pass) in [("0", "0", false), ("2", "1", false), ("2", "2", true)] {
        let receipt = decide("capture-result", &["OK", expected, got]).unwrap();
        assert_eq!(receipt.contains("PASS"), pass);
        assert_eq!(receipt.contains("INCOMPLETE_CAPTURE"), !pass);
    }
    assert_eq!(
        decide("capture-exit", &["UNKNOWN", "0"]).as_deref(),
        Some("1")
    );
    assert_eq!(
        decide("capture-exit", &["SKIPPED", "1"]).as_deref(),
        Some("2")
    );
}
