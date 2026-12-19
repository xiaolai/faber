//! UI schema and generated-file receipt policy.
use crate::grading::bits;
const VALID_ARCHETYPES: &[&str] = &[
    "list-detail",
    "settings.grouped",
    "studio.three-pane",
    "utility.menu-bar",
];
const VALID_PLATFORMS: &[&str] = &[
    "android",
    "harmonyos",
    "ios",
    "linux",
    "macos",
    "web",
    "windows",
];
const ALLOWED_UI_TOP_KEYS: &[&str] = &[
    "$schema",
    "actions",
    "app",
    "archetype",
    "fixtures",
    "foldablePolicy",
    "panes",
    "regions",
    "schemaVersion",
    "sections",
    "states",
    "symbols",
    "targets",
    "tokensRef",
];
const NUMERIC_EXEMPT_KEYS: &[&str] = &["cellCount", "schemaVersion", "version"];
const GENERATED_DS_NAMES: &[&str] = &[
    "DS.swift",
    "DSResources.xaml",
    "DSTokens.ets",
    "DSTokens.kt",
    "ds_tokens.rs",
    "gtk-tokens.css",
    "tokens.css",
];
const IGNORED_DIRS: &[&str] = &[
    ".angular",
    ".build",
    ".cache",
    ".dart_tool",
    ".expo",
    ".factory",
    ".git",
    ".gradle",
    ".hvigor",
    ".next",
    ".nuxt",
    ".output",
    ".parcel-cache",
    ".pytest_cache",
    ".storybook-static",
    ".svelte-kit",
    ".swiftpm",
    ".turbo",
    ".venv",
    ".vercel",
    ".wt",
    "Carthage",
    "DerivedData",
    "Pods",
    "__pycache__",
    "bin",
    "build",
    "coverage",
    "dist",
    "hvigor",
    "node_modules",
    "obj",
    "oh_modules",
    "out",
    "target",
    "venv",
];
const TEST_DIR_NAMES: &[&str] = &[
    "__tests__",
    "androidtest",
    "test",
    "tests",
    "uitests",
    "unittest",
    "unittests",
];
pub fn lock_requirement(lock: bool, generated: bool, valid: bool, entries: bool) -> u8 {
    if !lock {
        u8::from(generated)
    } else if !valid {
        2
    } else if !entries {
        3
    } else {
        4
    }
}
pub fn lock_entry(registered: bool, internal: bool, exists: bool, same: bool) -> u8 {
    if !registered {
        1
    } else if !internal {
        2
    } else if !exists {
        3
    } else if !same {
        4
    } else {
        0
    }
}
pub fn schema_target(known: bool, menu: bool, mac: bool) -> u8 {
    u8::from(!known) + 2 * u8::from(menu && !mac)
}
pub fn raw_numeric(number: bool, flag: bool, exempt: bool) -> bool {
    number && !flag && !exempt
}
pub fn generated_token(suffix: bool, name: bool, folder: bool, header: bool) -> bool {
    suffix || header || name && folder
}
pub fn excluded_path(builtin: bool, component: bool, prefix: bool, glob: bool) -> bool {
    builtin || component || prefix || glob
}
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "schema-table" if f.len() == 1 => {
            let table = match f[0] {
                "VALID_ARCHETYPES" => VALID_ARCHETYPES,
                "VALID_PLATFORMS" => VALID_PLATFORMS,
                "ALLOWED_UI_TOP_KEYS" => ALLOWED_UI_TOP_KEYS,
                "NUMERIC_EXEMPT_KEYS" => NUMERIC_EXEMPT_KEYS,
                "GENERATED_DS_NAMES" => GENERATED_DS_NAMES,
                "IGNORED_DIRS" => IGNORED_DIRS,
                "TEST_DIR_NAMES" => TEST_DIR_NAMES,
                _ => return None,
            };
            format!("{table:?}")
        }
        "schema-target" if f.len() == 2 => schema_target(
            VALID_PLATFORMS.contains(&f[1]),
            f[0] == "utility.menu-bar",
            f[1] == "macos",
        )
        .to_string(),
        "schema-number" => {
            let [a, b, c] = bits(f)?;
            raw_numeric(a, b, c).to_string()
        }
        "schema-generated" if f.len() == 3 => {
            let [folder, header] = bits(&f[1..])?;
            let name = f[0].to_ascii_lowercase();
            generated_token(
                name.ends_with(".generated.xaml") || name.ends_with(".generated.css"),
                matches!(f[0], "DSResources.xaml" | "tokens.css" | "gtk-tokens.css"),
                folder,
                header,
            )
            .to_string()
        }
        "schema-lock" | "schema-entry" | "schema-excluded" => {
            let [a, b, c, d] = bits(f)?;
            match op {
                "schema-lock" => lock_requirement(a, b, c, d).to_string(),
                "schema-entry" => lock_entry(a, b, c, d).to_string(),
                _ => excluded_path(a, b, c, d).to_string(),
            }
        }
        _ => return None,
    })
}
#[test]
fn schema_restrictions() {
    assert_eq!(
        decide("schema-target", &["utility.menu-bar", "macos"]).as_deref(),
        Some("0")
    );
    assert_eq!(
        decide("schema-target", &["utility.menu-bar", "linux"]).as_deref(),
        Some("2")
    );
    assert_eq!(
        decide("schema-target", &["utility.menu-bar", "unsupported"]).as_deref(),
        Some("3")
    );
    assert_eq!(
        decide("schema-generated", &["tokens.css", "1", "0"]).as_deref(),
        Some("true")
    );
    assert_eq!(
        decide("schema-generated", &["tokens.css", "0", "0"]).as_deref(),
        Some("false")
    );
    assert_eq!(decide("schema-excluded", &["0", "0", "0", "2"]), None);
}
