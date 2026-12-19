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
        let enabled_op = design::exposed(closed, expired, frozen, allow) as u8;
        let verified = design::receipt_verified(enabled, failed, complete) as u8;
        let action =
            design::faber_design_dispatch_v1(closed, enabled, expired, visible, identity, writer);
        let dry = design::preflight(design::DesignFields {
            project: closed,
            operation: expired,
            writer,
            session: identity,
            epoch: unique,
            generation: visible,
            revision: enabled,
            owner: gradable,
        });
        let status = design::faber_design_status_route_v1(rules, route, frame, failed);
        let range = design::value_range(complete as _, failed as _, enabled as _) as u8;
        let src = design::faber_design_frame_source_v1(frame, route, allow);
        let admit_evidence = design::faber_design_evidence_allowed_v1(
            complete, closed, expired, frozen, identity, visible,
        ) as u8;
        let scope = design::faber_design_query_scope_v1(rules, writer) as u8;
        let job = design::faber_design_job_route_v1(closed, writer, unique, visible);
        let result = design::faber_design_result_route_v1(failed, closed, expired);
        let submit = design::faber_design_submit_v1(frozen, failed);
        let describe = design::describe_gate(closed, expired, frozen);
        let dry_error = design::faber_design_dry_error_v1(identity, unique, enabled);
        let provenance = design::provenance_route(visible, frame, rules);
        println!(
            "[{write},{replay},{},{verdict},{cell},{summary},{badge},{count},{enabled_op},{verified},{action},{dry},{status},{range},{src},{admit_evidence},{scope},{job},{result},{submit},{describe},{dry_error},{provenance}]",
            u8::from(gate)
        );
    }
    Ok(())
}
