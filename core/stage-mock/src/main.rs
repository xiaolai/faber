use faber_stage_mock::*;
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
        return Err("use --json with stage_mock vector lines on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let mut fields = line.split_whitespace();
        let kind = next_u64(&mut fields)?;
        let out = match kind {
            0 => stage_schema_check(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            1 => stage_node_kind_check(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            2 => stage_variant_resolve(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            3 => stage_generation_fence(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            4 => stage_theme_locale_check(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            5 => stage_export_purity_guard(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            6 => stage_hotswap_gate(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            _ => return Err(format!("unknown kind {kind}").into()),
        };
        if fields.next().is_some() {
            return Err("unexpected trailing field".into());
        }
        println!("[{kind},{out}]");
    }
    Ok(())
}
