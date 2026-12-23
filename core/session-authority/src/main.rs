use faber_session_authority::*;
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
        return Err("use --json with session_lease_host_isolation vector lines on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let mut fields = line.split_whitespace();
        let kind = next_u64(&mut fields)?;
        let out = match kind {
            0 => host_authority_decision(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            1 => next_session_allow_host(next_u64(&mut fields)?, next_u64(&mut fields)?),
            2 => lease_expired(next_u64(&mut fields)?, next_u64(&mut fields)?),
            3 => lease_transition(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            4 => resource_reserve(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            5 => wall_proj_commit_state(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            6 => cas_idempotency_gate(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            7 => cas_commit_verify(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            8 => review_seal_transition(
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
