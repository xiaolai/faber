"""Stage 3 real-target replay and live source-mutant kill for T2-3: session_lease_host_isolation."""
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

EXPECTED_CASES = 2537

MUTATIONS = {
    "t2_3_sticky_host_meta_leak": (
        "if req_explicit_host_consent == 1 {\n            3\n        } else {\n            0\n        }",
        "if req_explicit_host_consent == 1 || session_meta_allow_host == 1 {\n            3\n        } else {\n            0\n        }",
    ),
    "t2_3_sticky_next_meta_reset": (
        "if req_explicit_host_consent == 1 {\n        1\n    } else {\n        0\n    }",
        "if _prev_meta_allow_host == 1 || req_explicit_host_consent == 1 {\n        1\n    } else {\n        0\n    }",
    ),
    "t2_3_missing_guest_host_fallback": (
        "    } else {\n        0\n    }\n}\n\n/// Non-sticky reset invariant",
        "    } else if target_kind == 3 {\n        3\n    } else {\n        0\n    }\n}\n\n/// Non-sticky reset invariant",
    ),
    "t2_3_dual_writer_allowed": (
        "else if has_active_writer != 0 {\n            8",
        "else if false {\n            8",
    ),
    "t2_3_stale_gen_stop_allowed": (
        "else if gen_matches != 1 {\n            6\n        } else {\n            4",
        "else if false {\n            6\n        } else {\n            4",
    ),
    "t2_3_wall_proj_rollback": (
        "    } else {\n        2\n    }\n}\n\n/// Sub-machine C",
        "    } else {\n        0\n    }\n}\n\n/// Sub-machine C",
    ),
    "t2_3_cas_missing_bytes_commit": (
        "if candidate_exists != 1 {\n        0",
        "if false {\n        0",
    ),
    "t2_3_cas_discarded_put_digest": (
        "else if receipt_digest != stored_digest {\n        0",
        "else if false {\n        0",
    ),
    "t2_3_sealed_review_reopen": (
        "else if cur_state == 2 {\n        3",
        "else if cur_state == 2 {\n        1",
    ),
    "t2_3_unauth_waiver_seals": (
        "else if blocking_waived_unauth != 0 {\n            4",
        "else if false {\n            4",
    ),
}


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    if len(rows) != EXPECTED_CASES:
        raise ValueError(f"session_lease_host_isolation case drift: got {len(rows)}, expected {EXPECTED_CASES}")
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="t2_session_lease_host_isolation",
        bin_name="faber-session-authority",
        cli_args=["--json"],
        source_rel="core/session-authority/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    check_local()
