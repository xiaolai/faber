"""Stage 3 real-target replay and live source-mutant kill for T2-2: capability_coverage_algebra."""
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

EXPECTED_CASES = 1438

MUTATIONS = {
    "t2_2_expired_waiver_stays_d": (
        "else if now_ts < waiver_expires_at {\n                3",
        "else if now_ts <= waiver_expires_at {\n                3",
    ),
    "t2_2_unknown_declared_passes": (
        "else if declared == 4 {\n        2",
        "else if declared == 4 {\n        0",
    ),
    "t2_2_empty_r_strict_pass": (
        "    u_count: u64,\n) -> u64 {\n    if r_count == 0 {\n        0\n    } else if p_count != r_count",
        "    u_count: u64,\n) -> u64 {\n    if r_count == 0 {\n        1\n    } else if p_count != r_count",
    ),
    "t2_2_waived_d_hides_in_strict": (
        "else if d_count != 0 {\n        0",
        "else if false {\n        0",
    ),
    "t2_2_expired_d_release_ok": (
        "if all_d_valid_unexpired == 1 {\n            1\n        } else {\n            0\n        }",
        "if all_d_valid_unexpired <= 1 {\n            1\n        } else {\n            0\n        }",
    ),
    "t2_2_silent_ratchet_increase": (
        "else if ratchet_approved_token == 1 {\n        1",
        "else if ratchet_approved_token <= 1 {\n        1",
    ),
    "t2_2_xpl003_missing_key_pass": (
        "else if key_present != 1 {\n        0",
        "else if false {\n        0",
    ),
    "t2_2_duplicate_counts_as_p": (
        "if duplicate_cell != 0 {\n        0",
        "if false {\n        0",
    ),
    "t2_2_asymmetric_parity_pass": (
        "else if rev_pass != 1 {\n        0",
        "else if false {\n        0",
    ),
}


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    if len(rows) != EXPECTED_CASES:
        raise ValueError(f"capability_coverage_algebra case drift: got {len(rows)}, expected {EXPECTED_CASES}")
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="t2_capability_coverage_algebra",
        bin_name="faber-behavior-parity",
        cli_args=["--json"],
        source_rel="core/behavior-parity/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    check_local()
