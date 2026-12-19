"""Compare icon metadata and every selected / retained rank in small layer stacks."""
import argparse
import itertools
import json
import subprocess


def cases():
    maximum = (1 << 64) - 1
    for meta in itertools.product((0, 1, maximum), range(2), (0, 1, 6),
                                  (0, 1, 4096, 4097, maximum), range(1, 7), range(3)):
        yield (*meta, 4, 1, 4, 1, 1, 0)
    for n in (*range(8), maximum):
        for selected, dest in itertools.product(range(9), repeat=2):
            for before in range(selected + 1):
                for moving in range(2):
                    limit = selected if moving else n - selected
                    for rank in {0, max(0, limit - 1), max(0, limit), maximum}:
                        yield (1, 1, 6, 1024, 3, 0, n, selected, dest, before, moving, rank)


def main(model, rust):
    states = list(itertools.product(range(2), range(2), range(2), range(4)))
    rows = [(*row, *states[i % len(states)]) for i, row in enumerate(cases())]
    rows.extend((1,1,1,1024,1,0,1,0,0,0,0,0,0,0,0,c) for c in range(256))
    rows.extend((1,1,1,1024,1,0,n,p,0,0,0,0,a,b,c,t)
                for n,p,a,b,c,t in itertools.product((0,5),range(2),range(2),range(2),range(2),(0,4,8,12,29,30,31,255)))
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    def run(*args):
        return subprocess.check_output(args, text=True, input=data, timeout=60).splitlines()
    actual, expected = run(rust, "--json"), run(model)
    if len(actual) != len(rows) or len(expected) != len(rows):
        raise ValueError("incomplete comparison")
    for row, got, want in zip(rows, actual, expected):
        schema, name, targets, canvas, plate, position, deletion, publish, refine, scan, background, install, undo, slug, authorize, launch, timing, safety, fresh, spacing, header, binding, target, startup, preference, starter, recovery, source, preview, job, autosave, advance, receipt, channel, metadata, group, asset, geometry, restore, render, color, compiler, master, mask_name, snapshot, studio_target, render_plan, project_scan, stroke, zone, outside, placement, snap, desktop, contrast, layer, tray_style, work_size, edge_width, cutout, grain, material_steps, ico_dimension, ico_count, tray_asset, variant, zone_size, dock_fit, treatment, visible, cutout_source, flood_step, texture_sample, strip_inset, keep_slot, rank_first, bg_errors, reserve_name, manifest_size, bake_rotation, apple_family, import_kind, alpha_subject, tray_merge, path_arity, svg_operation, svg_paint, svg_depth, relative_component, svg_admit, edit_admit, clock_effect, async_job, init_route, strength_valid, manual_edit, direction, mask_overflow, mask_path, cast_shadow, insert_layer, audit_input, workspace_flag, background_source, layer_role, trim_frame, spec_check, tray_issue, document_slot, restore_asset, loader_kind, loader_asset, loader_svg, loader_raster, loader_label, loader_layer, loader_offset, *pixels = map(int, want.split())
        issues = schema + 2 * name + 4 * targets + 8 * canvas
        if json.loads(got) != dict(issues=issues, plate=plate, position=position,
                                  deletion=deletion, publish=publish, refine=refine, scan=scan, background=background, install=install, undo=undo, slug=slug,
                                  authorize=authorize, launch=launch, timing=timing, safety=safety, fresh=fresh, spacing=spacing,
                                  header=header, binding=binding, target=target, startup=startup, preference=preference, starter=starter, recovery=recovery,
                                  source=source, preview=preview, job=job, autosave=autosave,
                                  advance=advance, receipt=receipt, channel=channel, metadata=metadata, pixels=pixels,
                                  group=group, asset=asset, geometry=geometry, restore=restore, render=render,
                                  color=color, compiler=compiler, master=master, mask_name=mask_name,
                                  snapshot=snapshot, studio_target=studio_target, render_plan=render_plan, project_scan=project_scan,
                                  stroke=stroke,zone=zone,outside=outside,placement=placement,snap=snap,desktop=desktop,contrast=contrast,
                                  layer=layer,tray_style=tray_style,work_size=work_size,edge_width=edge_width,cutout=cutout,grain=grain,material_steps=material_steps,ico_dimension=ico_dimension,ico_count=ico_count,tray_asset=tray_asset,variant=variant,zone_size=zone_size,dock_fit=dock_fit,treatment=treatment,visible=visible,cutout_source=cutout_source,flood_step=flood_step,texture_sample=texture_sample,strip_inset=strip_inset,keep_slot=keep_slot,rank_first=rank_first,bg_errors=bg_errors,reserve_name=reserve_name,manifest_size=manifest_size,bake_rotation=bake_rotation,apple_family=apple_family,import_kind=import_kind,alpha_subject=alpha_subject,tray_merge=tray_merge,path_arity=path_arity,svg_operation=svg_operation,svg_paint=svg_paint,svg_depth=svg_depth,relative_component=relative_component,svg_admit=svg_admit,edit_admit=edit_admit,clock_effect=clock_effect,async_job=async_job,init_route=init_route,strength_valid=strength_valid,manual_edit=manual_edit,direction=direction,mask_overflow=mask_overflow,mask_path=mask_path,cast_shadow=cast_shadow,insert_layer=insert_layer,audit_input=audit_input,workspace_flag=workspace_flag,background_source=background_source,layer_role=layer_role,trim_frame=trim_frame,spec_check=spec_check,tray_issue=tray_issue,document_slot=document_slot,restore_asset=restore_asset,
                                  loader_kind=loader_kind,loader_asset=loader_asset,loader_svg=loader_svg,loader_raster=loader_raster,loader_label=loader_label,loader_layer=loader_layer,loader_offset=loader_offset):
            raise ValueError((row, want, got))
    print(json.dumps({"ok": True, "iconCases": len(rows)}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--rust", required=True)
    args = parser.parse_args()
    main(args.model, args.rust)
