//! Eligibility rules over language parser facts.
use crate::grading::bits;
pub fn swift_path(apple: bool, opposite: bool, branch: bool) -> bool {
    !apple || !opposite || branch
}
pub fn swift_guard(known: bool, applicable: bool, fallback: bool) -> bool {
    if known {
        applicable
    } else {
        fallback
    }
}
pub fn panel(window: bool, direct: bool, subclass: bool, named: bool) -> bool {
    !window && (direct || subclass || named)
}
pub fn metrics(reserved: bool, matches: bool, numeric: bool) -> bool {
    !reserved && matches && numeric
}
pub fn severity(allowed: bool, warning: bool) -> u8 {
    if allowed {
        0
    } else if warning {
        1
    } else {
        2
    }
}
pub fn font(font: bool, branded: bool, fallback: bool) -> bool {
    font && branded && !fallback
}
pub fn theme(meta: bool, name: bool, theme: bool) -> bool {
    meta && name && theme
}
pub fn image(spread: bool, alt: bool) -> bool {
    !(spread || alt)
}
pub fn paste(blocked: bool, clipboard: bool) -> bool {
    blocked && !clipboard
}
pub fn label(icon: bool, text: bool, label: bool, linked: bool) -> bool {
    icon && !(text || label || linked)
}
pub fn waiver(same: bool, above: bool, alias: bool) -> u8 {
    if same || above {
        1 + u8::from(alias)
    } else {
        0
    }
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "swift-source"=>{
            let [mac,ios,known,applicable,mac_path,ios_path,branch]=bits(f)?;
            let opposite=(mac && ios_path && !mac_path)||(ios && mac_path && !ios_path);
            swift_guard((mac||ios)&&known,applicable,swift_path(mac||ios,opposite,branch)).to_string()
        }
        "swift-panel"|"web-label"=>{
            let [a,b,c,d]=bits(f)?;
            if op=="swift-panel" {panel(a,b,c,d)} else {label(a,b,c,d)}.to_string()
        }
        "source-metrics"|"gtk-font"|"web-theme"|"source-waiver"=>{
            let [a,b,c]=bits(f)?;
            match op {
                "source-metrics"=>metrics(a,b,c).to_string(),
                "gtk-font"=>font(a,b,c).to_string(),
                "web-theme"=>theme(a,b,c).to_string(),
                _=>waiver(a,b,c).to_string()
            }
        }
        "gtk-severity"|"web-image"|"web-paste"=>{
            let [a,b]=bits(f)?;
            match op{
                "gtk-severity"=>format!("{:?}",["","warning","error"][severity(a,b) as usize]),
                "web-image"=>image(a,b).to_string(),
                _=>paste(a,b).to_string()
            }
        }
        "gtk-rules" if f.is_empty()=>r##"{"chrome":["#FF5F56","#FFBD2E","#27C93F"],"warnings":["TOK-003","linux.list.no-tree-view","linux.style.no-prefer-dark","linux.css.button-min-height"],"aliases":{"TOK-003":["semantic-separator","linux.layout.semantic-separator"],"linux.adw.window":["raw-gtk-window"],"linux.shell.no-root-webview":["sidecar-webview"]}}"##.into(),
        _=>return None,
    })
}

#[test]
fn explicit_guards_and_native_window_ownership_win() {
    assert_eq!(
        decide("swift-source", &["0", "1", "1", "0", "0", "1", "1"]).as_deref(),
        Some("false")
    );
    assert!(!panel(true, true, true, true));
    assert!(!image(true, false));
    assert_eq!(severity(true, true), 0);
}
