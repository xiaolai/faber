use faber_review_core::storage::{available, fits, more, watch, Step::*};
use std::io::{self, BufRead};
fn main() -> io::Result<()> {
    for line in io::stdin().lock().lines() {
        let values: Vec<u64> = line?
            .split_whitespace()
            .map(str::parse)
            .collect::<Result<_, _>>()
            .map_err(|_| io::ErrorKind::InvalidData)?;
        let [step, ok, used, bytes, count] = values[..] else {
            return Err(io::ErrorKind::InvalidData.into());
        };
        let active = watch(step == 1, ok != 0, used == 1);
        let step = match step {
            0 => Begin,
            1 => Apply,
            2 => Commit,
            _ => Failed,
        };
        println!(
            "[{},{},{},{},{}]",
            step.next(ok == 1) as u32,
            fits(used, bytes) as u8,
            more(count) as u8,
            available(used, bytes),
            active as u8
        );
    }
    Ok(())
}
