# Action Route Verification Model

Rattle/AnTT formal model of Faber's canonical action routes shared identically by CLI, MCP, Daemon, and GUI.

## State & Surface Encoding
- `stage`: `0=Idle`, `1=Launched`, `2=Captured`, `3=Inspected`, `4=Pinned`, `5=Fixed`, `6=Reverified`, `7=Cleared`, `8=ErrorRecoverable`, `9=Evicted`
- `surface`: `0=CLI`, `1=MCP`, `2=Daemon`, `3=GUI`
- `action`: `1=Launch`, `2=Capture`, `3=Inspect`, `4=Pin`, `5=Fix`, `6=Reverify`, `7=Clear`, `8=Fail`, `9=Evict`, `10=Reset`

## Proven Invariants (`6` `#[total]` functions, `23` `ensures` clauses)
1. **Strict CLI=MCP=Daemon=GUI equivalence:** For all valid surfaces `s1, s2 < 4`, `surface_allowed(s1, stage, action) == surface_allowed(s2, stage, action)` — zero GUI-only transitions.
2. **Zero dead-end screens:** Every valid stage `0..9` has a canonical `recovery_action(stage)` that satisfies `legal_transition(stage, result) == true`.
3. **≤2-hop recovery from every error/eviction state:** `ErrorRecoverable (8)` recovers to `Captured (2)` in 1 hop; `Evicted (9)` recovers via `Launched (1)` to `Captured (2)` in 2 hops.
