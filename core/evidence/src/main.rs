use faber_evidence::*;
use std::io::{self, BufRead};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    if std::env::args().skip(1).collect::<Vec<_>>() != ["--json"] {
        return Err("use --json with 15 binary evidence flags on stdin".into());
    }
    for line in io::stdin().lock().lines() {
        let line = line?;
        let mut flags = [false; 15];
        let mut words = line.split_whitespace();
        for flag in &mut flags {
            *flag = match words.next() {
                Some("0") => false,
                Some("1") => true,
                _ => return Err("expected 15 binary flags".into()),
            };
        }
        if words.next().is_some() {
            return Err("unexpected extra flag".into());
        }
        let [closed, expired, frozen, allow, writer, identity, unique, visible, enabled, gradable, rules, route, frame, failed, complete] =
            flags;
        let write = faber_design_write_v1(closed, expired, frozen, allow, writer, identity);
        let replay = faber_design_replay_v1(closed, expired, frozen, identity);
        let gate = faber_pin_gate_v1(unique, visible, enabled, gradable, rules, route, frame);
        let verdict = faber_pin_verdict_v1(gate, failed, complete);
        let cell = faber_matrix_cell_v1(
            closed, expired, frozen, allow, writer, identity, failed, complete,
        );
        let summary = faber_matrix_summary_v1(unique, frozen, visible, failed, complete);
        let badge = matrix::display(
            closed, expired, frozen, allow, writer, identity, unique, failed, complete,
        );
        let count = matrix::tally(complete, unique, allow, writer);
        println!(
            "[{write},{replay},{},{verdict},{cell},{summary},{badge},{count}]",
            u8::from(gate)
        );
    }
    Ok(())
}
