use faber_icon::*;
use std::io::{self, BufRead};
use std::process::ExitCode;

fn decide(row: &str) -> Option<([u64; 114], [u16; 17])> {
    let mut fields = row.split_ascii_whitespace();
    let mut input = [0u64; 16];
    for value in &mut input[..if fields.clone().count() == 12 { 12 } else { 16 }] {
        *value = fields.next()?.parse().ok()?;
    }
    let [schema, name, targets, canvas, platform, style, count, selected, dest, before, moving, rank, current, enabled, overridden, code] =
        input;
    if fields.next().is_some()
        || name > 1
        || !(1..=6).contains(&platform)
        || style > 2
        || moving > 1
        || current > 1
        || enabled > 1
        || overridden > 1
        || code > 255
    {
        return None;
    }
    Some((
        [
            faber_icon_issues_v1(schema, name as u8, targets, canvas).into(),
            faber_icon_plate_v1(platform as u8, style as u8).into(),
            faber_icon_rank_v1(count, selected, dest, before, moving as u8, rank),
            document::deletion(count, selected, dest),
            document::publish(name != 0, moving != 0, style != 0).into(),
            studio::refinement(current == 1, enabled == 1, overridden == 1, code as u8) as u64,
            studio::link(
                current == 1,
                enabled == 1,
                overridden == 1,
                moving == 1,
                false,
                false,
                false,
            )
            .scan
            .into(),
            edit::background(count, selected, current == 1, enabled == 1, overridden == 1) as u64,
            publication::install(current != 0, enabled != 0, style, overridden != 0) as u64,
            publication::undo(current != 0, enabled != 0, overridden != 0) as u64,
            publication::slug_byte(code as u8) as u64,
            fixture::faber_icon_authorize_v1(current == 1, enabled == 1, count, overridden == 1)
                as u64,
            fixture::launch(current == 1, enabled == 1, overridden == 1) as u64,
            fixture::faber_icon_timing_v1(count, selected, code, current == 1, enabled == 1) as u64,
            fixture::faber_icon_safety_v1(current == 1, enabled == 1, overridden == 1) as u64,
            fixture::faber_icon_fresh_v1(count, selected) as u64,
            fixture::faber_icon_spacing_v1(code) as u64,
            icon_manifest::header(schema, current == 1, selected, enabled == 1) as u64,
            icon_manifest::binding(
                current == 1,
                enabled == 1,
                overridden == 1,
                count,
                moving == 1,
            ) as u64,
            icon_manifest::target(current == 1, enabled == 1) as u64,
            session::faber_icon_startup_v1(current == 1, enabled == 1) as u64,
            session::preference([current == 1, enabled == 1, overridden == 1, moving == 1]) as u64,
            session::starter(code) as u64,
            session::recovery_asset(current == 1, enabled == 1, overridden == 1) as u64,
            session::faber_icon_starter_v1(current == 1, enabled == 1) as u64,
            session::faber_icon_preview_source_v1(current == 1, enabled == 1, overridden == 1)
                as u64,
            session::faber_icon_preview_job_v1(code) as u64,
            session::faber_icon_autosave_v1(current == 1, enabled == 1, overridden == 1) as u64,
            document_host::advance(current == 1, enabled == 1, overridden == 1) as u64,
            document_host::receipt(current == 1, enabled == 1, overridden == 1) as u64,
            document_host::channel(current == 1, enabled == 1, overridden == 1, moving == 1) as u64,
            document_host::faber_icon_metadata_v1(current == 1, enabled == 1) as u64,
            artwork::background_group(current == 1, enabled == 1, overridden == 1, moving == 1)
                as u64,
            artwork::asset_name(current == 1, enabled == 1, overridden == 1, moving == 1) as u64,
            artwork::geometry(current == 1, enabled == 1, overridden == 1) as u64,
            artwork::faber_icon_restore_action_v1(current == 1, enabled == 1) as u64,
            artwork::faber_icon_render_current_v1(current == 1, enabled == 1, overridden == 1)
                as u64,
            artwork::color_source(code as u8) as u64,
            artwork::faber_icon_compiler_v1(current == 1, enabled == 1) as u64,
            artwork::faber_icon_master_v1(current == 1, enabled == 1, overridden == 1) as u64,
            artwork::faber_icon_mask_name_v1(code as usize) as u64,
            artwork::snapshot(current == 1, enabled == 1, overridden == 1) as u64,
            artwork::studio_target(code as u8, current == 1) as u64,
            artwork::render_plan(current == 1, enabled == 1, overridden == 1) as u64,
            artwork::faber_icon_scan_v1(current == 1, enabled == 1) as u64,
            optics::stroke(code, count) as u64,
            optics::alpha_zone(code, count, selected) as u64,
            optics::outside(code, count, current == 1, enabled == 1) as u64,
            optics::placement(current == 1, enabled == 1, overridden == 1) as u64,
            optics::snap(code) as u64,
            optics::desktop(current == 1, enabled == 1, platform as u8, code) as u64,
            optics::contrast(code) as u64,
            tray::layer(current == 1, enabled == 1) as u64,
            tray::tray_style(current == 1, code as u8) as u64,
            tray::work_size(count, code as u8),
            tray::edge_width(code) as u64,
            tray::cutout(code, enabled == 1, count, selected) as u64,
            material::grain(code, enabled == 1) as u64,
            material::material_steps(platform) as u64,
            export::faber_icon_ico_dimension_v1(count as usize, selected as usize) as u64,
            export::faber_icon_ico_count_v1(code as usize) as u64,
            export::faber_icon_tray_asset_v1(current == 1, enabled == 1) as u64,
            export::faber_icon_variant_v1(code as u8, enabled == 1, overridden == 1) as u64,
            (compositor::faber_icon_platform_v1(code as u8, 1., 1.).safe * 1000.).round() as u64,
            compositor::dock_fit(current == 1, enabled == 1, overridden == 1) as u64,
            compositor::faber_icon_treatment_v1(code as u8, enabled == 1) as u64,
            compositor::faber_icon_visible_v1(current == 1, enabled == 1) as u64,
            texture::faber_icon_cutout_source_v1(current == 1, enabled == 1, overridden == 1)
                as u64,
            texture::flood_step(current == 1, enabled == 1, overridden == 1) as u64,
            texture::texture_sample(code as u8, current == 1) as u64,
            texture::strip_inset(code as usize) as u64,
            icon_discovery::keep_slot(current == 1, count, enabled == 1) as u64,
            icon_discovery::faber_icon_raster_rank_v1(code, platform, count, selected) as u64,
            bundle::faber_icon_gradient_errors_v1(
                current == 1,
                enabled == 1,
                if overridden == 1 { 0. } else { f64::NAN },
            ) as u64,
            bundle::faber_icon_reserve_v1(current == 1, enabled == 1, overridden == 1) as u64,
            bundle::faber_icon_manifest_size_v1(count, selected) as u64,
            bundle::faber_icon_bake_v1(code as f64 / 1000.) as u64,
            apple_slots::apple_family(platform as u8, code as usize) as u64,
            studio::faber_icon_import_kind_v1(current == 1, enabled == 1, overridden == 1) as u64,
            studio::alpha_subject(code) as u64,
            studio::faber_icon_tray_merge_v1(current == 1, enabled == 1, overridden == 1) as u64,
            svg::path_arity(code as u8) as u64,
            svg::operation(current == 1, enabled == 1, overridden == 1) as u64,
            svg::paint(current == 1, enabled == 1, overridden == 1) as u64,
            svg::depth(code as usize) as u64,
            host_input::component(current == 1, enabled == 1, overridden == 1) as u64,
            host_input::admit_svg(current == 1, enabled == 1, overridden == 1) as u64,
            host_input::edit_admit(current == 1, platform as u8, count, selected, enabled == 1)
                as u64,
            workspace::clock_effect(code as u8) as u64,
            workspace::async_job(current == 1, code as u8, enabled == 1) as u64,
            host_input::faber_icon_init_route_v1(current == 1, enabled == 1, overridden == 1)
                as u64,
            host_input::strength_valid(current == 1, enabled == 1) as u64,
            host_input::faber_icon_manual_v1(current == 1, enabled == 1) as u64,
            host_input::direction(current == 1, enabled == 1) as u64,
            host_input::faber_icon_overflow_kind_v1(code as u8) as u64,
            compositor::faber_icon_mask_path_v1(code as _) as u64,
            compositor::cast_shadow(code as _, current == 1) as u64,
            workspace::faber_icon_admit_layer_v1(current == 1, enabled == 1, overridden == 1)
                as u64,
            optics::faber_icon_audit_input_v1(current == 1, enabled == 1, overridden == 1) as u64,
            workspace::workspace_flag(current == 1, enabled == 1, overridden == 1) as u64,
            compositor::faber_icon_bg_source_v1(current == 1, enabled == 1) as u64,
            compositor::faber_icon_layer_role_v1(selected as _, count as _) as u64,
            optics::faber_icon_trim_frame_v1(current == 1, enabled == 1) as u64,
            project_checks::spec_check(code as _, current == 1, enabled == 1) as u64,
            project_checks::tray_issue(current == 1, enabled == 1, overridden == 1) as u64,
            workspace::faber_icon_document_slot_v1(code as _, current == 1, enabled == 1) as u64,
            workspace::faber_icon_restore_asset_v1(current == 1, enabled == 1) as u64,
            loader::faber_icon_loader_kind_v1(
                current == 1,
                enabled == 1,
                overridden == 1,
                moving == 1,
            ) as u64,
            loader::loader_asset(current == 1, enabled == 1, overridden == 1, moving == 1) as u64,
            loader::faber_icon_loader_svg_v1(current == 1, enabled == 1, overridden == 1) as u64,
            loader::faber_icon_loader_raster_v1(
                current == 1,
                enabled == 1,
                overridden == 1,
                moving == 1,
            ) as u64,
            loader::faber_icon_loader_label_v1(current == 1) as u64,
            loader::loader_layer(current == 1, enabled == 1) as u64,
            loader::loader_offset(current == 1, enabled == 1) as u64,
        ],
        std::array::from_fn(|i| rendition::faber_icon_rendition_v1(i as u8, code as usize).pixels),
    ))
}

