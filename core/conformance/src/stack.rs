//! Stack probe outcomes. Native adapters supply host, SDK and named tool facts.
pub const PLATFORMS: [&str; 7] = [
    "macos",
    "ios",
    "windows",
    "web",
    "android",
    "harmonyos",
    "linux",
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Readiness {
    Unsupported,
    Incomplete,
    Ready,
    AvailableWithoutBrowser,
}

pub fn classify(platform: &str, host: bool, sdk: bool, tools: [bool; 4]) -> Option<Readiness> {
    use Readiness::*;
    let [a, b, c, d] = tools;
    Some(match platform {
        "macos" | "ios" | "windows" if !host => Unsupported,
        "macos" if a && b && d => Ready,
        "ios" if a && b && c => Ready,
        "windows" if a && b => Ready,
        "macos" | "ios" | "windows" => Incomplete,
        "web" if !a || !b => Unsupported,
        "web" if !c => AvailableWithoutBrowser,
        "web" => Ready,
        "android" if !sdk && (!a || !d) => Unsupported,
        "android" if a && b && d => Ready,
        "android" => Incomplete,
        "harmonyos" if !sdk && !a && !b && !c => Unsupported,
        "harmonyos" if a && b && c => Ready,
        "harmonyos" => Incomplete,
        "linux" if b && (if host { a } else { c }) => Ready,
        "linux" if host || b || c => Incomplete,
        "linux" => Unsupported,
        _ => return None,
    })
}

pub fn report(platform: &str, host: &str, sdk: bool, found: &[&str]) -> Option<String> {
    use Readiness::*;
    let (required, native): (&[&str], bool) = match platform {
        "macos" => (
            &["swift", "xcrun", "xcodebuild", "actool"],
            host == "Darwin",
        ),
        "ios" => (&["xcodebuild", "simctl", "ios_sdk"], host == "Darwin"),
        "windows" => (&["dotnet", "msbuild"], host == "Windows"),
        "web" => (&["node", "npm", "playwright"], true),
        "android" => (&["adb", "emulator", "gradle", "java"], true),
        "harmonyos" => (&["hdc", "hvigorw", "ohpm"], true),
        "linux" => (
            &["rustc", "cargo", "limactl", "pkg-config", "grim"],
            host == "Linux",
        ),
        _ => return None,
    };
    let present = std::array::from_fn(|i| required.get(i).is_some_and(|k| found.contains(k)));
    let verdict = classify(platform, native, sdk, present)?;
    let status = match verdict {
        Unsupported => "UNSUPPORTED_ENV",
        Ready => "READY",
        _ => "PARTIAL",
    };
    let available = matches!(verdict, Ready | AvailableWithoutBrowser);
    let missing: Vec<&str> = match (platform, verdict) {
        ("windows", Unsupported) => vec!["windows-11-host", "msbuild"],
        ("ios", Unsupported) => vec!["xcodebuild", "simctl"],
        ("macos", Unsupported) => vec!["swift", "xcrun", "actool"],
        _ => required
            .iter()
            .copied()
            .filter(|k| !(found.contains(k) || (platform == "macos" && *k == "xcodebuild")))
            .collect(),
    };
    // Only fixed tool names are emitted here. Host strings are formatted by the adapter.
    Some(format!(
        r#"{{"status":"{status}","available":{available},"missing":{missing:?}}}"#
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn optional_tools_do_not_block_ready() {
        let r = report("android", "Linux", false, &["adb", "emulator", "java"]).unwrap();
        assert_eq!(
            r,
            r#"{"status":"READY","available":true,"missing":["gradle"]}"#
        );
        let m = report("macos", "Darwin", false, &["swift", "xcrun", "actool"]).unwrap();
        assert_eq!(m, r#"{"status":"READY","available":true,"missing":[]}"#);
    }
    #[test]
    fn wrong_host_and_incomplete_browser() {
        let r = report("windows", "Darwin", false, &["dotnet", "msbuild"]).unwrap();
        assert!(r.contains("UNSUPPORTED_ENV"));
        let w = report("web", "Linux", false, &["npm", "node"]).unwrap();
        assert_eq!(
            w,
            r#"{"status":"PARTIAL","available":true,"missing":["playwright"]}"#
        );
        assert!(report("unsupported", "Linux", true, &[]).is_none());
    }
}
