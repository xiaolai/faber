//! Read-only SDK harvest, evidence requirements and audit gate composition.
use crate::{catalog, grading::bits};

pub fn sdk_record(scoped: bool, selected: bool, pinned: bool) -> u8 {
    if scoped && !selected {
        1
    } else if !pinned {
        2
    } else {
        0
    }
}
pub fn sdk_proposal(
    version: bool,
    symbols: bool,
    eligible: bool,
    same: bool,
    deprecated: bool,
) -> u8 {
    if !version && !symbols {
        return 4;
    }
    u8::from(version && eligible && !same) + 2 * u8::from(deprecated)
}
pub fn sdk_report(invalid: bool, drift: bool) -> u8 {
    if invalid {
        2
    } else {
        u8::from(drift)
    }
}
pub fn sdk_destination(protected: bool, source: bool, links: bool) -> bool {
    !(protected || source || links)
}
pub fn gate_filter(provenance: bool, allow: bool, budget: bool, eligible: bool) -> u8 {
    if provenance {
        0
    } else if allow {
        1
    } else if budget && eligible {
        2
    } else {
        0
    }
}
pub fn tier_status(failed: bool, mismatch: bool, skipped: bool) -> u8 {
    if failed || mismatch {
        1
    } else if skipped {
        2
    } else {
        0
    }
}
pub fn evidence_requirement(present: bool, required: bool, valid: bool) -> u8 {
    if !present && !required {
        2
    } else {
        u8::from(!(present && valid))
    }
}
pub fn candidate_plan(
    advisory: bool,
    cited: bool,
    stale: bool,
    missing: bool,
    source: bool,
    pattern: bool,
) -> u8 {
    match catalog::candidate(advisory, cited, stale, missing, false, source) {
        x @ 0..=2 => x,
        4 if !pattern => 3,
        _ => 4,
    }
}
const STATUS: [&str; 3] = ["PASS", "FAIL", "SKIPPED"];
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op{
 "sdk-platforms" if f.is_empty()=>r#"["macos","ios","android","linux","windows","harmonyos","web"]"#.into(),
 "sdk-windows" if f.is_empty()=>r#"{"microsoft.windowsappsdk":"windows-app-sdk","microsoft.windowsappsdk.winui":"winui3"}"#.into(),
 "sdk-stable" if f.iter().all(|s| matches!(*s,"0"|"1"))=>{
 f.iter().rposition(|s| *s=="1").or_else(||f.len().checked_sub(1)).map_or("-1".into(),|v|v.to_string())
 },
 "sdk-record"|"evidence-required"|"tier-status"|"sdk-exit"=>{
 let [a,b,c]=bits(f)?;
 match op{
 "sdk-record"=>sdk_record(a,b,c).to_string(),
 "evidence-required"=>evidence_requirement(a,b,c).to_string(),
 "tier-status"=>format!("{:?}",STATUS[tier_status(a,b,c) as usize]),
 _=>crate::faber_harvest_exit_v1(a,b,c).to_string(),
 }
 },
 "sdk-change"=>{let [a,b,c,d,e]=bits(f)?;sdk_proposal(a,b,c,d,e).to_string()},
 "sdk-report"=>{let [a,b]=bits(f)?;format!("{:?}",["CLEAN","DRIFT","UNKNOWN"][sdk_report(a,b) as usize])},
 "sdk-destination" if f.len()==3=>{
 let [same,linked]=bits(&f[1..])?;
 sdk_destination(matches!(f[0],"pins.lock.json"|"faber.lock.json"|"sources.json"),same,linked).to_string()
 },
 "gate-filter"=>{let [a,b,c,d]=bits(f)?;gate_filter(a,b,c,d).to_string()},
 "candidate-plan" if f.len()==7=>{
 let [a,b,c,d,e,g,h]=bits(f)?;
 let plan=candidate_plan(a,b,c,d,g,h);
 if plan==4 {catalog::candidate(a,b,c,d,e,g)}else if plan==3{6}else{plan}.to_string()
 },
 _=>return None
 })
}
#[test]
fn read_only_sdk_report() {
    assert_eq!(
        decide("sdk-destination", &["pins.lock.json", "0", "0"]).as_deref(),
        Some("false")
    );
    assert_eq!(decide("sdk-stable", &["0", "1", "0"]).as_deref(), Some("1"));
    assert_eq!(decide("sdk-stable", &["0", "0"]).as_deref(), Some("1"));
    assert_eq!(decide("sdk-stable", &[]).as_deref(), Some("-1"));
    assert_eq!(
        decide("sdk-report", &["1", "1"]).as_deref(),
        Some("\"UNKNOWN\"")
    );
    assert_eq!(
        decide("candidate-plan", &["0", "1", "0", "0", "0", "1", "0"]).as_deref(),
        Some("6")
    );
}
