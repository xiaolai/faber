use faber_workbench::*;
use std::io::{self, BufRead};
use std::process::ExitCode;

fn decide(row: &str) -> Option<[u8; 3]> {
    let mut fields = row.split_ascii_whitespace();
    let mut input = [0u64; 8];
    for value in &mut input {
        *value = fields.next()?.parse().ok()?;
    }
    let [count, dup, same, cross, platform, declared, selected, current] = input;
    if fields.next().is_some()
        || dup > 1
        || same > 1
        || cross > 1
        || platform > 2
        || !(1..=6).contains(&selected)
        || current > 6
    {
        return None;
    }
    let scope = faber_posture_scope_v1(platform as u8, declared);
    Some([
        faber_compare_admit_v1(count, dup as u8, same as u8, cross as u8),
        scope,
        faber_posture_broadcast_v1(scope, selected as u8, current as u8),
    ])
}

fn run_live_switch_json() -> ExitCode {
    for line in io::stdin().lock().lines() {
        let Ok(row) = line else {
            return ExitCode::from(2);
        };
        let vals: Result<Vec<u64>, _> = row.split_ascii_whitespace().map(|s| s.parse()).collect();
        let Ok(vals) = vals else {
            return ExitCode::from(2);
        };
        if vals.len() != 5 || vals[0] > 1 || vals[3] > 1 || vals[4] > 1 {
            eprintln!("Invalid live switch facts");
            return ExitCode::from(2);
        }
        let action = faber_workbench_switch_v1(
            vals[0] == 1,
            vals[1],
            vals[2],
            vals[3] == 1,
            vals[4] == 1,
        );
        println!("{{\"action\":{action}}}");
    }
    ExitCode::SUCCESS
}

