# Escalation Router Verification Model

Rattle/AnTT formal model of Faber's minimal-interruption escalation router.

## Inputs & Outputs
- `verdict_conf`: `0=Low/Fail`, `1=Borderline`, `2=High/Clear`
- `blast_radius`: `0=IsolatedVM`, `1=LocalWorkspace`, `2=HostDesktop`, `3=ExternalIrreversible`
- `host_opt_in`: `0=No`, `1=ExplicitOptIn`
- `retry_count`: `0..N` (auto-retry cap `< 2`)
- `resource_pressure`: `0=Normal`, `1=High`
- `pin_ambiguity`: `0=Clear`, `1=Ambiguous`
- `decision`: `0=AutoProceed`, `1=AutoRetry`, `2=AskHuman`, `3=HardBlock`

## Proven Invariants (`3` `#[total]` functions, `15` `ensures` clauses)
1. **Zero silent host-desktop hijacks:** `blast_radius == 2` with `host_opt_in == 0` always yields `HardBlock (3)` with `HostDesktopDenied (1)`.
2. **Strictly bounded agent retries:** `AutoRetry (1)` is only emitted when `retry_count < 2`; once `retry_count >= 2`, retries never fire again.
3. **Minimal human interruptions:** High-confidence isolated/local work (or explicitly opted-in host work) with normal pressure and unambiguous pins always yields `AutoProceed (0)`.
4. **Explicit irreversible gate:** `blast_radius == 3` never auto-proceeds or auto-retries.
