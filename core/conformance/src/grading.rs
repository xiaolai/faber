//! Shared grading primitives used by the evidence adapters.
pub fn combine(infra: bool, fail: bool, review: bool, pass: bool, gap: bool) -> u8 {
    if infra || (gap && (fail || review || pass)) {
        4
    } else if fail {
        3
    } else if review {
        2
    } else {
        u8::from(pass)
    }
}
pub fn baseline(present: bool, same: bool, pass: bool, review: bool) -> u8 {
    if !present {
        0
    } else if !same {
        1
    } else if pass {
        2
    } else if review {
        3
    } else {
        4
    }
}
pub fn clip(x: bool, y: bool, sx: bool, sy: bool) -> bool {
    (x && !sx) || (y && !sy)
}
pub fn contrast(measured: bool, fail: bool) -> u8 {
    if !measured {
        0
    } else if fail {
        2
    } else {
        1
    }
}
pub fn obstacle(
    unstable: bool,
    linux: bool,
    missing: bool,
    invalid: bool,
    offline: bool,
    blocked: bool,
) -> u8 {
    if unstable {
        1
    } else if linux && missing {
        2
    } else if linux && invalid {
        3
    } else if offline {
        4
    } else if blocked {
        5
    } else {
        0
    }
}

pub(crate) fn luminance([r, g, b]: [f64; 3]) -> f64 {
    let linear = |v: f64| {
        if v <= 0.04045 {
            v / 12.92
        } else {
            ((v + 0.055) / 1.055).powf(2.4)
        }
    };
    0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
}
pub(crate) fn apca(fg: [f64; 3], bg: [f64; 3]) -> f64 {
    let luma = |[r, g, b]: [f64; 3]| {
        let y = 0.2126729 * r.powf(2.4) + 0.7151522 * g.powf(2.4) + 0.0721750 * b.powf(2.4);
        if y < 0.022 {
            y + (0.022 - y).powf(1.414)
        } else {
            y
        }
    };
    let (t, b) = (luma(fg), luma(bg));
    if (t - b).abs() < 0.0005 {
        return 0.0;
    }
    if b > t {
        let v = (b.powf(0.56) - t.powf(0.57)) * 1.14;
        if v < 0.1 {
            0.0
        } else {
            (v - 0.027) * 100.
        }
    } else {
        let v = (b.powf(0.65) - t.powf(0.62)) * 1.14;
        if v > -0.1 {
            0.0
        } else {
            (v + 0.027) * 100.
        }
    }
}

pub(crate) fn rgb(fields: &[&str]) -> Option<[f64; 3]> {
    let mut c = [0.; 3];
    for (i, v) in c.iter_mut().enumerate() {
        *v = (number(fields.get(i)?)? / 255.).clamp(0., 1.);
    }
    Some(c)
}
pub(crate) fn number(text: &str) -> Option<f64> {
    text.parse::<f64>().ok().filter(|x| x.is_finite())
}

