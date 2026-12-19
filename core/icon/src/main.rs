use faber_icon::*;
use std::io::{self, BufRead};
use std::process::ExitCode;

fn decide(row: &str) -> Option<[u64; 5]> {
    let mut fields = row.split_ascii_whitespace();
    let mut input = [0u64; 12];
    for value in &mut input {
        *value = fields.next()?.parse().ok()?;
    }
    let [schema, name, targets, canvas, platform, style, count, selected, dest, before, moving, rank] =
        input;
    if fields.next().is_some()
        || name > 1
        || !(1..=6).contains(&platform)
        || style > 2
        || moving > 1
    {
        return None;
    }
    Some([
        faber_icon_issues_v1(schema, name as u8, targets, canvas).into(),
        faber_icon_plate_v1(platform as u8, style as u8).into(),
        faber_icon_rank_v1(count, selected, dest, before, moving as u8, rank),
        document::deletion(count, selected, dest),
        document::publish(name != 0, moving != 0, style != 0).into(),
    ])
}

fn main() -> ExitCode {
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-icon --json expects schema name_present targets canvas platform style count selected destination before moving rank");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Some([issues, plate, position, deletion, publish]) = line.ok().and_then(|s| decide(&s))
        else {
            eprintln!("Invalid icon facts");
            return ExitCode::from(2);
        };
        println!("{{\"issues\":{issues},\"plate\":{plate},\"position\":{position},\"deletion\":{deletion},\"publish\":{publish}}}");
    }
    ExitCode::SUCCESS
}

#[test]
fn validates_ids() {
    assert_eq!(decide("1 1 1 4096 3 2 4 1 4 1 1 0"), Some([0, 1, 3, 4, 0]));
    assert_eq!(decide("1 1 1 4096 7 2 4 1 4 1 1 0"), None);
}
