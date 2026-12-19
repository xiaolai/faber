//! Rule selection over SwiftUI, GTK and CSS lexical evidence.
use crate::grading::{bits, number};
use crate::registry::detector;

pub fn icon_name(
    icon: bool,
    text: bool,
    label: bool,
    tail: bool,
    gtk: bool,
    tooltip: bool,
) -> bool {
    icon && !text
        && if gtk {
            !(label && tooltip)
        } else {
            !(label || tail)
        }
}
pub fn sheet_size(body: bool, sheet: bool, scroll: bool, frame: bool, allowed: bool) -> bool {
    body && (!sheet || scroll) && !frame && !allowed
}
pub fn focus_ring(
    pointer: bool,
    shadow: bool,
    parent: bool,
    visible: bool,
    fallback: bool,
    allowed: bool,
) -> bool {
    !pointer && !shadow && !parent && (visible || !fallback) && !allowed
}
pub fn suggested_action(multiple: bool, known: bool, used: bool, duplicate: bool) -> u8 {
    if multiple && !known {
        0
    } else if used && !duplicate {
        2
    } else {
        1
    }
}
pub fn progress_gate(progress: bool, opacity: bool, image: bool, gate: bool, stable: bool) -> bool {
    progress && (opacity || image) && !gate && !stable
}
pub fn token_source(
    arithmetic: bool,
    container: bool,
    prefix: bool,
    folded: bool,
    zero: bool,
    axis: bool,
) -> u8 {
    if arithmetic {
        1
    } else if container && !prefix {
        2
    } else if folded && !(zero && axis) {
        3
    } else {
        0
    }
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "desktop-icon" | "css-focus" | "token-source" => {
            let [a, b, c, d, e, g] = bits(f)?;
            match op {
                "desktop-icon" => icon_name(a, b, c, d, e, g).to_string(),
                "css-focus" => focus_ring(a, b, c, d, e, g).to_string(),
                _ => token_source(a, b, c, d, e, g).to_string(),
            }
        }
        "sheet-size" | "progress-gate" => {
            let [a, b, c, d, e] = bits(f)?;
            if op == "sheet-size" {
                sheet_size(a, b, c, d, e)
            } else {
                progress_gate(a, b, c, d, e)
            }
            .to_string()
        }
        "suggested-action" => {
            let [a, b, c, d] = bits(f)?;
            suggested_action(a, b, c, d).to_string()
        }
        "desktop-metric" if f.len() == 3 => {
            let [allowed] = bits(&f[2..])?;
            let value = number(f[1])?;
            let hit = match f[0] {
                "grid" => value > 200.0,
                "gtk-height" => value < 24.0,
                _ => return None,
            };
            detector(hit, allowed, false, false).to_string()
        }
        "icon-weights" if f.len() == 2 => {
            (f[0].parse::<usize>().ok()? >= 2 && f[1].parse::<usize>().ok()? >= 2).to_string()
        }
        "chrome-dots" if f.len() == 5 => {
            let [r, y, g, allowed] = bits(&f[1..])?;
            detector(
                f[0].parse::<usize>().ok()? >= 3 && r && y && g,
                allowed,
                false,
                false,
            )
            .to_string()
        }
        _ => return None,
    })
}
#[test]
fn platform_boundaries() {
    for (name, boundary, invalid) in [("grid", "200", "201"), ("gtk-height", "24", "23.99")] {
        for (n, muted, want) in [
            (boundary, "0", "false"),
            (invalid, "0", "true"),
            (invalid, "1", "false"),
        ] {
            assert_eq!(
                decide("desktop-metric", &[name, n, muted]).as_deref(),
                Some(want)
            );
        }
    }
}
