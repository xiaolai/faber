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
target = "session_lease_host_isolation"
fn_count = tokens[tokens.index(target) + 1]
clause_count = tokens[tokens.index(target) + 2]

MUTANTS = [
    ("t2_3_sticky_host_meta_leak", "host_authority_decision",
     "if req_explicit_host_consent == 1 { 3 } else { 0 }",
     "if req_explicit_host_consent == 1 { 3 } else if session_meta_allow_host == 1 { 3 } else { 0 }"),
    ("t2_3_sticky_next_meta_reset", "next_session_allow_host",
     "if req_explicit_host_consent == 1 { 1 } else { 0 }",
     "if prev_meta_allow_host == 1 { 1 } else if req_explicit_host_consent == 1 { 1 } else { 0 }"),
    ("t2_3_missing_guest_host_fallback", "host_authority_decision",
     "else { 0 }\n}\n\n// Non-sticky",
     "else if target_kind == 3 { 3 } else { 0 }\n}\n\n// Non-sticky"),
    ("t2_3_dual_writer_allowed", "lease_transition",
     "else if has_active_writer != 0 { 8 }",
     "else if false { 8 }"),
    ("t2_3_stale_gen_stop_allowed", "lease_transition",
     "else if gen_matches != 1 { 6 }\n        else { 4 }",
     "else if false { 6 }\n        else { 4 }"),
    ("t2_3_wall_proj_rollback", "wall_proj_commit_state",
     "else { 2 }\n}\n\n// Sub-machine C",
     "else { 0 }\n}\n\n// Sub-machine C"),
    ("t2_3_cas_missing_bytes_commit", "cas_commit_verify",
     "if candidate_exists != 1 { 0 }",
     "if false { 0 }"),
    ("t2_3_cas_discarded_put_digest", "cas_commit_verify",
     "else if receipt_digest != stored_digest { 0 }",
     "else if false { 0 }"),
    ("t2_3_sealed_review_reopen", "review_seal_transition",
     "else if cur_state == 2 { 3 }",
     "else if cur_state == 2 { 1 }"),
    ("t2_3_unauth_waiver_seals", "review_seal_transition",
     "else if blocking_waived_unauth != 0 { 4 }",
     "else if false { 4 }"),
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
