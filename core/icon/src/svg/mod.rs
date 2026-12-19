//! SVG planning from a native XML reader's preorder element stream.
//! XML strings cannot contain NUL. Each record is a tag, attribute count, children
//! count, key/value pairs and child records. Fields are NUL terminated UTF-8.
mod path;
pub use path::path_arity;
use path::{numbers, shape};
use std::collections::HashMap;
use std::ffi::c_void;
type Draw<'a> = dyn FnMut(u8, &[f64]) + 'a;
type Color = [f64; 4];
type Attr<'a> = HashMap<String, &'a str>;

pub fn operation(hidden: bool, group: bool, shape: bool) -> u8 {
    match (hidden, group, shape) {
        (true, ..) => 0,
        (_, true, _) => 1,
        (_, _, true) => 2,
        _ => 0,
    }
}
pub fn paint(enabled: bool, gradient: bool, visible: bool) -> u8 {
    match (enabled, gradient, visible) {
        (false, ..) => 0,
        (_, true, _) => 2,
        (_, _, true) => 1,
        _ => 0,
    }
}
pub fn depth(n: usize) -> bool {
    n <= 128
}

struct Element<'a> {
    name: String,
    attrs: Attr<'a>,
    children: Vec<Self>,
}
impl<'a> Element<'a> {
    fn read(input: &mut impl Iterator<Item = &'a str>, level: usize) -> Option<Self> {
        if !depth(level) {
            return None;
        }
        let name = input.next()?.to_ascii_lowercase();
        let count = input.next()?.parse::<usize>().ok()?;
        let n = input.next()?.parse::<usize>().ok()?;
        let mut attrs = HashMap::new();
        for _ in 0..count {
            attrs.insert(input.next()?.to_owned(), input.next()?);
        }
        if let Some(raw) = attrs.get("style").copied() {
            for (key, val) in raw.split(';').filter_map(|s| s.split_once(':')) {
                if !val.trim().is_empty() {
                    attrs.insert(key.trim().to_ascii_lowercase(), val.trim());
                }
            }
        }
        let mut children = Vec::new();
        for _ in 0..n {
            children.push(Self::read(input, level + 1)?)
        }
        Some(Self {
            name,
            attrs,
            children,
        })
    }
    fn get(&self, key: &str) -> &'a str {
        self.attrs.get(key).copied().unwrap_or("").trim()
    }
    fn length(&self, key: &str) -> Option<f64> {
        number(self.get(key))
    }
    fn coord(&self, key: &str, fallback: f64, user: bool) -> f64 {
        let raw = self.get(key);
        if let Some(p) = raw.strip_suffix('%').and_then(number) {
            p / 100. * if user { 1024. } else { 1. }
        } else {
            number(raw).unwrap_or(fallback)
        }
    }
    fn defs(&'a self, defs: &mut HashMap<&'a str, &'a Self>) {
        match self.name.as_str() {
            "svg" | "defs" | "g" => {
                for el in &self.children {
                    el.defs(defs)
                }
            }
            "lineargradient" | "radialgradient" | "clippath" if !self.get("id").is_empty() => {
                defs.insert(self.get("id"), self);
            }
            _ => {}
        }
    }
    fn inherited(&self, parent: &Attr<'a>) -> Attr<'a> {
        let mut style = parent.clone();
        for key in [
            "fill",
            "stroke",
            "fill-opacity",
            "stroke-opacity",
            "stroke-width",
            "stroke-linecap",
            "stroke-linejoin",
            "stroke-miterlimit",
            "fill-rule",
            "stroke-dasharray",
            "stroke-dashoffset",
        ] {
            if let Some(s) = self.attrs.get(key) {
                style.insert(key.to_owned(), s);
            }
        }
        style
    }
}
fn number(raw: &str) -> Option<f64> {
    raw.trim()
        .trim_end_matches("px")
        .trim_end_matches("pt")
        .parse::<f64>()
        .ok()
        .filter(|x| x.is_finite())
}
fn reference(raw: &str) -> Option<&str> {
    let r = raw.trim();
    if !r.get(..4)?.eq_ignore_ascii_case("url(") {
        return None;
    }
    r[4..]
        .strip_suffix(')')?
        .trim_matches([' ', '\'', '"'])
        .strip_prefix('#')
}
fn color(raw: &str) -> Option<Color> {
    let s = raw.trim().to_ascii_lowercase();
    match s.as_str() {
        "none" | "transparent" => Some([0.; 4]),
        "black" => Some([0., 0., 0., 1.]),
        "white" => Some([1.; 4]),
        _ if s.starts_with('#') => {
            let n = u32::from_str_radix(&s[1..], 16).ok()?;
            let byte = |k: u32| ((n >> k) & 255) as f64 / 255.;
            let nibble = |k: u32| ((n >> k) & 15) as f64 / 15.;
            match s.len() {
                4 => Some([nibble(8), nibble(4), nibble(0), 1.]),
                7 => Some([byte(16), byte(8), byte(0), 1.]),
                9 => Some([byte(24), byte(16), byte(8), byte(0)]),
                _ => None,
            }
        }
        _ if s.starts_with("rgb(") || s.starts_with("rgba(") => {
            let a = numbers(s.split_once('(')?.1.strip_suffix(')')?);
            if a.len() < 3 {
                return None;
            }
            let channel = |v: f64| if v > 1. { v / 255. } else { v };
            Some([
                channel(a[0]),
                channel(a[1]),
                channel(a[2]),
                a.get(3).copied().unwrap_or(1.).clamp(0., 1.),
            ])
        }
        _ => None,
    }
}
fn transforms(raw: &str, draw: &mut Draw<'_>) {
    for item in raw.split(')') {
        let Some((key, args)) = item.split_once('(') else {
            continue;
        };
        let a = numbers(args);
        let value = |i: usize, fallback| a.get(i).copied().unwrap_or(fallback);
        let matrix = match key
            .trim_matches(|c: char| c == ',' || c.is_whitespace())
            .to_ascii_lowercase()
            .as_str()
        {
            "translate" => [1., 0., 0., 1., value(0, 0.), value(1, 0.)],
            "scale" => [value(0, 1.), 0., 0., value(1, value(0, 1.)), 0., 0.],
            "rotate" => {
                let (s, c) = value(0, 0.).to_radians().sin_cos();
                let (x, y) = if a.len() >= 3 { (a[1], a[2]) } else { (0., 0.) };
                [c, s, -s, c, x - x * c + y * s, y - x * s - y * c]
            }
            "matrix" if a.len() >= 6 => [a[0], a[1], a[2], a[3], a[4], a[5]],
            _ => continue,
        };
        draw(3, &matrix);
    }
}
fn gradient(el: &Element<'_>, opacity: f64, draw: &mut Draw<'_>) {
    let mut stops: Vec<_> = el
        .children
        .iter()
        .filter(|s| s.name == "stop")
        .filter_map(|s| {
            let mut c = color(s.attrs.get("stop-color").copied().unwrap_or("black"))?;
            c[3] *= s.length("stop-opacity").unwrap_or(1.).clamp(0., 1.);
            Some((s.coord("offset", 0., false).clamp(0., 1.), c))
        })
        .collect();
    if stops.is_empty() {
        return;
    }
    stops.sort_by(|a, b| a.0.total_cmp(&b.0));
    for (v, [r, g, b, a]) in stops {
        draw(17, &[v, r, g, b, a]);
    }
    let user = el.get("gradientUnits") == "userSpaceOnUse";
    let edge = if user { 1024. } else { 1. };
    let coord = |key, scale| el.coord(key, edge * scale, user);
    let user = user as u8 as f64;
    if el.name == "lineargradient" {
        draw(
            18,
            &[
                0.,
                user,
                opacity,
                coord("x1", 0.),
                coord("y1", 0.),
                coord("x2", 1.),
                coord("y2", 0.),
            ],
        );
    } else {
        draw(
            18,
            &[
                1.,
                user,
                opacity,
                coord("cx", 0.5),
                coord("cy", 0.5),
                coord("r", 0.5),
                0.,
            ],
        );
    }
}
type Defs<'a> = HashMap<&'a str, &'a Element<'a>>;
fn brush(style: &Attr<'_>, defs: &Defs<'_>, stroke: bool, draw: &mut Draw<'_>) {
    let attr = |key: &str| style.get(key).copied().unwrap_or("").trim();
    let width = number(attr("stroke-width")).unwrap_or(1.).max(0.);
    let raw = if stroke {
        attr("stroke")
    } else {
        style.get("fill").copied().unwrap_or("black")
    };
    let opacity = number(attr(if stroke {
        "stroke-opacity"
    } else {
        "fill-opacity"
    }))
    .unwrap_or(1.)
    .clamp(0., 1.);
    let grad = reference(raw)
        .and_then(|id| defs.get(id))
        .filter(|el| el.name != "clippath");
    let [r, g, b, a] = color(raw).unwrap_or_default();
    let mode = paint(!stroke || width > 0., grad.is_some(), a * opacity > 0.001);
    if mode == 0 {
        return;
    }
    let cap = match attr("stroke-linecap").to_ascii_lowercase().as_str() {
        "round" => 1.,
        "square" => 2.,
        _ => 0.,
    };
    let join = match attr("stroke-linejoin").to_ascii_lowercase().as_str() {
        "round" => 1.,
        "bevel" => 2.,
        _ => 0.,
    };
    let miter = number(attr("stroke-miterlimit"))
        .filter(|n| *n > 0.)
        .unwrap_or(4.);
    let even = attr("fill-rule").eq_ignore_ascii_case("evenodd");
    let mut settings = vec![
        stroke as u8 as f64,
        even as u8 as f64,
        width,
        cap,
        join,
        miter,
        number(attr("stroke-dashoffset")).unwrap_or(0.),
    ];
    if stroke {
        settings.extend(
            numbers(attr("stroke-dasharray"))
                .into_iter()
                .filter(|n| *n >= 0.),
        );
    }
    draw(15, &settings);
    if let Some(el) = grad {
        gradient(el, opacity, draw)
    } else {
        draw(16, &[r, g, b, a * opacity]);
    }
}
fn render(el: &Element<'_>, parent: &Attr<'_>, defs: &Defs<'_>, draw: &mut Draw<'_>) {
    let tag = el.name.as_str();
    let mode = operation(
        el.get("display").eq_ignore_ascii_case("none"),
        matches!(tag, "svg" | "g"),
        matches!(
            tag,
            "path" | "rect" | "ellipse" | "line" | "circle" | "polygon" | "polyline"
        ),
    );
    if mode == 0 {
        return;
    }
    let style = el.inherited(parent);
    draw(1, &[]);
    transforms(el.get("transform"), draw);
    if let Some(clip) = reference(el.get("clip-path"))
        .and_then(|id| defs.get(id))
        .filter(|e| e.name == "clippath")
    {
        draw(4, &[]);
        for child in &clip.children {
            shape(child, draw)
        }
        draw(12, &[]);
    }
    let opacity = el.length("opacity").unwrap_or(1.).clamp(0., 1.);
    if opacity < 0.999 {
        draw(13, &[opacity])
    }
    if mode == 1 {
        for child in &el.children {
            render(child, &style, defs, draw)
        }
    } else {
        draw(4, &[]);
        shape(el, draw);
        brush(&style, defs, false, draw);
        brush(&style, defs, true, draw);
    }
    if opacity < 0.999 {
        draw(14, &[])
    }
    draw(2, &[]);
}
fn plan(raw: &str, size: usize, draw: &mut Draw<'_>) -> Option<()> {
    let mut records = raw.split_terminator('\0');
    let root = Element::read(&mut records, 0)?;
    if root.name != "svg" || records.next().is_some() {
        return None;
    }
    let view = numbers(root.get("viewBox"));
    let [x, y, w, h] = match view.as_slice() {
        [x, y, w, h] if *w > 0. && *h > 0. => [*x, *y, *w, *h],
        _ => [
            0.,
            0.,
            root.length("width").unwrap_or(1024.).max(1.),
            root.length("height").unwrap_or(1024.).max(1.),
        ],
    };
    let side = size as f64;
    let scale = (side / w).min(side / h);
    let matrix = [
        scale,
        0.,
        0.,
        -scale,
        (side - w * scale) * 0.5 - x * scale,
        (side + h * scale) * 0.5 + y * scale,
    ];
    if !matrix.iter().all(|v| v.is_finite()) {
        return None;
    }
    draw(3, &matrix);
    let mut defs = HashMap::new();
    root.defs(&mut defs);
    let style = root.inherited(&HashMap::new());
    for child in &root.children {
        render(child, &style, &defs, draw)
    }
    Some(())
}

