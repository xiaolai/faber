"""Stage 3 real-target replay and live source-mutant kill for T2-1: evidence_verdict_lattice."""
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

EXPECTED_CASES = 1531

MUTATIONS = {
    "t2_1_posture_lookup_pass": (
        "else if source_class <= 3 {\n        4",
        "else if source_class <= 1 {\n        4",
    ),
    "t2_1_cross_build_reuse": (
        "else if build_match != 1 {\n        0",
        "else if false {\n        0",
    ),
    "t2_1_expired_ttl_stays_fresh": (
        "else if now_ts >= expires_at {\n        2",
        "else if now_ts > expires_at {\n        2",
    ),
    "t2_1_observer_disagreement_pass": (
        "if independent_status == 0 {\n            0\n        } else {\n            2\n        }",
        "if independent_status <= 1 {\n            0\n        } else {\n            2\n        }",
    ),
    "t2_1_retry_majority_vote_pass": (
        "if quarantine_signed == 1 {\n                3\n            } else {\n                2\n            }",
        "if quarantine_signed == 1 {\n                3\n            } else {\n                0\n            }",
    ),
    "t2_1_zero_mandatory_pass": (
        "else if mandatory_assertions == 0 {\n        2",
        "else if false {\n        2",
    ),
    "t2_1_non_idem_ambiguous_retry": (
        "if prev_ack_ambiguous == 1 {\n            0\n        } else {\n            1\n        }",
        "if false {\n            0\n        } else {\n            1\n        }",
    ),
    "t2_1_required_event_ignored": (
        "if ignorable_a == 1 {\n            3",
        "if false {\n            3",
    ),
}


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    if len(rows) != EXPECTED_CASES:
        raise ValueError(f"evidence_verdict_lattice case drift: got {len(rows)}, expected {EXPECTED_CASES}")
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="t2_evidence_verdict_lattice",
        bin_name="faber-evidence-lattice",
        cli_args=["--json"],
        source_rel="core/evidence-lattice/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    check_local()
