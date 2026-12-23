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
target = "extension_admission_abi"
fn_count = tokens[tokens.index(target) + 1]
clause_count = tokens[tokens.index(target) + 2]

MUTANTS = [
    ("t2_4_merkle_bypass", "extension_bundle_trust",
     "else if merkle_match != 1 { 2 }",
     "else if false { 2 }"),
    ("t2_4_abi_version_bypass", "extension_bundle_trust",
     "else if abi_ver > max_abi { 5 }",
     "else if false { 5 }"),
    ("t2_4_magic_gate_bypass", "extension_bundle_trust",
     "else if magic_ok != 1 { 4 }",
     "else if false { 4 }"),
    ("t2_4_cap_escalation_allowed", "extension_sandbox_allow",
     "else if req_write > grant_write { 2 }",
     "else if false { 2 }"),
    ("t2_4_readonly_mutation_allowed", "extension_invoke_allow",
     "if grant_write != 1 { 1 }",
     "if false { 1 }"),
    ("t2_4_warm_revoked_reused", "worker_pool_evict",
     "else if revoked != 0 { 1 }",
     "else if false { 1 }"),
    ("t2_4_late_response_overwrites_timeout", "request_terminal_transition",
     "else if cur_state != 0 { cur_state }",
     "else if cur_state == 3 { if event == 0 { 1 } else { 3 } } else if cur_state != 0 { cur_state }"),
    ("t2_4_rejected_response_commits_cas", "host_response_commit",
     "if req_state == 1 { 1 } else { 0 }",
     "if req_state == 1 { 1 } else if req_state == 5 { 1 } else { 0 }"),
    ("t2_4_child_tier_escalation", "sandbox_monotonic",
     "else if child_tier > parent_tier { 0 }",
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
