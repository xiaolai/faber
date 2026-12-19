//! Platform geometry normalization before shared hit target and contrast grading.
use crate::grading::{bits, number};

const ROLES: &[&str] = &[
    "a",
    "axbutton",
    "axcheckbox",
    "axlink",
    "axradiobutton",
    "axtextfield",
    "button",
    "checkbox",
    "combobox",
    "gtkbutton",
    "gtktogglebutton",
    "input",
    "link",
    "menuitem",
    "menuitemcheckbox",
    "menuitemradio",
    "option",
    "push button",
    "radio",
    "searchbox",
    "select",
    "slider",
    "spinbutton",
    "splitbutton",
    "switch",
    "tab",
    "textarea",
    "textbox",
];
pub fn name(explicit: bool, value: bool, system: bool, description: bool) -> u8 {
    if explicit {
        1
    } else if value {
        2
    } else if system && description {
        3
    } else {
        0
    }
}
pub fn action(explicit: bool, value: bool, known: bool) -> bool {
    if explicit {
        value
    } else {
        known
    }
}
pub fn large(bold: bool, weight: bool, medium: bool, large: bool) -> bool {
    large || (bold || weight) && medium
}
pub fn hidden(visible: bool, bounded: bool, positive: bool) -> bool {
    !visible && (!bounded || positive)
}
pub fn overflow(scrolls: bool, extent: bool, client: bool, above: bool) -> bool {
    !scrolls && extent && client && above
}
pub fn row(group: bool, bounds: bool, linux: bool, title: bool) -> bool {
    group && bounds && !(linux && title)
}
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "interactive-roles" if f.is_empty() => format!("{ROLES:?}"),
        "native-name" if f.len() == 5 => {
            let [explicit, value, description] = bits(&f[..3])?;
            let system = f[3] == "AXButton"
                && matches!(
                    f[4],
                    "AXCloseButton"
                        | "AXMinimizeButton"
                        | "AXZoomButton"
                        | "AXFullScreenButton"
                        | "AXIncrementPage"
                        | "AXDecrementPage"
                        | "AXIncrementArrow"
                        | "AXDecrementArrow"
                );
            name(explicit, value, system, description).to_string()
        }
        "native-action" => {
            let [a, b, c] = bits(f)?;
            action(a, b, c).to_string()
        }
        "native-large" if f.len() == 3 => {
            let size = number(f[2])?;
            large(
                bits::<1>(&f[..1])?[0],
                number(f[1])? >= 700.0,
                size >= 14.0,
                size >= 18.0,
            )
            .to_string()
        }
        "native-hidden" => {
            let [a, b, c] = bits(f)?;
            hidden(a, b, c).to_string()
        }
        "native-overflow" if f.len() == 4 => {
            let scrolls = bits::<1>(&f[..1])?[0];
            let (extent, client) = (f[1] != "none", f[2] != "none");
            let above = extent && client && number(f[1])? > number(f[2])? + number(f[3])?;
            overflow(scrolls, extent, client, above).to_string()
        }
        "native-row" => {
            let [a, b, c, d] = bits(f)?;
            row(a, b, c, d).to_string()
        }
        _ => return None,
    })
}
#[test]
fn system_buttons_only() {
    assert_eq!(
        decide("native-name", &["0", "0", "1", "AXButton", "AXZoomButton"]).as_deref(),
        Some("3")
    );
    assert_eq!(
        decide("native-name", &["0", "0", "1", "AXButton", "AXUnknown"]).as_deref(),
        Some("0")
    );
    assert_eq!(
        decide("native-name", &["1", "0", "1", "AXButton", "AXZoomButton"]).as_deref(),
        Some("1")
    );
}
