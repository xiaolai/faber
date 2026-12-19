# Control Lease Verification Model

Rattle/AnTT formal model of Faber's Agent ↔ Human control lease (`Freeze`, `Thaw`, `Handback`, and in-flight receipt preservation).

## State Encoding
- `owner`: `0=None`, `1=Agent`, `2=Human`
- `frozen`: `0=Active`, `1=Frozen`
- `inflight`: `0=Idle`, `1=ReceiptInFlight`
- `op`: `1=AgentAcquire`, `2=AgentAct`, `3=AgentRelease`, `4=HumanTakeover`, `5=HumanFreeze`, `6=HumanThaw`, `7=HumanHandback`, `8=FinalizeReceipt`

## Proven Invariants (`6` `#[total]` functions, `27` `ensures` clauses)
1. **Zero Agent↔Human tug-of-war:** Whenever `owner == 2` (Human), all Agent operations (`op ∈ {1,2,3}`) are rejected.
2. **≤1-step Human takeover without corrupting in-flight receipts:** `HumanTakeover` (`op == 4`) and `HumanFreeze` (`op == 5`) always succeed (`can_step == true`), transfer ownership to `Human (2)` in 1 step, and leave `inflight` untouched.
3. **Deterministic Agent pause on freeze:** Whenever `frozen == 1`, `agent_paused == true` and Agent operations (`op ∈ {1,2}`) are rejected; Agent operations can never unfreeze a frozen session.
4. **Monotonic lease epoch:** Ownership transfers (`op ∈ {1,4,7}`) advance `epoch` by `+1` without overflow.
