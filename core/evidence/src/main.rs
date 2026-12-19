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
        let provision = [
            provisioning::faber_provision_vm_signal_v1(closed, expired, frozen, allow),
            provisioning::faber_provision_pid_cleanup_v1(expired, frozen),
            provisioning::faber_provision_guest_setup_v1(frozen, allow, writer, identity),
            provisioning::faber_provision_vm_template_v1(allow, writer, identity),
            provisioning::faber_provision_backend_v1(writer, identity, unique, visible, enabled),
            provisioning::faber_provision_linux_isolation_v1(identity, unique, visible, enabled)
                as u8,
            provisioning::faber_provision_origin_v1(unique, visible, enabled) as u8,
            provisioning::faber_provision_portable_file_v1(visible, enabled, gradable) as u8,
            provisioning::faber_provision_digest_check_v1(enabled, gradable, rules, route, frame),
            provisioning::faber_provision_mobile_input_v1(gradable, rules, route) as u8,
            provisioning::faber_provision_android_image_v1(rules, route, frame, failed) as u8,
            provisioning::faber_provision_android_device_v1(route, frame, failed, complete) as u8,
            provisioning::faber_provision_ios_pin_v1(frame, failed, complete) as u8,
            provisioning::faber_provision_wda_cache_v1(failed, complete),
            provisioning::faber_provision_harmony_candidate_v1(complete, closed, expired) as u8,
            provisioning::faber_provision_harmony_portal_v1(closed, expired),
            provisioning::faber_provision_installation_v1(expired, frozen, allow, writer, identity)
                as u8,
            provisioning::faber_provision_lan_golden_v1(frozen, allow, writer, identity),
            provisioning::faber_provision_windows_import_v1(allow, writer, identity, unique),
            provisioning::faber_provision_vm_source_v1(writer, identity, unique),
            provisioning::faber_provision_vm_inventory_v1(identity, unique, visible),
            provisioning::faber_provision_sim_action_v1(closed, expired),
            provisioning::faber_provision_mobile_device_v1(expired, frozen, allow, writer),
            provisioning::faber_provision_runtime_format_v1(
                frozen, allow, writer, identity, unique,
            ),
            provisioning::faber_provision_harmony_source_v1(allow, writer, identity),
            provisioning::faber_provision_harmony_cli_v1(writer, identity, unique, visible) as u8,
            provisioning::faber_provision_harmony_verify_v1(identity),
            provisioning::faber_provision_vm_iso_v1(unique, visible, enabled),
            provisioning::faber_provision_vm_qualification_v1(visible, enabled, gradable, rules),
            provisioning::faber_provision_vm_proof_v1(enabled, gradable) as u8,
            provisioning::faber_provision_vm_catalog_v1(gradable, rules, route, frame),
            provisioning::faber_provision_vm_watcher_v1(rules, route, frame) as u8,
            provisioning::faber_provision_vm_required_v1(route, frame, failed, complete) as u8,
            provisioning::faber_provision_vm_checkpoint_v1(frame, failed, complete, closed),
            provisioning::faber_provision_vm_can_start_v1(failed, complete, closed) as u8,
            provisioning::faber_provision_image_kind_v1(closed, expired, frozen, allow),
            provisioning::faber_provision_image_stage_v1(expired, frozen, allow, writer, identity),
            provisioning::faber_provision_image_unattend_v1(frozen, allow, writer) as u8,
            provisioning::faber_provision_image_produced_v1(allow, writer) as u8,
            provisioning::faber_provision_image_golden_v1(writer, identity, unique),
            provisioning::faber_provision_image_copy_v1(identity, unique),
            provisioning::faber_provision_disk_admit_v1(unique, visible) as u8,
            native_observation::faber_observe_ax_keep_v1(closed, expired, frozen) as u8,
            native_observation::faber_observe_ax_continue_v1(expired, frozen, allow) as u8,
            native_observation::faber_observe_guest_launch_v1(frozen, allow) as u8,
            native_observation::faber_observe_guest_rollback_v1(allow, writer) as u8,
            native_observation::faber_observe_rgba_frame_v1(writer, identity, unique, visible),
            native_observation::faber_observe_compressed_frame_v1(identity, unique, visible),
            native_observation::faber_observe_wda_url_v1(unique, visible, enabled, gradable) as u8,
            native_observation::faber_observe_wda_ready_v1(visible, enabled) as u8,
            native_observation::faber_observe_fold_valid_v1(enabled, gradable, rules, route) as u8,
            native_observation::faber_observe_tree_available_v1(gradable, rules, route) as u8,
            native_observation::faber_observe_identity_required_v1(rules, route, frame, failed)
                as u8,
            native_observation::faber_observe_identity_pid_v1(route, frame, failed, complete),
            native_observation::faber_observe_foreground_v1(frame, failed, complete) as u8,
            native_observation::faber_observe_scene_sheet_v1(failed, complete, closed) as u8,
            native_observation::faber_observe_scene_selection_v1(complete, closed, expired),
            native_observation::faber_observe_scene_verdict_v1(closed, expired),
            native_observation::faber_observe_scene_frame_v1(expired, frozen) as u8,
            native_observation::faber_observe_scene_marker_v1(frozen, allow, writer),
            native_observation::faber_observe_capture_save_v1(allow, writer, identity),
            native_observation::faber_observe_capture_valid_v1(writer, identity) as u8,
            native_observation::faber_observe_capture_origin_v1(identity, unique, visible) as u8,
            native_observation::faber_observe_scene_occlusion_v1(
                unique, visible, enabled, gradable,
            ),
            native_observation::faber_observe_scene_snapshot_v1(visible, enabled) as u8,
            native_observation::faber_observe_scene_window_v1(enabled, gradable) as u8,
            native_observation::faber_observe_desktop_mac_v1(gradable, rules) as u8,
            native_observation::faber_observe_video_live_v1(closed, expired, frozen, allow) as u8,
            native_observation::faber_observe_video_recovery_v1(expired, frozen, allow),
            native_observation::faber_observe_video_wait_v1(frozen, allow),
            native_observation::faber_observe_device_bound_v1(allow, writer, identity, unique)
                as u8,
            native_observation::faber_observe_avd_verified_v1(writer, identity) as u8,
            native_observation::faber_observe_scene_enforce_v1(identity, unique) as u8,
            native_observation::faber_observe_capture_count_v1(unique, visible, enabled) as u8,
            native_observation::faber_observe_ax_path_v1(closed, expired, frozen),
            native_observation::faber_observe_ax_step_v1(expired, frozen, allow),
            native_observation::faber_observe_ax_toggle_v1(frozen, allow),
            native_observation::faber_observe_selection_item_v1(allow, writer, identity, unique),
            native_observation::faber_observe_capture_cell_v1(writer, identity, unique),
            native_observation::faber_observe_capture_status_v1(identity, unique, visible) as u8,
            native_observation::faber_observe_capture_target_v1(unique, visible),
            native_observation::faber_observe_capture_session_v1(visible, enabled, gradable),
            native_observation::daemon::faber_observe_linux_recipe_v1(
                closed, expired, frozen, allow,
            ) as u8,
            native_observation::daemon::faber_observe_linux_inputs_v1(expired, frozen, allow) as u8,
            native_observation::daemon::faber_observe_linux_demo_v1(frozen, allow) as u8,
            native_observation::daemon::faber_observe_linux_bound_v1(
                allow, writer, identity, unique,
            ) as u8,
            native_observation::daemon::faber_observe_linux_evidence_v1(
                writer, identity, unique, visible,
            ) as u8,
            native_observation::daemon::faber_observe_linux_running_v1(identity, unique, visible)
                as u8,
            native_observation::daemon::faber_observe_linux_watch_v1(
                unique, visible, enabled, gradable,
            ) as u8,
            native_observation::daemon::faber_observe_pilot_target_v1(visible, enabled, gradable)
                as u8,
            native_observation::daemon::faber_observe_pilot_config_v1(
                enabled, gradable, rules, route,
            ) as u8,
            native_observation::daemon::faber_observe_pilot_identity_v1(
                gradable, rules, route, frame,
            ) as u8,
            native_observation::daemon::faber_observe_pilot_binary_v1(rules, route) as u8,
            native_observation::daemon::faber_observe_pilot_launch_v1(route, frame, failed) as u8,
            native_observation::daemon::faber_observe_pilot_quit_v1(frame, failed, complete) as u8,
            native_observation::daemon::faber_observe_input_linux_v1(
                failed, complete, closed, expired,
            ) as u8,
            native_observation::daemon::faber_observe_input_managed_v1(complete, closed, expired)
                as u8,
            native_observation::daemon::faber_observe_input_remote_v1(closed, expired) as u8,
            native_observation::daemon::faber_observe_input_windows_v1(expired, frozen) as u8,
            native_observation::daemon::faber_observe_input_owner_v1(frozen, allow) as u8,
            native_observation::daemon::faber_observe_sample_geometry_v1(allow, writer, identity)
                as u8,
            native_observation::daemon::faber_observe_sample_stable_v1(
                writer, identity, unique, visible,
            ) as u8,
            native_observation::daemon::faber_observe_activity_epoch_v1(
                identity, unique, visible, enabled,
            ) as u8,
            native_observation::daemon::faber_observe_activity_binding_v1(
                unique, visible, enabled, gradable,
            ) as u8,
            native_observation::daemon::faber_observe_activity_hit_v1(
                visible, enabled, gradable, rules,
            ) as u8,
            native_observation::daemon::faber_observe_activity_inside_v1(enabled, gradable) as u8,
            native_observation::daemon::faber_observe_matrix_row_v1(gradable, rules, route, frame)
                as u8,
            native_observation::daemon::faber_observe_matrix_version_v1(rules, route) as u8,
            native_observation::daemon::faber_observe_matrix_capture_v1(route, frame, failed) as u8,
            native_observation::daemon::faber_observe_matrix_product_v1(frame, failed, complete)
                as u8,
            native_observation::daemon::faber_observe_matrix_target_v1(failed, complete) as u8,
            native_observation::daemon::faber_observe_matrix_baseline_v1(complete, closed) as u8,
            native_observation::daemon::faber_observe_matrix_attributed_v1(closed, expired) as u8,
            native_observation::daemon::faber_observe_matrix_web_origin_v1(expired, frozen) as u8,
            native_observation::daemon::faber_observe_matrix_route_v1(frozen, allow) as u8,
            native_observation::daemon::faber_observe_matrix_ready_v1(allow, writer) as u8,
            native_observation::daemon::faber_observe_input_mac_v1(
                writer, identity, unique, visible,
            ) as u8,
            native_observation::daemon::faber_observe_sample_finish_v1(identity, unique, visible)
                as u8,
            native_observation::daemon::faber_observe_matrix_gap_v1(unique, visible, enabled) as u8,
            native_observation::daemon::faber_observe_matrix_result_v1(visible, enabled),
            native_observation::daemon::faber_observe_matrix_exit_v1(
                enabled, gradable, rules, route,
            ),
            native_observation::daemon::faber_observe_matrix_session_v1(
                gradable, rules, route, frame,
            ),
            native_observation::daemon::faber_observe_matrix_settings_v1(
                rules, route, frame, failed,
            ),
            native_observation::daemon::faber_observe_matrix_candidate_v1(route, frame) as u8,
            evidence_workflows::faber_flow_design_record_v1(closed, expired, frozen, allow) as u8,
            evidence_workflows::faber_flow_design_frame_v1(expired, frozen, allow) as u8,
            evidence_workflows::faber_flow_design_scope_v1(frozen, allow) as u8,
            evidence_workflows::faber_flow_review_path_v1(allow, writer, identity, unique) as u8,
            evidence_workflows::faber_flow_review_lease_v1(writer, identity) as u8,
            evidence_workflows::faber_flow_review_match_v1(identity, unique, visible) as u8,
            evidence_workflows::faber_flow_update_hash_v1(unique, visible) as u8,
            evidence_workflows::faber_flow_update_length_v1(visible, enabled) as u8,
            evidence_workflows::faber_flow_update_target_v1(enabled, gradable, rules) as u8,
            evidence_workflows::faber_flow_update_candidate_v1(gradable, rules) as u8,
            evidence_workflows::faber_flow_update_validator_v1(rules, route) as u8,
            evidence_workflows::faber_flow_update_response_v1(route, frame) as u8,
            evidence_workflows::faber_flow_update_helper_v1(frame, failed) as u8,
            evidence_workflows::faber_flow_update_cleanup_v1(failed, complete) as u8,
            evidence_workflows::faber_flow_update_team_v1(complete, closed) as u8,
            evidence_workflows::faber_flow_swap_agent_v1(closed, expired) as u8,
            evidence_workflows::faber_flow_design_replay_v1(expired, frozen, allow, writer),
            evidence_workflows::faber_flow_design_result_v1(frozen, allow, writer),
            evidence_workflows::faber_flow_design_count_v1(allow, writer, identity) as u8,
            evidence_workflows::faber_flow_review_root_v1(writer, identity) as u8,
            evidence_workflows::faber_flow_review_capture_v1(identity, unique, visible),
            evidence_workflows::faber_flow_review_follow_v1(unique, visible) as u8,
            evidence_workflows::faber_flow_review_source_v1(visible, enabled, gradable),
            evidence_workflows::faber_flow_review_emit_v1(enabled, gradable, rules),
            evidence_workflows::faber_flow_update_archive_check_v1(gradable, rules, route) as u8,
            evidence_workflows::faber_flow_update_url_v1(rules, route, frame) as u8,
            evidence_workflows::faber_flow_update_retry_v1(route, frame),
            evidence_workflows::faber_flow_swap_cleanup_v1(frame, failed) as u8,
            evidence_workflows::faber_flow_swap_target_v1(failed, complete, closed),
            evidence_workflows::faber_flow_swap_plist_v1(complete, closed),
            evidence_workflows::faber_flow_swap_assets_v1(closed, expired, frozen),
        ];
        println!(
            "[{write},{replay},{},{verdict},{cell},{summary},{badge},{count},{enabled_op},{verified},{action},{dry},{status},{range},{src},{admit_evidence},{scope},{job},{result},{submit},{describe},{dry_error},{provenance},{provision:?}]",
            u8::from(gate)
        );
    }
    Ok(())
}
