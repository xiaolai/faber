use faber_policy::faber_optical_warnings_v1;
use std::io::{self, BufRead};
use std::process::ExitCode;

fn evaluate(row: &str) -> Option<u8> {
    let mut fields = row.split_ascii_whitespace();
    let mut values = [0.; 6];
    for (i, v) in values.iter_mut().enumerate() {
        *v = fields.next()?.parse::<f64>().ok()?;
        if !(if i < 4 {
            (0.0..=1.0).contains(v)
        } else {
            *v == 0. || (1.0..=21.0).contains(v)
        }) {
            return None;
        }
    }
    let [a, b, c, d, e, f] = values;
    fields
        .next()
        .is_none()
        .then(|| faber_optical_warnings_v1(a, b, c, d, e, f))
}

fn update_matrix() -> ExitCode {
    use faber_policy::update::*;
    for line in io::stdin().lock().lines() {
        let Ok(row) = line else {
            return ExitCode::from(2);
        };
        let mut values = row.split_ascii_whitespace().map(|v| match v {
            "1" => Some(true),
            "0" => Some(false),
            _ => None,
        });
        let [Some(a), Some(b), Some(c), Some(d), Some(e), Some(f)] =
            std::array::from_fn(|_| values.next().flatten())
        else {
            return ExitCode::from(2);
        };
        if values.next().is_some() {
            return ExitCode::from(2);
        }
        let decisions = [
            u8::from(faber_update_newer_v1(a, b, c, d, e, f)),
            rank(a, b, c, d, e, f),
            faber_update_feed_v1(a, b, c, d),
            faber_update_start_v1(a, b, c, d),
            response(a, b, c, d),
            faber_update_staged_v1(a, b, c, d, e, f),
            u8::from(faber_update_busy_v1(a, b, c)),
            faber_update_archive_v1(a, b, c),
        ];
        println!("{decisions:?}");
    }
    ExitCode::SUCCESS
}

fn main() -> ExitCode {
    if std::env::args().skip(1).eq(["--update-matrix", "--json"]) {
        return update_matrix();
    }
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-policy --json expects rows of coverage survival android pwa light dark");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Some(bits) = line.ok().and_then(|s| evaluate(&s)) else {
            eprintln!("Invalid optical measurements");
            return ExitCode::from(2);
        };
        println!("{{\"warnings\":{bits}}}");
    }
    ExitCode::SUCCESS
}

#[test]
fn validates_input() {
    assert_eq!(evaluate("0.35 1 0.03 0 0 1.1"), Some(36));
    for bad in [
        "0 0 0",
        "1 1 1 1 NaN 2",
        "0 1 1 1 0.2 3",
        "1 2 0 1 0 0",
        "0 0 0 0 0 0 0",
    ] {
        assert_eq!(evaluate(bad), None);
    }
}
