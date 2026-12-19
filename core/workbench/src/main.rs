use faber_workbench::{faber_compare_admit_v1, faber_posture_broadcast_v1, faber_posture_scope_v1};
use std::io::{self, BufRead};
use std::process::ExitCode;

fn decide(row: &str) -> Option<[u8; 3]> {
    let mut fields = row.split_ascii_whitespace();
    let mut input = [0u64; 8];
    for value in &mut input {
        *value = fields.next()?.parse().ok()?;
    }
    let [count, dup, same, cross, platform, declared, selected, current] = input;
    if fields.next().is_some()
        || dup > 1
        || same > 1
        || cross > 1
        || platform > 2
        || !(1..=6).contains(&selected)
        || current > 6
    {
        return None;
    }
    let scope = faber_posture_scope_v1(platform as u8, declared);
    Some([
        faber_compare_admit_v1(count, dup as u8, same as u8, cross as u8),
        scope,
        faber_posture_broadcast_v1(scope, selected as u8, current as u8),
    ])
}

fn main() -> ExitCode {
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-workbench --json expects count duplicate same_class cross_class platform declared selected current");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Some([admit, scope, broadcast]) = line.ok().and_then(|s| decide(&s)) else {
            eprintln!("Invalid compare target");
            return ExitCode::from(2);
        };
        println!("{{\"admission\":{admit},\"scope\":{scope},\"broadcast\":{broadcast}}}");
    }
    ExitCode::SUCCESS
}

#[test]
fn rejects_invalid_ids() {
    assert_eq!(decide("0 0 1 1 2 6 1 0"), Some([1, 2, 2]));
    assert_eq!(decide("0 0 1 1 3 6 1 0"), None);
    assert_eq!(decide("0 0 1 1 2 6 257 0"), None);
}
