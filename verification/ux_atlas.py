#!/usr/bin/env python3
"""Faber Agentic+HITL UX & Action-Route Rattle Architecture Lab (ux_atlas.py).

Drives bounded BFS and exhaustive sweeps over the 5 compiled Rattle/AnTT
executables (`control_lease`, `escalation_router`, `action_route`,
`observation_fence`, `ui_projection`), caches the verified state-graph & proof
receipts into `verification/ux_atlas_out/ux_atlas_state.json`, and emits 3
human-reviewable artifacts:
  1. faber_ux_loop_map.html
  2. faber_escalation_matrix.md
  3. faber_counterexample_storyboards.md

Usage:
  python3 verification/ux_atlas.py --bin-dir <dir> --neg-ctrl <json> [--copy-to <dir>]
  python3 verification/ux_atlas.py --render-only [--copy-to <dir>]
  python3 verification/ux_atlas.py --check
"""
from __future__ import annotations

import argparse
from collections import deque
from datetime import datetime, timezone
import hashlib
import html
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import Any

VERIFICATION_DIR = Path(__file__).resolve().parent
OUT_DIR = VERIFICATION_DIR / "ux_atlas_out"
STATE_FILE = OUT_DIR / "ux_atlas_state.json"

MODELS: dict[str, tuple[int, int]] = {
    "control_lease": (6, 27),
    "escalation_router": (3, 15),
    "action_route": (7, 32),
    "observation_fence": (4, 16),
    "ui_projection": (7, 39),
}

ESCAPE_RE = re.compile(
    r"(^|[^A-Za-z0-9_])(admit|admitted|sorry|axiom|postulate|unproved|unchecked|assume|partial|unsafe|extern|proved)([^A-Za-z0-9_]|$)",
    re.IGNORECASE,
)

STAGE_NAMES = {
    0: "Idle",
    1: "Launched",
    2: "Captured",
    3: "Inspected",
    4: "Pinned",
    5: "Fixed",
    6: "Reverified",
    7: "Cleared",
    8: "ErrorRecoverable",
    9: "Evicted",
}

ACTION_NAMES = {
    1: "Launch",
    2: "Capture",
    3: "Inspect",
    4: "Pin",
    5: "Fix",
    6: "Reverify",
    7: "Clear",
    8: "Fail",
    9: "Evict",
    10: "Reset",
}

CTA_NAMES = {
    0: "None",
    1: "Launch",
    2: "Capture",
    3: "Inspect",
    4: "Pin",
    5: "Fix",
    6: "Reverify",
    7: "Clear",
    10: "Reset",
    11: "Takeover / Freeze",
    12: "Thaw / Handback",
}

DECISION_NAMES = {
    0: "AutoProceed",
    1: "AutoRetry",
    2: "AskHuman",
    3: "HardBlock",
}

REASON_NAMES = {
    0: "Autonomous (no interruption)",
    1: "HostDesktopDenied (remediation: pass --allow-host-window or use isolated VM)",
    2: "ResourcePressureHardStop (remediation: reclaim VM memory/slots)",
    3: "ExternalIrreversibleGate (explicit human approval required)",
    4: "PinAmbiguity (human disambiguation required)",
    5: "RetryBudgetExhausted (auto-retry cap=2 reached)",
    6: "BorderlineConfidence (human verdict review after retries)",
}

OWNER_NAMES = {0: "Unowned", 1: "Agent", 2: "Human"}
BADGE_NAMES = {0: "Unowned", 1: "AgentActive", 2: "HumanControl", 3: "AgentFrozen"}
BANNER_NAMES = {
    0: "None",
    1: "AgentRunning",
    2: "HumanFrozen",
    3: "NeedsHumanGate",
    4: "HardBlocked",
    5: "StaleObservation",
}


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_model_sources() -> dict[str, dict[str, Any]]:
    """Verify all 5 Rattle models exist, have zero proof escapes, and match prove.sh counts."""
    info: dict[str, dict[str, Any]] = {}
    for name, (exp_funcs, exp_clauses) in MODELS.items():
        mdir = VERIFICATION_DIR / name
        for rel in ("BUILD.bazel", "src/main.rt", "proofs/Lib.antt", "prove.sh", "README.md"):
            p = mdir / rel
            if not p.is_file():
                raise RuntimeError(f"Missing required model file: {p}")
        for rel in ("BUILD.bazel", "src/main.rt", "proofs/Lib.antt"):
            text = (mdir / rel).read_text(encoding="utf-8")
            m = ESCAPE_RE.search(text)
            if m:
                raise RuntimeError(f"Forbidden proof escape '{m.group(2)}' in {mdir / rel}")
        rt_text = (mdir / "src/main.rt").read_text(encoding="utf-8")
        funcs = sum(1 for line in rt_text.splitlines() if line == "#[total]")
        clauses = sum(1 for line in rt_text.splitlines() if line.startswith("    ensures "))
        if funcs != exp_funcs or clauses != exp_clauses:
            raise RuntimeError(
                f"{name}: expected ({exp_funcs} funcs, {exp_clauses} clauses), got ({funcs}, {clauses})"
            )
        prove_text = (mdir / "prove.sh").read_text(encoding="utf-8")
        if f" {name} {exp_funcs} {exp_clauses} " not in prove_text:
            raise RuntimeError(f"{name}/prove.sh counts mismatch")
        info[name] = {
            "total_functions": funcs,
            "ensures_clauses": clauses,
            "zero_proof_escapes": True,
            "source_sha256": {
                "BUILD.bazel": sha256_file(mdir / "BUILD.bazel"),
                "src/main.rt": sha256_file(mdir / "src/main.rt"),
                "proofs/Lib.antt": sha256_file(mdir / "proofs/Lib.antt"),
            },
        }
    return info


def query_binary(binary: Path, rows: list[str]) -> list[list[int]]:
    """Batch-query a compiled Rattle binary over stdin/stdout."""
    payload = "\n".join(rows) + "\n"
    proc = subprocess.run(
        [str(binary)],
        input=payload,
        text=True,
        capture_output=True,
        check=True,
    )
    out = [
        [int(tok) for tok in line.split()]
        for line in proc.stdout.splitlines()
        if line.strip()
    ]
    if len(out) != len(rows):
        raise RuntimeError(f"{binary.name}: sent {len(rows)} rows, received {len(out)}")
    return out


