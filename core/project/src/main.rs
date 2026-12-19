use faber_project::*;
use std::io::{self, BufRead};

fn main() -> Result<(), &'static str> {
    if !std::env::args().skip(1).eq(["--json"]) {
        return Err("expected --json");
    }
    for row in io::stdin().lock().lines() {
        let line = row.map_err(|_| "read error")?;
        let mut fields = line.split_whitespace();
        let width = fields.clone().count();
        let legacy = width == 4;
        let extended = width == 8 && line.ends_with(" probe");
        let mut values = [0u8; 7];
        for n in &mut values[..if legacy { 4 } else { 7 }] {
            *n = fields
                .next()
                .ok_or("short row")?
                .parse()
                .map_err(|_| "invalid integer")?;
        }
        let [p, s, flow, profile, op, pt, payload] = values;
        if (fields.next().is_some() && !extended)
            || !(1..=7).contains(&p)
            || s > 6
            || profile > 1
            || flow > 1
            || pt > 1
            || payload > 1
        {
            return Err("invalid row");
        }
        let kind = faber_project_kind_v1(p, s, profile);
        use project_document::*;
        let (a, b, c, d) = (flow == 1, profile == 1, pt == 1, payload == 1);
        let result = [
            faber_project_posture_v1(p, s) as u16,
            faber_project_foldable_v1(p, s, flow) as u16,
            faber_project_rank_v1(p) as u16,
            kind as u16,
            faber_project_dimension_v1(kind, 0),
            faber_project_dimension_v1(kind, 1),
            manifest::eligible(op, flow == 1, pt == 1, profile == 1, payload == 1) as u16,
            discovery::priority(op, s) as u16,
            discovery::faber_project_recipe_v1(flow == 1, profile == 1, pt == 1, payload == 1)
                as u16,
            era::faber_era_attention_v1(flow == 1, profile == 1, pt == 1, payload == 1) as u16,
            faber_project_desktop_v1(a, b, c, d) as u16,
            faber_project_command_v1(a, b, c, d) as u16,
            faber_project_location_v1(a, b, c) as u16,
            faber_project_publish_v1(a, b, c) as u16,
            faber_project_pairs_v1(a, b, c, d) as u16,
            window(a, b, c) as u16,
            faber_project_scope_v1(a, b, c, d) as u16,
            faber_project_manifest_v1(a, b, c) as u16,
            faber_project_selection_v1(a, b, c, d) as u16,
            faber_project_editable_v1(a, b, c) as u16,
        ];
        println!(
            "{:?}",
            &result[..if legacy {
                6
            } else if extended {
                result.len()
            } else {
                7
            }]
        );
    }
    Ok(())
}
