//! CLI for generating seeded torture corpora (`--gen-corpus <seed> --out <dir> [--mode smoke|full]`).

use review_bench::corpus::{generate_corpus, CorpusMode};
use std::path::PathBuf;
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut seed: Option<u64> = None;
    let mut out_dir: Option<PathBuf> = None;
    let mut mode = CorpusMode::Smoke;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--gen-corpus" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("missing seed after --gen-corpus");
                    return ExitCode::from(2);
                }
                seed = match args[i].parse::<u64>() {
                    Ok(v) => Some(v),
                    Err(e) => {
                        eprintln!("invalid seed: {e}");
                        return ExitCode::from(2);
                    }
                };
            }
            "--out" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("missing dir after --out");
                    return ExitCode::from(2);
                }
                out_dir = Some(PathBuf::from(&args[i]));
            }
            "--mode" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("missing mode after --mode");
                    return ExitCode::from(2);
                }
                mode = match args[i].as_str() {
                    "smoke" => CorpusMode::Smoke,
                    "full" => CorpusMode::Full,
                    other => {
                        eprintln!("invalid mode: {other} (expected smoke|full)");
                        return ExitCode::from(2);
                    }
                };
            }
            "--help" | "-h" => {
                println!("review-bench --gen-corpus <u64-seed> --out <dir> [--mode smoke|full]");
                return ExitCode::SUCCESS;
            }
            other => {
                eprintln!("unknown argument: {other}");
                return ExitCode::from(2);
            }
        }
        i += 1;
    }

    let (Some(seed), Some(out_dir)) = (seed, out_dir) else {
        eprintln!("usage: review-bench --gen-corpus <u64-seed> --out <dir> [--mode smoke|full]");
        return ExitCode::from(2);
    };

    match generate_corpus(seed, &out_dir, mode) {
        Ok(manifest) => {
            println!(
                "{{\"ok\":true,\"seed\":{},\"mode\":\"{}\",\"files\":{}}}",
                manifest.seed,
                manifest.mode,
                manifest.files.len()
            );
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("corpus generation failed: {e}");
            ExitCode::FAILURE
        }
    }
}
