use faber_conformance::*;
use std::io::{self, BufRead};
use std::process::ExitCode;

fn decide(row: &str) -> Option<[u8; 5]> {
    let mut fields = row.split_ascii_whitespace();
    let mut flags = [0u8; 11];
    for f in &mut flags {
        *f = fields.next()?.parse().ok()?;
        if *f > 1 {
            return None;
        }
    }
    let count = fields.next()?.parse().ok()?;
    if fields.next().is_some() {
        return None;
    }
    let [measured, rubric, error, muted, skip, available, tool, known, old, toolkit, strict] =
        flags;
    let blocks = faber_audit_blocks_v1(measured, rubric, error, muted);
    let result = faber_audit_result_v1(skip, blocks);
    let freshness = faber_spec_freshness_v1(available, tool, known, old);
    let verdict = faber_desktop_verdict_v1(count, toolkit);
    Some([
        blocks,
        result,
        freshness,
        verdict,
        faber_desktop_exit_v1(verdict, strict),
    ])
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args == ["protocol", "--json"] {
        // Bump together with conformance/core_adapter.py when changing wire operations.
        println!(r#"{{"protocol":18}}"#);
        return ExitCode::SUCCESS;
    }
    if args == ["grade", "--json"] {
        for line in io::stdin().lock().lines() {
            let Ok(line) = line else {
                return ExitCode::from(2);
            };
            println!("{}", grading::request(&line).as_deref().unwrap_or("null"));
        }
        return ExitCode::SUCCESS;
    }
    if args.first().is_some_and(|s| s == "stack") {
        if args.len() < 5 || args[1] != "--json" || !matches!(args[4].as_str(), "0" | "1") {
            return ExitCode::from(2);
        }
        let tools: Vec<_> = args[5..].iter().map(String::as_str).collect();
        let Some(result) = stack::report(&args[2], &args[3], args[4] == "1", &tools) else {
            return ExitCode::from(2);
        };
        println!("{result}");
        return ExitCode::SUCCESS;
    }
    if args == ["stack-matrix", "--json"] {
        for line in io::stdin().lock().lines() {
            let Ok(line) = line else {
                return ExitCode::from(2);
            };
            let Ok(v) = line
                .split_ascii_whitespace()
                .map(|x| match x {
                    "0" => Ok(false),
                    "1" => Ok(true),
                    _ => Err(()),
                })
                .collect::<Result<Vec<_>, _>>()
            else {
                return ExitCode::from(2);
            };
            let &[native, sdk, a, b, c, d] = v.as_slice() else {
                return ExitCode::from(2);
            };
            let row = stack::PLATFORMS.map(|platform| {
                stack::classify(platform, native, sdk, [a, b, c, d]).unwrap() as u8
            });
            println!("{row:?}");
            let audit = [
                faber_harvest_exit_v1(native, sdk, a),
                i32::from(faber_harvest_consistent_v1(native, sdk, a, b, c)),
                faber_missing_pack_exit_v1(native, sdk, a),
                i32::from(faber_grade_v1(native, sdk, a)),
                i32::from(faber_rule_rank_v1(native, sdk, a, b)),
                i32::from(faber_rule_scope_v1(native, sdk, a, b)),
            ];
            println!("{audit:?}");
            let grades = [
                grading::combine(native, sdk, a, b, c),
                grading::baseline(native, sdk, a, b),
                u8::from(grading::clip(native, sdk, a, b)),
                grading::contrast(native, sdk),
                grading::obstacle(native, sdk, a, b, c, d),
            ];
            println!("{grades:?}");
            let policy = [
                rules::register(native, sdk, a),
                u8::from(rules::blocks(native, sdk, a, b)),
                rules::gate_exit(native, sdk),
                u8::from(rules::numeric(native, sdk, a, b, c, d)),
                rules::finding(native, sdk),
                faber_helper_plan_v1(native, sdk, a, b, c),
            ];
            println!("{policy:?}");
            let lifecycle = [
                catalog::citation(native, sdk, a, b),
                u8::from(catalog::sdk_change(native, sdk)),
                catalog::candidate(native, sdk, a, b, c, d),
                catalog::promote(native, sdk, a, b, c, d),
                catalog::refresh(native, sdk, a, b),
                catalog::region(native, sdk, a, b),
                catalog::screen(native, sdk, a),
            ];
            println!("{lifecycle:?}");
            let registry = [
                u8::from(registry::token(native, sdk, a, b, c)),
                u8::from(registry::noncolor(native, sdk, a, b, c, d)),
                u8::from(registry::detector(native, sdk, a, b)),
                registry::brief(native, sdk, a, b, c),
                registry::alias(native, sdk, a, b),
                registry::validation(native, sdk, a, b, c, d),
                u8::from(registry::mapping(native, sdk, a)),
                registry::reference(native, sdk),
                u8::from(registry::file_test(native, sdk, a, b)),
            ];
            println!("{registry:?}");
            let analyzer = [
                u8::from(registry::generated(native, sdk, a)),
                u8::from(registry::hotkey(native, sdk, a, b, c, d)),
                u8::from(registry::placeholder(native, sdk, a, b)),
                u8::from(registry::diagnostic(native, sdk, a, b, c, d)),
            ];
            println!("{analyzer:?}");
            let guidelines = [
                u8::from(guidelines::legacy_collision(native, sdk, a)),
                guidelines::binding(native, sdk),
                guidelines::asset(native, sdk, a),
                u8::from(guidelines::reserved(native, sdk, a, b, c)),
                guidelines::identity(native, sdk, a, b, c, d),
            ];
            println!("{guidelines:?}");
            let evidence = [
                u8::from(evidence::rubric_rule(native, sdk, a)),
                u8::from(evidence::usable(native, sdk, a)),
                evidence::review_source(native, sdk, a, b),
                u8::from(evidence::visible(native, sdk, a, b)),
                evidence::radar_policy(native, sdk),
                u8::from(evidence::clean_probe(native, sdk, a)),
            ];
            println!("{evidence:?}");
            let controls = [
                controls::window(native, sdk, a, b),
                u8::from(controls::icon_name(native, sdk, a, b)),
                controls::xaml_color(native, sdk, a, b),
                controls::dimension(native, sdk, a, b, c, d),
                u8::from(controls::insets(native, sdk, a)),
            ];
            println!("{controls:?}");
            let capture = [
                u8::from(capture::fixture(native, sdk, a)),
                capture::capture_plan(native, sdk, a, b, c),
                capture::capture_exit(native, sdk, a),
                capture::capture_result(native, sdk, a, b, c),
                u8::from(capture::tree_valid(native, sdk, a, b)),
                u8::from(capture::capture_state(native, sdk, a, b)),
            ];
            println!("{capture:?}");
            let project = [
                faber_project_root_v1(native, sdk, a, b),
                u8::from(faber_orphan_pin_v1(native, sdk)),
                u8::from(faber_valid_pack_v1(native, sdk)),
                faber_registry_source_v1(native, sdk, a),
                u8::from(faber_registry_directory_v1(native, sdk, a)),
                faber_contrast_plan_v1(native, sdk, a, b),
            ];
            println!("{project:?}");
            let audit = [
                static_audit::static_line(native, sdk, a, b, c),
                static_audit::static_platform(native, sdk, a, b, c, d),
                static_audit::static_asset(native, sdk, a, b, c),
                static_audit::static_raster(native, sdk, a, b),
                static_audit::faber_desktop_rule_v1(native, sdk, a, b, c, d),
                u8::from(static_audit::faber_desktop_path_v1(native, sdk, a, b, c)),
            ];
            println!("{audit:?}");
            let measurements = [
                measure::sample(native, sdk, a, b, c, d),
                u8::from(measure::noisy(native, sdk, a)),
                measure::contrast_fail(native, sdk, a, b, c, d),
                u8::from(measure::accessible_name(native, sdk, a, b, c, d)),
                measure::geometry_target(native, sdk, a, b, c, d),
                u8::from(measure::safe_area(native, sdk, a, b)),
                u8::from(measure::cjk_truncated(native, sdk, a, b, c, d)),
            ];
            println!("{measurements:?}");
            let geometry = [
                measure::clip_reason(native, sdk, a, b, c, d),
                measure::target_failure(native, sdk, a, b, c, d),
            ];
            println!("{geometry:?}");
            let visual_results = [
                visual_conformance::platform_check(native, sdk, a, b),
                visual_conformance::measured_source(native, sdk, a, b, c, d),
                visual_conformance::state_check(native, sdk, a, b),
                u8::from(visual_conformance::visual_rejection(native, sdk)),
                u8::from(visual_conformance::summary_allowed(native, sdk, a, b)),
                u8::from(visual_conformance::outside_band(native, sdk, a)),
                visual_conformance::allow_priority(native, sdk, a, b),
                visual_conformance::observed_frame(native, sdk, a, b, c, d),
                visual_conformance::grade_status(native, sdk, a, b),
            ];
            println!("{visual_results:?}");
            let provenance_results = [
                provenance::lock_requirement(native, sdk, a, b),
                provenance::lock_entry(native, sdk, a, b),
                provenance::schema_target(native, sdk, a),
                u8::from(provenance::raw_numeric(native, sdk, a)),
                u8::from(provenance::generated_token(native, sdk, a, b)),
                u8::from(provenance::excluded_path(native, sdk, a, b)),
            ];
            println!("{provenance_results:?}");
            let desktop_results = [
                u8::from(desktop_analyzer::icon_name(native, sdk, a, b, c, d)),
                u8::from(desktop_analyzer::sheet_size(native, sdk, a, b, c)),
                u8::from(desktop_analyzer::focus_ring(native, sdk, a, b, c, d)),
                desktop_analyzer::suggested_action(native, sdk, a, b),
                u8::from(desktop_analyzer::progress_gate(native, sdk, a, b, c)),
                desktop_analyzer::token_source(native, sdk, a, b, c, d),
            ];
            println!("{desktop_results:?}");
            let workflow_results = [
                audit_workflow::sdk_record(native, sdk, a),
                audit_workflow::sdk_proposal(native, sdk, a, b, c),
                audit_workflow::sdk_report(native, sdk),
                u8::from(audit_workflow::sdk_destination(native, sdk, a)),
                audit_workflow::gate_filter(native, sdk, a, b),
                audit_workflow::tier_status(native, sdk, a),
                audit_workflow::evidence_requirement(native, sdk, a),
                audit_workflow::candidate_plan(native, sdk, a, b, c, d),
            ];
            println!("{workflow_results:?}");
            let icon_results = [
                u8::from(icon_audit::template(native, sdk)),
                u8::from(icon_audit::ink(native, sdk, a, b)),
                u8::from(icon_audit::svg(native, sdk, a, b, c)),
                u8::from(icon_audit::plate(native, sdk, a)),
                u8::from(icon_audit::missing(native, sdk, a, b)),
                icon_audit::exit(native, sdk, a),
                icon_audit::layer(native, sdk, a, b),
            ];
            println!("{icon_results:?}");
            let probe_results = [
                probe::target(native, sdk, a),
                probe::simulator(native, sdk, a, b, c),
                u8::from(probe::preflight(native, sdk, a, b)),
                u8::from(probe::windows(native, sdk, a, b)),
                probe::web(native, sdk, a),
                probe::posture(native, sdk, a),
                icon_audit::route(native, sdk, a, b, c, d),
                icon_audit::apple(native, sdk, a, b, c),
            ];
            println!("{probe_results:?}");
            let runner_results = [
                audit_runner::lease(native, sdk, a, b, c),
                audit_runner::preflight(native, sdk, a, b, c, d),
                audit_runner::step(native, sdk, a, b, c, d),
                audit_runner::evidence(native, sdk, a, b, c),
                u8::from(audit_runner::commit(native, sdk, a)),
                audit_runner::device(native, sdk, a, b, c),
            ];
            println!("{runner_results:?}");
            let native_results = [
                native_geometry::name(native, sdk, a, b),
                u8::from(native_geometry::action(native, sdk, a)),
                u8::from(native_geometry::large(native, sdk, a, b)),
                u8::from(native_geometry::hidden(native, sdk, a)),
                u8::from(native_geometry::overflow(native, sdk, a, b)),
                u8::from(native_geometry::row(native, sdk, a, b)),
            ];
            println!("{native_results:?}");
            let cli_results = [
                cli_audit::faber_cli_pin_v1(native, sdk, a, b, c),
                u8::from(cli_audit::faber_cli_baseline_v1(native, sdk, a, b, c, d)),
                cli_audit::faber_cli_aggregate_v1(native, sdk, a, b, c),
                cli_audit::audit_exit(native, sdk, a, b, c),
                u8::from(cli_audit::faber_cli_block_v1(native, sdk, a, b, c)),
                cli_audit::hig_exit(native, sdk, a),
                u8::from(cli_audit::faber_cli_shared_v1(native, sdk, a)),
                cli_audit::faber_cli_gate_v1(native, sdk, a),
                u8::from(cli_audit::refresh(native, sdk, a)),
            ];
            println!("{cli_results:?}");
            let repo_results = [
                repo_init::choose([native, sdk, a, b, c, d]),
                u8::from(repo_init::prefix(native, sdk, a)),
                repo_init::url(native, sdk, a),
                repo_init::faber_repo_apple_v1(native, sdk),
                u8::from(repo_init::scheme(native, sdk, a)),
                repo_init::web(native, sdk, a),
                repo_init::linux(native, sdk),
            ];
            println!("{repo_results:?}");
            let scope_results = [
                audit_scope::cap(native, sdk),
                u8::from(audit_scope::exclude(native, sdk, a)),
                u8::from(audit_scope::allow(native, sdk, a, b)),
                u8::from(audit_scope::required(native, sdk, a)),
                u8::from(audit_scope::backend(native, sdk, a)),
                audit_scope::contrast(native, sdk),
                audit_scope::desktop(native, sdk, a),
                u8::from(audit_scope::gap(native, sdk, a)),
                audit_scope::harvest(native, sdk),
                u8::from(audit_scope::faber_digest_adopt_v1(native, sdk, a, b)),
                u8::from(audit_scope::faber_digest_proposed_v1(native, sdk)),
            ];
            println!("{scope_results:?}");
            let render_results = [
                render_checks::issue(native, sdk, a),
                render_checks::landmark(native, sdk),
                u8::from(render_checks::visible(native, sdk, a)),
                u8::from(render_checks::layer(native, sdk)),
                u8::from(render_checks::outline(native, sdk, a)),
                u8::from(render_checks::paint(native, sdk, a)),
                render_checks::font(native, sdk),
                u8::from(render_checks::visible(native, sdk, a)),
                u8::from(render_checks::response(native, sdk)),
                u8::from(render_checks::shell(native, sdk, a)),
            ];
            println!("{render_results:?}");
            let discovery_results = [
                u8::from(audit_discovery::faber_cli_worktree_v1(native, sdk, a)),
                audit_discovery::faber_cli_proof_v1(native, sdk, a),
                u8::from(audit_discovery::faber_cli_folder_v1(native, sdk, a)),
                u8::from(audit_discovery::faber_cli_path_v1(native, sdk)),
                u8::from(audit_discovery::route(native, sdk, a, b)),
                audit_discovery::apple_rule(native, sdk),
                u8::from(audit_discovery::merge(native, sdk)),
                u8::from(audit_discovery::faber_cli_token_order_v1(
                    native, sdk, a, b, c,
                )),
            ];
            println!("{discovery_results:?}");
            let source_results = [
                u8::from(source_checks::swift_path(native, sdk, a)),
                u8::from(source_checks::swift_guard(native, sdk, a)),
                u8::from(source_checks::panel(native, sdk, a, b)),
                u8::from(source_checks::metrics(native, sdk, a)),
                source_checks::severity(native, sdk),
                u8::from(source_checks::font(native, sdk, a)),
                u8::from(source_checks::theme(native, sdk, a)),
                u8::from(source_checks::image(native, sdk)),
                u8::from(source_checks::paste(native, sdk)),
                u8::from(source_checks::label(native, sdk, a, b)),
                source_checks::waiver(native, sdk, a),
            ];
            println!("{source_results:?}");
            let operations_results = [
                u8::from(cli_operations::faber_cmd_init_v1(native, sdk)),
                cli_operations::faber_cmd_selection_v1(native, sdk),
                u8::from(cli_operations::faber_cmd_tray_v1(native, sdk, a, b)),
                cli_operations::faber_cmd_skill_v1(native, sdk, a),
                cli_operations::faber_cmd_parent_v1(native, sdk, a),
                cli_operations::faber_cmd_file_v1(native, sdk, a),
                u8::from(cli_operations::faber_cmd_vm_v1(native, sdk, a)),
                u8::from(cli_operations::faber_cmd_iso_v1(native, sdk, a, b)),
                cli_operations::faber_cmd_ram_v1(native, sdk),
                u8::from(cli_operations::faber_cmd_drift_v1(native, sdk)),
                u8::from(cli_operations::faber_cmd_status_v1(native, sdk, a, b, c)),
                cli_operations::faber_cmd_session_v1(native, sdk, a),
                cli_operations::faber_cmd_cached_v1(native, sdk, a),
            ];
            println!("{operations_results:?}");
            let option_results = [
                cli_operations::faber_cmd_record_v1(native, sdk, a, b),
                u8::from(cli_operations::faber_cmd_mobile_options_v1(
                    native, sdk, a, b,
                )),
                u8::from(cli_operations::faber_cmd_checkpoint_v1(native, sdk)),
                cli_operations::faber_cmd_destination_v1(native, sdk),
                u8::from(cli_operations::faber_cmd_starter_v1(native, sdk)),
                u8::from(cli_operations::faber_cmd_listing_v1(native, sdk)),
            ];
            println!("{option_results:?}");
            let baseline_results = [
                audit_baseline::source(native, sdk),
                u8::from(audit_baseline::budget(native, sdk, a, b)),
                u8::from(audit_baseline::show(native, sdk)),
                u8::from(audit_baseline::platform(native, sdk)),
                audit_baseline::contrast(native, sdk, a),
                audit_baseline::rank(native, sdk),
            ];
            println!("{baseline_results:?}");
            let mcp_results = [
                u8::from(cli_operations::faber_cmd_mcp_error_v1(native, sdk, a, b)),
                cli_operations::faber_cmd_inventory_v1(native, sdk, a, b, c, d),
                cli_operations::faber_cmd_inventory_exit_v1(native, sdk),
                u8::from(cli_operations::faber_cmd_health_v1(native, sdk, a)),
            ];
            println!("{mcp_results:?}");
            let inventory_results = [
                cli_operations::faber_cmd_session_state_v1(native, sdk, a, b),
                u8::from(cli_operations::faber_cmd_diagnostics_v1(native, sdk, a)),
            ];
            println!("{inventory_results:?}");
            let target_results = [
                cli_operations::faber_cmd_target_edit_v1(native, sdk, a, b),
                u8::from(cli_operations::faber_cmd_target_inventory_v1(native, sdk, a)),
            ];
            println!("{target_results:?}");
        }
        return ExitCode::SUCCESS;
    }
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-conformance --json expects measured rubric error muted skip available actool sdk_known below_floor toolkit strict count");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Some([b, r, f, v, e]) = line.ok().and_then(|s| decide(&s)) else {
            eprintln!("Invalid conformance facts");
            return ExitCode::from(2);
        };
        println!(
            "{{\"blocking\":{b},\"audit\":{r},\"freshness\":{f},\"desktop\":{v},\"exit\":{e}}}"
        );
    }
    ExitCode::SUCCESS
}

#[test]
fn validates_flag_domain() {
    assert_eq!(decide("1 0 1 0 0 1 1 1 0 1 1 4"), Some([1, 1, 0, 1, 1]));
    assert_eq!(decide("1 0 1 0 0 1 1 1 0 1 2 4"), None);
    assert_eq!(decide("1 0 1 0 0 1 1 1 0 1 1"), None);
}
