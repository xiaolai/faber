"""Stage 3 real-target replay and live source-mutant kill for stage_mock (#2973)."""
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
VERIF = HERE.parent
for p in (str(HERE), str(VERIF)):
    if p not in sys.path:
        sys.path.insert(0, p)

import crate_replay
import oracle

EXPECTED_CASES = len(oracle.cases())

MUTATIONS = {
    "sm_unknown_node_bypass": (
        "else if unknown_kind_count > 0 {\n        3",
        "else if false {\n        3",
    ),
    "sm_depth_limit_bypass": (
        "else if max_depth > 12 {\n        4",
        "else if false {\n        4",
    ),
    "sm_leaf_children_allowed": (
        "if child_count > 0 {\n            2",
        "if false {\n            2",
    ),
    "sm_unaccepted_variant_allowed": (
        "if accepted != 1 || variant_count == 0 || variant_count > 8 {\n        255",
        "if accepted == 99 || variant_count == 0 || variant_count > 8 {\n        255",
    ),
    "sm_stale_frame_accepted": (
        "else if incoming_gen < current_gen {\n        2",
        "else if incoming_gen < current_gen {\n        4",
    ),
    "sm_bad_theme_accepted": (
        "if theme > 1 {\n        1",
        "if theme > 99 {\n        1",
    ),
    "sm_html_export_allowed": (
        "else if contains_html != 0 {\n        4",
        "else if false {\n        4",
    ),
    "sm_magic_number_export_allowed": (
        "else if contains_magic_number != 0 {\n        5",
        "else if false {\n        5",
    ),
    "sm_hotswap_forbidden_call_allowed": (
        "else if has_forbidden_call != 0 {\n        3",
        "else if false {\n        3",
    ),
}


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    if len(rows) != EXPECTED_CASES:
        raise ValueError(f"stage_mock case drift: got {len(rows)}, expected {EXPECTED_CASES}")
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="stage_mock",
        bin_name="faber-stage-mock",
        cli_args=["--json"],
        source_rel="core/stage-mock/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    check_local()
