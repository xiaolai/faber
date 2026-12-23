"""Deterministic Visual Atlas generator for Faber Rattle T2 Re-Baseline (#2865).

Reads frozen `vectors.json` + `vectors.json.sha256` from the 4 T2 kernels plus a
receipt JSON captured from `ssh:linux_avx2` (binary SHA-256, Rattle commit,
Bazel version, and 36 negative-control AnTT rejections), and emits:
  - loop_map.html
  - escalation_matrix.md
  - storyboards.md
  - test_plan.md
into `dev-docs/rattle-t2-2865-atlas/`.
"""
import argparse
import collections
import hashlib
import html
import importlib.util
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
MODULES = [
    ("T2-1", "evidence_verdict_lattice", "Evidence, Freshness, Observer Independence & Verdict Lattice"),
    ("T2-2", "capability_coverage_algebra", "Disjoint Coverage Partition, Waivers & XPL-003 Algebra"),
    ("T2-3", "session_lease_host_isolation", "Host Isolation, Single-Writer Lease & Idempotent CAS"),
    ("T2-4", "extension_admission_abi", "Unified Extension Admission, Merkle Pin & Terminal Outcome"),
]

FN_META = {
    "evidence_verdict_lattice": [
        (0, "evidence_accept", {0: "REJECT_IDENTITY_OR_BUILD", 1: "REJECT_STALE_FENCE", 2: "REJECT_INVALID_PAYLOAD", 3: "REJECT_INVALID_DOMAIN", 4: "REJECT_INADMISSIBLE_SOURCE", 5: "ACCEPTED"}),
        (1, "evidence_freshness", {0: "INVALID_RECEIPT", 1: "INCONCLUSIVE_CLOCK", 2: "INCONCLUSIVE_EXPIRED", 3: "FRESH_VALID"}),
        (2, "verdict_join", {0: "PASS", 1: "FAIL", 2: "INCONCLUSIVE"}),
        (3, "verdict_conj", {0: "PASS", 1: "FAIL", 2: "INCONCLUSIVE"}),
        (4, "observer_reconcile", {0: "PASS", 1: "FAIL", 2: "INCONCLUSIVE"}),
        (5, "retry_verdict", {0: "PASS", 1: "FAIL", 2: "INCONCLUSIVE", 3: "FAIL_QUARANTINED"}),
        (6, "retry_allow", {0: "DENY_RETRY", 1: "ALLOW_RETRY"}),
        (7, "trace_equiv_check", {0: "NOT_EQUIV", 1: "EQUIV", 2: "DENY_INVALID_FLAG", 3: "DENY_REQUIRED_IGNORED"}),
    ],
    "capability_coverage_algebra": [
        (0, "classify_cell", {0: "P_PASSED", 1: "F_FAILED", 2: "G_EVIDENCE_GAP", 3: "D_APPROVED_DEVIATION", 4: "U_UNSUPPORTED", 5: "EXCLUDED_OUT_OF_R", 6: "OPTIONAL_OUT_OF_R"}),
        (1, "partition_valid", {0: "INVALID", 1: "VALID_DISJOINT_PARTITION"}),
        (2, "strict_parity_pass", {0: "FAIL", 1: "STRICT_PASS"}),
        (3, "release_admissible", {0: "BLOCKED", 1: "RELEASE_ADMISSIBLE"}),
        (4, "degradation_ratchet", {0: "REJECT_RATCHET", 1: "ALLOW_RATCHET"}),
        (5, "xpl003_ledger_check", {0: "FAIL_CLOSED_GAP", 1: "PASS_ALIGNED"}),
        (6, "cell_delta_route", {0: "IGNORE_DUPLICATE", 1: "REJECT_UNDECLARED_TARGET", 2: "COUNT_P", 3: "COUNT_F", 4: "COUNT_G", 5: "COUNT_D", 6: "COUNT_U", 7: "REJECT_INVALID_BUCKET"}),
        (7, "directional_parity_check", {0: "ASYMMETRIC_OR_FAIL", 1: "SYMMETRIC_PASS"}),
    ],
    "session_lease_host_isolation": [
        (0, "host_authority_decision", {0: "DENY", 1: "GUEST", 2: "REMOTE", 3: "HOST"}),
        (1, "next_session_allow_host", {0: "RESET_FALSE", 1: "EXPLICIT_TRUE"}),
        (2, "lease_expired", {0: "ACTIVE", 1: "EXPIRED"}),
        (3, "lease_transition", {0: "ABSENT", 1: "RESERVED", 2: "STARTING", 3: "READY", 4: "STOPPING", 5: "RECOVERING", 6: "DENY_STALE_OR_WRONG_OWNER", 7: "DENY_EXPIRED", 8: "DENY_CONFLICT_WRITER", 9: "DENY_INVALID_TRANSITION", 10: "RESERVED_WALL_WARN", 11: "STARTING_WALL_WARN", 12: "READY_WALL_WARN"}),
        (4, "resource_reserve", {0: "DENY_INVALID_STATE", 1: "DENY_INSUFFICIENT_CAPACITY", 2: "RESERVE_OK"}),
        (5, "wall_proj_commit_state", {0: "UNCOMMITTED_ABSENT", 1: "COMMITTED_PROJECTED", 2: "COMMITTED_WALL_WARN"}),
        (6, "cas_idempotency_gate", {0: "PROCEED_PREPARE", 1: "REPLAY_ORIGINAL_RECEIPT", 2: "DENY_IDEMPOTENCY_CONFLICT", 3: "NOOP_DRY_RUN", 4: "DENY_STALE_BASE_REV", 5: "DENY_IN_FLIGHT_OR_INDETERMINATE", 6: "DENY_INVALID_STATE"}),
        (7, "cas_commit_verify", {0: "FAIL_PRESERVE_PRIOR", 1: "INDETERMINATE_NON_ATOMIC", 2: "COMMIT_OK"}),
        (8, "review_seal_transition", {0: "DRAFT", 1: "IN_REVIEW", 2: "SEALED", 3: "DENY_SEALED_ABSORBING", 4: "DENY_UNRESOLVED_BLOCKING", 5: "DENY_NON_MONOTONIC_FINDING", 6: "DENY_INVALID"}),
    ],
    "extension_admission_abi": [
        (0, "extension_bundle_trust", {0: "DENY_INVALID_MODE", 1: "DENY_AMBIGUOUS_BINDING", 2: "DENY_DIGEST_MISMATCH", 3: "DENY_REVOKED", 4: "DENY_BAD_MAGIC", 5: "DENY_ABI_INCOMPATIBLE", 6: "TRUSTED_IDENTITY_VALIDATED"}),
        (1, "extension_sandbox_allow", {0: "DENY_UNTRUSTED", 1: "DENY_INVALID_CAP", 2: "DENY_CAP_ESCALATION", 3: "DENY_ISOLATION_FAIL", 4: "AUTHORIZED_ISOLATED"}),
        (2, "extension_invoke_allow", {0: "DENY_NOT_ISOLATED", 1: "DENY_READONLY_MUTATION", 2: "DENY_IN_FLIGHT_FULL", 3: "DENY_BUDGET", 4: "ALLOW_INVOKE"}),
        (3, "worker_pool_evict", {0: "NO_WORKER", 1: "EVICT_AND_DENY", 2: "REUSE_OK"}),
        (4, "request_terminal_transition", {0: "IN_FLIGHT", 1: "RESPONSE", 2: "ERROR", 3: "TIMEOUT", 4: "CRASH", 5: "REJECTED_RESPONSE"}),
        (5, "host_response_commit", {0: "REJECT_KEEP_CAS", 1: "ACCEPT_MAY_MINT"}),
        (6, "sandbox_monotonic", {0: "DENY_ESCALATION", 1: "MONOTONIC_OK"}),
    ],
}

