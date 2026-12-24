"""Independent Python oracle for Faber Stage: stage_mock (#2973).

Derived strictly from the prose RFC contract in:
  dev-docs/FABER_STAGE_NATIVE_MOCK_STUDIO_RFC_2026-12-24.md (Section 4)

Functions (kinds 0..6):
  0: stage_schema_check(schema_ver, root_present, unknown_kind_count, max_depth, node_count, variant_count, dup_variant_count, epoch_valid)
  1: stage_node_kind_check(kind, is_container, child_count, max_children)
  2: stage_variant_resolve(accepted, variant_count, requested_idx, fallback_idx)
  3: stage_generation_fence(current_gen, incoming_gen, source_epoch_ok, same_screen)
  4: stage_theme_locale_check(theme, locale, scale_x10, width, height)
  5: stage_export_purity_guard(accepted, source_mutated, deterministic_ast, contains_html, contains_magic_number, has_unguarded_glass)
  6: stage_hotswap_gate(ext_is_swift, has_import_swiftui, has_forbidden_call, file_bytes, max_bytes, compile_ok)
"""
import argparse
import hashlib
import itertools
import json
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent


def ref_stage_schema_check(
    schema_ver,
    root_present,
    unknown_kind_count,
    max_depth,
    node_count,
    variant_count,
    dup_variant_count,
    epoch_valid,
):
    if schema_ver != 1:
        return 1
    if root_present != 1:
        return 2
    if unknown_kind_count > 0:
        return 3
    if max_depth > 12:
        return 4
    if node_count == 0 or node_count > 256:
        return 5
    if variant_count == 0 or variant_count > 8 or dup_variant_count > 0:
        return 6
    if epoch_valid != 1:
        return 7
    return 0


def ref_stage_node_kind_check(kind, is_container, child_count, max_children):
    if kind > 21:
        return 1
    if is_container > 1:
        return 2
    if is_container == 0 and child_count > 0:
        return 2
    if max_children == 0 or max_children > 64:
        return 3
    if is_container == 1 and child_count > max_children:
        return 4
    return 0


def ref_stage_variant_resolve(accepted, variant_count, requested_idx, fallback_idx):
    if accepted != 1 or variant_count == 0 or variant_count > 8:
        return 255
    if requested_idx < variant_count:
        return requested_idx
    if fallback_idx < variant_count:
        return fallback_idx
    return 0


def ref_stage_generation_fence(current_gen, incoming_gen, source_epoch_ok, same_screen):
    if source_epoch_ok != 1:
        return 0
    if same_screen != 1:
        return 1
    if incoming_gen < current_gen:
        return 2
    if incoming_gen == current_gen:
        return 3
    return 4


def ref_stage_theme_locale_check(theme, locale, scale_x10, width, height):
    if theme > 1:
        return 1
    if locale > 2:
        return 2
    if scale_x10 not in (10, 20, 30):
        return 3
    if width < 320 or width > 3840 or height < 240 or height > 2160:
        return 4
    return 0


def ref_stage_export_purity_guard(
    accepted,
    source_mutated,
    deterministic_ast,
    contains_html,
    contains_magic_number,
    has_unguarded_glass,
):
    if accepted != 1:
        return 1
    if source_mutated != 0:
        return 2
    if deterministic_ast != 1:
        return 3
    if contains_html != 0:
        return 4
    if contains_magic_number != 0:
        return 5
    if has_unguarded_glass != 0:
        return 6
    return 0


def ref_stage_hotswap_gate(
    ext_is_swift,
    has_import_swiftui,
    has_forbidden_call,
    file_bytes,
    max_bytes,
    compile_ok,
):
    if ext_is_swift != 1:
        return 1
    if has_import_swiftui != 1:
        return 2
    if has_forbidden_call != 0:
        return 3
    if max_bytes == 0 or max_bytes > 262144 or file_bytes == 0 or file_bytes > max_bytes:
        return 4
    if compile_ok != 1:
        return 5
    return 0


FUNCS = {
    0: ref_stage_schema_check,
    1: ref_stage_node_kind_check,
    2: ref_stage_variant_resolve,
    3: ref_stage_generation_fence,
    4: ref_stage_theme_locale_check,
    5: ref_stage_export_purity_guard,
    6: ref_stage_hotswap_gate,
}


