"""Stage 3 real-target replay and live source-mutant kill for connection_matrix (#3074)."""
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
    "cm_host_window_non_macos": (
        "else { u64::from(platform == 0) }",
        "else { u64::from(platform <= 6) }",
    ),
    "cm_physical_device_web": (
        "    } else if mode == 2 {\n        match platform {\n            1 | 2 | 5 => 1,",
        "    } else if mode == 2 {\n        match platform {\n            1 | 2 | 5 | 6 => 1,",
    ),
    "cm_harmony_bad_dev_tr": (
        "5 => u64::from(dev_tr == 1 || dev_tr == 3),",
        "5 => u64::from(dev_tr == 1 || dev_tr == 2),",
    ),
    "cm_bare_metal_missing_remote_display": (
        "43 => u64::from(matches!(op, 1 | 2 | 8)),",
        "43 => u64::from(matches!(op, 2 | 8)),",
    ),
    "cm_web_remote_url_requires_ssh": (
        "44 => u64::from(op <= 3 || matches!(op, 7 | 8)),",
        "42 => u64::from(op <= 3),\n                44 => u64::from(op <= 3 || matches!(op, 7 | 8)),",
    ),
    "cm_start_host_window_no_consent": (
        "if allow_host_window == 1 { 8 } else { 9 }",
        "if allow_host_window == 1 { 8 } else { 8 }",
    ),
    "cm_session_rfb_bypass_then_inspect": (
        "if op == 1 && then_inspect == 0 && live_kind == 2 {",
        "if op == 1 && then_inspect <= 1 && live_kind == 2 {",
    ),
    "cm_isolation_emulator_in_physical": (
        "if serial_is_emulator != 0 {\n                6",
        "if serial_is_emulator != 0 {\n                1",
    ),
    "cm_machine_kind_lan_allows_local_vm": (
        "(1, 3) => 1,",
        "(1, 3) | (1, 0) => 1,",
    ),
}


def check_local():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    if len(rows) != EXPECTED_CASES:
        raise ValueError(f"connection_matrix case drift: got {len(rows)}, expected {EXPECTED_CASES}")
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    receipt = crate_replay.replay_and_mutate(
        domain="connection_matrix",
        bin_name="faber-connection-matrix",
        cli_args=["--json"],
        source_rel="core/connection-matrix/src/lib.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=stdin_data,
        expected=expected,
        parse_line=json.loads,
        mutations=MUTATIONS,
    )
    print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    check_local()
