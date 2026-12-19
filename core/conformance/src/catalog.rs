//! Curated rule lifecycles and review evidence selection.
pub fn citation(verified: bool, recorded: bool, observed: bool, changed: bool) -> u8 {
    if !verified || !recorded {
        0
    } else if observed && changed {
        2
    } else {
        1
    }
}
pub fn sdk_change(version: bool, rules: bool) -> bool {
    version && rules
}
pub fn candidate(
    advisory: bool,
    cited: bool,
    stale: bool,
    missing: bool,
    asset: bool,
    source: bool,
) -> u8 {
    if advisory || !cited {
        0
    } else if stale {
        1
    } else if missing {
        2
    } else if asset {
        3
    } else if source {
        4
    } else {
        5
    }
}
pub fn promote(
    bad: bool,
    good: bool,
    clean: bool,
    positive: bool,
    apply: bool,
    destination: bool,
) -> u8 {
    if !bad {
        0
    } else if good {
        1
    } else if !clean {
        2
    } else if positive {
        3
    } else if !apply {
        5
    } else if !destination {
        4
    } else {
        6
    }
}
pub(crate) const INTERVAL_SECONDS: u32 = 21_600;

pub fn refresh(due: bool, force: bool, recent: bool, available: bool) -> u8 {
    if due && !force && recent {
        0
    } else if !available {
        1
    } else {
        2
    }
}
pub fn region(one: bool, viewport: bool, file: bool, visible: bool) -> u8 {
    if one {
        1
    } else if viewport {
        2
    } else if file {
        3
    } else if visible {
        4
    } else {
        0
    }
}
pub fn screen(seen: bool, usable: bool, full: bool) -> u8 {
    if seen || !usable {
        0
    } else if full {
        2
    } else {
        1
    }
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    use crate::grading::bits;
    let result = match op {
        "citation" => {
            let [a, b, c, d] = bits(f)?;
            citation(a, b, c, d)
        }
        "sdk" => {
            let [a, b] = bits(f)?;
            return Some(sdk_change(a, b).to_string());
        }
        "candidate" => {
            let [a, b, c, d, e, g] = bits(f)?;
            candidate(a, b, c, d, e, g)
        }
        "promote" => {
            let [a, b, c, d, e, g] = bits(f)?;
            promote(a, b, c, d, e, g)
        }
        "interval" if f.is_empty() => return Some(INTERVAL_SECONDS.to_string()),
        "refresh" if f.len() == 4 => {
            let [due, force, available] = bits(&f[..3])?;
            let recent = if f[3] == "never" {
                false
            } else {
                f[3].parse::<f64>().ok()? < f64::from(INTERVAL_SECONDS)
            };
            refresh(due, force, recent, available)
        }
        "region" => {
            let [a, b, c, d] = bits(f)?;
            region(a, b, c, d)
        }
        "screen" if f.len() == 4 => {
            let [seen, usable] = bits(&f[..2])?;
            screen(
                seen,
                usable,
                f[2].parse::<usize>().ok()? >= f[3].parse::<usize>().ok()?,
            )
        }
        _ => return crate::registry::decide(op, f),
    };
    Some(result.to_string())
}

#[test]
fn boundaries() {
    assert_eq!(
        decide("refresh", &["1", "0", "1", "21599"]).as_deref(),
        Some("0")
    );
    assert_eq!(
        decide("refresh", &["1", "0", "1", "21600"]).as_deref(),
        Some("2")
    );
    assert_eq!(
        decide("screen", &["0", "1", "12", "12"]).as_deref(),
        Some("2")
    );
    assert_eq!(
        decide("screen", &["1", "1", "12", "12"]).as_deref(),
        Some("0")
    );
}
