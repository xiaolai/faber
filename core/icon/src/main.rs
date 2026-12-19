use faber_icon::*;
use std::io::{self, BufRead};
use std::process::ExitCode;

fn decide(row: &str) -> Option<[u64; 20]> {
    let mut fields = row.split_ascii_whitespace();
    let mut input = [0u64; 16];
    for value in &mut input[..if fields.clone().count() == 12 { 12 } else { 16 }] {
        *value = fields.next()?.parse().ok()?;
    }
    let [schema, name, targets, canvas, platform, style, count, selected, dest, before, moving, rank, current, enabled, overridden, code] =
        input;
    if fields.next().is_some()
        || name > 1
        || !(1..=6).contains(&platform)
        || style > 2
        || moving > 1
        || current > 1
        || enabled > 1
        || overridden > 1
        || code > 255
    {
        return None;
    }
    Some([
        faber_icon_issues_v1(schema, name as u8, targets, canvas).into(),
        faber_icon_plate_v1(platform as u8, style as u8).into(),
        faber_icon_rank_v1(count, selected, dest, before, moving as u8, rank),
        document::deletion(count, selected, dest),
        document::publish(name != 0, moving != 0, style != 0).into(),
        studio::refinement(current == 1, enabled == 1, overridden == 1, code as u8) as u64,
        studio::link(
            current == 1,
            enabled == 1,
            overridden == 1,
            moving == 1,
            false,
            false,
            false,
        )
        .scan
        .into(),
        edit::background(count, selected, current == 1, enabled == 1, overridden == 1) as u64,
        publication::install(current != 0, enabled != 0, style, overridden != 0) as u64,
        publication::undo(current != 0, enabled != 0, overridden != 0) as u64,
        publication::slug_byte(code as u8) as u64,
        fixture::faber_icon_authorize_v1(current == 1, enabled == 1, count, overridden == 1) as u64,
        fixture::launch(current == 1, enabled == 1, overridden == 1) as u64,
        fixture::faber_icon_timing_v1(count, selected, code, current == 1, enabled == 1) as u64,
        fixture::faber_icon_safety_v1(current == 1, enabled == 1, overridden == 1) as u64,
        fixture::faber_icon_fresh_v1(count, selected) as u64,
        fixture::faber_icon_spacing_v1(code) as u64,
        icon_manifest::header(schema, current == 1, selected, enabled == 1) as u64,
        icon_manifest::binding(
            current == 1,
            enabled == 1,
            overridden == 1,
            count,
            moving == 1,
        ) as u64,
        icon_manifest::target(current == 1, enabled == 1) as u64,
    ])
}

fn main() -> ExitCode {
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-icon --json expects schema name_present targets canvas platform style count selected destination before moving rank");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Some(
            [issues, plate, position, deletion, publish, refine, scan, background, install, undo, slug, authorize, launch, timing, safety, fresh, spacing, header, binding, target],
        ) = line.ok().and_then(|s| decide(&s))
        else {
            eprintln!("Invalid icon facts");
            return ExitCode::from(2);
        };
        println!("{{\"issues\":{issues},\"plate\":{plate},\"position\":{position},\"deletion\":{deletion},\"publish\":{publish},\"refine\":{refine},\"scan\":{scan},\"background\":{background},\"install\":{install},\"undo\":{undo},\"slug\":{slug},\"authorize\":{authorize},\"launch\":{launch},\"timing\":{timing},\"safety\":{safety},\"fresh\":{fresh},\"spacing\":{spacing},\"header\":{header},\"binding\":{binding},\"target\":{target}}}");
    }
    ExitCode::SUCCESS
}

#[test]
fn validates_ids() {
    assert_eq!(
        decide("1 1 1 4096 3 2 4 1 4 1 1 0"),
        Some([0, 1, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 3, 1, 3, 0, 0, 2, 1, 1])
    );
    assert_eq!(decide("1 1 1 4096 7 2 4 1 4 1 1 0"), None);
}