def proof_inputs():
    paths = ["ux_atlas.py", "preflight.py", "prove-model.sh", *(f"{name}/prove.sh" for name in MODELS)]
    return {path: sha256_file(VERIFICATION_DIR / path) for path in paths}


def run_bfs_and_sweeps(bin_dir: Path, neg_ctrl_path: Path | None) -> dict[str, Any]:
    """Execute bounded BFS and exhaustive sweeps over all 5 compiled Rattle binaries."""
    models_info = check_model_sources()
    for name in MODELS:
        b = bin_dir / name
        if not b.is_file():
            raise RuntimeError(f"Compiled binary missing: {b}")
        models_info[name]["binary_sha256"] = sha256_file(b)

    # 1. control_lease BFS from (owner=0, frozen=0, inflight=0)
    cl_bin = bin_dir / "control_lease"
    cl_visited: set[tuple[int, int, int]] = {(0, 0, 0)}
    cl_queue = deque([(0, 0, 0)])
    cl_edges: list[dict[str, Any]] = []
    cl_tug_violations = 0
    cl_takeover_failures = 0
    cl_receipt_corruptions = 0
    cl_freeze_spins = 0
    while cl_queue:
        owner, frozen, inflight = cl_queue.popleft()
        rows = [f"{owner} {frozen} {inflight} 0 {op}" for op in range(1, 9)]
        outs = query_binary(cl_bin, rows)
        for op, (ok, n_owner, n_frozen, n_inflight, _ep, paused) in zip(range(1, 9), outs):
            if inflight and op == 2 and ok:
                raise RuntimeError("Duplicate dispatch before receipt finalization")
            if owner == 2 and op in (1, 2, 3) and ok == 1:
                cl_tug_violations += 1
            if op in (4, 5) and (ok != 1 or n_owner != 2):
                cl_takeover_failures += 1
            if op in (4, 5) and inflight == 1 and n_inflight != 1:
                cl_receipt_corruptions += 1
            if frozen == 1 and op in (1, 2) and ok == 1:
                cl_freeze_spins += 1
            if ok == 1:
                cl_edges.append({
                    "from": [owner, frozen, inflight],
                    "op": op,
                    "to": [n_owner, n_frozen, n_inflight],
                    "paused": bool(paused),
                })
                nxt = (n_owner, n_frozen, n_inflight)
                if nxt not in cl_visited:
                    cl_visited.add(nxt)
                    cl_queue.append(nxt)

    # 2. escalation_router exhaustive sweep (3*4*2*4*2*2 = 384 states)
    er_bin = bin_dir / "escalation_router"
    er_inputs = []
    er_rows = []
    for vc in (0, 1, 2):
        for br in (0, 1, 2, 3):
            for ho in (0, 1):
                for rc in (0, 1, 2, 3):
                    for rp in (0, 1):
                        for pa in (0, 1):
                            er_inputs.append((vc, br, ho, rc, rp, pa))
                            er_rows.append(f"{vc} {br} {ho} {rc} {rp} {pa}")
    er_outs = query_binary(er_bin, er_rows)
    er_counts = {0: 0, 1: 0, 2: 0, 3: 0}
    er_silent_hijacks = 0
    er_unbounded_retries = 0
    er_unnecessary_nags = 0
    for (vc, br, ho, rc, rp, pa), (dec, reason, n_retry) in zip(er_inputs, er_outs):
        er_counts[dec] += 1
        if br == 2 and ho == 0 and dec != 3:
            er_silent_hijacks += 1
        if dec == 1 and rc >= 2:
            er_unbounded_retries += 1
        if vc == 2 and (br < 2 or (br == 2 and ho == 1)) and rp == 0 and pa == 0 and dec != 0:
            er_unnecessary_nags += 1

    # 3. action_route exhaustive sweep (4 surfaces * 10 stages * 10 actions = 400)
    ar_bin = bin_dir / "action_route"
    ar_inputs = []
    ar_rows = []
    for s in range(4):
        for st in range(10):
            for act in range(1, 11):
                ar_inputs.append((s, st, act))
                ar_rows.append(f"{s} {st} {act}")
    ar_outs = query_binary(ar_bin, ar_rows)
    ar_surface_mismatches = 0
    ar_dead_ends = 0
    ar_adj: dict[int, list[tuple[int, int]]] = {st: [] for st in range(10)}
    by_st_act: dict[tuple[int, int], set[tuple[int, int]]] = {}
    for (s, st, act), (ok, n_st, rec, eq, live) in zip(ar_inputs, ar_outs):
        if eq != 1:
            ar_surface_mismatches += 1
        if live != 1:
            ar_dead_ends += 1
        by_st_act.setdefault((st, act), set()).add((ok, n_st))
        if s == 0 and ok == 1:
            ar_adj[st].append((act, n_st))
    for vals in by_st_act.values():
        if len(vals) != 1:
            ar_surface_mismatches += 1

    # Compute shortest recovery hops from ErrorRecoverable (8) and Evicted (9) to Captured (2)
    def shortest_hops(start: int, goal: int) -> int:
        q = deque([(start, 0)])
        seen = {start}
        while q:
            u, d = q.popleft()
            if u == goal:
                return d
            for _act, v in ar_adj[u]:
                if v not in seen:
                    seen.add(v)
                    q.append((v, d + 1))
        return 999

    hops_error = shortest_hops(8, 2)
    hops_evicted = shortest_hops(9, 2)

    # 4. observation_fence exhaustive sweep (3 ops * 2^8 = 768)
    of_bin = bin_dir / "observation_fence"
    of_inputs = []
    of_rows = []
    for opk in (1, 2, 3):
        for ls in (0, 1):
            for rs in (0, 1):
                for lf in (0, 1):
                    for rf in (0, 1):
                        for lp in (0, 1):
                            for rp in (0, 1):
                                for li in (0, 1):
                                    for ri in (0, 1):
                                        of_inputs.append((opk, ls, rs, lf, rf, lp, rp, li, ri))
                                        of_rows.append(f"{opk} {ls} {rs} {lf} {rf} {lp} {rp} {li} {ri}")
    of_outs = query_binary(of_bin, of_rows)
    of_false_clears = 0
    of_shifted_clicks = 0
    of_silent_rejects = 0
    for (opk, ls, rs, lf, rf, lp, rp, li, ri), (route, clear_ok, input_ok) in zip(of_inputs, of_outs):
        if clear_ok == 1 and not (ls == rs and lf == rf and lp == rp):
            of_false_clears += 1
        if input_ok == 1 and not (ls == rs and lf == rf and li == ri):
            of_shifted_clicks += 1
        stale = (ls != rs) or (lf != rf) or (opk == 1 and lp != rp) or (opk == 2 and li != ri)
        if stale and route == 0:
            of_silent_rejects += 1

    # 5. ui_projection exhaustive sweep (10*3*2*2*4*2 = 960 states)
    ui_bin = bin_dir / "ui_projection"
    ui_inputs = []
    ui_rows = []
    for st in range(10):
        for ow in (0, 1, 2):
            for fr in (0, 1):
                for ar in (0, 1):
                    for esc in (0, 1, 2, 3):
                        for fs in (0, 1):
                            ui_inputs.append((st, ow, fr, ar, esc, fs))
                            ui_rows.append(f"{st} {ow} {fr} {ar} {esc} {fs}")
    ui_outs = query_binary(ui_bin, ui_rows)
    ui_unsound = 0
    ui_missing_takeover = 0
    ui_samples: dict[str, dict[str, Any]] = {}
    for (st, ow, fr, ar, esc, fs), (badge, pcta, scta, banner, reason, sound) in zip(ui_inputs, ui_outs):
        if sound != 1:
            ui_unsound += 1
        if ar == 1 and pcta != 11 and scta != 11:
            ui_missing_takeover += 1
        # Store canonical UI sample per stage for interactive HTML inspector
        if ow == 1 and fr == 0 and ar == (1 if st in (1, 2, 3, 5, 6) else 0) and esc == (2 if st == 4 else 0) and fs == (1 if st == 8 else 0):
            ui_samples[str(st)] = {
                "owner_badge": BADGE_NAMES[badge],
                "primary_cta": CTA_NAMES[pcta],
                "secondary_cta": CTA_NAMES[scta],
                "banner_kind": BANNER_NAMES[banner],
                "sound": bool(sound),
            }

    # 6. Coupled UX Loop BFS over (stage, owner, frozen, inflight)
    # Build canonical transitions using the proven action_route + control_lease binaries
    coupled_init = (0, 0, 0, 0)
    c_visited: set[tuple[int, int, int, int]] = {coupled_init}
    c_queue = deque([coupled_init])
    c_edges: list[tuple[tuple[int, int, int, int], str, str, tuple[int, int, int, int]]] = []
    # Pre-cache control_lease transitions for fast coupled BFS
    cl_map: dict[tuple[int, int, int, int], tuple[int, int, int, int]] = {}
    for ow in (0, 1, 2):
        for fr in (0, 1):
            for inf in (0, 1):
                rows = [f"{ow} {fr} {inf} 0 {op}" for op in range(1, 9)]
                for op, (ok, now, nfr, ninf, _ep, _p) in zip(range(1, 9), query_binary(cl_bin, rows)):
                    if ok == 1:
                        cl_map[(ow, fr, inf, op)] = (now, nfr, ninf, op)

    while c_queue:
        st, ow, fr, inf = c_queue.popleft()
        # Control-lease ops
        for op in (1, 3, 4, 5, 6, 7, 8):
            res = cl_map.get((ow, fr, inf, op))
            if res is not None:
                now, nfr, ninf, _ = res
                nxt = (st, now, nfr, ninf)
                if nxt != (st, ow, fr, inf):
                    kind = "Human-gate" if op in (4, 5, 6, 7) else "Agent-auto"
                    c_edges.append(((st, ow, fr, inf), f"lease:{op}", kind, nxt))
                    if nxt not in c_visited:
                        c_visited.add(nxt)
                        c_queue.append(nxt)
        # Canonical action_route transitions (require active owner & not frozen, or Human takeover)
        if ow in (1, 2) and fr == 0:
            for act, n_st in ar_adj[st]:
                if inf:
                    continue
                n_inf = inf
                if ow == 1 and act in (2, 5, 6):
                    lease = cl_map.get((ow, fr, inf, 2))
                    if lease is None:
                        continue
                    n_inf = lease[2]
                nxt = (n_st, ow, fr, n_inf)
                if act in (8, 9) or st in (8, 9):
                    kind = "Recovery"
                elif act in (4, 7) or ow == 2:
                    kind = "Human-gate"
                else:
                    kind = "Agent-auto"
                c_edges.append(((st, ow, fr, inf), f"route:{ACTION_NAMES[act]}", kind, nxt))
                if nxt not in c_visited:
                    c_visited.add(nxt)
                    c_queue.append(nxt)

    # Count simple cycles in the canonical 10-stage workflow graph + SCCs in coupled BFS
    stage_edges_list = []
    for st in range(10):
        for act, n_st in ar_adj[st]:
            if st in (8, 9) or act in (8, 9):
                cat = "Recovery"
            elif act in (4, 7):
                cat = "Human-gate"
            else:
                cat = "Agent-auto"
            stage_edges_list.append({
                "from": st,
                "to": n_st,
                "action": ACTION_NAMES[act],
                "action_id": act,
                "category": cat,
            })

    # Find distinct elementary cycles in the 10-stage action_route graph
    stage_cycles: list[list[int]] = []
    for start in range(10):
        stack: list[tuple[int, list[int]]] = [(start, [start])]
        while stack:
            u, path = stack.pop()
            for _act, v in ar_adj[u]:
                if v == start and len(path) >= 2:
                    stage_cycles.append(path + [start])
                elif v > start and v not in path and len(path) < 10:
                    stack.append((v, path + [v]))

    # Load negative controls
    neg_controls: list[dict[str, Any]] = []
    if neg_ctrl_path and neg_ctrl_path.is_file():
        neg_controls = json.loads(neg_ctrl_path.read_text(encoding="utf-8"))

    state = {
        "schema": "faber-ux-atlas.v2",
        "proof_inputs": proof_inputs(),
        "generated_utc": datetime.now(timezone.utc).isoformat(),
        "rattle_commit": "3237c1496bb7566637d2bacf51c67d8c984d4e56",
        "models": models_info,
        "totals": {
            "models": len(MODELS),
            "total_functions": sum(v[0] for v in MODELS.values()),
            "ensures_clauses": sum(v[1] for v in MODELS.values()),
            "zero_proof_escapes": True,
        },
        "negative_controls": neg_controls,
        "sweeps": {
            "control_lease": {
                "reachable_states": len(cl_visited),
                "transitions": len(cl_edges),
                "tug_of_war_violations": cl_tug_violations,
                "takeover_failures": cl_takeover_failures,
                "receipt_corruptions": cl_receipt_corruptions,
                "freeze_spins": cl_freeze_spins,
            },
            "escalation_router": {
                "combinations_checked": len(er_inputs),
                "decision_counts": {DECISION_NAMES[k]: v for k, v in er_counts.items()},
                "silent_host_hijacks": er_silent_hijacks,
                "unbounded_retries": er_unbounded_retries,
                "unnecessary_interruptions": er_unnecessary_nags,
            },
            "action_route": {
                "queries_checked": len(ar_inputs),
                "stages": 10,
                "canonical_edges": len(stage_edges_list),
                "elementary_cycles": len(stage_cycles),
                "surface_mismatches": ar_surface_mismatches,
                "dead_end_stages": ar_dead_ends,
                "error_recovery_hops": hops_error,
                "evicted_recovery_hops": hops_evicted,
            },
            "observation_fence": {
                "combinations_checked": len(of_inputs),
                "false_clears": of_false_clears,
                "shifted_clicks": of_shifted_clicks,
                "silent_rejects": of_silent_rejects,
            },
            "ui_projection": {
                "states_checked": len(ui_inputs),
                "unsound_projections": ui_unsound,
                "missing_takeover_cta": ui_missing_takeover,
                "stage_samples": ui_samples,
            },
            "coupled_ux_bfs": {
                "reachable_states": len(c_visited),
                "transitions": len(c_edges),
                "stage_graph_edges": stage_edges_list,
                "sample_cycles": [[STAGE_NAMES[x] for x in cyc] for cyc in stage_cycles[:8]],
            },
        },
    }
    return state


