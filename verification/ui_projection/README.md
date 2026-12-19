# UI Projection Verification Model

Rattle/AnTT formal model of Faber's pure UI projection `project_ui(canonical_daemon_state) -> (owner_badge, primary_cta, secondary_cta, banner_kind, blocked_reason)`.

## Proven Invariants (`7` `#[total]` functions, `39` `ensures` clauses)
1. **Legal CTA projection:** Every enabled `primary_cta` and `secondary_cta` maps to a legal `action_route` or legal `control_lease` action.
2. **Zero contradictory CTAs:** `ctas_non_contradictory` proves `primary_cta != secondary_cta` and `TakeoverFreeze (11)` and `ThawHandback (12)` are never simultaneously enabled.
3. **Always-available 1-click Takeover/Freeze:** Whenever `agent_running > 0`, `primary_cta == 11` (`TakeoverFreeze`).
