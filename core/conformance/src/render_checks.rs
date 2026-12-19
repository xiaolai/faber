//! Browser DOM findings, CSS cascade and native analyzer checks.
use crate::grading::bits;
pub fn issue(present: bool, image: bool, button: bool) -> u8 {
    if present {
        0
    } else if image {
        1
    } else if button {
        2
    } else {
        3
    }
}
pub fn landmark(lang: bool, main: bool) -> u8 {
    u8::from(!lang) + 2 * u8::from(!main)
}
pub fn visible(excluded: bool, transparent: bool, zero: bool) -> bool {
    !(excluded || transparent || zero)
}
pub fn layer(incoming: bool, previous: bool) -> bool {
    incoming || !previous
}
pub fn outline(style: bool, width: bool, color: bool) -> bool {
    style && width && color
}
pub fn paint(invisible: bool, explicit: bool, longhand: bool) -> bool {
    explicit || !(invisible || longhand)
}
pub fn font(arithmetic: bool, folded: bool) -> u8 {
    if arithmetic {
        1
    } else {
        2 * u8::from(folded)
    }
}
pub fn response(irreversible: bool, destructive: bool) -> bool {
    irreversible && !destructive
}
pub fn shell(window: bool, owner: bool, binding: bool) -> bool {
    window || owner && !binding
}
fn dom(fields: &[&str]) -> Option<String> {
    let [lang, main, images, buttons] = fields else {
        return None;
    };
    let [lang, main] = bits(&[lang, main])?;
    let gaps = landmark(lang, main);
    let mut rows = Vec::new();
    if gaps & 1 != 0 {
        rows.push(r#"{"id":"html-has-lang","impact":"serious","description":"<html> missing lang attribute"}"#.to_string())
    }
    if gaps & 2 != 0 {
        rows.push(r#"{"id":"landmark-one-main","impact":"moderate","description":"Document missing <main> landmark"}"#.to_string())
    }
    for (group, image) in [(images, true), (buttons, false)] {
        if *group == "-" {
            continue;
        }
        for (i, value) in group.bytes().enumerate() {
            if !matches!(value, b'0' | b'1') {
                return None;
            }
            match issue(value==b'1',image,!image) {
                1=>rows.push(format!(r#"{{"id":"image-alt","impact":"critical","description":"Image #{i} missing alt attribute"}}"#)),
                2=>rows.push(format!(r#"{{"id":"button-name","impact":"critical","description":"Button #{i} missing accessible name"}}"#)),
                _=>{}
            }
        }
    }
    Some(format!(
        r#"{{"engine":"faber-axe-fallback","violations":[{}]}}"#,
        rows.join(",")
    ))
}
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "dom-check" => dom(f)?,
        "css-shadow" | "css-outline" | "css-paint" | "swift-placeholder" | "gtk-shell" => {
            let [a, b, c] = bits(f)?;
            match op {
                "css-shadow" | "swift-placeholder" => visible(a, b, c),
                "css-outline" => outline(a, b, c),
                "css-paint" => paint(a, b, c),
                _ => shell(a, b, c),
            }
            .to_string()
        }
        "css-layer" | "swift-font" | "gtk-response" => {
            let [a, b] = bits(f)?;
            match op {
                "css-layer" => layer(a, b).to_string(),
                "swift-font" => font(a, b).to_string(),
                _ => response(a, b).to_string(),
            }
        }
        "gtk-irreversible" if f.is_empty() => r#"["delete","erase","discard","purge"]"#.to_owned(),
        _ => return None,
    })
}
#[test]
fn dom_violations_use_original_indices() {
    let result = dom(&["1", "0", "10", "0"]).unwrap();
    assert!(
        result.contains("Image #1")
            && result.contains("Button #0")
            && result.contains("landmark-one-main")
    );
    assert!(!result.contains("html-has-lang"));
    assert!(dom(&["1", "1", "01a", "-"]).is_none());
}
