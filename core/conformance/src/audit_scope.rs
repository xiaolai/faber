//! Audit scoping, missing-evidence floors and project digest eligibility.
use crate::grading::bits;

pub fn cap(low: bool, middle: bool) -> u8 {
    if low {
        0
    } else if middle {
        1
    } else {
        2
    }
}
pub fn exclude(canonical: bool, present: bool, withdrawn: bool) -> bool {
    canonical && (!present || withdrawn)
}
pub fn allow(matched: bool, scoped: bool, inside: bool, path: bool) -> bool {
    matched && (!scoped || inside) && path
}
pub fn required(required: bool, found: bool, mismatch: bool) -> bool {
    mismatch || required && !found
}
pub fn backend(seen: bool, tree: bool, default: bool) -> bool {
    if seen {
        tree
    } else {
        default
    }
}
pub fn contrast(checked: bool, failed: bool) -> u8 {
    if checked {
        failed.into()
    } else {
        2
    }
}
pub fn desktop(scoped: bool, native: bool, windows: bool) -> u8 {
    if scoped && !native {
        0
    } else if windows || !scoped {
        2
    } else {
        1
    }
}
pub fn gap(hint: bool, infra: bool, skipped: bool) -> bool {
    hint || infra || skipped
}
pub fn harvest(local: bool, supplied: bool) -> u8 {
    u8::from(!local) + 2 * u8::from(!supplied)
}
#[no_mangle]
pub extern "C" fn faber_digest_adopt_v1(
    present: bool,
    valid: bool,
    safe: bool,
    earlier: bool,
) -> bool {
    present && valid && safe && earlier
}
#[no_mangle]
pub extern "C" fn faber_digest_proposed_v1(present: bool, moved: bool) -> bool {
    !present || moved
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "audit-cap"|"audit-contrast"|"audit-harvest"=>{
            let [a,b]=bits(f)?;
            match op {
                "audit-cap"=>cap(a,b).to_string(),
                "audit-contrast"=>format!("{:?}",["PASS","FAIL","UNMEASURED"][contrast(a,b) as usize]),
                _=>harvest(a,b).to_string(),
            }
        }
        "audit-exclude"|"audit-required"|"audit-backend"|"audit-desktop"|"audit-gap"=>{
            let [a,b,c]=bits(f)?;
            match op {
                "audit-exclude"=>exclude(a,b,c).to_string(),
                "audit-required"=>required(a,b,c).to_string(),
                "audit-backend"=>backend(a,b,c).to_string(),
                "audit-desktop"=>desktop(a,b,c).to_string(),
                _=>gap(a,b,c).to_string(),
            }
        }
        "audit-allow"=>{let [a,b,c,d]=bits(f)?;allow(a,b,c,d).to_string()}
        "audit-extensions" if f.is_empty()=>r#"{ "web":[".html",".htm",".css",".js",".mjs",".cjs",".ts",".tsx",".jsx",".vue",".svelte"], "macos":[".swift"], "ios":[".swift"], "android":[".kt"], "windows":[".xaml",".cs"], "linux":[".rs",".css"], "harmony":[".ets"] }"#.into(),
        "audit-directories" if f.is_empty()=>r#"{ "web":["web"], "macos":["macos"], "ios":["ios"], "android":["android"], "windows":["windows"], "linux":["linux"], "harmony":["harmony","harmonyos"] }"#.into(),
        "audit-wrappers" if f.is_empty()=>r#"{ "package.json":["electron","@tauri-apps/api","@tauri-apps/cli"], "Cargo.toml":["tauri","tauri-build","wry"], "csproj":["<UseWPF>true</UseWPF>","<UseWindowsForms>true</UseWindowsForms>"] }"#.into(),
        _=>return None,
    })
}

#[test]
fn missing_evidence_and_scope_cannot_be_overridden() {
    assert!(!allow(true, true, false, true));
    assert!(required(true, false, false));
    assert!(required(false, true, true));
    assert!(gap(false, false, true));
    assert!(!faber_digest_adopt_v1(true, false, true, true));
}
