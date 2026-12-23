"""Stage 3 real-target replay and live source-mutant kill for T2-4: extension_admission_abi."""
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
VERIF = HERE.parents[1]
for p in (str(HERE), str(VERIF)):
    if p not in sys.path:
        sys.path.insert(0, p)

import crate_replay
import oracle

EXPECTED_CASES = 1028

MUTATIONS = {
    "t2_4_merkle_bypass": (
        "else if merkle_match != 1 {\n        2",
        "else if false {\n        2",
    ),
    "t2_4_abi_version_bypass": (
        "else if abi_ver > max_abi {\n        5",
        "else if false {\n        5",
    ),
    "t2_4_magic_gate_bypass": (
        "else if magic_ok != 1 {\n        4",
        "else if false {\n        4",
    ),
    "t2_4_cap_escalation_allowed": (
        "else if req_write > grant_write {\n        2",
        "else if false {\n        2",
    ),
    "t2_4_readonly_mutation_allowed": (
        "else if op_is_mutating == 1 && grant_write != 1 {\n        1",
        "else if false {\n        1",
    ),
    "t2_4_warm_revoked_reused": (
        "else if revoked != 0 {\n        1",
        "else if false {\n        1",
    ),
    "t2_4_late_response_overwrites_timeout": (
        "else if cur_state != 0 {\n        cur_state",
        "else if cur_state == 3 && event == 0 {\n        1\n    } else if cur_state != 0 {\n        cur_state",
    ),
    "t2_4_rejected_response_commits_cas": (
        "if req_state == 1 {\n        1\n    } else {\n        0\n    }",
        "if req_state == 1 || req_state == 5 {\n        1\n    } else {\n        0\n    }",
    ),
    "t2_4_child_tier_escalation": (
        "else if child_tier > parent_tier {\n        0",
        "else if false {\n        0",
    ),
}


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    if len(rows) != EXPECTED_CASES:
        raise ValueError(f"extension_admission_abi case drift: got {len(rows)}, expected {EXPECTED_CASES}")
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="t2_extension_admission_abi",
        bin_name="faber-plugin-trust",
        cli_args=["--json"],
        source_rel="core/plugin-trust/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    check_local()
