//! Unified static/live finding matching. Every measured occurrence consumes
//! one equivalent baseline entry, never a whole rule or screen.
use crate::grading::bits;
use std::collections::HashMap;
pub fn source(explicit: bool, element: bool) -> u8 {
    if explicit {
        1
    } else {
        2 * u8::from(element)
    }
}
pub fn budget(provenance: bool, measured: bool, matched: bool, remaining: bool) -> bool {
    crate::audit_workflow::gate_filter(provenance, false, matched && remaining, measured) == 2
}
pub fn show(inferred: bool, include: bool) -> bool {
    !inferred || include
}
pub fn platform(declared: bool, same: bool) -> bool {
    !declared || same
}
pub fn contrast(measured: bool, checked: bool, failed: bool) -> u8 {
    crate::audit_scope::contrast(measured && checked, failed)
}
pub fn rank(error: bool, warning: bool) -> u8 {
    if error {
        2
    } else {
        u8::from(warning)
    }
}

#[derive(Hash, PartialEq, Eq)]
struct Fingerprint<'a> {
    rule: &'a str,
    source: &'a str,
    target: &'a str,
    cell: &'a str,
    description: &'a str,
    severity: &'a str,
    metrics: &'a str,
}
fn row(input: &str) -> Option<(Fingerprint<'_>, bool, bool)> {
    let values: Vec<_> = input.split(',').collect();
    let &[rule, origin, path, element, cell, snippet, message, severity, metrics, measured, protected] =
        values.as_slice()
    else {
        return None;
    };
    let [measured, protected] = bits(&[measured, protected])?;
    if !values[..9]
        .iter()
        .all(|s| s.len().is_multiple_of(2) && s.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        return None;
    }
    Some((
        Fingerprint {
            rule,
            source: match source(!origin.is_empty(), !element.is_empty()) {
                1 => origin,
                2 => "6c697665",     // live
                _ => "737461746963", // static
            },
            target: if path.is_empty() { element } else { path },
            cell,
            description: if snippet.is_empty() { message } else { snippet },
            severity,
            metrics,
        },
        measured,
        protected,
    ))
}

fn pair(fields: &[&str]) -> Option<String> {
    let (count, records) = fields.split_first()?;
    let (baseline, actual) = records.split_at_checked(count.parse().ok()?)?;
    let mut counts = HashMap::<Fingerprint, usize>::new();
    for entry in baseline {
        let (key, measured, _) = row(entry)?;
        if measured {
            *counts.entry(key).or_default() += 1;
        }
    }
    let mut flags = Vec::with_capacity(actual.len());
    for entry in actual {
        let (key, measured, protected) = row(entry)?;
        let count = counts.get_mut(&key);
        let suppress = budget(
            protected,
            measured,
            count.is_some(),
            count.as_deref().is_some_and(|n| *n > 0),
        );
        if let Some(n) = count.filter(|_| suppress) {
            *n -= 1;
        }
        flags.push(suppress);
    }
    Some(format!(
        r#"{{"waived":{flags:?},"resolved":{}}}"#,
        counts.values().sum::<usize>()
    ))
}
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "baseline-pair" => pair(f)?,
        "baseline-contrast" => {
            let [a, b, c] = bits(f)?;
            format!(
                "{:?}",
                ["PASS", "FAIL", "UNMEASURED"][contrast(a, b, c) as usize]
            )
        }
        "baseline-show" | "baseline-platform" | "baseline-rank" => {
            let [a, b] = bits(f)?;
            match op {
                "baseline-show" => show(a, b).to_string(),
                "baseline-platform" => platform(a, b).to_string(),
                _ => format!("{:?}", ["info", "warning", "error"][rank(a, b) as usize]),
            }
        }
        _ => return None,
    })
}
#[test]
fn each_equivalent_occurrence_consumes_one_waiver() {
    let good = "61,6c697665,,62,63,,64,65,66,1,0";
    let implicit = "61,,,62,63,,64,65,66,1,0";
    let other = "61,,,62,63,,64,65,67,1,0";
    let protected = "61,,,62,63,,64,65,66,1,1";
    assert_eq!(
        pair(&["1", good, other, protected, implicit, implicit]).as_deref(),
        Some(r#"{"waived":[false, false, true, false],"resolved":0}"#)
    );
    assert!(pair(&["2", good]).is_none());
    assert!(row("malformed").is_none());
}