fn run_live_reload_json() -> ExitCode {
    for line in io::stdin().lock().lines() {
        let Ok(row) = line else {
            return ExitCode::from(2);
        };
        let vals: Result<Vec<u64>, _> = row.split_ascii_whitespace().map(|s| s.parse()).collect();
        let Ok(vals) = vals else {
            return ExitCode::from(2);
        };
        if vals.first() == Some(&0) && vals.len() == 7 && vals[1..].iter().all(|&v| v <= 1) {
            let plan = faber_icon_external_event_v1(
                vals[1] == 1,
                vals[2] == 1,
                vals[3] == 1,
                vals[4] == 1,
                vals[5] == 1,
                vals[6] == 1,
            );
            println!(
                "{{\"kind\":0,\"action\":{},\"cancel_autosave\":{},\"render_preview_only\":{},\"clear_error\":{},\"error_kind\":{}}}",
                plan.action, plan.cancel_autosave, plan.render_preview_only, plan.clear_error, plan.error_kind
            );
        } else if vals.first() == Some(&1) && vals.len() == 4 && vals[1..].iter().all(|&v| v <= 1) {
            let plan = faber_icon_autosave_outcome_v1(vals[1] == 1, vals[2] == 1, vals[3] == 1);
            println!(
                "{{\"kind\":1,\"update_last_disk_digest\":{},\"clear_local_dirty\":{},\"record_self_digest\":{}}}",
                plan.update_last_disk_digest, plan.clear_local_dirty, plan.record_self_digest
            );
        } else {
            eprintln!("Invalid live reload facts");
            return ExitCode::from(2);
        }
    }
    ExitCode::SUCCESS
}

