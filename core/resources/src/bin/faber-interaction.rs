use faber_resources::interaction::*;
use std::io::{self, BufRead};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if args.len() != 2 || args[0] != "--json" {
        return Err("expected --json MODEL".into());
    }
    for line in io::stdin().lock().lines() {
        let row: Vec<u64> = line?
            .split_whitespace()
            .map(str::parse)
            .collect::<Result<_, _>>()?;
        let fields = row.as_slice();
        let result = match args[1].as_str() {
            "control_lease" => lease(fields.try_into()?).to_vec(),
            "action_route" => route(fields.try_into()?).to_vec(),
            "escalation_router" => escalate(fields.try_into()?).to_vec(),
            "observation_fence" => fence(fields.try_into()?).to_vec(),
            "ui_projection" => projection(fields.try_into()?).to_vec(),
            _ => return Err("unknown interaction policy".into()),
        };
        println!("{result:?}");
    }
    Ok(())
}
