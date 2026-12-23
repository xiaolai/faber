//! Asset measurements from uncompressed RGBA or alpha planes supplied by the host codec.
fn number(text: &str) -> Option<f64> {
    text.parse::<f64>().ok().filter(|x| x.is_finite())
}

fn bits<const N: usize>(args: &[&str]) -> Option<[bool; N]> {
    if args.len() != N {
        return None;
    }
    let mut out = [false; N];
    for (bit, s) in out.iter_mut().zip(args) {
        *bit = match *s {
            "0" => false,
            "1" => true,
            _ => return None,
        };
    }
    Some(out)
}
const TRIM: u8 = 12;
pub fn template(ink: bool, color: bool) -> bool {
    ink && !color
}
pub fn ink(low: bool, high: bool, tray: bool, alive: bool) -> bool {
    !low && !high && (!tray || alive)
}
pub fn svg(view: bool, width: bool, height: bool, linux: bool, plated: bool) -> bool {
    (view || width && height) && !(linux && plated)
}
pub fn plate(wide: bool, tall: bool, rounded: bool) -> bool {
    wide && tall && rounded
}
pub fn missing(requested: bool, files: bool, mac: bool, dock: bool) -> bool {
    requested && !files && !(mac && dock)
}
pub fn exit(infra: bool, checked: bool, failed: bool) -> u8 {
    if infra {
        3
    } else {
        u8::from(!checked || failed)
    }
}
pub fn layer(group: bool, layer: bool, image: bool, bezel: bool) -> u8 {
    if group || layer || image {
        1
    } else if bezel {
        2
    } else {
        0
    }
}

fn nibble(byte: u8) -> Option<u8> {
    match byte {
        b'0'..=b'9' => Some(byte - b'0'),
        b'a'..=b'f' => Some(byte - b'a' + 10),
        _ => None,
    }
}
fn plane(text: &str, n: usize) -> Option<Vec<u8>> {
    let bytes = text.strip_prefix('x')?.as_bytes();
    if n.checked_mul(2)? != bytes.len() {
        return None;
    }
    bytes
        .as_chunks::<2>()
        .0
        .iter()
        .map(|p| Some(nibble(p[0])? * 16 + nibble(p[1])?))
        .collect()
}
fn bounds(w: usize, h: usize, alpha: &[u8]) -> (usize, usize) {
    let (mut left, mut right, mut top, mut bottom) = (w, 0, h, 0);
    for (i, &value) in alpha.iter().enumerate() {
        if value <= TRIM {
            continue;
        }
        let (x, y) = (i % w, i / w);
        left = left.min(x);
        right = right.max(x + 1);
        top = top.min(y);
        bottom = bottom.max(y + 1);
    }
    (right.saturating_sub(left), bottom.saturating_sub(top))
}
fn fraction(hits: usize, count: usize) -> f64 {
    if count == 0 {
        1.0
    } else {
        hits as f64 / count as f64
    }
}
fn sample(f: &[&str]) -> Option<String> {
    let [kind, width, height, raw, tail @ ..] = f else {
        return None;
    };
    let (w, h) = (width.parse::<usize>().ok()?, height.parse::<usize>().ok()?);
    let n = w.checked_mul(h)?;
    if *kind == "template" && tail.is_empty() {
        let rgba = plane(raw, n.checked_mul(4)?)?;
        let mut ink = false;
        let mut color = false;
        for p in rgba.as_chunks::<4>().0.iter().filter(|p| p[3] > TRIM) {
            ink = true;
            color |= p[0] != p[1] || p[0] != p[2];
        }
        return Some(template(ink, color).to_string());
    }
    let alpha = plane(raw, n)?;
    let result = match (*kind, tail) {
        ("ink", []) => {
            let (x, y) = bounds(w, h, &alpha);
            x.max(y) as f64 / w.max(h).max(1) as f64
        }
        ("web", []) if (w, h) == (16, 16) => {
            let (x, y) = bounds(w, h, &alpha);
            (x * y) as f64 / 256.0
        }
        ("android", []) if (w, h) == (128, 128) => {
            let (mut outside, mut total) = (0, 0);
            let radius = 66.0 / 108.0 * 64.0;
            for (i, &a) in alpha.iter().enumerate() {
                if a > TRIM {
                    total += 1;
                    let (dx, dy) = ((i % 128) as f64 - 63.5, (i / 128) as f64 - 63.5);
                    outside += usize::from(dx * dx + dy * dy > radius * radius);
                }
            }
            fraction(outside, total)
        }
        ("survival", [reduced]) => {
            let small = plane(reduced, 18 * 18)?;
            let (mut live, mut total) = (0, 0);
            for (i, &a) in alpha.iter().enumerate() {
                if a >= 128 {
                    total += 1;
                    let x = (i % w).checked_mul(18)? / w;
                    let y = (i / w).checked_mul(18)? / h;
                    live += usize::from(small[y * 18 + x] >= 64);
                }
            }
            fraction(live, total)
        }
        ("corners", []) if n > 0 => {
            return Some(
                [0, w - 1, n - w, n - 1]
                    .iter()
                    .all(|&i| alpha[i] <= TRIM)
                    .to_string(),
            )
        }
        _ => return None,
    };
    Some(format!("{result:?}"))
}
pub fn decide(op: &str, f: &[&str]) -> Option<String> {
    Some(match op {
        "asset-family" if f.len() == 1 => format!("{:?}", family(f[0])),
        "asset-pixels" => return sample(f),
        "asset-svg" => {
            let [a, b, c, d, e] = bits(f)?;
            svg(a, b, c, d, e).to_string()
        }
        "asset-missing" | "asset-layer" => {
            let [a, b, c, d] = bits(f)?;
            if op == "asset-layer" {
                layer(a, b, c, d).to_string()
            } else {
                missing(a, b, c, d).to_string()
            }
        }
        "asset-exit" => {
            let [a, b, c] = bits(f)?;
            exit(a, b, c).to_string()
        }
        "asset-plate" if f.len() == 4 => {
            let size = number(f[0])?;
            plate(
                number(f[1])? >= size * 0.9,
                number(f[2])? >= size * 0.9,
                number(f[3])? >= size * 0.08,
            )
            .to_string()
        }
        "asset-ink" if f.len() == 2 => {
            let x = number(f[0])?;
            let tray = f[1] != "none";
            ink(x < 0.72, x > 0.86, tray, tray && number(f[1])? >= 0.6).to_string()
        }
        "asset-scale" if f.len() == 2 => {
            let scale = number(f[1])?;
            let scale = if (0.0..=1.5).contains(&scale) {
                scale
            } else {
                1.0
            };
            (number(f[0])? * scale).min(1.0).to_string()
        }
        "asset-android" if f.len() == 1 => (number(f[0])? <= 0.02).to_string(),
        "asset-web" if f.len() == 1 => (number(f[0])? >= 0.35).to_string(),
        "asset-platforms" if f.is_empty() => {
            r#"["macos","ios","windows","android","harmonyos","linux","web"]"#.into()
        }
        "asset-aliases" if f.is_empty() => {
            r#"{"harmony":"harmonyos","apple":"macos","win":"windows"}"#.into()
        }
        _ => return None,
    })
}
#[test]
fn alpha_thresholds() {
    for (raw, expected) in [
        ("x0000000c", "false"),
        ("x8787870d", "true"),
        ("x010203ff", "false"),
    ] {
        assert_eq!(
            sample(&["template", "1", "1", raw]).as_deref(),
            Some(expected)
        );
    }
    assert_eq!(
        sample(&["ink", "2", "2", "x000c0d00"]).as_deref(),
        Some("0.5")
    );
    assert_eq!(sample(&["ink", "2", "2", "x000c0d"]), None);
    assert_eq!(sample(&["ink", "2", "2", "x000c0dzz"]), None);
    assert_eq!(sample(&["ink", "0", "2", "x"]).as_deref(), Some("0.0"));
}