fn main() -> ExitCode {
    if std::env::args().skip(1).eq(["--live-reload-json"]) {
        return run_live_reload_json();
    }
    if !std::env::args().skip(1).eq(["--json"]) {
        eprintln!("faber-icon --json expects schema name_present targets canvas platform style count selected destination before moving rank");
        return ExitCode::from(2);
    }
    for line in io::stdin().lock().lines() {
        let Some((
            [issues, plate, position, deletion, publish, refine, scan, background, install, undo, slug, authorize, launch, timing, safety, fresh, spacing, header, binding, target, startup, preference, starter, recovery, source, preview, job, autosave, advance, receipt, channel, metadata, group, asset, geometry, restore, render, color, compiler, master, mask_name, snapshot, studio_target, render_plan, project_scan, stroke, zone, outside, placement, snap, desktop, contrast, layer, tray_style, work_size, edge_width, cutout, grain, material_steps, ico_dimension, ico_count, tray_asset, variant, zone_size, dock_fit, treatment, visible, cutout_source, flood_step, texture_sample, strip_inset, keep_slot, rank_first, bg_errors, reserve_name, manifest_size, bake_rotation, apple_family, import_kind, alpha_subject, tray_merge, path_arity, svg_operation, svg_paint, svg_depth, relative_component, svg_admit, edit_admit, clock_effect, async_job, init_route, strength_valid, manual_edit, direction, mask_overflow, mask_path, cast_shadow, insert_layer, audit_input, workspace_flag, background_source, layer_role, trim_frame, spec_check, tray_issue, document_slot, restore_asset, loader_kind, loader_asset, loader_svg, loader_raster, loader_label, loader_layer, loader_offset],
            pixels,
        )) = line.ok().and_then(|s| decide(&s))
        else {
            eprintln!("Invalid icon facts");
            return ExitCode::from(2);
        };
        println!("{{\"issues\":{issues},\"plate\":{plate},\"position\":{position},\"deletion\":{deletion},\"publish\":{publish},\"refine\":{refine},\"scan\":{scan},\"background\":{background},\"install\":{install},\"undo\":{undo},\"slug\":{slug},\"authorize\":{authorize},\"launch\":{launch},\"timing\":{timing},\"safety\":{safety},\"fresh\":{fresh},\"spacing\":{spacing},\"header\":{header},\"binding\":{binding},\"target\":{target},\"startup\":{startup},\"preference\":{preference},\"starter\":{starter},\"recovery\":{recovery},\"source\":{source},\"preview\":{preview},\"job\":{job},\"autosave\":{autosave},\"advance\":{advance},\"receipt\":{receipt},\"channel\":{channel},\"metadata\":{metadata},\"group\":{group},\"asset\":{asset},\"geometry\":{geometry},\"restore\":{restore},\"render\":{render},\"color\":{color},\"compiler\":{compiler},\"master\":{master},\"mask_name\":{mask_name},\"snapshot\":{snapshot},\"studio_target\":{studio_target},\"render_plan\":{render_plan},\"project_scan\":{project_scan},\"stroke\":{stroke},\"zone\":{zone},\"outside\":{outside},\"placement\":{placement},\"snap\":{snap},\"desktop\":{desktop},\"contrast\":{contrast},\"layer\":{layer},\"tray_style\":{tray_style},\"work_size\":{work_size},\"edge_width\":{edge_width},\"cutout\":{cutout},\"grain\":{grain},\"material_steps\":{material_steps},\"ico_dimension\":{ico_dimension},\"ico_count\":{ico_count},\"tray_asset\":{tray_asset},\"variant\":{variant},\"zone_size\":{zone_size},\"dock_fit\":{dock_fit},\"treatment\":{treatment},\"visible\":{visible},\"cutout_source\":{cutout_source},\"flood_step\":{flood_step},\"texture_sample\":{texture_sample},\"strip_inset\":{strip_inset},\"keep_slot\":{keep_slot},\"rank_first\":{rank_first},\"bg_errors\":{bg_errors},\"reserve_name\":{reserve_name},\"manifest_size\":{manifest_size},\"bake_rotation\":{bake_rotation},\"apple_family\":{apple_family},\"import_kind\":{import_kind},\"alpha_subject\":{alpha_subject},\"tray_merge\":{tray_merge},\"path_arity\":{path_arity},\"svg_operation\":{svg_operation},\"svg_paint\":{svg_paint},\"svg_depth\":{svg_depth},\"relative_component\":{relative_component},\"svg_admit\":{svg_admit},\"edit_admit\":{edit_admit},\"clock_effect\":{clock_effect},\"async_job\":{async_job},\"init_route\":{init_route},\"strength_valid\":{strength_valid},\"manual_edit\":{manual_edit},\"direction\":{direction},\"mask_overflow\":{mask_overflow},\"mask_path\":{mask_path},\"cast_shadow\":{cast_shadow},\"insert_layer\":{insert_layer},\"audit_input\":{audit_input},\"workspace_flag\":{workspace_flag},\"background_source\":{background_source},\"layer_role\":{layer_role},\"trim_frame\":{trim_frame},\"spec_check\":{spec_check},\"tray_issue\":{tray_issue},\"document_slot\":{document_slot},\"restore_asset\":{restore_asset},\"loader_kind\":{loader_kind},\"loader_asset\":{loader_asset},\"loader_svg\":{loader_svg},\"loader_raster\":{loader_raster},\"loader_label\":{loader_label},\"loader_layer\":{loader_layer},\"loader_offset\":{loader_offset},\"pixels\":{pixels:?}}}");
    }
    ExitCode::SUCCESS
}

#[test]
fn validates_ids() {
    assert_eq!(
        decide("1 1 1 4096 3 2 4 1 4 1 1 0").map(|x| x.0),
        Some([
            0, 1, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 3, 1, 3, 0, 0, 2, 1, 1, 1, 4, 1, 0, 0, 0, 1, 0, 0,
            0, 0, 3, 0, 0, 1, 1, 0, 4, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0, 4, 2, 0, 1,
            2, 0, 1, 1, 0, 0, 0, 0, 1, 4, 0, 0, 0, 0, 1, 7, 1, 2, 0, 4, 4, 0, 0, 0, 0, 0, 1, 1, 0,
            1, 0, 0, 2, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 7, 0, 0, 2, 0, 2, 1, 0, 0, 0
        ])
    );
    assert_eq!(decide("1 1 1 4096 7 2 4 1 4 1 1 0"), None);
}