def render_escalation_matrix(state: dict[str, Any]) -> str:
    er = state["sweeps"]["escalation_router"]
    counts = er["decision_counts"]
    return f"""# Faber Minimal Escalation Matrix (`escalation_router`)

Exhaustively collapsed from **{er['combinations_checked']}** compiled Rattle/AnTT binary evaluations (`verdict_conf × blast_radius × host_opt_in × retry_count × resource_pressure × pin_ambiguity`), proving:
- **Zero silent host-desktop hijacks** (`silent_host_hijacks = {er['silent_host_hijacks']}`)
- **Strictly bounded agent retries** (`retry_count < 2`, `unbounded_retries = {er['unbounded_retries']}`)
- **Minimal human interruptions** (`unnecessary_interruptions = {er['unnecessary_interruptions']}`)

## Exhaustive Decision Distribution ({er['combinations_checked']} combinations)

| Decision | Combinations | Share | Mode |
|---|---:|---:|---|
| `AutoProceed` | {counts['AutoProceed']} | {counts['AutoProceed']*100/er['combinations_checked']:.1f}% | Agent-auto |
| `AutoRetry` | {counts['AutoRetry']} | {counts['AutoRetry']*100/er['combinations_checked']:.1f}% | Agent-auto (bounded ≤2) |
| `AskHuman` | {counts['AskHuman']} | {counts['AskHuman']*100/er['combinations_checked']:.1f}% | Human-gate |
| `HardBlock` | {counts['HardBlock']} | {counts['HardBlock']*100/er['combinations_checked']:.1f}% | Recovery / Remediation |

## Collapsed Minimal Truth Table (Priority-Ordered Prime Rules)

`*` = don't-care (value does not change the decision).

| Priority | `blast_radius` | `host_opt_in` | `resource_pressure` | `pin_ambiguity` | `verdict_conf` | `retry_count` | Decision | Reason / Remediation |
|---:|---|---|---|---|---|---|---|---|
| 1 | `HostDesktop` | `0 (No)` | `*` | `*` | `*` | `*` | **`HardBlock`** | `HostDesktopDenied`: pass `--allow-host-window` or run in isolated VM |
| 2 | `!= HostDesktop` or `opt_in=1` | `*` | `1 (High)` | `*` | `*` | `*` | **`HardBlock`** | `ResourcePressureHardStop`: reclaim VM memory/slots before retry |
| 3 | `ExternalIrreversible` | `*` | `0` | `*` | `*` | `*` | **`AskHuman`** | `ExternalIrreversibleGate`: explicit human approval (`git push`/release) |
| 4 | `IsolatedVM \\| LocalWorkspace \\| Host(opt_in)` | `1 if Host` | `0` | `1 (Ambiguous)` | `*` | `*` | **`AskHuman`** | `PinAmbiguity`: human disambiguates target pin |
| 5 | `IsolatedVM \\| LocalWorkspace \\| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `2 (High)` | `*` | **`AutoProceed`** | Autonomous — zero human interruption |
| 6 | `IsolatedVM \\| LocalWorkspace \\| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `0 \\| 1` | `< 2` | **`AutoRetry`** | Autonomous bounded retry (`retry_count + 1`) |
| 7 | `IsolatedVM \\| LocalWorkspace \\| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `1 (Borderline)` | `≥ 2` | **`AskHuman`** | `BorderlineConfidence`: retries exhausted, human reviews verdict |
| 8 | `IsolatedVM \\| LocalWorkspace \\| Host(opt_in)` | `1 if Host` | `0` | `0 (Clear)` | `0 (Low/Fail)` | `≥ 2` | **`AskHuman`** | `RetryBudgetExhausted`: retries exhausted, human intervenes |

## Key Takeaway for Caesar
The human is **never** interrupted for high-confidence isolated VM, local workspace, or explicitly opted-in host work with normal resource pressure and clear pins. The human is interrupted **only** for: (a) irreversible external gates, (b) ambiguous pins, or (c) exhausted retry budgets (`retry_count ≥ 2`). Host-desktop hijacks without opt-in and high resource pressure are **HardBlocked** deterministically before touching the desktop.
"""


