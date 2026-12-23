use faber_behavior_parity::*;
use std::io::{self, BufRead};

fn next_u64<'a>(
    fields: &mut impl Iterator<Item = &'a str>,
) -> Result<u64, Box<dyn std::error::Error>> {
    fields
        .next()
        .ok_or("missing field")?
        .parse::<u64>()
        .map_err(Into::into)
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::args().skip(1).collect::<Vec<_>>() != ["--json"] {
        return Err("use --json with capability_coverage_algebra vector lines on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let mut fields = line.split_whitespace();
        let kind = next_u64(&mut fields)?;
        let out = match kind {
            0 => classify_cell(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            1 => partition_valid(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            2 => strict_parity_pass(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            3 => release_admissible(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            4 => degradation_ratchet(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            5 => xpl003_ledger_check(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            6 => cell_delta_route(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            7 => directional_parity_check(next_u64(&mut fields)?, next_u64(&mut fields)?),
            _ => return Err(format!("unknown kind {kind}").into()),
        };
        if fields.next().is_some() {
            return Err("unexpected trailing field".into());
        }
        println!("[{kind},{out}]");
    }
    Ok(())
}
