//! Rule catalog, analyzer exceptions and strict audit verdicts.

pub fn register(known: bool, rubric: bool, source: bool) -> u8 {
    if known || rubric {
        0
    } else if source {
        1
    } else {
        2
    }
}
pub fn blocks(measured: bool, error: bool, warning: bool, strict: bool) -> bool {
    measured && (error || (warning && strict))
}
pub fn gate_exit(infra: bool, failed: bool) -> u8 {
    if infra {
        3
    } else {
        u8::from(failed)
    }
}
pub fn numeric(
    known: bool,
    zero: bool,
    swift: bool,
    fraction: bool,
    rust: bool,
    minus: bool,
) -> bool {
    known && !zero && !(swift && fraction) && !(rust && minus)
}
pub fn finding(severity: bool, confidence: bool) -> u8 {
    u8::from(severity) | (u8::from(confidence) << 1)
}

fn snippet(raw: &str) -> Option<String> {
    let input = raw.strip_prefix('x')?;
    if !input.len().is_multiple_of(2) || !input.is_ascii() {
        return None;
    }
    let bytes = (0..input.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(&input[i..i + 2], 16))
        .collect::<Result<Vec<_>, _>>()
        .ok()?;
    let s = std::str::from_utf8(&bytes).ok()?;
    Some(
        s.trim()
            .chars()
            .take(160)
            .collect::<String>()
            .bytes()
            .map(|b| format!("{b:02x}"))
            .collect(),
    )
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    use crate::grading::bits;
    Some(match op {
        "register" => {
            let [a, b, c] = bits(f)?;
            register(a, b, c).to_string()
        }
        "blocks" => {
            let [a, b, c, d] = bits(f)?;
            blocks(a, b, c, d).to_string()
        }
        "gate" => {
            let [a, b] = bits(f)?;
            gate_exit(a, b).to_string()
        }
        "finding" if f.len() == 3 => {
            let [severity, confidence] = bits(&f[..2])?;
            format!(
                r#"[{},"{}"]"#,
                finding(severity, confidence),
                snippet(f[2])?
            )
        }
        "numeric" if f.len() == 2 => {
            let v = if f[1] == "none" {
                None
            } else {
                Some(f[1].parse::<f64>().ok()?)
            };
            if !matches!(f[0], "layout" | "swift" | "gtk") {
                return None;
            }
            numeric(
                v.is_some(),
                v == Some(0.),
                f[0] == "swift",
                matches!(v, Some(0.5 | 1.0)),
                f[0] == "gtk",
                v == Some(-1.),
            )
            .to_string()
        }
        _ => return crate::catalog::decide(op, f),
    })
}

#[test]
fn examples() {
    assert_eq!(
        decide("numeric", &["swift", "0.5"]).as_deref(),
        Some("false")
    );
    assert_eq!(
        decide("numeric", &["layout", "0.5"]).as_deref(),
        Some("true")
    );
    assert_eq!(decide("numeric", &["gtk", "-1"]).as_deref(), Some("false"));
    assert_eq!(
        decide("finding", &["0", "1", "x20e4b8ad20"]).as_deref(),
        Some(r#"[2,"e4b8ad"]"#)
    );
}