pub(crate) fn bits<const N: usize>(args: &[&str]) -> Option<[bool; N]> {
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

pub fn request(line: &str) -> Option<String> {
    let mut fields = line.split_ascii_whitespace();
    let op = fields.next()?;
    let f: Vec<_> = fields.collect();
    Some(match op {
        "combine" => {
            let [a, b, c, d, e] = bits(&f)?;
            combine(a, b, c, d, e).to_string()
        }
        "obstacle" => {
            let [a, b, c, d, e, g] = bits(&f)?;
            obstacle(a, b, c, d, e, g).to_string()
        }
        "contrast" => {
            let [a, b] = bits(&f)?;
            contrast(a, b).to_string()
        }
        "baseline" => {
            let [a, b] = bits(&f)?;
            baseline(a, b, false, false).to_string()
        }
        "distance" if f.len() == 3 => {
            let d = f[0].parse::<i64>().ok()?;
            baseline(true, true, d <= f[1].parse().ok()?, d <= f[2].parse().ok()?).to_string()
        }
        "dhash" if !f.is_empty() => {
            let n = f[0].parse::<usize>().ok()?;
            if n.checked_mul(n.checked_add(1)?)? != f.len() - 1 {
                return None;
            }
            let mut out = String::from("\"0");
            for row in f[1..].chunks(n + 1) {
                for pair in row.windows(2) {
                    out.push(
                        if pair[0].parse::<u8>().ok()? > pair[1].parse::<u8>().ok()? {
                            '1'
                        } else {
                            '0'
                        },
                    );
                }
            }
            out.push('"');
            out
        }
        "hamming" if f.len() == 2 && f[0].len() == f[1].len() => f[0]
            .bytes()
            .zip(f[1].bytes())
            .map(|(a, b)| Some((hex(a)? ^ hex(b)?).count_ones()))
            .sum::<Option<u32>>()?
            .to_string(),
        "luminance" if f.len() == 3 => luminance(rgb(&f)?).to_string(),
        "colors" if f.len() == 6 => {
            let (fg, bg) = (rgb(&f)?, rgb(&f[3..])?);
            let (a, b) = (luminance(fg), luminance(bg));
            format!(
                "[{},{}]",
                (a.max(b) + 0.05) / (a.min(b) + 0.05),
                apca(fg, bg)
            )
        }
        "clip" | "overlap" if f.len() == 11 => {
            let mut v = [0.; 9];
            for (i, value) in v.iter_mut().enumerate() {
                *value = number(f[i])?;
            }
            let [x, y, right, bottom, bx, by, br, bb, e] = v;
            let [sx, sy] = bits(&f[9..])?;
            if op == "clip" {
                clip(
                    x < bx - e || right > br + e,
                    y < by - e || bottom > bb + e,
                    sx,
                    sy,
                )
            } else {
                right.min(br) - x.max(bx) > e && bottom.min(bb) - y.max(by) > e
            }
            .to_string()
        }
        _ => {
            return crate::rules::decide(op, &f)
                .or_else(|| crate::catalog::decide(op, &f))
                .or_else(|| crate::registry::decide(op, &f))
                .or_else(|| crate::guidelines::decide(op, &f))
                .or_else(|| crate::evidence::decide(op, &f))
                .or_else(|| crate::controls::decide(op, &f))
                .or_else(|| crate::capture::decide(op, &f))
                .or_else(|| crate::measure::decide(op, &f))
                .or_else(|| crate::visual_conformance::decide(op, &f))
                .or_else(|| crate::provenance::decide(op, &f))
                .or_else(|| crate::desktop_analyzer::decide(op, &f))
                .or_else(|| crate::audit_workflow::decide(op, &f))
                .or_else(|| crate::audit_scope::decide(op, &f))
                .or_else(|| crate::audit_baseline::decide(op, &f))
                .or_else(|| crate::render_checks::decide(op, &f))
                .or_else(|| crate::source_checks::decide(op, &f))
                .or_else(|| crate::icon_audit::decide(op, &f))
                .or_else(|| crate::probe::decide(op, &f))
                .or_else(|| crate::audit_runner::decide(op, &f))
                .or_else(|| crate::native_geometry::decide(op, &f))
        }
    })
}
pub(crate) fn hex(ch: u8) -> Option<u32> {
    char::from(ch).to_digit(16)
}

#[test]
fn numeric_boundaries() {
    assert_eq!(request("dhash 2 1 2 3 5 4 3").as_deref(), Some("\"00011\""));
    assert_eq!(request("hamming ff 00").as_deref(), Some("8"));
    assert_eq!(request("hamming xx 00"), None);
    assert_eq!(request("luminance 255 255 255").as_deref(), Some("1"));
    assert_eq!(request("luminance NaN 0 0"), None);
    assert_eq!(request("distance 6 6 12").as_deref(), Some("2"));
    assert_eq!(request("distance 12 6 12").as_deref(), Some("3"));
    assert_eq!(request("distance 13 6 12").as_deref(), Some("4"));
}
