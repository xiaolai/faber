# Verification Consolidation Map (`#2865` Re-Baseline)

This document maps Faber's existing `verification/` domains (kept untouched during `T2_FORMAL --design-only` so `.legion/verification.yaml`'s 16 active SHA-bound verifiers remain green against `fbbae57`) onto the 4 locked Rattle T2 kernels in `verification/rebaseline_t2/`.

> **Design/Implementation Separation (`INV_DESIGN_IMPL_SEPARATION`):** No existing verifier under `verification/`, `.legion/verification.yaml`, `Sources/`, `core/`, `runtime/`, or `conformance/` is modified or deleted in `#2865`. Phase 2 real-target binding replaces the overlapping domain checks below one crate at a time after all 8 Phase 0 defects and Phase 1 authority collapse land.

| Existing `verification/` Domain | Active Role in `fbbae57` | Target Re-Baseline Kernel | What Consolidates |
|---|---|---|---|
| `verification/evidence/` | 178-fn boolean snapshot flags | **`T2-1` `evidence_verdict_lattice`** | Admissibility, source-class guards, TTL freshness, 3-state honesty |
| `verification/observation_fence/` | Observation fence sequence guard | **`T2-1` `evidence_verdict_lattice`** | `seq > action_fence`, observer independence |
| `verification/comparison/` | Comparison verdict checks | **`T2-1` `evidence_verdict_lattice`** | Conservative `verdict_join`, Kleene K3 `verdict_conj`, projected trace `≈` |
| `verification/live/` | Live flow checks | **`T2-1` `evidence_verdict_lattice`** + **`T2-3` `session_lease_host_isolation`** | Outcome observation vs requested posture; session authority & teardown |
| `verification/parity/` | Parity threshold booleans | **`T2-2` `capability_coverage_algebra`** | Disjoint `R = P ⊔ F ⊔ G ⊔ D ⊔ U`, `strict_parity_pass`, `XPL-003` replacement |
| `verification/conformance/` | Tier-2 rules & ledger check | **`T2-2` `capability_coverage_algebra`** | Unexpired `D` waivers, degradation ratchet, denominator stability |
| `verification/host/` | Host isolation guards | **`T2-3` `session_lease_host_isolation`** | Non-sticky `allowHostWindow` reset, `GuestMissing` never escalates |
| `verification/control_lease/` | Control lease FSM | **`T2-3` `session_lease_host_isolation`** | Single-writer lease + fencing epochs, exact expiry boundary |
| `verification/resources/` | VM / resource pool reservations | **`T2-3` `session_lease_host_isolation`** | Overflow-free `resource_reserve` checked arithmetic |
| `verification/startup/` | Startup / wall projection init | **`T2-3` `session_lease_host_isolation`** | `wall_proj_commit_state` (projection failure never rolls back DB commit) |
| `verification/escalation_router/` | Escalation & action gating | **`T2-3` `session_lease_host_isolation`** + **`T2-4` `extension_admission_abi`** | Human review sealing & authority escalation fail-closed |
| `verification/action_route/` | Route / dispatch permissions | **`T2-4` `extension_admission_abi`** | Unified single gate for `auto_match` & `explicit_select` |
| `verification/universal_reviewer/` | Wave 1 reviewer SHM/CAS/anchor/cap | **`T2-3`** (CAS/review) + **`T2-4`** (magic/ABI/sandbox) + **`P2b`** (`review-shm` w/ `loom`/`miri`) | Re-anchor (`K2`) moves to T1 replay; SHM stays behind `P2b` gate |

## Retained Outside These 4 Kernels

- **`P2b` (`review-shm`):** Bounded 3-slot SPSC ring ownership + `loom`/`miri`/ASan gate on real Rust atomics (only if SHM transport stays enabled).
- **T1 Differential Replay & Mutant Queue:** `K2` (re-anchor), `K7` (schema codegen round-trip), `K8` (linter determinism), `P2` (intent-spec well-formedness), `P7` (t-wise covering arrays), plus **Swift-boundary adapter mutation testing**.
- **Existing Icon/Editor/Desktop/Storage/History Domains (`icon`, `editor`, `desktop`, `console`, `workbench`, `storage`, `history`, `reopen`, `live_reload`, `project`, `visual`, `policy`):** Continue running unchanged in `.legion/verification.yaml` until Phase 1 crate collapse (`core/` → `~6` crates).
