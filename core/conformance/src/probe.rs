//! Device selection and probe eligibility. Tool invocations stay on the native host.
use crate::grading::bits;
pub fn target(requested: bool, matched: bool, available: bool) -> u8 {
    if requested {
        u8::from(matched)
    } else {
        2 * u8::from(available)
    }
}
pub fn simulator(ios: bool, available: bool, identified: bool, booted: bool, fallback: bool) -> u8 {
    if !(ios && available && identified) {
        0
    } else if booted {
        2
    } else {
        u8::from(!fallback)
    }
}
pub fn preflight(first: bool, second: bool, third: bool, fourth: bool) -> bool {
    first && second && third && fourth
}
pub fn windows(native: bool, dotnet: bool, agent: bool, msbuild: bool) -> bool {
    native && dotnet && (agent || msbuild)
}
pub fn web(factory: bool, index: bool, injected: bool) -> u8 {
    if !factory {
        1
    } else if !index && !injected {
        2
    } else {
        0
    }
}
pub fn posture(closed: bool, half: bool, flat: bool) -> u8 {
    if closed {
        1
    } else if half {
        2
    } else if flat {
        3
    } else {
        0
    }
}

fn prerequisites(f: &[&str]) -> Option<String> {
    let (kind, fields) = f.split_first()?;
    let mut flags = [true; 4];
    let names: &[&str] = match *kind {
        "android" => &["adb", "android-sdk-env", "target"],
        "harmonyos" => &["harmonyos-sdk-api12", "hdc", "hvigorw", "target"],
        "linux" => &["cage-or-labwc", "grim", "cargo", "Noto Sans CJK SC"],
        "lima" => &["limactl", "target"],
        "ios-remote" => &["ssh", "ios-simulator-runtime"],
        "ios" => &[
            "darwin-host",
            "xcodebuild",
            "simctl",
            "ios-simulator-runtime",
        ],
        "windows" => {
            let [a, b, c, d] = bits(fields)?;
            if !a {
                return Some(
                    r#"["windows-11-runner","windows-app-sdk-1.7","flaui-uia3","wgc"]"#.into(),
                );
            }
            if windows(a, b, c, d) {
                return Some("[]".into());
            }
            flags = [a, b, c || d, true];
            &["windows-11-runner", "dotnet-9", "agent"]
        }
        _ => return None,
    };
    if *kind != "windows" {
        if fields.len() != names.len() {
            return None;
        }
        for (flag, field) in flags.iter_mut().zip(fields) {
            *flag = bits::<1>(&[*field])?[0];
        }
    }
    let [a, b, c, d] = flags;
    if preflight(a, b, c, d) {
        return Some("[]".into());
    }
    let missing = names
        .iter()
        .zip(flags)
        .filter_map(|(name, ok)| (!ok).then_some(name))
        .collect::<Vec<_>>();
    Some(format!("{missing:?}"))
}
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "probe-requirements" => return prerequisites(f),
        "probe-target" | "probe-web" | "probe-posture" => {
            let [a, b, c] = bits(f)?;
            match op {
                "probe-target" => target(a, b, c).to_string(),
                "probe-web" => web(a, b, c).to_string(),
                _ => posture(a, b, c)
                    .checked_sub(1)
                    .map_or("-1".into(), |state| state.to_string()),
            }
        }
        "probe-simulator" => {
            let [a, b, c, d, e] = bits(f)?;
            simulator(a, b, c, d, e).to_string()
        }
        _ => return None,
    })
}
#[test]
fn toolchain() {
    assert_eq!(
        prerequisites(&["linux", "1", "1", "1", "0"]).as_deref(),
        Some(r#"["Noto Sans CJK SC"]"#)
    );
    assert_eq!(
        prerequisites(&["windows", "1", "1", "0", "1"]).as_deref(),
        Some("[]")
    );
    assert_eq!(
        prerequisites(&["android", "1", "1", "0"]).as_deref(),
        Some(r#"["target"]"#)
    );
    assert_eq!(prerequisites(&["android", "1", "1"]), None);
}