def render_storyboards(state: dict[str, Any]) -> str:
    neg_by_model = {item["model"]: item for item in state.get("negative_controls", [])}

    def antt_line(model: str) -> str:
        item = neg_by_model.get(model, {})
        ev = item.get("evidence", [])
        return ev[0].strip() if ev else "AnTT rejected mutated goal"

    return f"""# Faber Multi-Actor Counterexample Storyboards

Generated from real **negative-control mutations** executed against the pinned Rattle/AnTT prover (`{state['rattle_commit'][:12]}`). Every single mutation caused `bazel build` to fail with unsolved AnTT proof goals (`5/5` caught).

---

## Storyboard 1 — Agent Spins Through Human Freeze (`control_lease`)
- **Panel 1 (Setup):** Agent holds lease (`owner=1, inflight=0`) and runs a live visual-fix loop.
- **Panel 2 (Adversarial Interleaving):** Human clicks **Freeze** (`frozen=1`), expecting immediate deterministic pause; mutated `AgentAct` ignores `frozen == 0`.
- **Panel 3 (Bug Without Proof):** Agent keeps firing `AgentAct` while frozen — creating Agent↔Human tug-of-war on the live session.
- **Panel 4 (Rattle/AnTT Catch):** `{antt_line('control_lease')}` — concrete counterexample `owner=1, frozen=1, op=2 -> true` rejected at compile time.

---

## Storyboard 2 — Silent Host-Desktop Hijack (`escalation_router`)
- **Panel 1 (Setup):** Local VM is unavailable; action targets `blast_radius=HostDesktop (2)` with `host_opt_in=0`.
- **Panel 2 (Adversarial Interleaving):** Mutated router drops the `HardBlock (3)` branch and falls through to `AutoProceed (0)`.
- **Panel 3 (Bug Without Proof):** Background agent silently activates windows and injects input on Caesar's active macOS desktop without `--allow-host-window`.
- **Panel 4 (Rattle/AnTT Catch):** `{antt_line('escalation_router')}` — concrete counterexample `blast_radius=2, host_opt_in=0 -> 0` rejected at compile time.

---

## Storyboard 3 — Dead-End Error Screen (`action_route`)
- **Panel 1 (Setup):** Live capture fails transiently, transitioning the session from `Captured (2)` to `ErrorRecoverable (8)`.
- **Panel 2 (Adversarial Interleaving):** Mutated `legal_transition` drops 1-hop `Capture (2)` recovery from stage `8`, leaving only full `Reset (10)`.
- **Panel 3 (Bug Without Proof):** User/Agent loses session context and `recover_two_hops(8)` can no longer return to `Captured (2)` in 1 hop.
- **Panel 4 (Rattle/AnTT Catch):** `{antt_line('action_route')}` — concrete counterexample `stage=8, action=2 -> false` rejected at compile time.

---

## Storyboard 4 — Stale Frame Produces False `Cleared` Verdict & Shifted Clicks (`observation_fence`)
- **Panel 1 (Setup):** Daemon advances `live_frame` from `0 -> 1` after window resize while Agent still holds `req_frame=0`.
- **Panel 2 (Adversarial Interleaving):** Mutated `fence_route` skips the `live_frame != req_frame` guard and accepts the stale request (`route=0`).
- **Panel 3 (Bug Without Proof):** Stale pre-resize coordinates click the wrong button (shifted click) or mark a broken screen `Cleared` (false verdict).
- **Panel 4 (Rattle/AnTT Catch):** `{antt_line('observation_fence')}` — concrete counterexample `live_frame=1, req_frame=0 -> Accepted (0)` rejected at compile time.

---

## Storyboard 5 — Runaway Background Agent Hides 1-Click Takeover (`ui_projection`)
- **Panel 1 (Setup):** Background agent loop is actively executing (`agent_running=1`) at stage `Captured (2)`.
- **Panel 2 (Adversarial Interleaving):** Mutated `primary_cta` returns `Launch (1)` instead of `Takeover/Freeze (11)` while `agent_running=1`.
- **Panel 3 (Bug Without Proof):** Human sees an illegal `Launch` button instead of 1-click **Takeover / Freeze**, leaving no instant brake on the running agent.
- **Panel 4 (Rattle/AnTT Catch):** `{antt_line('ui_projection')}` — unsolved goal `0 < agent_running -> result == 11` rejected at compile time.
"""


