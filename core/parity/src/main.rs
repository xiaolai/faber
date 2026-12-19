use faber_parity::*;
use std::io::{self, BufRead};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::args().skip(1).collect::<Vec<_>>() != ["--json"] {
        return Err("use --json with history prior_clipped clipped missing control same_tag metric delta_bits on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let row = line?
            .split_whitespace()
            .map(str::parse::<u64>)
            .collect::<Result<Vec<_>, _>>()?;
        let [history, prior, clipped, missing, control, same, metric, bits] = row[..] else {
            return Err("expected eight integers".into());
        };
        let delta = f64::from_bits(bits);
        if row[..6].iter().any(|&flag| flag > 1) || delta.is_sign_negative() || delta.is_nan() {
            return Err("invalid flag or unsigned delta".into());
        }
        let decision = faber_parity_hint_v1(
            history == 1,
            prior == 1,
            clipped == 1,
            missing == 1,
            control == 1,
            same == 1,
        );
        let result = match metric {
            0 => faber_parity_geometry_v1(delta),
            1 => faber_parity_style_v1(delta),
            2 => faber_parity_scroll_v1(delta),
            _ => return Err("invalid metric".into()),
        };
        println!("[{decision},{}]", result as u8);
    }
    Ok(())
}
