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
target = "connection_matrix"
fn_count = tokens[tokens.index(target) + 1]
clause_count = tokens[tokens.index(target) + 2]

MUTANTS = [
    ("cm_host_window_non_macos", "cm_mode_allowed",
     "if platform == 0 { 1 } else { 0 }",
     "if platform <= 6 { 1 } else { 0 }"),
    ("cm_physical_device_web", "cm_mode_allowed",
     "else if platform == 5 { 1 }\n        else { 0 }",
     "else if platform == 5 { 1 }\n        else if platform == 6 { 1 }\n        else { 0 }"),
    ("cm_harmony_bad_dev_tr", "cm_subkind_check",
     "else if dev_tr == 3 { 0 }",
     "else if dev_tr == 2 { 0 }"),
    ("cm_bare_metal_missing_remote_display", "cm_probe_required",
     "else if probe_id == 43 {\n                    if op == 1 { 1 } else if op == 2 { 1 } else if op == 8 { 1 } else { 0 }",
     "else if probe_id == 43 {\n                    if op == 1 { 0 } else if op == 2 { 1 } else if op == 8 { 1 } else { 0 }"),
    ("cm_web_remote_url_requires_ssh", "cm_probe_required",
     "if web_rk == 1 {\n                if probe_id == 44 {",
     "if web_rk == 1 {\n                if probe_id == 42 { 1 } else if probe_id == 44 {"),
    ("cm_start_host_window_no_consent", "cm_start_route",
     "else if allow_host_window == 1 { 8 }\n        else { 9 }",
     "else if allow_host_window == 1 { 8 }\n        else { 8 }"),
    ("cm_session_rfb_bypass_then_inspect", "cm_session_route",
     "if then_inspect == 0 {",
     "if then_inspect <= 1 {"),
    ("cm_isolation_emulator_in_physical", "cm_isolation_verdict",
     "else if serial_is_emulator != 0 { 6 }",
     "else if serial_is_emulator != 0 { 1 }"),
    ("cm_machine_kind_lan_allows_local_vm", "cm_machine_kind_compatible",
     "else if kind == 1 { if mode == 3 { 1 } else { 0 } }",
     "else if kind == 1 { if mode == 3 { 1 } else if mode == 0 { 1 } else { 0 } }"),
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