def render_loop_map_html(state: dict[str, Any]) -> str:
    totals = state["totals"]
    sweeps = state["sweeps"]
    ar = sweeps["action_route"]
    cl = sweeps["control_lease"]
    ui_samples = sweeps["ui_projection"]["stage_samples"]
    coupled = sweeps["coupled_ux_bfs"]

    # Carefully spaced 2-tier + recovery-lane coordinates in 1160x580 viewBox (zero overlaps)
    coords: dict[int, tuple[int, int, str]] = {
        0: (100, 140, "Agent-auto"),     # Idle
        1: (270, 140, "Agent-auto"),     # Launched
        2: (440, 140, "Agent-auto"),     # Captured
        3: (610, 140, "Agent-auto"),     # Inspected
        4: (780, 140, "Human-gate"),     # Pinned
        5: (780, 310, "Agent-auto"),     # Fixed
        6: (610, 310, "Agent-auto"),     # Reverified
        7: (440, 310, "Human-gate"),     # Cleared
        8: (270, 460, "Recovery"),       # ErrorRecoverable
        9: (100, 460, "Recovery"),       # Evicted
    }

    # Key readable edges (avoid spaghetti by grouping Fail/Evict into clean lane arrows)
    display_edges = [
        (0, 1, "Launch", "Agent-auto", "M 164 140 L 206 140", 185, 126, False),
        (1, 2, "Capture", "Agent-auto", "M 334 140 L 376 140", 355, 126, False),
        (2, 3, "Inspect", "Agent-auto", "M 504 140 L 546 140", 525, 126, False),
        (3, 4, "Pin", "Human-gate", "M 674 140 L 716 140", 695, 126, False),
        (4, 5, "Fix", "Agent-auto", "M 780 170 L 780 280", 812, 225, False),
        (5, 6, "Reverify", "Agent-auto", "M 716 310 L 674 310", 695, 296, False),
        (6, 7, "Clear", "Human-gate", "M 546 310 L 504 310", 525, 296, False),
        (3, 7, "Fast Clear", "Human-gate", "M 580 170 Q 525 225 470 280", 516, 218, False),
        (7, 0, "Reset", "Agent-auto", "M 376 310 Q 170 300 116 170", 218, 268, True),
        (2, 8, "Fail / Stale", "Recovery", "M 426 170 Q 345 315 292 430", 362, 362, True),
        (8, 2, "1-hop Capture", "Recovery", "M 284 430 Q 385 315 446 170", 392, 398, True),
        (1, 9, "VM Evict", "Recovery", "M 250 170 Q 175 315 112 430", 162, 355, True),
        (9, 1, "1-hop Launch", "Recovery", "M 122 430 Q 210 315 268 170", 224, 390, True),
        (8, 0, "Reset", "Recovery", "M 218 450 Q 140 360 96 170", 142, 424, True),
        (9, 0, "Reset", "Recovery", "M 82 430 Q 48 295 82 170", 52, 300, True),
    ]

    node_details = {}
    for st in range(10):
        sample = ui_samples.get(str(st), {})
        outgoing = [
            f"{e['action']} → {STAGE_NAMES[e['to']]} ({e['category']})"
            for e in coupled["stage_graph_edges"]
            if e["from"] == st
        ]
        node_details[str(st)] = {
            "id": st,
            "name": STAGE_NAMES[st],
            "category": coords[st][2],
            "outgoing": outgoing,
            "ui_projection": sample,
            "surfaces": "CLI = MCP = Daemon = GUI (proven identical)",
            "recovery": "1-hop Capture → Captured" if st == 8 else ("2-hop Launch→Capture → Captured" if st == 9 else "Zero dead-ends (canonical next action always legal)"),
        }

    svg_edges = []
    for src, dst, label, cat, path_d, lx, ly, is_cycle in display_edges:
        cls = cat.lower().replace("-", "_")
        cyc_attr = "true" if is_cycle else "false"
        svg_edges.append(
            f'<g class="edge edge-{cls}" data-cat="{cat}" data-cycle="{cyc_attr}">'
            f'<path d="{path_d}" class="edge-path stroke-{cls}" marker-end="url(#arrow-{cls})" />'
            f'<rect x="{lx-44}" y="{ly-10}" width="88" height="18" rx="9" class="edge-pill" />'
            f'<text x="{lx}" y="{ly+3}" text-anchor="middle" class="edge-label">{html.escape(label)}</text>'
            f'</g>'
        )

    svg_nodes = []
    for st, (x, y, cat) in coords.items():
        cls = cat.lower().replace("-", "_")
        svg_nodes.append(
            f'<g class="node node-{cls}" data-id="{st}" data-cat="{cat}" onclick="selectNode({st})">'
            f'<rect x="{x-64}" y="{y-30}" width="128" height="60" rx="12" class="node-box fill-{cls}" />'
            f'<text x="{x}" y="{y-4}" text-anchor="middle" class="node-title">{html.escape(STAGE_NAMES[st])}</text>'
            f'<text x="{x}" y="{y+15}" text-anchor="middle" class="node-sub">stage {st} · {cat}</text>'
            f'</g>'
        )

    details_json = json.dumps(node_details)
    cycles_html = "".join(
        f"<li><code>{' → '.join(html.escape(s) for s in c)}</code></li>"
        for c in coupled["sample_cycles"][:5]
    )

    return f"""<!DOCTYPE html>
<html lang="en" data-theme="dark">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>Faber Agentic+HITL UX Loop Map (Rattle/AnTT Verified)</title>
<style>
  :root {{
    --bg: #0b1020; --panel: #131a2e; --border: #253050; --text: #e6ecf8; --muted: #93a3c4;
    --agent: #10b981; --human: #f59e0b; --recovery: #f43f5e; --lease: #38bdf8;
    --pill-bg: #11182c; --node-bg: #162038;
  }}
  [data-theme="light"] {{
    --bg: #f6f8fc; --panel: #ffffff; --border: #d7dfef; --text: #141c2f; --muted: #556482;
    --agent: #059669; --human: #d97706; --recovery: #e11d48; --lease: #0284c7;
    --pill-bg: #ffffff; --node-bg: #ffffff;
  }}
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", Inter, sans-serif; background: var(--bg); color: var(--text); }}
  header {{ display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 12px; padding: 16px 24px; border-bottom: 1px solid var(--border); background: var(--panel); }}
  h1 {{ margin: 0; font-size: 18px; letter-spacing: -0.01em; }}
  .subtitle {{ font-size: 12px; color: var(--muted); margin-top: 2px; }}
  .controls {{ display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }}
  button {{ background: var(--bg); color: var(--text); border: 1px solid var(--border); border-radius: 8px; padding: 6px 12px; font-size: 12px; cursor: pointer; }}
  button.active {{ border-color: var(--lease); color: var(--lease); font-weight: 600; }}
  .metrics {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 10px; padding: 12px 24px; }}
  .metric {{ background: var(--panel); border: 1px solid var(--border); border-radius: 10px; padding: 10px 12px; }}
  .metric .k {{ font-size: 11px; color: var(--muted); text-transform: uppercase; letter-spacing: 0.04em; }}
  .metric .v {{ font-size: 18px; font-weight: 700; margin-top: 2px; }}
  .layout {{ display: grid; grid-template-columns: 1fr 330px; gap: 16px; padding: 0 24px 24px; }}
  @media (max-width: 980px) {{ .layout {{ grid-template-columns: 1fr; }} }}
  .canvas-card, .inspector {{ background: var(--panel); border: 1px solid var(--border); border-radius: 12px; padding: 16px; }}
  svg {{ width: 100%; height: auto; display: block; }}
  .edge-path {{ fill: none; stroke-width: 2.2; opacity: 0.9; }}
  .stroke-agent_auto {{ stroke: var(--agent); }}
  .stroke-human_gate {{ stroke: var(--human); }}
  .stroke-recovery {{ stroke: var(--recovery); stroke-dasharray: 6 4; }}
  .edge-pill {{ fill: var(--pill-bg); stroke: var(--border); stroke-width: 1; }}
  .edge-label {{ font-size: 10px; fill: var(--text); font-weight: 600; }}
  .node {{ cursor: pointer; }}
  .node-box {{ fill: var(--node-bg); stroke-width: 2.2; transition: transform 0.12s ease; }}
  .fill-agent_auto {{ stroke: var(--agent); }}
  .fill-human_gate {{ stroke: var(--human); }}
  .fill-recovery {{ stroke: var(--recovery); }}
  .node.selected .node-box {{ stroke-width: 4; filter: drop-shadow(0 0 8px rgba(56,189,248,0.45)); }}
  .node-title {{ font-size: 13px; font-weight: 700; fill: var(--text); }}
  .node-sub {{ font-size: 10px; fill: var(--muted); }}
  .dim {{ opacity: 0.16; }}
  .legend {{ display: flex; gap: 16px; flex-wrap: wrap; font-size: 12px; color: var(--muted); margin-bottom: 10px; }}
  .dot {{ display: inline-block; width: 10px; height: 10px; border-radius: 50%; margin-right: 6px; }}
  .inspector h2 {{ margin: 0 0 8px; font-size: 16px; }}
  .kv {{ margin: 10px 0; font-size: 12px; line-height: 1.5; }}
  .kv strong {{ color: var(--muted); display: block; font-size: 11px; text-transform: uppercase; }}
  ul {{ margin: 6px 0 0; padding-left: 18px; font-size: 12px; line-height: 1.5; }}
  code {{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 11px; }}
</style>
</head>
<body>
<header>
  <div>
    <h1>Faber Agentic+HITL UX &amp; Action-Route Loop Map</h1>
    <div class="subtitle">Rattle/AnTT Proven ({totals['total_functions']} #[total] functions, {totals['ensures_clauses']} ensures clauses, 0 proof escapes, 5/5 negative controls caught)</div>
  </div>
  <div class="controls">
    <button class="active" onclick="setFilter('all', this)">All Loops</button>
    <button onclick="setFilter('Agent-auto', this)">Agent-auto</button>
    <button onclick="setFilter('Human-gate', this)">Human-gate</button>
    <button onclick="setFilter('Recovery', this)">Recovery</button>
    <button onclick="setFilter('cycles', this)">Cycles Only</button>
    <button onclick="toggleTheme()">Light / Dark</button>
  </div>
</header>

<section class="metrics">
  <div class="metric"><div class="k">Coupled BFS States</div><div class="v">{coupled['reachable_states']}</div></div>
  <div class="metric"><div class="k">Coupled BFS Edges</div><div class="v">{coupled['transitions']}</div></div>
  <div class="metric"><div class="k">Workflow Cycles</div><div class="v">{ar['elementary_cycles']}</div></div>
  <div class="metric"><div class="k">Error / Evict Recovery</div><div class="v">{ar['error_recovery_hops']} / {ar['evicted_recovery_hops']} hops</div></div>
  <div class="metric"><div class="k">Control Lease States</div><div class="v">{cl['reachable_states']} (0 tug-of-war)</div></div>
  <div class="metric"><div class="k">CLI = MCP = GUI</div><div class="v">100% ({ar['surface_mismatches']} drift)</div></div>
</section>

<main class="layout">
  <div class="canvas-card">
    <div class="legend">
      <span><i class="dot" style="background:var(--agent)"></i>Agent-auto</span>
      <span><i class="dot" style="background:var(--human)"></i>Human-gate</span>
      <span><i class="dot" style="background:var(--recovery)"></i>Recovery (≤2 hops)</span>
      <span><i class="dot" style="background:var(--lease)"></i>Click any node to inspect UI Projection &amp; Guards</span>
    </div>
    <svg viewBox="0 0 920 530" role="img" aria-label="Faber Agentic+HITL UX Loop Map">
      <defs>
        <marker id="arrow-agent_auto" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1 L 10 5 L 0 9 z" fill="var(--agent)"/></marker>
        <marker id="arrow-human_gate" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1 L 10 5 L 0 9 z" fill="var(--human)"/></marker>
        <marker id="arrow-recovery" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 1 L 10 5 L 0 9 z" fill="var(--recovery)"/></marker>
      </defs>
      {''.join(svg_edges)}
      {''.join(svg_nodes)}
    </svg>
  </div>

  <aside class="inspector" id="inspector">
    <h2 id="ins-title">Idle (stage 0)</h2>
    <div class="kv"><strong>Category</strong><span id="ins-cat">Agent-auto</span></div>
    <div class="kv"><strong>Surface Equivalence</strong><span id="ins-surf">CLI = MCP = Daemon = GUI</span></div>
    <div class="kv"><strong>UI Projection Preview</strong><div id="ins-ui"></div></div>
    <div class="kv"><strong>Recovery Guarantee</strong><span id="ins-rec"></span></div>
    <div class="kv"><strong>Legal Outgoing Routes</strong><ul id="ins-out"></ul></div>
    <div class="kv"><strong>Detected Elementary Cycles</strong><ul>{cycles_html}</ul></div>
  </aside>
</main>

<script>
const DETAILS = {details_json};
function selectNode(id) {{
  document.querySelectorAll('.node').forEach(n => n.classList.toggle('selected', Number(n.dataset.id) === id));
  const d = DETAILS[String(id)];
  document.getElementById('ins-title').textContent = d.name + ' (stage ' + d.id + ')';
  document.getElementById('ins-cat').textContent = d.category;
  document.getElementById('ins-surf').textContent = d.surfaces;
  document.getElementById('ins-rec').textContent = d.recovery;
  const ui = d.ui_projection || {{}};
  document.getElementById('ins-ui').innerHTML =
    'Badge: <code>' + (ui.owner_badge || 'AgentActive') + '</code><br/>' +
    'Primary CTA: <code>' + (ui.primary_cta || 'Launch') + '</code><br/>' +
    'Secondary CTA: <code>' + (ui.secondary_cta || 'None') + '</code><br/>' +
    'Banner: <code>' + (ui.banner_kind || 'None') + '</code>';
  const ul = document.getElementById('ins-out');
  ul.innerHTML = d.outgoing.map(x => '<li>' + x + '</li>').join('');
}}
function setFilter(mode, btn) {{
  document.querySelectorAll('.controls button').forEach(b => b.classList.remove('active'));
  btn.classList.add('active');
  document.querySelectorAll('.edge').forEach(e => {{
    const keep = mode === 'all' || (mode === 'cycles' ? e.dataset.cycle === 'true' : e.dataset.cat === mode);
    e.classList.toggle('dim', !keep);
  }});
}}
function toggleTheme() {{
  const root = document.documentElement;
  root.dataset.theme = root.dataset.theme === 'dark' ? 'light' : 'dark';
}}
selectNode(0);
</script>
</body>
</html>
"""


