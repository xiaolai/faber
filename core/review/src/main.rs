#![forbid(unsafe_code)]
use faber_review_core::{Action, Agent, Holder, Lease, Token};
use std::io::{self, BufRead, Write};
use std::process::ExitCode;

const USAGE: &str = "faber-review-core --json | --plain\nstdin, one row per transition: owner generation expiry op now agent expected_generation digest_matches\nop: 1 claim, 2 renew, 3 release, 4 deliver, 5 observe, 6 reply\noutput: accepted owner generation expiry observed";

fn step(row: &[u8]) -> Option<[u64; 5]> {
    let mut fields = std::str::from_utf8(row).ok()?.split_ascii_whitespace();
    let mut values = [0; 8];
    for value in &mut values {
        let word = fields.next()?;
        if !word.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        *value = word.parse::<u64>().ok()?;
    }
    if fields.next().is_some() {
        return None;
    }
    let [owner, generation, expiry, op, now, agent, expected, matches] = values;
    if matches > 1 || !(1..=6).contains(&op) {
        return None;
    }
    let lease = Lease {
        holder: Agent::new(owner).map(|agent| Holder {
            agent,
            expires_at: expiry,
        }),
        generation,
    };
    let rejected = [0, owner, generation, expiry, 0];
    let action = if op == 5 {
        Action::Observe {
            digest_matches: matches == 1,
        }
    } else {
        let Some(agent) = Agent::new(agent) else {
            return Some(rejected);
        };
        let token = Token {
            agent,
            generation: expected,
        };
        match op {
            1 => Action::Claim(agent),
            2 => Action::Renew(token),
            3 => Action::Release(token),
            4 => Action::Deliver(token),
            _ => Action::Reply(token),
        }
    };
    let Ok(result) = lease.apply(now, action) else {
        return Some(rejected);
    };
    let (next_owner, next_expiry) = result
        .lease
        .holder
        .map_or((0, 0), |h| (h.agent.get(), h.expires_at));
    Some([
        1,
        next_owner,
        result.lease.generation,
        next_expiry,
        result.observed.into(),
    ])
}

fn run(json: bool) -> io::Result<()> {
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    let mut row = Vec::new();
    let mut line = 0_u64;
    loop {
        row.clear();
        // Eight decimal u64 fields require at most 167 bytes with single spaces.
        if std::io::Read::take(&mut input, 257).read_until(b'\n', &mut row)? == 0 {
            return Ok(());
        }
        line += 1;
        let [a, b, c, d, e] = step(&row).filter(|_| row.len() <= 256).ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidData, format!("invalid row {line}"))
        })?;
        if json {
            writeln!(output, "[{a},{b},{c},{d},{e}]")?;
        } else {
            writeln!(output, "{a} {b} {c} {d} {e}")?;
        }
    }
}

fn main() -> ExitCode {
    let mut args = std::env::args_os().skip(1);
    let mode = args.next();
    let mode = mode.as_deref().and_then(|m| m.to_str());
    if args.next().is_some() || !matches!(mode, Some("--json" | "--plain" | "--help")) {
        eprintln!("{USAGE}");
        return ExitCode::from(2);
    }
    if mode == Some("--help") {
        println!("{USAGE}");
        return ExitCode::SUCCESS;
    }
    match run(mode == Some("--json")) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}
