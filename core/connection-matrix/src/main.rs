use faber_connection_matrix::*;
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
        return Err("use --json with connection_matrix vector lines on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let mut fields = line.split_whitespace();
        let kind = next_u64(&mut fields)?;
        let out = match kind {
            0 => cm_mode_allowed(next_u64(&mut fields)?, next_u64(&mut fields)?),
            1 => cm_subkind_check(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            2 => cm_probe_required(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            3 => cm_start_route(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            4 => cm_session_route(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            5 => cm_isolation_verdict(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            6 => cm_machine_kind_compatible(next_u64(&mut fields)?, next_u64(&mut fields)?),
            _ => return Err(format!("unknown kind {kind}").into()),
        };
        if fields.next().is_some() {
            return Err("unexpected trailing field".into());
        }
        println!("[{kind},{out}]");
    }
    Ok(())
}