pub fn route(nested: bool, web: bool, ico: bool, linux: bool, android: bool, harmony: bool) -> u8 {
    if nested {
        0
    } else if web {
        1
    } else if ico {
        2
    } else if linux {
        3
    } else if android {
        4
    } else if harmony {
        5
    } else {
        0
    }
}
pub fn apple(nested: bool, png: bool, ios: bool, tray: bool, dock: bool) -> u8 {
    if !png {
        0
    } else if !nested && ios {
        1
    } else if tray {
        2
    } else if !nested && dock {
        3
    } else {
        0
    }
}
fn family(rel: &str) -> &'static str {
    let full = format!("/{rel}");
    let name = rel.rsplit('/').next().unwrap_or("");
    if matches!(name, "manifest.webmanifest" | "manifest.json") {
        return "manifest";
    }
    if full.ends_with(".icon/icon.json") {
        return "bundle";
    }
    let png = name.ends_with(".png");
    let ico = name.ends_with(".ico");
    let nested = rel.contains(".icon/");
    let web = (png || ico || name.ends_with(".svg"))
        && (matches!(name, "favicon.png" | "favicon.ico" | "favicon.svg")
            || name.starts_with("apple-touch-icon")
            || [
                "/public/icons/",
                "/public/brand/",
                "/static/icons/",
                "/static/brand/",
            ]
            .iter()
            .any(|p| full.contains(p))
            || (!ico
                && [
                    "app/icon",
                    "src/app/icon",
                    "web/app/icon",
                    "web/src/app/icon",
                ]
                .iter()
                .any(|p| rel.starts_with(p)))
            || (full.contains("/web/") && png)
            || ((rel.starts_with("public/") || rel.starts_with("static/"))
                && ["favicon", "icon", "maskable", "pwa", "logo"]
                    .iter()
                    .any(|p| name.contains(p))));
    let android = png
        && name.contains("foreground")
        && ["android", "mipmap", "adaptive"]
            .iter()
            .any(|p| rel.contains(p));
    let harmony = name == "layered_image.json"
        || matches!(
            name,
            "foreground.png" | "background.png" | "app_icon.png" | "app_icon_512.png"
        ) && (rel.contains("harmony") || full.contains("/resources/base/media/"));
    let first = route(
        nested,
        web,
        ico,
        rel.contains("hicolor") && name.ends_with(".svg"),
        android,
        harmony,
    );
    if first != 0 {
        return ["", "web", "windows", "linux", "android", "harmonyos"][first as usize];
    }
    let local = apple(
        nested,
        png,
        full.contains("/ios/") || rel.contains("appiconset"),
        name.contains("tray") || name.contains("menubar"),
        name == "appicon.png" || name.starts_with("dock") || full.contains("/macos/"),
    );
    ["", "ios", "tray", "macos"][local as usize]
}
#[test]
fn discovery() {
    assert_eq!(family("some.icon/assets/ios/a.png"), "");
    assert_eq!(family("some.icon/assets/tray.png"), "tray");
    assert_eq!(family("public/icons/a.ico"), "web");
    assert_eq!(family("test/a.ico"), "windows");
    assert_eq!(family("android/foreground.png"), "android");
    assert_eq!(family("resources/base/media/foreground.png"), "harmonyos");
}