fn main() -> ExitCode {
    if std::env::args().skip(1).eq(["--live-switch-json"]) {
        return run_live_switch_json();
    }
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-workbench --json expects count duplicate same_class cross_class platform declared selected current");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Ok(row) = line else {
            return ExitCode::from(2);
        };
        let values: Vec<_> = row.split_whitespace().collect();
        let Some([admit, scope, broadcast]) = values.get(..8).and_then(|s| decide(&s.join(" ")))
        else {
            eprintln!("Invalid compare target");
            return ExitCode::from(2);
        };
        let policy = match values.len() {
            8 => String::new(),
            11 => {
                let Ok(nums) = values
                    .iter()
                    .map(|v| v.parse::<u64>())
                    .collect::<Result<Vec<_>, _>>()
                else {
                    return ExitCode::from(2);
                };
                if nums[8..].iter().any(|n| *n > 1) {
                    return ExitCode::from(2);
                }
                let (d, s, x, a, b, c) = (
                    nums[1] == 1,
                    nums[2] == 1,
                    nums[3] == 1,
                    nums[8] == 1,
                    nums[9] == 1,
                    nums[10] == 1,
                );
                let policy = [
                    u8::from(faber_frame_accept_v1(
                        d, nums[4], nums[5], nums[6], nums[7], nums[0],
                    )),
                    faber_input_queue_v1(s, x, nums[0]),
                    u8::from(faber_pin_commit_v1(d, s, x, a, b)),
                    faber_board_change_v1(a, b, c, x),
                    faber_scenario_gate_v1(d, s, x, a, b, c),
                    faber_session_inspect_v1(nums[7] as u8, d, s, x),
                    faber_session_result_v1(a, b, c, d, nums[5], nums[0]),
                    faber_session_matrix_v1(a, b, c, nums[4] as u8, x),
                    faber_session_step_v1(d, s, x, nums[5], nums[0], a),
                    faber_sync_next_v1(nums[7] as u8, d, s, x),
                    faber_lifecycle_v1(nums[7] as u8, d, s, x, a, b),
                    faber_runtime_failure_v1(a, b, c, d),
                    pin_hit(a, b, c) as u8,
                    pin_before(d, s, x, c) as u8,
                    pin_sibling(d, a, b) as u8,
                    faber_pin_finding_v1(s, x, c, a) as u8,
                    pin_limit(nums[0]),
                    faber_pin_reply_v1(a, b, c, s) as u8,
                    faber_preview_effect_v1(a, b, c, s),
                    faber_rebind_v1(a, b),
                    faber_phone_rank_v1(nums[0]),
                    faber_remove_column_v1(nums[0], a) as u8,
                    faber_era_match_v1(a, b, nums[0]) as u8,
                    faber_workspace_mode_v1(a, b),
                    faber_focus_rank_v1(a, b, c),
                    pin_command(a, b, c),
                    faber_pin_transition_v1(a, b),
                    pin_scenario(a, b),
                    faber_workbench_key_v1(a, b, c, s),
                    preview_dispatch(a, b, c, s, x, nums[0]),
                    faber_workbench_reopen_v1(a, b, c, s) as u8,
                    faber_workbench_running_v1(a, b) as u8,
                    faber_workbench_resubscribe_v1(a, b, c, s),
                    faber_workbench_order_v1(a, b, c, s, x) as u8,
                    faber_workbench_drain_v1(a, b, c, s),
                    faber_workbench_verify_pin_v1(a, b, c, s),
                    target_flags(a, b) as u8,
                    projection(nums[7], a) as u8,
                    faber_queue_invalidate_v1(a, b, c) as u8,
                    faber_workbench_reset_v1(a, b),
                    faber_workbench_summary_v1(nums[0]) as u8,
                    faber_driver_product_v1(a, b, c),
                    faber_pin_screen_v1(a, b, c),
                    faber_pin_save_v1(a, b, c),
                    faber_pin_response_v1(a, b, c, s, x),
                    faber_workbench_cells_v1(a, b, nums[0]),
                    faber_workbench_restore_v1(a, b) as u8,
                    faber_workbench_project_v1(a, b),
                    app_rank(nums[0], a),
                    faber_workbench_linux_pair_v1(a, b, c),
                    faber_workbench_viewport_v1(a, b),
                    faber_workbench_option_v1(a, b) as u8,
                    faber_workbench_frame_status_v1(a, b, c, s, x),
                    faber_workbench_external_v1(a, b, c, s, x),
                    faber_workbench_observed_v1(a, b, c),
                    faber_workbench_outcome_v1(a, b, c),
                    faber_pin_verify_remote_v1(a, b) as u8,
                    faber_pin_identity_v1(a, b, c, s, x) as u8,
                    faber_pin_ack_v1(a, b, c, s),
                    faber_pin_stage_v1(a, b, c, s, x),
                    faber_pin_rebase_v1(a, b, c, s, x),
                    faber_pin_projection_v1(a, b, c) as u8,
                    column_limit(nums[0], a),
                    comparison(a, b, nums[0]),
                    faber_workbench_sampled_v1(nums[0]) as u8,
                    faber_workbench_initial_v1(a, b, c) as u8,
                    change_status(a, b, c),
                    faber_session_failure_v1(a, b),
                    faber_workbench_sync_reply_v1(a, b, c, s),
                    faber_workbench_idle_v1(a, b, c),
                    faber_board_scroll_v1(a, b, c, s),
                    faber_board_release_v1(a, b, c, s, x),
                    faber_driver_step_v1(nums[0], a, b),
                    faber_driver_capture_v1(nums[0], a, b, c, s),
                    faber_driver_evidence_v1(a, b, c) as u8,
                    faber_driver_warning_v1(a, b, c, s),
                ];
                let mut policy = policy.map(u64::from).to_vec();
                policy.extend([
                    faber_board_delay_v1(a, b),
                    faber_board_width_v1(nums[0]),
                    faber_board_height_v1(nums[0]),
                    faber_workbench_dismiss_v1(a, b, c, s) as u64,
                    faber_workbench_diff_v1(a, b, c) as u64,
                    faber_workbench_restart_v1(a, b, c) as u64,
                    faber_workbench_draft_v1(a, b, c, s) as u64,
                    faber_web_admit_v1(a, b, c, s) as u64,
                    faber_web_join_v1(a, b, c) as u64,
                    faber_web_selector_v1(a, b, c) as u64,
                    faber_web_result_v1(a, b, c) as u64,
                    faber_web_action_v1(a, b, c, s, x) as u64,
                    faber_web_route_v1(a, b) as u64,
                    faber_web_probe_v1(a, b) as u64,
                    faber_web_identity_v1(a, b, c, s) as u64,
                    faber_web_revision_v1(a, b, c, s) as u64,
                    faber_web_capability_v1(a, b, c, s) as u64,
                    faber_web_desktop_v1(a, b) as u64,
                    faber_web_helper_v1(a, b, c, s, x) as u64,
                    faber_web_reply_v1(a, b, c) as u64,
                    faber_web_current_v1(a, b, c, s) as u64,
                    faber_web_snapshot_v1(a, b, c, s, x) as u64,
                    faber_web_resize_v1(a, b, c) as u64,
                    faber_web_record_v1(a, b, c) as u64,
                    faber_web_frame_v1(a, b, c, s) as u64,
                    faber_web_settle_v1(nums[0]) as u64,
                    faber_web_epoch_v1(nums[0], a) as u64,
                    faber_web_epoch_binding_v1(a, b, c, s, x) as u64,
                    faber_web_grid_v1(a, b, c, s) as u64,
                    faber_console_transition_v1(
                        u8::try_from(nums[0]).unwrap_or(u8::MAX),
                        a,
                        b,
                        c,
                        s,
                    ) as u64,
                    console_region(a, b, c, nums[0]) as u64,
                ]);
                format!(r#","policy":{policy:?}"#)
            }
            _ => return ExitCode::from(2),
        };
        println!("{{\"admission\":{admit},\"scope\":{scope},\"broadcast\":{broadcast}{policy}}}");
    }
    ExitCode::SUCCESS
}

#[test]
fn rejects_invalid_ids() {
    assert_eq!(decide("0 0 1 1 2 6 1 0"), Some([1, 2, 2]));
    assert_eq!(decide("0 0 1 1 3 6 1 0"), None);
    assert_eq!(decide("0 0 1 1 2 6 257 0"), None);
}
