//! Real-target Rust replay harness (`ur-replay`) importing Zone-1 crates directly.
//!
//! Usage:
//!   ur-replay [--json]          # reads `<kind> <args...>` lines from stdin
//!   ur-replay --check-traces    # executes all 5 distinguishing traces directly

use review_bench::replay::{dispatch_row, run_distinguishing_traces};
use std::io::{self, BufRead, Write};
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.iter().any(|a| a == "--check-traces") {
        return match run_distinguishing_traces() {
            Ok(traces) => {
                println!(
                    "{{\"ok\":true,\"traces\":[{}]}}",
                    traces
                        .iter()
                        .map(|t| format!("\"{t}\""))
                        .collect::<Vec<_>>()
                        .join(",")
                );
                ExitCode::SUCCESS
            }
            Err(err) => {
                eprintln!("TRACE_FAIL: {err}");
                ExitCode::FAILURE
            }
        };
    }

    let json = args.iter().any(|a| a == "--json");
    let stdin = io::stdin();
    let stdout = io::stdout();
    let mut out = io::BufWriter::new(stdout.lock());
    let mut line_num = 0usize;

    for line_res in stdin.lock().lines() {
        let line = match line_res {
            Ok(l) => l,
            Err(e) => {
                eprintln!("IO error: {e}");
                return ExitCode::FAILURE;
            }
        };
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        line_num += 1;
        let fields: Result<Vec<u64>, _> = trimmed
            .split_ascii_whitespace()
            .map(|tok| tok.parse::<u64>())
            .collect();
        let fields = match fields {
            Ok(f) => f,
            Err(e) => {
                eprintln!("Parse error on line {line_num}: {e}");
                return ExitCode::from(2);
            }
        };
        match dispatch_row(&fields) {
            Ok((kind, val)) => {
                let res = if json {
                    writeln!(out, "[{kind},{val}]")
                } else {
                    writeln!(out, "{kind} {val}")
                };
                if let Err(e) = res {
                    eprintln!("Write error: {e}");
                    return ExitCode::FAILURE;
                }
            }
            Err(err) => {
                eprintln!("Dispatch error on line {line_num}: {err}");
                return ExitCode::from(2);
            }
        }
    }
    if let Err(e) = out.flush() {
        eprintln!("Flush error: {e}");
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}
