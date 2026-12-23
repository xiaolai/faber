#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 1 ]]; then
    echo "usage: negative.sh RATTLE_SOURCE_DIRECTORY" >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd -P)
upstream="$1"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

python3 - "$here" "$upstream" "$scratch" <<'PY'
import json
import shutil
import subprocess
import sys
from pathlib import Path

here, upstream, scratch = map(Path, sys.argv[1:4])
prove_model = here.parents[1] / "prove-model.sh"
tokens = (here / "prove.sh").read_text().strip().splitlines()[-1].split()
target = "capability_coverage_algebra"
fn_count = tokens[tokens.index(target) + 1]
clause_count = tokens[tokens.index(target) + 2]

MUTANTS = [
    ("t2_2_expired_waiver_stays_d", "classify_cell",
     "else if now_ts < waiver_expires_at { 3 }",
     "else if now_ts <= waiver_expires_at { 3 }"),
    ("t2_2_unknown_declared_passes", "classify_cell",
     "else if declared == 4 { 2 }",
     "else if declared == 4 { 0 }"),
    ("t2_2_empty_r_strict_pass", "strict_parity_pass",
     "if r_count == 0 { 0 }\n    else if p_count != r_count { 0 }\n    else if f_count != 0 { 0 }",
     "if r_count == 0 { 1 }\n    else if p_count != r_count { 0 }\n    else if f_count != 0 { 0 }"),
    ("t2_2_waived_d_hides_in_strict", "strict_parity_pass",
     "else if d_count != 0 { 0 }",
     "else if false { 0 }"),
    ("t2_2_expired_d_release_ok", "release_admissible",
     "if all_d_valid_unexpired == 1 { 1 } else { 0 }",
     "if all_d_valid_unexpired <= 1 { 1 } else { 0 }"),
    ("t2_2_silent_ratchet_increase", "degradation_ratchet",
     "else if ratchet_approved_token == 1 { 1 }",
     "else if ratchet_approved_token <= 1 { 1 }"),
    ("t2_2_xpl003_missing_key_pass", "xpl003_ledger_check",
     "else if key_present != 1 { 0 }",
     "else if false { 0 }"),
    ("t2_2_duplicate_counts_as_p", "cell_delta_route",
     "if duplicate_cell != 0 { 0 }",
     "if false { 0 }"),
    ("t2_2_asymmetric_parity_pass", "directional_parity_check",
     "else if rev_pass != 1 { 0 }",
     "else if false { 0 }"),
]

results = []
for name, fn, old, new in MUTANTS:
    mdir = scratch / name
    shutil.copytree(here, mdir)
    src = mdir / "src/main.rt"
    text = src.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"Mutant {name}: expected 1 match for {old!r}, found {text.count(old)}")
    src.write_text(text.replace(old, new, 1))
    out_bin = scratch / f"{name}.bin"
    proc = subprocess.run(
        ["bash", str(prove_model), str(mdir), target, fn_count, clause_count, str(upstream), str(out_bin)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    evidence = [l.strip() for l in proc.stdout.splitlines() if f"error: `{fn}` has goals" in l or "goal returns" in l]
    if proc.returncode != 1 or not any(f"`{fn}` has goals" in l for l in evidence):
        print(proc.stdout[-2500:], file=sys.stderr)
        raise SystemExit(f"FAIL: mutant {name} NOT rejected by AnTT on `{fn}` (rc={proc.returncode})")
    results.append({"mutant": name, "function": fn, "exit_code": proc.returncode, "caught_by_antt": True, "evidence": evidence[:3]})
    print(f"CAUGHT {name} ({fn}): {evidence[0]}", file=sys.stderr)

print(json.dumps({"ok": True, "target": target, "total": len(results), "caught": len(results), "mutants": results}, indent=2))
PY