/// # Safety
/// Input contains len readable bytes. emit is synchronous and borrows each argument
/// array only until return. The host owns its context for the entire call.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_svg_v1(
    data: *const u8,
    len: usize,
    size: usize,
    ctx: *mut c_void,
    emit: extern "C" fn(*mut c_void, u8, *const f64, usize),
) -> bool {
    if data.is_null()
        || len == 0
        || len > isize::MAX as usize
        || size == 0
        || size > crate::MAX_CANVAS as usize
    {
        return false;
    }
    let Ok(raw) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(data, len) }) else {
        return false;
    };
    let mut valid = true;
    let ok = plan(raw, size, &mut |op, args| {
        if !args.iter().all(|v| v.is_finite()) {
            valid = false;
            return;
        }
        emit(ctx, op, args.as_ptr(), args.len())
    })
    .is_some();
    valid && ok
}
#[test]
fn svg_records() {
    let records = [
        "svg",
        "1",
        "1",
        "viewBox",
        "0 0 100 50",
        "g",
        "1",
        "1",
        "style",
        "fill:#ff0000;opacity:0.5",
        "path",
        "1",
        "0",
        "d",
        "M10 10L40 20Z",
    ]
    .join("\0");
    let mut ops = vec![];
    plan(&records, 200, &mut |op, args| ops.push((op, args.to_vec()))).unwrap();
    assert_eq!(ops[0].1, [2., 0., 0., -2., 0., 150.]);
    assert!(ops.contains(&(16, vec![1., 0., 0., 1.])));
    assert!(ops.contains(&(13, vec![0.5])));
    assert!(plan("svg\u{0}1", 128, &mut |_, _| {}).is_none());
}
