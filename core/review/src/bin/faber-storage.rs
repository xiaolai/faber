use faber_review_core::services::{advance, invariant, outcome, provenance, schedule};
use faber_review_core::storage::{available, fits, more, watch, Step::*};
use std::io::{self, BufRead};
fn main() -> io::Result<()> {
    for line in io::stdin().lock().lines() {
        let values: Vec<u64> = line?
            .split_whitespace()
            .map(str::parse)
            .collect::<Result<_, _>>()
            .map_err(|_| io::ErrorKind::InvalidData)?;
        let [step, ok, used, bytes, count, queued, cancel, deadline, lease, frozen, valid, writer, current] =
            values[..]
        else {
            return Err(io::ErrorKind::InvalidData.into());
        };
        let dispatch = faber_review_core::services::Gate {
            queued: queued == 1,
            cancel: cancel == 1,
            deadline: deadline == 1,
            lease: lease == 1,
            frozen: frozen == 1,
            valid: valid == 1,
            writer: writer == 1,
            current: current == 1,
        }
        .dispatch();
        let active = watch(step == 1, ok != 0, used == 1);
        let exit = outcome(step);
        let step = match step {
            0 => Begin,
            1 => Apply,
            2 => Commit,
            _ => Failed,
        };
        println!(
            "[{},{},{},{},{},{},{},{},{},{},{},{}]",
            step.next(ok == 1) as u32,
            fits(used, bytes) as u8,
            more(count) as u8,
            available(used, bytes),
            active as u8,
            dispatch as u8,
            faber_review_core::storage::update_gate(
                queued == 1,
                cancel == 1,
                deadline == 1,
                lease == 1,
                u32::from(frozen == 1) + u32::from(valid == 1)
            ),
            advance(used, bytes),
            schedule(queued == 1, cancel == 1, deadline == 1) as u8,
            exit,
            provenance(writer == 1, current == 1, used, bytes, count),
            invariant(lease != 0, frozen != 0, valid != 0, writer != 0) as u8
        );
    }
    Ok(())
}