def cases():
    rows = []
    # Kind 0: stage_schema_check
    for sv, rp, uk, md, nc, vc, dv, ev in itertools.product(
        (0, 1, 2),
        (0, 1),
        (0, 1),
        (0, 12, 13),
        (0, 1, 256, 257),
        (0, 3, 9),
        (0, 1),
        (0, 1),
    ):
        # Keep representative cross-product compact & deterministic while hitting every branch/boundary.
        if sv != 1 and (rp != 1 or uk != 0 or md > 0 or nc > 1 or vc > 3 or dv > 0 or ev != 1):
            continue
        if rp == 0 and (uk != 0 or md > 0 or nc > 1 or vc > 3 or dv > 0 or ev != 1):
            continue
        rows.append([0, sv, rp, uk, md, nc, vc, dv, ev])
    # Kind 1: stage_node_kind_check
    for kind, is_c, cc, mc in itertools.product(
        (0, 9, 10, 21, 22),
        (0, 1, 2),
        (0, 1, 8, 64, 65),
        (0, 8, 64, 65),
    ):
        rows.append([1, kind, is_c, cc, mc])
    # Kind 2: stage_variant_resolve
    for acc, vc, req, fb in itertools.product(
        (0, 1),
        (0, 1, 3, 8, 9),
        (0, 1, 2, 3, 9),
        (0, 1, 2, 9),
    ):
        rows.append([2, acc, vc, req, fb])
    # Kind 3: stage_generation_fence
    for cur, inc, ep, same in itertools.product(
        (0, 1, 5, 100),
        (0, 1, 5, 100, 101),
        (0, 1),
        (0, 1),
    ):
        rows.append([3, cur, inc, ep, same])
    # Kind 4: stage_theme_locale_check
    for th, loc, sc, w, h in itertools.product(
        (0, 1, 2),
        (0, 1, 2, 3),
        (0, 10, 20, 30, 40),
        (319, 320, 1120, 3840, 3841),
        (239, 240, 720, 2160, 2161),
    ):
        if th > 1 and (loc > 0 or sc != 20 or w != 1120 or h != 720):
            continue
        if loc > 2 and (th != 0 or sc != 20 or w != 1120 or h != 720):
            continue
        rows.append([4, th, loc, sc, w, h])
    # Kind 5: stage_export_purity_guard
    for acc, sm, det, html, mag, gl in itertools.product(
        (0, 1), (0, 1), (0, 1), (0, 1), (0, 1), (0, 1)
    ):
        rows.append([5, acc, sm, det, html, mag, gl])
    # Kind 6: stage_hotswap_gate
    for sw, imp, forb, fb, mb, cok in itertools.product(
        (0, 1),
        (0, 1),
        (0, 1),
        (0, 1, 2048, 262144, 262145),
        (0, 4096, 262144, 262145),
        (0, 1),
    ):
        if sw == 0 and (imp != 1 or forb != 0 or fb != 2048 or mb != 262144 or cok != 1):
            continue
        if imp == 0 and (forb != 0 or fb != 2048 or mb != 262144 or cok != 1):
            continue
        rows.append([6, sw, imp, forb, fb, mb, cok])
    return rows


def eval_row(row):
    kind = row[0]
    return [kind, FUNCS[kind](*row[1:])]


def distinguishing_traces():
    traces = [
        {
            "id": "ce_unknown_node_rejected",
            "desc": "Schema with unknown node kind count=1 is rejected with code 3",
            "input": [0, 1, 1, 1, 3, 12, 3, 0, 1],
            "expected": [0, 3],
        },
        {
            "id": "ce_depth_13_rejected",
            "desc": "Tree exceeding max depth 12 is rejected with code 4",
            "input": [0, 1, 1, 0, 13, 20, 3, 0, 1],
            "expected": [0, 4],
        },
        {
            "id": "ce_dup_variant_rejected",
            "desc": "Duplicate variant IDs are rejected with code 6",
            "input": [0, 1, 1, 0, 4, 20, 3, 1, 1],
            "expected": [0, 6],
        },
        {
            "id": "ce_leaf_with_child_rejected",
            "desc": "Leaf node carrying children is rejected with code 2",
            "input": [1, 10, 0, 1, 16],
            "expected": [1, 2],
        },
        {
            "id": "ce_unaccepted_variant_sentinel",
            "desc": "Variant resolver returns 255 fail-closed when schema not accepted",
            "input": [2, 0, 3, 0, 0],
            "expected": [2, 255],
        },
        {
            "id": "ce_stale_frame_fenced",
            "desc": "Incoming frame generation 4 < current 5 is rejected as STALE_FRAME (2)",
            "input": [3, 5, 4, 1, 1],
            "expected": [3, 2],
        },
        {
            "id": "ce_html_export_denied",
            "desc": "Non-native HTML emission is blocked with code 4",
            "input": [5, 1, 0, 1, 1, 0, 0],
            "expected": [5, 4],
        },
        {
            "id": "ce_hotswap_forbidden_call_denied",
            "desc": "Hot-swap file containing forbidden call is blocked with code 3",
            "input": [6, 1, 1, 1, 1024, 262144, 1],
            "expected": [6, 3],
        },
    ]
    for t in traces:
        got = eval_row(t["input"])
        assert got == t["expected"], f"trace {t['id']}: want {t['expected']} got {got}"
    return traces


