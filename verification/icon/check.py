"""Compare icon metadata, plates, and layer rank reordering against frozen vectors, production Rust, and live mutants."""
import argparse
import itertools
import json
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
VERIF = HERE.parent
for p in (str(HERE), str(VERIF)):
    if p not in sys.path:
        sys.path.insert(0, p)

import crate_replay
import oracle

MUTATIONS = {
    "issueSchema": ("u8::from(schema == 0)", "u8::from(schema != 0)"),
    "issueName": ("u8::from(name_present != 1)", "u8::from(name_present == 1)"),
    "issueTargets": ("u8::from(targets == 0)", "u8::from(targets != 0)"),
    "issueCanvas": ("!(1..=MAX_CANVAS).contains(&canvas)", "!(0..=MAX_CANVAS).contains(&canvas)"),
    "plateStyle": ("style == 2 || (style == 0 && matches!(platform, 1 | 2 | 5))", "style == 2 || (style == 0 && matches!(platform, 1 | 2))"),
    "rankBounds": ("if gap > kept {", "if gap >= kept {"),
    "rankMoving": ("1 if rank < selected => gap + rank,", "1 if rank < selected => rank,"),
    "rankKeptShift": ("0 if rank < kept => rank + selected,", "0 if rank < kept => rank,"),
}

KEYS = (
    "plate", "position", "deletion", "publish", "refine", "scan", "background", "install", "undo", "slug",
    "authorize", "launch", "timing", "safety", "fresh", "spacing", "header", "binding", "target", "startup",
    "preference", "starter", "recovery", "source", "preview", "job", "autosave", "advance", "receipt",
    "channel", "metadata", "group", "asset", "geometry", "restore", "render", "color", "compiler", "master",
    "mask_name", "snapshot", "studio_target", "render_plan", "project_scan", "stroke", "zone", "outside",
    "placement", "snap", "desktop", "contrast", "layer", "tray_style", "work_size", "edge_width", "cutout",
    "grain", "material_steps", "ico_dimension", "ico_count", "tray_asset", "variant", "zone_size", "dock_fit",
    "treatment", "visible", "cutout_source", "flood_step", "texture_sample", "strip_inset", "keep_slot",
    "rank_first", "bg_errors", "reserve_name", "manifest_size", "bake_rotation", "apple_family", "import_kind",
    "alpha_subject", "tray_merge", "path_arity", "svg_operation", "svg_paint", "svg_depth", "relative_component",
    "svg_admit", "edit_admit", "clock_effect", "async_job", "init_route", "strength_valid", "manual_edit",
    "direction", "mask_overflow", "mask_path", "cast_shadow", "insert_layer", "audit_input", "workspace_flag",
    "background_source", "layer_role", "trim_frame", "spec_check", "tray_issue", "document_slot", "restore_asset",
    "loader_kind", "loader_asset", "loader_svg", "loader_raster", "loader_label", "loader_layer", "loader_offset",
)


def vector_to_dict(vals):
    schema, name, targets, canvas, *rest = vals
    issues = schema + 2 * name + 4 * targets + 8 * canvas
    out = {"issues": issues}
    for key, val in zip(KEYS, rest[:len(KEYS)]):
        out[key] = val
    out["pixels"] = rest[len(KEYS):]
    return out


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


def run_model_compare(model, rust):
    states = list(itertools.product(range(2), range(2), range(2), range(4)))
    rows = [(*row, *states[i % len(states)]) for i, row in enumerate(cases())]
    rows.extend((1, 1, 1, 1024, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, c) for c in range(256))
    rows.extend(
        (1, 1, 1, 1024, 1, 0, n, p, 0, 0, 0, 0, a, b, c, t)
        for n, p, a, b, c, t in itertools.product((0, 5), range(2), range(2), range(2), range(2), (0, 4, 8, 12, 29, 30, 31, 255))
    )
    data = "".join(" ".join(map(str, row)) + "\n" for row in rows)

    def run(*args):
        return subprocess.check_output(args, text=True, input=data, timeout=60).splitlines()

    actual, expected = run(rust, "--json"), run(model)
    if len(actual) != len(rows) or len(expected) != len(rows):
        raise ValueError("incomplete comparison")
    for row, got, want in zip(rows, actual, expected):
        if json.loads(got) != vector_to_dict(list(map(int, want.split()))):
            raise ValueError((row, want, got))
    print(json.dumps({"ok": True, "iconCases": len(rows)}))


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    raw_vectors = json.loads((HERE / "vectors.json").read_bytes())
    expected = [vector_to_dict(v) for v in raw_vectors]
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="icon",
        bin_name="faber-icon",
        cli_args=["--json"],
        source_rel="core/icon/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model")
    parser.add_argument("--rust")
    args = parser.parse_args()
    if args.model or args.rust:
        if not (args.model and args.rust):
            raise SystemExit("Both --model and --rust are required together")
        run_model_compare(args.model, args.rust)
    else:
        check_local()
