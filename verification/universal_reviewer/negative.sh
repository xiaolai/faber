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

# 11 surgical negative controls covering every clause of all 5 invariants.
python3 - "$here" "$upstream" "$scratch" <<'PY'
import json
import shutil
import subprocess
import sys
from pathlib import Path

here, upstream, scratch = map(Path, sys.argv[1:4])
prove_model = here.parent / "prove-model.sh"

# Read exact function and clause counts from prove.sh
prove_text = (here / "prove.sh").read_text()
tokens = prove_text.strip().splitlines()[-1].split()
fn_count = tokens[tokens.index("universal_reviewer") + 1]
clause_count = tokens[tokens.index("universal_reviewer") + 2]

MUTANTS = [
    ("inv1_phantom_signoff", "anchor_approval_valid",
     "else if approved_sha != current_sha { 0 }",
     "else if false { 0 }"),
    ("inv1_relocated_auto_approve", "anchor_remap_decision",
     "else if new_approval_signed == 0 { 1 }",
     "else if new_approval_signed == 0 { 2 }"),
    ("inv2_silent_source_write", "patch_op_route",
     "if source_write_requested == 1 { 1 }",
     "if source_write_requested == 1 { 0 }"),
    ("inv2_stale_frame_accept", "frame_header_accept",
     "else if header_sha != expected_sha { 1 }",
     "else if header_sha != expected_sha { 3 }"),
    ("inv1_ambiguous_fail_open", "anchor_reanchor_state",
     "if ambiguous != 0 { 2 }",
     "if ambiguous == 1 { 2 }"),
    ("inv3_ring_alias_tear", "ring_commit_action",
     "else if producer_slot == consumer_slot { 0 }\n    else if producer_slot == spare_slot { 0 }\n    else if consumer_slot == spare_slot { 0 }\n    else if frame_epoch < live_epoch { 1 }",
     "else if false { 0 }\n    else if producer_slot == spare_slot { 0 }\n    else if consumer_slot == spare_slot { 0 }\n    else if frame_epoch < live_epoch { 1 }"),
    ("inv3_fence_deadlock", "ring_commit_action",
     "else if fence_elapsed_us >= fence_timeout_us { 2 }",
     "else if false { 2 }"),
    ("inv3_unsealed_slab_sigbus", "slab_bounds_safe",
     "else if grow_sealed != 1 { 0 }",
     "else if false { 0 }"),
    ("inv4_publish_before_fsync", "cas_publish_state",
     "else if fsync_ok != 1 { 1 }",
     "else if fsync_ok != 1 { 5 }"),
    ("inv4_cache_ignores_params", "cas_cache_lookup",
     "else if req_params != cached_params { 0 }",
     "else if false { 0 }"),
    ("inv5_polyglot_allowed", "magic_classify",
     "else if polyglot_flag != 0 { 1 }",
     "else if polyglot_flag != 0 { 2 }"),
    ("inv5_sandbox_fail_open", "capability_gate",
     "else if sandbox_ok != 1 { 3 }",
     "else if sandbox_ok != 1 { 5 }"),
]

results = []
for name, fn, old, new in MUTANTS:
    mdir = scratch / name
    shutil.copytree(here, mdir)
    src = mdir / "src/main.rt"
    text = src.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"Mutant {name}: expected unique match for {old!r}, found {text.count(old)}")
    src.write_text(text.replace(old, new, 1))
    out_bin = scratch / f"{name}.bin"
    proc = subprocess.run(
        ["bash", str(prove_model), str(mdir), "universal_reviewer",
         fn_count, clause_count, str(upstream), str(out_bin)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    evidence = [
        line.strip()
        for line in proc.stdout.splitlines()
        if f"error: `{fn}` has goals" in line or "goal returns" in line
    ]
    if proc.returncode != 1 or not any(f"`{fn}` has goals" in line for line in evidence):
        print(proc.stdout[-2500:], file=sys.stderr)
        raise SystemExit(f"FAIL: mutant {name} was NOT rejected by AnTT on `{fn}` (rc={proc.returncode})")
    entry = {"mutant": name, "function": fn, "exit_code": proc.returncode, "caught_by_antt": True, "evidence": evidence[:3]}
    results.append(entry)
    print(f"CAUGHT {name} ({fn}): {evidence[0]}", file=sys.stderr)

print(json.dumps({"ok": True, "total": len(results), "caught": len(results), "mutants": results}, indent=2))
PY
