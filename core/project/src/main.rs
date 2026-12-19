use faber_project::*;
use std::io::{self, BufRead};

fn main() -> Result<(), &'static str> {
    if !std::env::args().skip(1).eq(["--json"]) {
        return Err("expected --json");
    }
    for row in io::stdin().lock().lines() {
        let line = row.map_err(|_| "read error")?;
        let mut fields = line.split_whitespace();
        let mut values = [0u8; 4];
        for n in &mut values {
            *n = fields
                .next()
                .ok_or("short row")?
                .parse()
                .map_err(|_| "invalid integer")?;
        }
        let [p, s, flow, profile] = values;
        if fields.next().is_some() || !(1..=7).contains(&p) || s > 6 || profile > 1 || flow > 1 {
            return Err("invalid row");
        }
        let kind = faber_project_kind_v1(p, s, profile);
        let result = [
            faber_project_posture_v1(p, s) as u16,
            faber_project_foldable_v1(p, s, flow) as u16,
            faber_project_rank_v1(p) as u16,
            kind as u16,
            faber_project_dimension_v1(kind, 0),
            faber_project_dimension_v1(kind, 1),
        ];
        println!("{result:?}");
    }
    Ok(())
}