def self_test():
    # Every valid schema with bounds satisfied returns 0
    assert ref_stage_schema_check(1, 1, 0, 12, 256, 8, 0, 1) == 0
    # Monotonic fence trichotomy
    assert ref_stage_generation_fence(5, 4, 1, 1) == 2
    assert ref_stage_generation_fence(5, 5, 1, 1) == 3
    assert ref_stage_generation_fence(5, 6, 1, 1) == 4
    # Variant resolution always in range when accepted and count in 1..8
    for vc in range(1, 9):
        for req in range(12):
            for fb in range(12):
                r = ref_stage_variant_resolve(1, vc, req, fb)
                assert 0 <= r < vc
    # Theme/locale valid scales strictly {10, 20, 30}
    for s in (10, 20, 30):
        assert ref_stage_theme_locale_check(1, 1, s, 1120, 720) == 0
    assert ref_stage_theme_locale_check(1, 1, 15, 1120, 720) == 3
    traces = distinguishing_traces()
    return {"ok": True, "domain": "stage_mock", "cases": len(cases()), "traces": len(traces)}


def verify_binary(binary_path: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, r)) + "\n" for r in rows)
    out = subprocess.check_output([binary_path], input=stdin_data, text=True, timeout=120).splitlines()
    if len(out) != len(rows):
        raise SystemExit(f"truncated output: {len(out)} != {len(rows)}")
    expected = [eval_row(r) for r in rows]
    actual = [[int(x) for x in line.split()] for line in out]
    for i, (r, w, g) in enumerate(zip(rows, expected, actual)):
        if w != g:
            raise SystemExit(f"DIVERGENCE at case {i} ({r}): oracle={w} binary={g}")
    return expected


def verify_frozen():
    vec_path = HERE / "vectors.json"
    sha_path = HERE / "vectors.json.sha256"
    raw = vec_path.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    recorded = sha_path.read_text().strip().split()[0]
    if digest != recorded:
        raise SystemExit(f"SHA mismatch: computed={digest} recorded={recorded}")
    frozen = json.loads(raw)
    expected = [eval_row(r) for r in cases()]
    if frozen != expected:
        raise SystemExit("Frozen vectors diverge from independent oracle")
    traces = distinguishing_traces()
    return {"ok": True, "domain": "stage_mock", "cases": len(frozen), "traces": len(traces), "vectorsSha256": digest}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--self-test", action="store_true")
    p.add_argument("--binary")
    p.add_argument("--freeze", action="store_true")
    p.add_argument("--verify-frozen", action="store_true")
    p.add_argument("--emit-traces", action="store_true")
    args = p.parse_args()
    if args.self_test:
        print(json.dumps(self_test(), indent=2))
    elif args.emit_traces:
        print(json.dumps(distinguishing_traces(), indent=2))
    elif args.binary:
        self_test()
        expected = verify_binary(args.binary)
        if args.freeze:
            payload = (json.dumps(expected, separators=(",", ":")) + "\n").encode("utf-8")
            (HERE / "vectors.json").write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()
            (HERE / "vectors.json.sha256").write_text(f"{digest}  vectors.json\n")
            print(json.dumps({"ok": True, "frozen": True, "cases": len(expected), "vectorsSha256": digest}))
        else:
            print(json.dumps(expected, separators=(",", ":")))
    elif args.verify_frozen:
        print(json.dumps(verify_frozen(), indent=2))
    else:
        print(json.dumps([eval_row(r) for r in cases()], separators=(",", ":")))


if __name__ == "__main__":
    main()
