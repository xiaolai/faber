use faber_conformance::*;
use std::io::{self, BufRead};
use std::process::ExitCode;

fn decide(row: &str) -> Option<[u8; 5]> {
    let mut fields = row.split_ascii_whitespace();
    let mut flags = [0u8; 11];
    for f in &mut flags {
        *f = fields.next()?.parse().ok()?;
        if *f > 1 {
            return None;
        }
    }
    let count = fields.next()?.parse().ok()?;
    if fields.next().is_some() {
        return None;
    }
    let [measured, rubric, error, muted, skip, available, tool, known, old, toolkit, strict] =
        flags;
    let blocks = faber_audit_blocks_v1(measured, rubric, error, muted);
    let result = faber_audit_result_v1(skip, blocks);
    let freshness = faber_spec_freshness_v1(available, tool, known, old);
    let verdict = faber_desktop_verdict_v1(count, toolkit);
    Some([
        blocks,
        result,
        freshness,
        verdict,
        faber_desktop_exit_v1(verdict, strict),
    ])
}

fn main() -> ExitCode {
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-conformance --json expects measured rubric error muted skip available actool sdk_known below_floor toolkit strict count");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Some([b, r, f, v, e]) = line.ok().and_then(|s| decide(&s)) else {
            eprintln!("Invalid conformance facts");
            return ExitCode::from(2);
        };
        println!(
            "{{\"blocking\":{b},\"audit\":{r},\"freshness\":{f},\"desktop\":{v},\"exit\":{e}}}"
        );
    }
    ExitCode::SUCCESS
}

#[test]
fn validates_flag_domain() {
    assert_eq!(decide("1 0 1 0 0 1 1 1 0 1 1 4"), Some([1, 1, 0, 1, 1]));
    assert_eq!(decide("1 0 1 0 0 1 1 1 0 1 2 4"), None);
    assert_eq!(decide("1 0 1 0 0 1 1 1 0 1 1"), None);
}
