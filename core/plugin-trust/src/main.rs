use faber_plugin_trust::*;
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
        return Err("use --json with extension_admission_abi vector lines on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let mut fields = line.split_whitespace();
        let kind = next_u64(&mut fields)?;
        let out = match kind {
            0 => extension_bundle_trust(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            1 => extension_sandbox_allow(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            2 => extension_invoke_allow(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            3 => worker_pool_evict(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            4 => request_terminal_transition(
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
                next_u64(&mut fields)?,
            ),
            5 => host_response_commit(next_u64(&mut fields)?),
            6 => sandbox_monotonic(next_u64(&mut fields)?, next_u64(&mut fields)?),
            _ => return Err(format!("unknown kind {kind}").into()),
        };
        if fields.next().is_some() {
            return Err("unexpected trailing field".into());
        }
        println!("[{kind},{out}]");
    }
    Ok(())
}
