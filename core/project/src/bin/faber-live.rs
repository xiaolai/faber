use faber_project::adapters::*;
use faber_project::live::*;
use faber_project::wall::*;
use std::io::{self, BufRead};
fn main() -> Result<(), &'static str> {
    if !std::env::args().skip(1).eq(["--json"]) {
        return Err("expected --json");
    }
    for line in io::stdin().lock().lines() {
        let s = line.map_err(|_| "read")?;
        let mut fields = s.split_whitespace();
        let mut values = [0u64; 7];
        for v in &mut values {
            *v = fields
                .next()
                .ok_or("short")?
                .parse()
                .map_err(|_| "number")?
        }
        let [a, b, c, d, e, f, g] = values;
        if fields.next().is_some() || [a, c, d, e].iter().any(|x| *x > 1) || g > 255 {
            return Err("invalid row");
        }
        let result = [
            faber_live_frame_v1(a == 1, b, c == 1, d == 1, e == 1) as u64,
            faber_live_finish_v1(b, f, c, d == 1) as u64,
            faber_live_step_v1(g as u8, a == 1, e == 1) as u64,
            faber_live_confirmed_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_floor_v1(g as u8) as u64,
            typography(a == 1, c == 1, d == 1, e == 1, b == 1) as u64,
            hit(a == 1, c == 1, d == 1, e == 1) as u64,
            u64::from(faber_wall_backoff_v1(a == 1, b)),
            cursor(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_toggle_v1(a == 1, b) as u64,
            faber_wall_missing_v1(g as u8, a == 1, c == 1, d == 1) as u64,
            faber_wall_stale_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_replace_v1(b, f) as u64,
            faber_wall_pin_v1(g as u8, a == 1, c == 1) as u64,
            faber_wall_visible_v1(a == 1, c == 1) as u64,
            navigation(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_bundle_v1(g as u8, a == 1) as u64,
            faber_wall_restore_v1(a == 1, c == 1) as u64,
            faber_wall_attach_v1(g as u8) as u64,
            note(a == 1, c == 1) as u64,
            recovery(a == 1, c == 1, b, d == 1),
            faber_wall_advance_v1(b, f),
            faber_wall_plan_v1(g as u8, a == 1) as u64,
            faber_wall_edit_present_v1(a == 1, g as u8) as u64,
            faber_wall_export_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_refresh_v1(g as u8, a == 1) as u64,
            faber_wall_selection_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_draft_v1(a == 1, c == 1) as u64,
            faber_wall_flow_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_snapshot_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_sync_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_banner_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_metadata_v1(g as u8, a == 1, c == 1) as u64,
            faber_wall_launch_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_base_v1(g as u8, a == 1, c == 1) as u64,
            faber_wall_clamp_v1(b, f),
            faber_wall_commit_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_clear_error_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_tap_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_capability_v1(g as u8, a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_pin_write_v1(a == 1, c == 1) as u64,
            faber_wall_pin_receipt_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_incoming_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_read_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_errors_v1(b, a == 1, c == 1),
            faber_wall_reservation_v1(g as u8, a == 1, c == 1, d == 1) as u64,
            faber_wall_runner_status_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_matches_v1(a == 1, c == 1) as u64,
            faber_wall_clear_frame_v1(a == 1, c == 1, b, d == 1) as u64,
            faber_wall_dismiss_v1(a == 1, c == 1, d == 1, e == 1, f == 1) as u64,
            faber_wall_record_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_history_v1(b),
            faber_wall_begin_action_v1(g as u8, a == 1, c == 1) as u64,
            faber_wall_receipt_v1(a == 1, c == 1, d == 1, b, e == 1) as u64,
            faber_wall_operation_v1(g as u8, a == 1, c == 1) as u64,
            faber_wall_session_read_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_install_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_pick_v1(a == 1, c == 1, d == 1) as u64,
            faber_wall_publish_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_cursor_face_v1(a == 1, c == 1) as u64,
            faber_wall_refresh_reply_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_capture_reply_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_wall_continue_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_probe_status_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_profile_status_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_profile_config_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_session_match_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_registration_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_stop_lane_v1(a == 1, c == 1) as u64,
            faber_adapter_stop_result_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_stop_target_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_manage_windows_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_source_choice_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_connected_device_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_device_inventory_v1(a == 1, c == 1) as u64,
            faber_adapter_simulator_rank_v1(a == 1, c == 1) as u64,
            faber_adapter_simulator_start_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_mac_target_v1(a == 1, c == 1) as u64,
            faber_adapter_guest_start_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_guest_ack_v1(a == 1, c == 1) as u64,
            faber_adapter_preview_engine_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_mobile_start_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_boot_capability_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_guest_identity_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_daemon_stop_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_daemon_confirm_v1(a == 1, c == 1) as u64,
            faber_adapter_live_ax_tier_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_input_path_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_log_header_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_linux_preview_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_linux_shell_v1(a == 1, c == 1) as u64,
            faber_adapter_linux_identity_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_linux_matches_v1(a == 1, c == 1, d == 1, e == 1) as u64,
            faber_adapter_flow_evidence_v1(a == 1, c == 1, d == 1) as u64,
            faber_adapter_live_tier_v1(g as u8) as u64,
            faber_adapter_live_order_v1(g as u8) as u64,
            faber_adapter_live_backend_v1(g as u8) as u64,
            faber_adapter_live_family_v1(g as u8) as u64,
            faber_adapter_live_capabilities_v1(g as u8) as u64,
            faber_adapter_live_width_v1(g as u8) as u64,
            faber_adapter_live_height_v1(g as u8) as u64,
            faber_adapter_live_android_v1(g as u8) as u64,
            faber_adapter_live_panes_v1(g as u8) as u64,
            faber_adapter_live_ax_bonus_v1(a == 1, c == 1, b) as u64,
        ];
        println!("{result:?}");
    }
    Ok(())
}
