//! WinUI, ArkUI and Compose control policies over lexical evidence.
use crate::{grading::bits, registry::detector, rules::numeric};

pub fn window(backdrop: bool, custom: bool, web: bool, sidecar: bool) -> u8 {
    u8::from(!backdrop && !custom) | (u8::from(web && !sidecar) << 1)
}
pub fn icon_name(button: bool, icon: bool, text: bool, name: bool) -> bool {
    button && icon && !text && !name
}
pub fn xaml_color(property: bool, hex: bool, traffic: bool, token: bool) -> u8 {
    if !property || !hex {
        0
    } else if traffic {
        1
    } else if !token {
        2
    } else {
        0
    }
}
pub fn dimension(
    eligible: bool,
    percent: bool,
    arithmetic: bool,
    container: bool,
    token: bool,
    raw: bool,
) -> u8 {
    if !eligible || percent {
        0
    } else if arithmetic {
        1
    } else if container && !token {
        2
    } else if raw {
        3
    } else {
        0
    }
}
pub fn insets(ime: bool, nav: bool, window: bool) -> bool {
    !(ime || nav || window)
}

fn mobile(f: &[&str]) -> Option<String> {
    let [lang, key, folded, flags @ ..] = f else {
        return None;
    };
    let [percent, arithmetic, container, token] = bits(flags)?;
    let eligible = match *lang {
        "arkts" => matches!(
            *key,
            "@" | "space" | "top" | "bottom" | "left" | "right" | "width" | "height"
        ),
        "kotlin" => matches!(
            *key,
            "@" | "all"
                | "horizontal"
                | "vertical"
                | "start"
                | "top"
                | "end"
                | "bottom"
                | "width"
                | "height"
                | "size"
                | "space"
                | "x"
                | "y"
        ),
        _ => return None,
    };
    let value = if *folded == "none" {
        None
    } else {
        Some(folded.parse::<f64>().ok()?)
    };
    let raw = numeric(
        value.is_some(),
        value == Some(0.),
        false,
        false,
        false,
        false,
    );
    let direct = *lang == "arkts" && *key == "@";
    Some(
        dimension(
            eligible,
            direct && percent,
            arithmetic,
            container && (*lang == "kotlin" || direct || !raw),
            token,
            raw,
        )
        .to_string(),
    )
}

fn attribute(f: &[&str]) -> Option<String> {
    let [name, hex, flags @ ..] = f else {
        return None;
    };
    let [content, automation, raw, frameless, traffic_name, token, placeholder] = bits(flags)?;
    let layout = matches!(
        *name,
        "Margin"
            | "Padding"
            | "CornerRadius"
            | "Spacing"
            | "Width"
            | "Height"
            | "MinWidth"
            | "MaxWidth"
            | "MinHeight"
            | "MaxHeight"
            | "FontSize"
    );
    let color = matches!(
        *name,
        "Background" | "Foreground" | "BorderBrush" | "Fill" | "Stroke" | "Color"
    );
    let light = matches!(
        *hex,
        "#FF5F56" | "#FFBD2E" | "#27C93F" | "#FFFF5F56" | "#FFFFBD2E" | "#FF27C93F"
    );
    let facts = [
        matches!(*name, "Icon" | "Glyph"),
        matches!(*name, "Content" | "Label") && content,
        name.ends_with("AutomationProperties.Name") || (*name == "Name" && automation),
        layout && raw,
        matches!(*name, "WindowStyle" | "AllowsTransparency") && frameless,
        *name == "Name" && traffic_name,
        matches!(*name, "Text" | "Content" | "Header" | "Title") && placeholder,
    ];
    Some(format!(
        "[{facts:?},{}]",
        xaml_color(color, *hex != "-", light, token)
    ))
}

pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "xaml-window" => {
            let [a, b, c, d] = bits(f)?;
            window(a, b, c, d).to_string()
        }
        "xaml-attr" => return attribute(f),
        "xaml-icon" => {
            let (&tag, flags) = f.split_first()?;
            let [a, b, c] = bits(flags)?;
            icon_name(matches!(tag, "AppBarButton" | "Button"), a, b, c).to_string()
        }
        "xaml-tag" => {
            let (&tag, flags) = f.split_first()?;
            let [hex, token, allow] = bits(flags)?;
            let color = detector(tag == "Color" && hex, false, false, token);
            let separator = detector(
                matches!(tag, "MenuFlyoutSeparator" | "AppBarSeparator"),
                allow,
                false,
                false,
            );
            format!("[{color},{separator}]")
        }
        "mobile-dimension" => return mobile(f),
        "mobile-insets" => {
            let [a, b, c] = bits(f)?;
            insets(a, b, c).to_string()
        }
        "mobile-guard" => {
            let [a, b, c] = bits(f)?;
            detector(a, false, false, b || c).to_string()
        }
        "mobile-container" => {
            let (&name, flags) = f.split_first()?;
            let [container, raw] = bits(flags)?;
            detector(
                container && raw,
                false,
                false,
                matches!(name, "DSTokens" | "DS"),
            )
            .to_string()
        }
        _ => return None,
    })
}

#[test]
fn platform_specific_exemptions() {
    assert_eq!(
        mobile(&["arkts", "top", "12", "0", "0", "1", "0"]).as_deref(),
        Some("3")
    );
    assert_eq!(
        mobile(&["arkts", "@", "12", "1", "0", "0", "0"]).as_deref(),
        Some("0")
    );
    assert_eq!(
        mobile(&["kotlin", "horizontal", "12", "0", "0", "1", "0"]).as_deref(),
        Some("2")
    );
    assert_eq!(
        mobile(&["kotlin", "color", "12", "0", "0", "1", "0"]).as_deref(),
        Some("0")
    );
    assert_eq!(
        attribute(&["Fill", "#FF5F56", "1", "0", "0", "0", "0", "1", "0"]).as_deref(),
        Some("[[false, false, false, false, false, false, false],1]")
    );
}