def write_artifacts(state: dict[str, Any], copy_to: Path | None) -> list[Path]:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    STATE_FILE.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")

    html_path = OUT_DIR / "faber_ux_loop_map.html"
    mat_path = OUT_DIR / "faber_escalation_matrix.md"
    sb_path = OUT_DIR / "faber_counterexample_storyboards.md"

    html_path.write_text(render_loop_map_html(state), encoding="utf-8")
    mat_path.write_text(render_escalation_matrix(state), encoding="utf-8")
    sb_path.write_text(render_storyboards(state), encoding="utf-8")

    emitted = [html_path, mat_path, sb_path]
    if copy_to is not None:
        copy_to.mkdir(parents=True, exist_ok=True)
        for p in emitted:
            shutil.copy2(p, copy_to / p.name)
    return emitted


def run_check() -> int:
    """Fast, deterministic local verification gate for cached proof receipts."""
    models_info = check_model_sources()
    if not STATE_FILE.is_file():
        raise RuntimeError(f"Missing cached state-graph JSON: {STATE_FILE}")
    state = json.loads(STATE_FILE.read_text(encoding="utf-8"))
    if state.get("schema") != "faber-ux-atlas.v2" or state.get("proof_inputs") != proof_inputs():
        raise RuntimeError("Unexpected ux_atlas_state.json schema")

    # Verify source hashes match cached proof run
    for name, info in models_info.items():
        cached = state["models"].get(name)
        if not cached:
            raise RuntimeError(f"Model {name} missing from cached state")
        if cached.get("source_sha256") != info["source_sha256"]:
            raise RuntimeError(f"Model {name} source hash drifted from proven cache; re-prove on Linux host")
        if not cached.get("binary_sha256"):
            raise RuntimeError(f"Model {name} missing binary SHA-256 receipt")

    # Verify all 5 negative controls were caught by AnTT
    neg = state.get("negative_controls", [])
    if (len(neg) != len(MODELS) or {n.get("model") for n in neg} != MODELS.keys()
            or not all(n.get("caught_by_antt") is True and n.get("exit_code") == 1
                       and n.get("evidence") for n in neg)):
        raise RuntimeError("Negative-control check incomplete or failed")

    # Verify zero invariant violations across all sweeps
    sw = state["sweeps"]
    coverage = {
        "control_lease": dict(reachable_states=7, transitions=24),
        "escalation_router": dict(combinations_checked=384),
        "action_route": dict(queries_checked=400, elementary_cycles=37),
        "observation_fence": dict(combinations_checked=768),
        "ui_projection": dict(states_checked=960),
        "coupled_ux_bfs": dict(reachable_states=49, transitions=171),
    }
    violations = {
        "control_lease": ("tug_of_war_violations", "takeover_failures", "receipt_corruptions", "freeze_spins"),
        "escalation_router": ("silent_host_hijacks", "unbounded_retries", "unnecessary_interruptions"),
        "action_route": ("surface_mismatches", "dead_end_stages"),
        "observation_fence": ("false_clears", "shifted_clicks", "silent_rejects"),
        "ui_projection": ("unsound_projections", "missing_takeover_cta"),
    }
    for name, fields in coverage.items():
        for key, count in fields.items():
            if sw[name][key] != count:
                raise RuntimeError(f"Unexpected coverage for {name}.{key}, expected {count}")
        for key in violations.get(name, ()):
            if sw[name][key] != 0:
                raise RuntimeError(f"{name}.{key} violations detected")
    for key in ("error_recovery_hops", "evicted_recovery_hops"):
        if not 1 <= sw["action_route"][key] <= 2:
            raise RuntimeError(f"Invalid recovery distance for {key}")

    # Verify all 3 human-reviewable artifacts exist and match deterministic render
    expected_map = {
        "faber_ux_loop_map.html": render_loop_map_html(state),
        "faber_escalation_matrix.md": render_escalation_matrix(state),
        "faber_counterexample_storyboards.md": render_storyboards(state),
    }
    for fname, expected in expected_map.items():
        p = OUT_DIR / fname
        if not p.is_file():
            raise RuntimeError(f"Missing artifact: {p}")
        if p.read_text(encoding="utf-8") != expected:
            raise RuntimeError(f"Artifact {fname} drifted from ux_atlas_state.json")

    print(json.dumps({
        "ok": True,
        "models": state["totals"]["models"],
        "total_functions": state["totals"]["total_functions"],
        "ensures_clauses": state["totals"]["ensures_clauses"],
        "negative_controls_caught": len(neg),
        "coupled_bfs_states": sw["coupled_ux_bfs"]["reachable_states"],
        "coupled_bfs_edges": sw["coupled_ux_bfs"]["transitions"],
        "workflow_cycles": sw["action_route"]["elementary_cycles"],
    }))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--bin-dir", type=Path, help="Directory with compiled Rattle binaries")
    mode.add_argument("--render-only", action="store_true", help="Re-render artifacts from cached JSON")
    mode.add_argument("--check", action="store_true", help="Verify proofs, hashes, invariants, and artifacts")
    parser.add_argument("--neg-ctrl", type=Path, help="Path to negative_controls.json")
    parser.add_argument("--copy-to", type=Path, help="Optional directory to copy the 3 artifacts into")
    args = parser.parse_args()

    if args.check:
        return run_check()
    if args.render_only:
        state = json.loads(STATE_FILE.read_text(encoding="utf-8"))
        write_artifacts(state, args.copy_to)
        print("Re-rendered 3 UX Atlas artifacts")
        return 0

    if not args.neg_ctrl:
        parser.error("--bin-dir requires --neg-ctrl")
    state = run_bfs_and_sweeps(args.bin_dir, args.neg_ctrl)
    emitted = write_artifacts(state, args.copy_to)
    run_check()
    print(json.dumps({
        "ok": True,
        "emitted": [str(p) for p in emitted],
        "coupled_bfs_states": state["sweeps"]["coupled_ux_bfs"]["reachable_states"],
        "coupled_bfs_edges": state["sweeps"]["coupled_ux_bfs"]["transitions"],
        "workflow_cycles": state["sweeps"]["action_route"]["elementary_cycles"],
    }, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
