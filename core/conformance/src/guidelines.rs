//! Pack identity, artifact completeness and canonical binding validation.
use crate::grading::bits;

const PLATFORMS: [&str; 7] = [
    "macos", "ios", "windows", "android", "harmony", "linux", "web",
];
pub fn legacy_collision(previous: bool, same: bool, canonical: bool) -> bool {
    previous && !same && !canonical
}
pub fn binding(present: bool, occupied: bool) -> u8 {
    if !present {
        0
    } else if occupied {
        2
    } else {
        1
    }
}
pub fn asset(file: bool, nonempty: bool, platform: bool) -> u8 {
    if !file || !nonempty {
        1
    } else if !platform {
        2
    } else {
        0
    }
}
pub fn reserved(geo2: bool, geo3: bool, emitter: bool, relaunch: bool, optical: bool) -> bool {
    (geo2 && (emitter || !relaunch)) || (geo3 && (emitter || !optical))
}
pub fn identity(
    present: bool,
    engine: bool,
    bound: bool,
    alias: bool,
    duplicate: bool,
    citation: bool,
) -> u8 {
    if !present {
        return 16;
    }
    u8::from(engine && !bound)
        | (u8::from(alias) << 1)
        | (u8::from(duplicate) << 2)
        | (u8::from(!citation) << 3)
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "pack-platforms" if f.is_empty() => format!("{PLATFORMS:?}"),
        "pack-coverage" => {
            (f.len() == PLATFORMS.len() && PLATFORMS.iter().all(|key| f.contains(key))).to_string()
        }
        "pack-assets" if f.is_empty() => {
            r#"["rules.yaml","patterns.yaml","citations.json","digest.md"]"#.into()
        }
        "pack-fields" if f.is_empty() => {
            r#"["severity","tier","confidence","applies_when","skip_when","native_fix"]"#.into()
        }
        "pack-cell" if f.is_empty() => {
            r#"["native_constructs","key_rules","anti_patterns","notes"]"#.into()
        }
        "legacy-collision" => {
            let [a, b, c] = bits(f)?;
            legacy_collision(a, b, c).to_string()
        }
        "binding" => {
            let [a, b] = bits(f)?;
            binding(a, b).to_string()
        }
        "asset" => {
            let [a, b, c] = bits(f)?;
            asset(a, b, c).to_string()
        }
        "reserved" => {
            let (&code, flags) = f.split_first()?;
            let [a, b, c] = bits(flags)?;
            reserved(code == "GEO-002", code == "GEO-003", a, b, c).to_string()
        }
        "identity" => {
            let [a, b, c, d, e, g] = bits(f)?;
            identity(a, b, c, d, e, g).to_string()
        }
        _ => return crate::evidence::decide(op, f),
    })
}

#[test]
fn duplicate_platforms_cannot_replace_missing_packs() {
    assert_eq!(decide("pack-coverage", &PLATFORMS).as_deref(), Some("true"));
    let mut keys = PLATFORMS;
    keys[1] = keys[0];
    assert_eq!(decide("pack-coverage", &keys).as_deref(), Some("false"));
    assert_eq!(
        decide("reserved", &["GEO-002", "0", "1", "0"]).as_deref(),
        Some("false")
    );
    assert_eq!(
        decide("reserved", &["GEO-003", "1", "1", "1"]).as_deref(),
        Some("true")
    );
    assert_eq!(identity(true, true, false, true, true, false), 15);
    assert_eq!(identity(false, true, false, true, true, false), 16);
}
