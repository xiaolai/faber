use std::io::{self, BufRead};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::args().skip(1).collect::<Vec<_>>() != ["--json"] {
        return Err(
            "use --json with delta tolerance masked evaluated total allow_sparse on stdin".into(),
        );
    }
    for line in io::stdin().lock().lines() {
        let row = line?
            .split_whitespace()
            .map(str::parse::<u64>)
            .collect::<Result<Vec<_>, _>>()?;
        let [delta, tolerance, masked, n, total, sparse] = row[..] else {
            return Err("expected six integers".into());
        };
        if masked > 1 || sparse > 1 || total == 0 || n > total {
            return Err("invalid row".into());
        }
        let class = faber_visual::classify(delta.try_into()?, tolerance.try_into()?, masked == 1);
        let gate = faber_visual::coverage(n, total, sparse == 1);
        use faber_visual::visual_policy::*;
        println!(
            "[{},{},{},{},{},{},{},{},{},{}]",
            class as u8,
            gate as u8,
            descending(delta, tolerance) as u8,
            accept(masked == 1, sparse == 1) as u8,
            columns(delta as usize, tolerance as usize),
            pairing(delta > 0, tolerance > 0),
            eligible(delta as usize, masked == 1) as u8,
            within(total, n, delta) as u8,
            align_names(delta.cmp(&tolerance)),
            use_relative(masked == 1, sparse == 1) as u8
        );
    }
    Ok(())
}
