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
target = "evidence_verdict_lattice"
fn_count = tokens[tokens.index(target) + 1]
clause_count = tokens[tokens.index(target) + 2]

MUTANTS = [
    ("t2_1_posture_lookup_pass", "evidence_accept",
     "else if source_class <= 3 { 4 }",
     "else if source_class <= 1 { 4 }"),
    ("t2_1_cross_build_reuse", "evidence_accept",
     "else if build_match != 1 { 0 }",
     "else if false { 0 }"),
    ("t2_1_expired_ttl_stays_fresh", "evidence_freshness",
     "else if now_ts >= expires_at { 2 }",
     "else if now_ts > expires_at { 2 }"),
    ("t2_1_observer_disagreement_pass", "observer_reconcile",
     "if independent_status == 0 { 0 } else { 2 }",
     "if independent_status <= 1 { 0 } else { 2 }"),
    ("t2_1_retry_majority_vote_pass", "retry_verdict",
     "if quarantine_signed == 1 { 3 } else { 2 }",
     "if quarantine_signed == 1 { 3 } else { 0 }"),
    ("t2_1_zero_mandatory_pass", "retry_verdict",
     "else if mandatory_assertions == 0 { 2 }",
     "else if false { 2 }"),
    ("t2_1_non_idem_ambiguous_retry", "retry_allow",
     "if prev_ack_ambiguous == 1 { 0 } else { 1 }",
     "if false { 0 } else { 1 }"),
    ("t2_1_required_event_ignored", "trace_equiv_check",
     "if ignorable_a == 1 { 3 }",
     "if false { 3 }"),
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
