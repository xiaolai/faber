//! SVG path numbers, implicit commands, smooth continuations and elliptical arcs.
use super::{Draw, Element};
use std::f64::consts::{FRAC_PI_2, TAU};

pub fn path_arity(c: u8) -> usize {
    match c {
        b'M' | b'L' | b'T' => 2,
        b'H' | b'V' => 1,
        b'Q' | b'S' => 4,
        b'C' => 6,
        b'A' => 7,
        _ => 0,
    }
}
struct Scanner<'a>(&'a [u8]);
impl Scanner<'_> {
    fn eat(&mut self, predicate: impl FnOnce(u8) -> bool) -> bool {
        if self.0.first().is_some_and(|c| predicate(*c)) {
            self.0 = &self.0[1..];
            true
        } else {
            false
        }
    }
    fn skip(&mut self) {
        while self.eat(|c| c.is_ascii_whitespace() || c == b',') {}
    }
    fn number(&mut self) -> Option<f64> {
        self.skip();
        let start = self.0;
        self.eat(|c| c == b'-' || c == b'+');
        while self.eat(|c| c.is_ascii_digit()) {}
        if self.eat(|c| c == b'.') {
            while self.eat(|c| c.is_ascii_digit()) {}
        }
        if self.eat(|c| c == b'e' || c == b'E') {
            self.eat(|c| c == b'-' || c == b'+');
            while self.eat(|c| c.is_ascii_digit()) {}
        }
        std::str::from_utf8(&start[..start.len() - self.0.len()])
            .ok()?
            .parse::<f64>()
            .ok()
            .filter(|n| n.is_finite())
    }
    fn flag(&mut self) -> Option<f64> {
        self.skip();
        if self.eat(|c| c == b'0') {
            Some(0.)
        } else if self.eat(|c| c == b'1') {
            Some(1.)
        } else {
            None
        }
    }
}
pub(super) fn numbers(raw: &str) -> Vec<f64> {
    let mut scan = Scanner(raw.as_bytes());
    std::iter::from_fn(|| scan.number()).collect()
}

type Point = [f64; 2];
fn arc(draw: &mut Draw<'_>, [x, y]: Point, [u, v]: Point, args: &[f64; 7]) {
    let (mut rx, mut ry) = (args[0].abs(), args[1].abs());
    if rx <= 1e-6 || ry <= 1e-6 || (x == u && y == v) {
        draw(6, &[u, v]);
        return;
    }
    let (sn, cs) = args[2].to_radians().sin_cos();
    let (dx, dy) = ((x - u) * 0.5, (y - v) * 0.5);
    let (a, b) = (cs * dx + sn * dy, -sn * dx + cs * dy);
    let k = (a / rx).hypot(b / ry).max(1.);
    rx *= k;
    ry *= k;
    let (large, sweep) = (args[3] == 1., args[4] == 1.);
    let den = (rx * b).powi(2) + (ry * a).powi(2);
    let coef = if large == sweep { -1. } else { 1. }
        * ((((rx * ry).powi(2) - den).max(0.)) / den.max(1e-9)).sqrt();
    let (cx, cy) = (coef * rx * b / ry, -coef * ry * a / rx);
    let center = [
        cs * cx - sn * cy + (x + u) * 0.5,
        sn * cx + cs * cy + (y + v) * 0.5,
    ];
    let point = |p: f64, q: f64| {
        [
            cs * rx * p - sn * ry * q + center[0],
            sn * rx * p + cs * ry * q + center[1],
        ]
    };
    let mut start = ((b - cy) / ry).atan2((a - cx) / rx);
    let mut delta = ((-b - cy) / ry).atan2((-a - cx) / rx) - start;
    if sweep && delta < 0. {
        delta += TAU
    }
    if !sweep && delta > 0. {
        delta -= TAU
    }
    let count = (delta.abs() / FRAC_PI_2).ceil().clamp(1., 4.) as usize;
    let step = delta / count as f64;
    let tangent = 4. / 3. * (step / 4.).tan();
    for _ in 0..count {
        let (s, c) = start.sin_cos();
        start += step;
        let (t, d) = start.sin_cos();
        let [x1, y1] = point(c - tangent * s, s + tangent * c);
        let [x2, y2] = point(d + tangent * t, t - tangent * d);
        let [x3, y3] = point(d, t);
        draw(7, &[x1, y1, x2, y2, x3, y3]);
    }
}

