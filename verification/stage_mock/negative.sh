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
prove_model = here.parent / "prove-model.sh"
tokens = (here / "prove.sh").read_text().strip().splitlines()[-1].split()
target = "stage_mock"
fn_count = tokens[tokens.index(target) + 1]
clause_count = tokens[tokens.index(target) + 2]

MUTANTS = [
    ("sm_unknown_node_bypass", "stage_schema_check",
     "else if unknown_kind_count > 0 { 3 }",
     "else if false { 3 }"),
    ("sm_depth_limit_bypass", "stage_schema_check",
     "else if max_depth > 12 { 4 }",
     "else if false { 4 }"),
    ("sm_leaf_children_allowed", "stage_node_kind_check",
     "if child_count > 0 { 2 }",
     "if false { 2 }"),
    ("sm_unaccepted_variant_allowed", "stage_variant_resolve",
     "if accepted != 1 { 255 }",
     "if accepted == 99 { 255 }"),
    ("sm_stale_frame_accepted", "stage_generation_fence",
     "else if incoming_gen < current_gen { 2 }",
     "else if incoming_gen < current_gen { 4 }"),
    ("sm_bad_theme_accepted", "stage_theme_locale_check",
     "if theme > 1 { 1 }",
     "if theme > 99 { 1 }"),
    ("sm_html_export_allowed", "stage_export_purity_guard",
     "else if contains_html != 0 { 4 }",
     "else if false { 4 }"),
    ("sm_magic_number_export_allowed", "stage_export_purity_guard",
     "else if contains_magic_number != 0 { 5 }",
     "else if false { 5 }"),
    ("sm_hotswap_forbidden_call_allowed", "stage_hotswap_gate",
     "else if has_forbidden_call != 0 { 3 }",
     "else if false { 3 }"),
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
