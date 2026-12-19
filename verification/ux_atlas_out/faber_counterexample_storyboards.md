# Faber Multi-Actor Counterexample Storyboards

Generated from real **negative-control mutations** executed against the pinned Rattle/AnTT prover (`3237c1496bb7`). Every single mutation caused `bazel build` to fail with unsolved AnTT proof goals (`5/5` caught).

---

## Storyboard 1 — Agent Spins Through Human Freeze (`control_lease`)
- **Panel 1 (Setup):** Agent holds lease (`owner=1, inflight=0`) and runs a live visual-fix loop.
- **Panel 2 (Adversarial Interleaving):** Human clicks **Freeze** (`frozen=1`), expecting immediate deterministic pause; mutated `AgentAct` ignores `frozen == 0`.
- **Panel 3 (Bug Without Proof):** Agent keeps firing `AgentAct` while frozen — creating Agent↔Human tug-of-war on the live session.
- **Panel 4 (Rattle/AnTT Catch):** `error: `can_step` has goals that its tactic doesn't prove` — concrete counterexample `owner=1, frozen=1, op=2 -> true` rejected at compile time.

---

## Storyboard 2 — Silent Host-Desktop Hijack (`escalation_router`)
- **Panel 1 (Setup):** Local VM is unavailable; action targets `blast_radius=HostDesktop (2)` with `host_opt_in=0`.
- **Panel 2 (Adversarial Interleaving):** Mutated router drops the `HardBlock (3)` branch and falls through to `AutoProceed (0)`.
- **Panel 3 (Bug Without Proof):** Background agent silently activates windows and injects input on Caesar's active macOS desktop without `--allow-host-window`.
- **Panel 4 (Rattle/AnTT Catch):** `error: `route_decision` has goals that its tactic doesn't prove` — concrete counterexample `blast_radius=2, host_opt_in=0 -> 0` rejected at compile time.

---

## Storyboard 3 — Dead-End Error Screen (`action_route`)
- **Panel 1 (Setup):** Live capture fails transiently, transitioning the session from `Captured (2)` to `ErrorRecoverable (8)`.
- **Panel 2 (Adversarial Interleaving):** Mutated `legal_transition` drops 1-hop `Capture (2)` recovery from stage `8`, leaving only full `Reset (10)`.
- **Panel 3 (Bug Without Proof):** User/Agent loses session context and `recover_two_hops(8)` can no longer return to `Captured (2)` in 1 hop.
- **Panel 4 (Rattle/AnTT Catch):** `error: `recovery_action` has goals that its tactic doesn't prove` — concrete counterexample `stage=8, action=2 -> false` rejected at compile time.

---

## Storyboard 4 — Stale Frame Produces False `Cleared` Verdict & Shifted Clicks (`observation_fence`)
- **Panel 1 (Setup):** Daemon advances `live_frame` from `0 -> 1` after window resize while Agent still holds `req_frame=0`.
- **Panel 2 (Adversarial Interleaving):** Mutated `fence_route` skips the `live_frame != req_frame` guard and accepts the stale request (`route=0`).
- **Panel 3 (Bug Without Proof):** Stale pre-resize coordinates click the wrong button (shifted click) or mark a broken screen `Cleared` (false verdict).
- **Panel 4 (Rattle/AnTT Catch):** `error: `fence_route` has goals that its tactic doesn't prove` — concrete counterexample `live_frame=1, req_frame=0 -> Accepted (0)` rejected at compile time.

---

## Storyboard 5 — Runaway Background Agent Hides 1-Click Takeover (`ui_projection`)
- **Panel 1 (Setup):** Background agent loop is actively executing (`agent_running=1`) at stage `Captured (2)`.
- **Panel 2 (Adversarial Interleaving):** Mutated `primary_cta` returns `Launch (1)` instead of `Takeover/Freeze (11)` while `agent_running=1`.
- **Panel 3 (Bug Without Proof):** Human sees an illegal `Launch` button instead of 1-click **Takeover / Freeze**, leaving no instant brake on the running agent.
- **Panel 4 (Rattle/AnTT Catch):** `error: `primary_cta` has goals that its tactic doesn't prove` — unsolved goal `0 < agent_running -> result == 11` rejected at compile time.