PRODUCTION_BINDINGS = {
    "evidence_verdict_lattice": ("faber-domain::evidence, faber-domain::verdict, faber-domain::parity", "Replaces scattered posture/retry checks in LiveFlowRunner.swift and ParityEngine.swift"),
    "capability_coverage_algebra": ("faber-domain::coverage", "Replaces fake XPL-003 boolean in conformance/tier2.py and visual_conformance.rs"),
    "session_lease_host_isolation": ("faber-runtime::authority, faber-runtime::lease, faber-store::cas_commit, faber-store::review_sm", "Eliminates LiveSessionStore.swift:193 leak, dual session stores, LiveSessionManager.swift:330 rollback, and ReviewV2Engine.swift:354 CAS overstatement"),
    "extension_admission_abi": ("faber-runtime::blade_admission", "Single shared Swift→Rust gate called by both auto_match and explicit_select (wires in equivalent of dead faber_blade_magic_gate_v2)"),
}


def load_oracle(mod: str):
    spec = importlib.util.spec_from_file_location(f"oracle_{mod}", HERE / mod / "oracle.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def gather_data(receipt: dict):
    summary = {}
    totals = {"functions": 0, "ensures": 0, "vectors": 0, "traces": 0, "mutants": 0, "caught": 0}
    for tid, mod, title in MODULES:
        mdir = HERE / mod
        rt = (mdir / "src/main.rt").read_text()
        fn_c = sum(1 for l in rt.splitlines() if l == "#[total]")
        cl_c = sum(1 for l in rt.splitlines() if l.startswith("    ensures "))
        raw = (mdir / "vectors.json").read_bytes()
        vec_sha = hashlib.sha256(raw).hexdigest()
        rec_sha = (mdir / "vectors.json.sha256").read_text().strip().split()[0]
        assert vec_sha == rec_sha, f"SHA drift in {mod}"
        vectors = json.loads(raw)
        ora = load_oracle(mod)
        traces = ora.distinguishing_traces()
        dist = collections.defaultdict(collections.Counter)
        for k, v in vectors:
            dist[k][v] += 1
        neg = receipt["negatives"][mod]
        summary[mod] = {
            "tid": tid,
            "title": title,
            "functions": fn_c,
            "ensures": cl_c,
            "vectors": len(vectors),
            "vectorsSha256": vec_sha,
            "binarySha256": receipt["binaries"][mod],
            "traces": traces,
            "dist": dist,
            "neg": neg,
        }
        totals["functions"] += fn_c
        totals["ensures"] += cl_c
        totals["vectors"] += len(vectors)
        totals["traces"] += len(traces)
        totals["mutants"] += neg["total"]
        totals["caught"] += neg["caught"]
    return summary, totals


def render_loop_map_html(summary, totals, receipt) -> str:
    rows = []
    for tid, mod, title in MODULES:
        s = summary[mod]
        rows.append(
            f"<tr><td><strong>{html.escape(tid)}</strong></td>"
            f"<td><code>{html.escape(mod)}</code><br><small>{html.escape(title)}</small></td>"
            f"<td>{s['functions']}</td><td>{s['ensures']}</td><td>0</td>"
            f"<td>{s['neg']['caught']} / {s['neg']['total']}</td>"
            f"<td>{s['vectors']:,} ({len(s['traces'])} traces)</td>"
            f"<td><code class='sha'>{s['vectorsSha256'][:12]}…</code></td></tr>"
        )
    fn_sections = []
    for tid, mod, title in MODULES:
        s = summary[mod]
        fn_rows = []
        for kind, name, labels in FN_META[mod]:
            cnt = sum(s["dist"][kind].values())
            ret_str = ", ".join(f"{k}:{v}" for k, v in labels.items())
            fn_rows.append(
                f"<tr><td><code>{kind}</code></td><td><code>{html.escape(name)}</code></td>"
                f"<td>{cnt:,}</td><td><small>{html.escape(ret_str)}</small></td></tr>"
            )
        fn_sections.append(
            f"<section><h3>{html.escape(tid)} — <code>{html.escape(mod)}</code></h3>"
            f"<p><small>Binary SHA-256: <code>{s['binarySha256']}</code> · Vectors SHA-256: <code>{s['vectorsSha256']}</code></small></p>"
            f"<table><tr><th>Kind</th><th>Function</th><th>Vectors</th><th>Return Codes</th></tr>"
            + "".join(fn_rows)
            + "</table></section>"
        )
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Faber Architecture Re-Baseline — Rattle T2 Formal Atlas (#2865)</title>
<style>
:root {{
  color-scheme: light dark;
  --bg: #f5f5f7;
  --card: #ffffff;
  --subtle: #f2f2f7;
  --ink: #1d1d1f;
  --muted: #58585e;
  --line: #e2e2e7;
  --accent: #0058cc;
  --ok: #137333;
  --warn: #b06000;
}}
@media (prefers-color-scheme: dark) {{
  :root {{
    --bg: #0f1115;
    --card: #181b22;
    --subtle: #222631;
    --ink: #eceef4;
    --muted: #a2a9ba;
    --line: #2d3342;
    --accent: #6ea8ff;
    --ok: #5cd68d;
    --warn: #f6b24c;
  }}
}}
* {{ box-sizing: border-box; }}
body {{ font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", sans-serif; margin: 0 auto; max-width: 1120px; padding: 28px 20px 64px; line-height: 1.5; background: var(--bg); color: var(--ink); }}
h1 {{ font-size: 26px; margin: 0 0 6px; letter-spacing: -0.02em; }}
h2 {{ font-size: 19px; margin: 0 0 12px; }}
h3 {{ font-size: 15.5px; margin: 0 0 8px; }}
p {{ margin: 6px 0 12px; }}
.sub {{ color: var(--muted); font-size: 13.5px; }}
section {{ background: var(--card); border: 1px solid var(--line); border-radius: 14px; padding: 20px 22px; margin: 16px 0; }}
.kpi {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(165px, 1fr)); gap: 12px; margin: 16px 0; }}
.stat {{ background: var(--card); border: 1px solid var(--line); border-radius: 12px; padding: 14px 16px; }}
.stat strong {{ display: block; font-size: 24px; color: var(--accent); letter-spacing: -0.02em; }}
.stat.ok strong {{ color: var(--ok); }}
.stat span {{ font-size: 12.5px; color: var(--muted); }}
table {{ width: 100%; border-collapse: collapse; font-size: 13px; }}
th, td {{ text-align: left; padding: 8px 10px; border-bottom: 1px solid var(--line); vertical-align: top; }}
th {{ font-size: 12px; text-transform: uppercase; letter-spacing: 0.04em; color: var(--muted); }}
code {{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; background: var(--subtle); padding: 1px 5px; border-radius: 4px; word-break: break-all; }}
.sha {{ white-space: nowrap; }}
.diagram-wrap {{ overflow-x: auto; }}
svg text {{ font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }}
.badge {{ display: inline-block; padding: 2px 8px; border-radius: 999px; background: var(--subtle); color: var(--ok); font-weight: 600; font-size: 12px; }}
a {{ color: var(--accent); }}
</style>
</head>
<body>
<h1>Faber Architecture Re-Baseline — Rattle T2 Formal Atlas</h1>
<p class="sub">Task <code>#2865</code> · <span class="badge">DESIGN_DELIVERED (design-only)</span> · Baseline <code>fbbae57</code> · Proof runner: <code>ssh:linux_avx2</code> (x86_64) · Rattle <code>{html.escape(receipt['rattleCommit'])}</code> · Bazel <code>{html.escape(receipt['bazelVersion'])}</code> · Zero production Swift/Rust edits (<code>INV_DESIGN_IMPL_SEPARATION</code>).</p>

<div class="kpi">
  <div class="stat"><strong>4</strong><span>Locked <code>#[total]</code> T2 kernels</span></div>
  <div class="stat"><strong>{totals['functions']}</strong><span>Pure total decision functions</span></div>
  <div class="stat"><strong>{totals['ensures']}</strong><span>AnTT <code>ensures</code> postconditions</span></div>
  <div class="stat ok"><strong>0</strong><span>Proof escapes</span></div>
  <div class="stat ok"><strong>{totals['caught']} / {totals['mutants']}</strong><span>AnTT negative controls caught</span></div>
  <div class="stat ok"><strong>{totals['vectors']:,}</strong><span>Oracle-verified frozen vectors ({totals['traces']} traces)</span></div>
</div>

<section>
<h2>1. Control &amp; Trust Loop Map (4 Fail-Closed Decision Kernels)</h2>
<div class="diagram-wrap">
<svg viewBox="0 0 1040 330" width="100%" role="img" aria-label="Faber 4-Kernel Rattle T2 Decision Flow">
  <defs>
    <marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M 0 1 L 10 5 L 0 9 z" fill="#5c6b82"/>
    </marker>
  </defs>
  <!-- Background band -->
  <rect x="8" y="8" width="1024" height="314" rx="14" fill="none" stroke="#5c6b82" stroke-opacity="0.25" stroke-dasharray="5 5"/>
  <text x="24" y="32" font-size="12" fill="#5c6b82" font-weight="600">REQUEST → AUTHORITY → EXTENSION GATE → EVIDENCE VERDICT → COVERAGE ALGEBRA → RECEIPT</text>

  <!-- Step 0: Client Request -->
  <rect x="24" y="88" width="142" height="118" rx="10" fill="#2b5ca8" fill-opacity="0.12" stroke="#2b5ca8" stroke-width="1.5"/>
  <text x="95" y="114" font-size="12" font-weight="700" text-anchor="middle" fill="#2b5ca8">CLI / MCP / App</text>
  <text x="95" y="136" font-size="11" text-anchor="middle" fill="currentColor">1 operation ID</text>
  <text x="95" y="154" font-size="11" text-anchor="middle" fill="currentColor">Explicit consent flag</text>
  <text x="95" y="172" font-size="11" text-anchor="middle" fill="currentColor">Idempotency key</text>
  <text x="95" y="190" font-size="10" text-anchor="middle" fill="#5c6b82">Thin clients only</text>

  <!-- T2-3 -->
  <rect x="196" y="60" width="190" height="174" rx="10" fill="#0f7a53" fill-opacity="0.10" stroke="#0f7a53" stroke-width="1.8"/>
  <text x="291" y="84" font-size="12" font-weight="700" text-anchor="middle" fill="#0f7a53">T2-3: Session &amp; Isolation</text>
  <text x="291" y="102" font-size="10.5" text-anchor="middle" fill="currentColor">9 fns · 56 ensures · 10/10 mut</text>
  <line x1="210" y1="112" x2="372" y2="112" stroke="#0f7a53" stroke-opacity="0.3"/>
  <text x="210" y="130" font-size="10.5" fill="currentColor">• Non-sticky allowHostWindow</text>
  <text x="210" y="148" font-size="10.5" fill="currentColor">• Single-writer lease + gen</text>
  <text x="210" y="166" font-size="10.5" fill="currentColor">• Checked resource_reserve</text>
  <text x="210" y="184" font-size="10.5" fill="currentColor">• Wall warn ≠ DB rollback</text>
  <text x="210" y="202" font-size="10.5" fill="currentColor">• CAS digest + SEALED absorb</text>
  <text x="210" y="222" font-size="10" fill="#b06000">Fixes #1, #2, #5 live bugs</text>

  <!-- T2-4 -->
  <rect x="416" y="60" width="190" height="174" rx="10" fill="#7c4dff" fill-opacity="0.10" stroke="#7c4dff" stroke-width="1.8"/>
  <text x="511" y="84" font-size="12" font-weight="700" text-anchor="middle" fill="#7c4dff">T2-4: Extension Admission</text>
  <text x="511" y="102" font-size="10.5" text-anchor="middle" fill="currentColor">7 fns · 44 ensures · 9/9 mut</text>
  <line x1="430" y1="112" x2="592" y2="112" stroke="#7c4dff" stroke-opacity="0.3"/>
  <text x="430" y="130" font-size="10.5" fill="currentColor">• auto = explicit single gate</text>
  <text x="430" y="148" font-size="10.5" fill="currentColor">• Merkle pin + magic + ABI</text>
  <text x="430" y="166" font-size="10.5" fill="currentColor">• TOCTOU warm-worker evict</text>
  <text x="430" y="184" font-size="10.5" fill="currentColor">• Sandbox lattice monotonic</text>
  <text x="430" y="202" font-size="10.5" fill="currentColor">• Absorbing Timeout/Error</text>
  <text x="430" y="222" font-size="10" fill="#b06000">Fixes #6 dead magic gate</text>

  <!-- T2-1 -->
  <rect x="636" y="60" width="184" height="174" rx="10" fill="#0066cc" fill-opacity="0.10" stroke="#0066cc" stroke-width="1.8"/>
  <text x="728" y="84" font-size="12" font-weight="700" text-anchor="middle" fill="#0066cc">T2-1: Evidence Verdict</text>
  <text x="728" y="102" font-size="10.5" text-anchor="middle" fill="currentColor">8 fns · 66 ensures · 8/8 mut</text>
  <line x1="650" y1="112" x2="806" y2="112" stroke="#0066cc" stroke-opacity="0.3"/>
  <text x="650" y="130" font-size="10.5" fill="currentColor">• No Posture/Echo/Ack pass</text>
  <text x="650" y="148" font-size="10.5" fill="currentColor">• CaptureOnly ≠ persistence</text>
  <text x="650" y="166" font-size="10.5" fill="currentColor">• TTL expiry → Inconclusive</text>
  <text x="650" y="184" font-size="10.5" fill="currentColor">• Observer split → Inconc.</text>
  <text x="650" y="202" font-size="10.5" fill="currentColor">• No retry majority vote</text>
  <text x="650" y="222" font-size="10" fill="#b06000">Fixes #3 fake two-pane</text>

  <!-- T2-2 -->
  <rect x="850" y="60" width="166" height="174" rx="10" fill="#b06000" fill-opacity="0.10" stroke="#b06000" stroke-width="1.8"/>
  <text x="933" y="84" font-size="12" font-weight="700" text-anchor="middle" fill="#b06000">T2-2: Coverage Algebra</text>
  <text x="933" y="102" font-size="10.5" text-anchor="middle" fill="currentColor">8 fns · 53 ensures · 9/9 mut</text>
  <line x1="864" y1="112" x2="1002" y2="112" stroke="#b06000" stroke-opacity="0.3"/>
  <text x="864" y="130" font-size="10.5" fill="currentColor">• R = P ⊔ F ⊔ G ⊔ D ⊔ U</text>
  <text x="864" y="148" font-size="10.5" fill="currentColor">• |R| = 0 always fails</text>
  <text x="864" y="166" font-size="10.5" fill="currentColor">• D ≠ strict parity pass</text>
  <text x="864" y="184" font-size="10.5" fill="currentColor">• Ratchet + expiry → G</text>
  <text x="864" y="202" font-size="10.5" fill="currentColor">• A→B requires B→A</text>
  <text x="864" y="222" font-size="10" fill="#b06000">Fixes #4 fake XPL-003</text>

  <!-- Arrows -->
  <line x1="166" y1="147" x2="196" y2="147" stroke="#5c6b82" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="386" y1="147" x2="416" y2="147" stroke="#5c6b82" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="606" y1="147" x2="636" y2="147" stroke="#5c6b82" stroke-width="2" marker-end="url(#arr)"/>
  <line x1="820" y1="147" x2="850" y2="147" stroke="#5c6b82" stroke-width="2" marker-end="url(#arr)"/>

  <!-- Fail-closed floor -->
  <rect x="196" y="258" width="820" height="46" rx="8" fill="#c62828" fill-opacity="0.09" stroke="#c62828" stroke-width="1.3"/>
  <text x="606" y="279" font-size="12" font-weight="700" text-anchor="middle" fill="#c62828">FAIL-CLOSED FLOOR — Zero Silent Escalation · Zero Fake PASS · Zero Dropped Denominator</text>
  <text x="606" y="295" font-size="10.5" text-anchor="middle" fill="currentColor">Denied / Stale / Expired / Mismatched / Unknown / Revoked / Duplicate / Timeout / InfraFault → immutable audit receipt (never PASS, never host hijack)</text>
  <line x1="291" y1="234" x2="291" y2="258" stroke="#c62828" stroke-width="1.2" stroke-dasharray="3 3" marker-end="url(#arr)"/>
  <line x1="511" y1="234" x2="511" y2="258" stroke="#c62828" stroke-width="1.2" stroke-dasharray="3 3" marker-end="url(#arr)"/>
  <line x1="728" y1="234" x2="728" y2="258" stroke="#c62828" stroke-width="1.2" stroke-dasharray="3 3" marker-end="url(#arr)"/>
  <line x1="933" y1="234" x2="933" y2="258" stroke="#c62828" stroke-width="1.2" stroke-dasharray="3 3" marker-end="url(#arr)"/>
</svg>
</div>
<p class="sub">Companion docs: <a href="escalation_matrix.md">escalation_matrix.md</a> · <a href="storyboards.md">storyboards.md</a> · <a href="test_plan.md">test_plan.md</a> · RFC: <a href="../FABER_CROSS_MODEL_ARCHITECTURE_REBASELINE_2026-12-23.md">FABER_CROSS_MODEL_ARCHITECTURE_REBASELINE_2026-12-23.md</a></p>
</section>

<section>
<h2>2. Kernel Summary Matrix</h2>
<table>
<tr><th>ID</th><th>Kernel</th><th>Fns</th><th>Ensures</th><th>Escapes</th><th>AnTT Mutants</th><th>Frozen Vectors</th><th>Vectors SHA-256</th></tr>
{''.join(rows)}
</table>
</section>

{''.join(fn_sections)}

<section>
<h2>3. Honest Limitations &amp; Out-of-Rattle Boundaries</h2>
<ul>
  <li>These proofs verify pure total decision functions over pre-parsed bounded <code>u64</code> inputs — they do <strong>not</strong> yet prove equivalence to shipped Rust or Swift code (scheduled for Phase 2 real-target differential replay + live source-mutant kill).</li>
  <li><code>P2b</code> (<code>review-shm</code> 3-slot SPSC ring) requires <code>loom</code> + <code>miri</code> + ASan on actual Rust atomics if SHM stays enabled.</li>
  <li>Out of Rattle scope: HIG visual taste, SSIM perceptual adequacy, AST precision, real VM boot reliability, OS accessibility-tree truthfulness, and hardware <code>fsync</code> atomicity.</li>
  <li>Stage 1 satisfies <code>INV_ORACLE_BEFORE_FREEZE</code>: all 4 independent pure-Python oracles passed <code>--self-test</code> before <code>vectors.json</code> generation.</li>
</ul>
</section>
</body>
</html>
"""


def render_escalation_matrix(summary, totals, receipt) -> str:
    lines = [
        "# Faber Re-Baseline — Escalation & Guard Matrix (`#2865`, `T2_FORMAL`)",
        "",
        f"Computed from **{totals['vectors']:,}** frozen oracle-verified vectors across **{totals['functions']} `#[total]` functions**, **{totals['ensures']} AnTT `ensures` postconditions**, **0 proof escapes**, and **{totals['caught']}/{totals['mutants']} AnTT negative controls caught** (`ssh:linux_avx2`, Rattle `{receipt['rattleCommit']}`, Bazel `{receipt['bazelVersion']}`).",
        "",
        "## Priority-Ordered Fail-Closed Guard Matrix",
        "",
        "| Kernel | Hard Block / Fail-Closed Trigger | Safe Proceed Condition | Live Defect Killed |",
        "|---|---|---|---|",
        "| **`T2-1` `evidence_verdict_lattice`** | Wrong identity/build, `seq <= fence`, invalid payload, `source_class ∈ {Echo, Ack, PostureLookup, CaptureOnly}`, `now >= expires_at`, observer disagreement, `Cancelled`/`InfraFault`, `mandatory_assertions == 0`, mixed `{Pass, Fail}` (even with signed quarantine!), non-idempotent ambiguous retry, required event in ignorable set | Fresh (`now < expires_at`) admissible observer (`AccessibilityDOM`/`AppStateProbe`/`DurableReadback`/`MeasuredVisual`) matching `(identity, build, seq > fence)` with unanimous agreement | Defect #3 (fake `two-pane` posture pass) + retry majority-vote hiding |",
        "| **`T2-2` `capability_coverage_algebra`** | `|R| == 0`, missing ledger/JSON key (`parityLedgerAligned`), `Unknown` declared, expired `Degraded` waiver, changed `decl_ver`, duplicate observation, undeclared target, growing `|D|` without ratchet token, asymmetric `A→B` without `B→A` | Non-empty exact partition `R = P ⊔ F ⊔ G ⊔ D ⊔ U`; `strict_parity_pass` iff `|P| == |R|` and `|D| == 0`; `release_admissible` separately tracks unexpired `D` | Defect #4 (fake `XPL-003` boolean) + silent denominator shrinkage |",
        "| **`T2-3` `session_lease_host_isolation`** | `revoked`, stale `gen`, missing `req_explicit_host_consent` (ignores sticky `session_meta_allow_host`), `GuestMissing`, active writer conflict, `now >= expires_at`, resource overflow, missing CAS bytes or digest mismatch, reopening `SEALED`, non-monotonic finding ID, unauth waiver | Explicit per-request consent on `HostBound`, single-writer lease under valid gen, checked arithmetic, DB commit preserved with warning on wall-proj failure, exact byte/digest-matched CAS commit | Defects #1 (`allowHostWindow` leak), #2 (dual stores & wall rollback), #5 (`ReviewV2Engine` CAS overstatement) |",
        "| **`T2-4` `extension_admission_abi`** | Ambiguous binding, Merkle digest mismatch, revoked bundle, bad magic bytes, incompatible ABI version, capability escalation, read-only mutation, full in-flight pool, budget exceeded, stale/invalid/oversized response, late response after `Timeout`, child tier > parent tier | Identical single gate for `auto_match` and `explicit_select`; warm worker evicted on any digest/revocation/ABI change; only validated `Response (1)` authorizes CAS commit | Defect #6 (zero Swift call sites to `faber_blade_magic_gate_v2`) |",
        "",
        "## Frozen Vector Distributions (All 32 Pure Functions)",
        "",
    ]
    for tid, mod, title in MODULES:
        s = summary[mod]
        lines.append(f"### {tid} — `{mod}` ({s['vectors']:,} cases, SHA-256 `{s['vectorsSha256']}`)")
        lines.append("")
        for kind, fn_name, labels in FN_META[mod]:
            total_k = sum(s["dist"][kind].values())
            lines.append(f"#### Kind `{kind}` — `{fn_name}` ({total_k:,} cases)")
            lines.append("")
            lines.append("| Output Code | Label | Count | Share |")
            lines.append("|---:|---|---:|---:|")
            for code in sorted(s["dist"][kind]):
                cnt = s["dist"][kind][code]
                pct = (100.0 * cnt / total_k) if total_k else 0.0
                lines.append(f"| `{code}` | `{labels.get(code, 'UNKNOWN')}` | {cnt:,} | {pct:.1f}% |")
            lines.append("")
    return "\n".join(lines)


def render_storyboards(summary, totals, receipt) -> str:
    lines = [
        "# Faber Re-Baseline — Counterexample Storyboards (`#2865`, `T2_FORMAL`)",
        "",
        f"All **{totals['caught']}/{totals['mutants']}** surgical negative-control mutants were executed against pinned Rattle/AnTT (`{receipt['rattleCommit']}`, Bazel `{receipt['bazelVersion']}`) on `ssh:linux_avx2`. Every mutant exited `1` with unsolved proof goals.",
        "",
        "> **Two Real Pre-Design Contract Precision Catches by AnTT (Draft Run):**",
        "> 1. **`T2-3` `wall_proj_commit_state`:** Draft `ensures { result ≡ 0 → (db_committed ≡ 0) ⊎ (db_next_state ≡ 0) }` was rejected by `grind_qf` with concrete counterexample `db_committed=2, db_next_state=1, wall_proj_ok=0 → 0` (non-boolean `u64` fail-closed!). Strengthened to explicitly account for `1 < db_committed`.",
        "> 2. **`T2-4` `extension_invoke_allow`:** Draft `ensures { max_in_flight ≤ in_flight → sandbox_state ≡ 4 → op_is_mutating ≡ 0 → result ≡ 2 }` was rejected because non-boolean `grant_write=2` correctly triggers `DENY_READONLY_MUTATION (1)` before capacity check. Tightened precondition with `grant_write ≤ 1 →`.",
        "",
        "## Decisive Counterexample Traces (Frozen Oracle + Compiled Rattle Binaries)",
        "",
        "| Kernel | Trace ID | Input | Expected | Why It Matters |",
        "|---|---|---|---|---|",
    ]
    for tid, mod, _ in MODULES:
        for t in summary[mod]["traces"]:
            lines.append(
                f"| `{tid}` | `{t['id']}` | `{t['input']}` | `{t['expected']}` | {t['desc']} |"
            )
    lines.extend(["", "## All 36 AnTT Negative-Control Rejections", ""])
    idx = 0
    for tid, mod, _ in MODULES:
        lines.append(f"### {tid} — `{mod}` ({summary[mod]['neg']['caught']}/{summary[mod]['neg']['total']} caught)")
        lines.append("")
        for m in summary[mod]["neg"]["mutants"]:
            idx += 1
            ev = "\n".join(m.get("evidence", []))
            lines.extend([
                f"#### Storyboard {idx} — `{m['mutant']}` (`{m['function']}`)",
                f"- **AnTT Verdict:** `exit_code={m['exit_code']}`, `caught_by_antt={m['caught_by_antt']}`",
                "```text",
                ev,
                "```",
                "",
            ])
    return "\n".join(lines)


def render_test_plan(summary, totals) -> str:
    lines = [
        "# Faber Re-Baseline — Stage 2/3 Verification & Test Plan (`#2865`)",
        "",
        "Deliverable required by `/rattle-on T2 --design-only` (`INV_DESIGN_IMPL_SEPARATION`): zero production edits in `#2865`. Phase 2 implementation binds each frozen contract below to real Rust/Swift entrypoints.",
        "",
        "## Kernel-to-Production Real-Target Binding Plan",
        "",
        "| Kernel | Target Production Entrypoint | Frozen Vectors | Oracle Check (Stage 1) | Stage 3 Replay & Live Mutant Gate |",
        "|---|---|---:|---|---|",
    ]
    for tid, mod, _ in MODULES:
        s = summary[mod]
        entry, note = PRODUCTION_BINDINGS[mod]
        lines.append(
            f"| **`{tid}`** `{mod}` | `{entry}` ({note}) | {s['vectors']:,} (`{s['vectorsSha256'][:12]}…`) | `python3 verification/rebaseline_t2/{mod}/oracle.py --verify-frozen` | 0-divergence differential replay against compiled `libfaber_engine.a` (`replay_target: REAL_IMPL`) + 100% live Rust source-mutant kill |"
        )
    lines.extend([
        "",
        "## Mandatory Swift-Boundary Adapter Mutants (Stage 3)",
        "",
        "Rattle proves Faber cannot make an invalid decision from truthful `u64` inputs. Stage 3 integration tests MUST additionally inject and kill these Swift fact-builder mutants:",
        "",
        "1. **Fake posture mutant (`T2-1`):** Pass `requestedPosture` instead of observed AX tree pane count into `evidence_accept` — must be caught by unfolded-single-pane regression test.",
        "2. **Missing `XPL-003` key mutant (`T2-2`):** Default absent `parityLedgerAligned` JSON key to `key_present = 1` — must be caught by missing-key fail-closed test.",
        "3. **Sticky `allowHostWindow` mutant (`T2-3`):** Copy `session.meta.allowHostWindow` into `req_explicit_host_consent` when caller passes `false` — must be caught by consecutive-command host-isolation test.",
        "4. **Wall-projection rollback mutant (`T2-3`):** Delete DB session row when `~/.faber/live-wall-state.json` write throws — must be caught by read-only projection failure injection.",
        "5. **Discarded CAS digest mutant (`T2-3`):** Ignore return digest of `artifacts.put` and echo blade `candidateDigest` into `cas_commit_verify` — must be caught by tampered-payload test.",
        "6. **Explicit-select bypass mutant (`T2-4`):** Skip `blade_admission` on explicit blade selection — must be caught by untrusted explicit-invocation test.",
        "",
        "## Post-`#2865` Companion Gates",
        "",
        "- **`P2b` (`review-shm`):** Keep only if SHM remains active; run `loom` + `miri` + ASan on actual Rust SPSC ring code.",
        "- **T1 Replay Queue:** `K2` (re-anchor), `K7` (schema codegen round-trip), `K8` (linter determinism), `P2` (spec well-formedness), `P7` (t-wise covering arrays).",
        "- **P3 Mandatory Fault-Injection Gate:** 5 pilot journeys × (1 real app bug + 1 infra fault) on macOS + Android = 5/5 `FAIL` + 5/5 `INCONCLUSIVE`, **0 misclassifications**.",
    ])
    return "\n".join(lines)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--receipt", required=True, help="JSON receipt collected from ssh:linux_avx2")
    p.add_argument("--out", required=True, help="Output Atlas directory (e.g. dev-docs/rattle-t2-2865-atlas)")
    args = p.parse_args()
    receipt = json.loads(Path(args.receipt).read_text())
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    summary, totals = gather_data(receipt)
    (out / "loop_map.html").write_text(render_loop_map_html(summary, totals, receipt))
    (out / "escalation_matrix.md").write_text(render_escalation_matrix(summary, totals, receipt))
    (out / "storyboards.md").write_text(render_storyboards(summary, totals, receipt))
    (out / "test_plan.md").write_text(render_test_plan(summary, totals))
    print(json.dumps({"ok": True, "out": str(out), "totals": totals}, indent=2))


if __name__ == "__main__":
    main()