fn path(draw: &mut Draw<'_>, d: &str) -> Option<()> {
    let mut scan = Scanner(d.as_bytes());
    let (mut current, mut start) = ([0., 0.], [0., 0.]);
    let (mut cubic, mut quad): (Option<Point>, Option<Point>) = (None, None);
    let mut command = 0u8;
    loop {
        scan.skip();
        let Some(&c) = scan.0.first() else {
            return Some(());
        };
        if scan.eat(|b| b.is_ascii_alphabetic()) {
            command = c
        }
        let op = command.to_ascii_uppercase();
        let count = path_arity(op);
        if count == 0 && op != b'Z' {
            return None;
        }
        let mut a = [0.; 7];
        for (i, v) in a.iter_mut().enumerate().take(count) {
            *v = if op == b'A' && matches!(i, 3 | 4) {
                scan.flag()?
            } else {
                scan.number()?
            };
        }
        let [x, y] = current;
        let (dx, dy) = if command.is_ascii_lowercase() {
            (x, y)
        } else {
            (0., 0.)
        };
        let p = |i: usize| [a[i] + dx, a[i + 1] + dy];
        let reflect = |[u, v]: Point| [x + x - u, y + y - v];
        let mut next_c = None;
        let mut next_q = None;
        current = match op {
            b'M' => {
                start = p(0);
                draw(5, &start);
                command = if command == b'M' { b'L' } else { b'l' };
                start
            }
            b'L' | b'H' | b'V' => {
                let pt = match op {
                    b'H' => [a[0] + dx, y],
                    b'V' => [x, a[0] + dy],
                    _ => p(0),
                };
                draw(6, &pt);
                pt
            }
            b'S' | b'C' => {
                let [u, v] = if op == b'S' {
                    cubic.map(reflect).unwrap_or(current)
                } else {
                    p(0)
                };
                let [r, s] = p(count - 4);
                next_c = Some([r, s]);
                let [i, j] = p(count - 2);
                draw(7, &[u, v, r, s, i, j]);
                [i, j]
            }
            b'Q' | b'T' => {
                let [u, v] = if op == b'T' {
                    quad.map(reflect).unwrap_or(current)
                } else {
                    p(0)
                };
                next_q = Some([u, v]);
                let [i, j] = p(count - 2);
                draw(8, &[u, v, i, j]);
                [i, j]
            }
            b'A' => {
                arc(draw, current, p(5), &a);
                p(5)
            }
            b'Z' => {
                draw(9, &[]);
                command = 0;
                start
            }
            _ => return None,
        };
        cubic = next_c;
        quad = next_q;
    }
}
pub(super) fn shape(el: &Element<'_>, draw: &mut Draw<'_>) {
    let n = |key| el.length(key).unwrap_or(0.);
    match el.name.as_str() {
        "path" => {
            let _ = path(draw, el.get("d"));
        }
        "rect" => {
            let (w, h) = (n("width"), n("height"));
            if w > 0. && h > 0. {
                let (rx, ry) = (el.length("rx"), el.length("ry"));
                draw(
                    10,
                    &[
                        n("x"),
                        n("y"),
                        w,
                        h,
                        rx.or(ry).unwrap_or(0.).clamp(0., w * 0.5),
                        ry.or(rx).unwrap_or(0.).clamp(0., h * 0.5),
                    ],
                );
            }
        }
        "circle" | "ellipse" => {
            let (rx, ry) = if el.name == "circle" {
                (n("r"), n("r"))
            } else {
                (n("rx"), n("ry"))
            };
            if rx > 0. && ry > 0. {
                draw(11, &[n("cx") - rx, n("cy") - ry, 2. * rx, 2. * ry])
            }
        }
        "line" => {
            draw(5, &[n("x1"), n("y1")]);
            draw(6, &[n("x2"), n("y2")]);
        }
        "polyline" | "polygon" => {
            let points = numbers(el.get("points"));
            if points.len() >= 4 {
                for (i, p) in points.as_chunks::<2>().0.iter().enumerate() {
                    draw(if i == 0 { 5 } else { 6 }, p)
                }
                if el.name == "polygon" {
                    draw(9, &[])
                }
            }
        }
        _ => {}
    }
}

#[test]
fn mixed_path() {
    let mut ops = vec![];
    path(
        &mut |op, v| ops.push((op, v.to_vec())),
        "m1,2 3,4h2v3C1,2 3,4 5,6s1,2 3,4Q1,1 2,2t3,4A10 10 0 0110 12z",
    )
    .unwrap();
    assert_eq!(ops[1].1, [4., 6.]);
    assert_eq!(ops[5].1, [7., 8., 6., 8., 8., 10.]);
    assert_eq!(ops[7].1, [3., 3., 5., 6.]);
    assert_eq!(ops.last().unwrap().0, 9);
    assert!(path(&mut |_, _| {}, "M0 0z 1").is_none());
    assert!(path(&mut |_, _| {}, "M1e+ 0").is_none());
}
