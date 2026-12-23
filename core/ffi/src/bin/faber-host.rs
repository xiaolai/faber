use faber_policy::contour::*;
use faber_policy::guest::*;
use faber_policy::host::*;
use faber_policy::inspection::*;
use faber_policy::inventory::*;
use faber_policy::logs::*;
use faber_policy::mcp::*;
use faber_policy::native::*;
use faber_policy::observation::*;
use faber_policy::operations::*;
use faber_policy::portable::*;
use faber_policy::routes::*;
use faber_policy::runners::*;
use faber_policy::smoke::*;
use faber_policy::spec_registry::*;
use faber_policy::stream::*;
use faber_policy::workflow::*;
use std::io::{self, BufRead};
fn main() -> Result<(), Box<dyn std::error::Error>> {
    if !std::env::args().skip(1).eq(["--json"]) {
        return Err("expected --json".into());
    }
    for line in io::stdin().lock().lines() {
        let line = line?;
        let (flags, op) = line.rsplit_once(' ').ok_or("missing operation")?;
        let values: Vec<_> = flags
            .split_ascii_whitespace()
            .map(|s| match s {
                "0" => Ok(false),
                "1" => Ok(true),
                _ => Err("expected binary flag"),
            })
            .collect::<Result<_, _>>()?;
        let &[a, b, c, d, e, f] = values.as_slice() else {
            return Err("expected six flags".into());
        };
        let defaults = faber_platform_defaults_v1(op.parse()?);
        let canvas = match defaults.canvas {
            1024 => 1,
            432 => 2,
            512 => 3,
            _ => 0,
        };
        let out = [
            faber_update_destination_v1(a, b, c, d, e, f),
            faber_update_checks_v1(a, b, c, d, e),
            construct(a, b, c, d, e) as u8,
            link(a, b, c, d, e),
            crop(a, b, c) as u8,
            faber_construct_fallback_v1(a, b, c),
            faber_update_manual_v1(a, b, c, d),
            faber_update_recover_v1(a, b, c),
            preview(a, op.parse()?, b, c, d),
            faber_frame_reuse_v1(a, b, c) as u8,
            action(a, b, c),
            faber_receipt_v1(a, b, c, d) as u8,
            faber_snapshot_v1(a, b, c, d) as u8,
            faber_proof_requirement_v1(a, b, c, d),
            faber_remote_guest_v1(a, b, c, d, e, f) as u8,
            member(op.parse()?, [a, b, c, d, e, f]) as u8,
            faber_mobile_match_v1(a, b, c, d, e, f) as u8,
            faber_log_sequence_v1(a as u64, b as u64, op.parse()?) as u8,
            faber_action_retry_v1(a),
            faber_native_guest_v1(a, b, c, d, e, f) as u8,
            gesture(op.parse()?, a, b, c, d),
            faber_linux_stamp_v1(a, b, c),
            source(a, b, c, d, e, f),
            faber_route_observed_v1(a, b, c, d),
            faber_route_request_v1(a, b, c, d),
            faber_build_hook_v1(a, b, c, d, e, f),
            node(a, b, c, d) as u8,
            ring(a, b, c, d),
            100 * defaults.menu as u8 + 10 * defaults.token + canvas,
            faber_registry_release_v1(if a { 2 } else { 1 }, b, c as i64, d) as u8,
            faber_registry_stack_v1(a, 0, (!b) as u8, c as usize, d as usize, e as usize) as u8,
            registry(a, b, c, d, e, f) as u8,
            contour(op.parse()?, a),
            perimeter(a, b),
            faber_registry_archive_v1(a, b, c),
            faber_registry_binding_v1(a, b, c, d),
            faber_registry_artifact_v1(a, b, c, d) as u8,
            portable(a, b, c, d, e, f),
            faber_portable_query_v1(a, b, c),
            page(a, b, c),
            faber_portable_pack_v1(a, b, c, d),
            faber_smoke_confirm_v1(a, b, c, d, e, f) as u8,
            faber_smoke_observe_v1(a, b, c, d, e),
            loopstep(op.parse()?, a, b),
            faber_finding_v1(a, b, if c { 0 } else { -1 }, d, e, f) as u8,
            pin(a, b, c, d, e, f) as u8,
            faber_pin_match_v1(a, b as usize, c, d, e as usize),
            toggle(a, b),
            faber_session_select_v1(if b { 2 } else { a as usize }, c, d),
            faber_session_update_v1(a, b, c),
            faber_session_precedence_v1(a, b),
            faber_session_owner_v1(a, b, c) as u8,
            faber_session_workspace_v1(a, b, c, d),
            faber_portable_full_v1(a, b, c, d) as u8,
            (!faber_portable_catalog_v1(6 + a as u8, op.parse()?).is_null()) as u8,
            faber_portable_frame_v1(if a { 1 } else { -1 }, b as usize),
            faber_portable_dispatch_v1(a, b, c),
            faber_proof_state_v1(a, b, c, d, e, f),
            faber_proof_path_v1(op.parse()?, a),
            faber_mobile_stamp_v1(op.parse()?, a, b, c),
            faber_doctor_cache_v1(a, b, c, d, e, f) as u8,
            faber_doctor_mode_v1(a, b, c, d, e),
            faber_doctor_result_v1(a, b, c, d),
            faber_doctor_probe_v1(a, b, c),
            faber_doctor_source_v1(a, b, c, d),
            faber_doctor_lima_v1(a, b, c),
            faber_pair_inputs_v1(a, b, c, d, e, f) as u8,
            faber_pair_rotate_v1(a, b, c, d),
            faber_pair_copy_v1(a, b, c, d, e, if f { 1048576 } else { 1048577 }) as u8,
            faber_mobile_owner_v1(a as usize, b, c, d, e, f) as u8,
            faber_mobile_stop_v1(op.parse()?, a, b, c, d, e),
            faber_driver_stop_v1(a, b, c, d, e, f),
            faber_canary_identity_v1(a, b, c) as u8,
            publish(a, b, c, d, e, f),
            faber_stream_buffer_v1(
                if a {
                    0
                } else if b {
                    2
                } else {
                    1
                },
                1,
                if c { 2 } else { 1 },
            ),
            faber_stream_listener_v1(a, b, c),
            faber_stream_subscribe_v1(
                a,
                if b { 240 } else { 241 },
                c,
                d,
                e,
                if f { 32 } else { 31 },
            ),
            faber_stream_write_v1(a, b, c) as u8,
            faber_log_rotate_v1(i64::from(b), usize::from(c), i64::from(a)) as u8,
            faber_log_keep_v1(d as u8, 1, e as u8 as f64, 1.) as u8,
            (faber_log_duration_v1(
                if !a {
                    0.
                } else if b {
                    1.
                } else {
                    f64::INFINITY
                },
                b"smhd".get(op.parse::<usize>()?).copied().unwrap_or(0),
            ) > 0.) as u8,
            faber_policy::dom::sample(a, b, c, d, e, f),
            faber_mcp_tool_v1(a, b, c, d, e, f) as u8,
            faber_mcp_dispatch_v1(a, b, c, d, e, f),
            faber_mcp_set_v1(a, b, c, d),
            faber_mcp_scope_v1(a, b, c, d, e, f),
            faber_named_ready_v1(a, b, c, d, e, f),
            faber_scene_status_v1(a, b, c, d, e),
            faber_policy::digest::buffers(a, b, c, d) as u8,
            faber_app_call_v1(op.parse()?, a, b, c, d, e, f),
            faber_host_activity_v1(a, b),
            faber_host_reclaim_v1(a, b, c, d),
            faber_host_resume_v1(a, b, c),
            faber_host_victim_v1(c, d, e, f) as u8,
            faber_runner_source_v1(a, b, c, d, e),
            faber_runner_enabled_v1(a, b, c, d) as u8,
            default_vm(op.parse()?),
            faber_capture_identity_v1(a, b, c, d, e) as u8,
            pin_measure(a, b, c, d, e, f) as u8,
            faber_conformance::measure::faber_windows_marker_v1(op.parse()?, 0),
            faber_conformance::measure::faber_windows_marker_v1(op.parse()?, 1),
            faber_conformance::measure::faber_windows_marker_v1(op.parse()?, 2),
            faber_conformance::measure::faber_windows_marker_v1(op.parse()?, 3),
            faber_conformance::measure::faber_windows_rule_v1(a, b, c) as u8,
            faber_conformance::measure::windows_pin(op.parse()?, a, b, c, d, e, f) as u8,
            faber_pin_refresh_v1(a, b, c, d) as u8,
            faber_audit_choice_v1(a, b, c, d) as u8,
            faber_audit_capture_v1(c, d, e, f),
            base_prefix(a, b, c),
            faber_link_admit_v1(a, b, c, d) as u8,
            faber_flow_input_v1(op.parse()?, a, b, c, d, e, f) as u8,
            faber_route_start_v1(a, b, c),
            faber_graph_edge_v1(a, b, c),
            faber_cli_snapshot_v1(a, b, c, d),
            faber_cli_target_v1(a, b, c, d, e, f),
            faber_media_grade_v1(a, b, c, d) as u8,
            faber_url_proof_v1(a, b, c, d) as u8,
            faber_media_frame_v1(a, b, c, d, e) as u8,
            faber_web_matrix_v1(a, b, c),
            faber_guest_identity_v1(a, b, c, d, e, f),
            faber_guest_launch_v1(a, b, c, d, e, f),
            faber_inventory_status_v1(a, b, c, d, e),
            faber_open_project_v1(a, b),
            faber_probe_readiness_v1(a, b, c, d, e),
            faber_act_result_v1(a, b, c, d, e),
            faber_preview_ack_v1(a, b, c, d) as u8,
            faber_desktop_audit_v1(a, b, c, d),
        ];
        println!("{out:?}");
    }
    Ok(())
}
