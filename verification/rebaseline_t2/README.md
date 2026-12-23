# Faber Architecture Re-Baseline — Stage 1 Rattle T2 Models (`#2865`)

Verification-only `T2_FORMAL --design-only` formal models for Faber's architecture re-baseline (`dev-docs/FABER_CROSS_MODEL_ARCHITECTURE_REBASELINE_2026-12-23.md`, Decision `#376`).

> **Strict Separation (`INV_DESIGN_IMPL_SEPARATION`):** Zero edits to `Sources/`, `core/`, `runtime/`, `conformance/`, or `.legion/verification.yaml`. `#2865` delivers proved specs, independent Python oracles, frozen canonical vectors, and visual Atlas artifacts at `DESIGN_DELIVERED`.

## Kernels

| ID | Module | Purpose |
|---|---|---|
| `T2-1` | [`evidence_verdict_lattice/`](evidence_verdict_lattice/) | Evidence admissibility, source-class guards, TTL freshness, flat conservative join, Kleene K3 conjunction, observer independence, retry honesty, projected trace equivalence |
| `T2-2` | [`capability_coverage_algebra/`](capability_coverage_algebra/) | Disjoint coverage partition (`R = P ⊔ F ⊔ G ⊔ D ⊔ U`), non-empty denominator, unexpired waivers, strict vs release gate, degradation ratchet, `XPL-003` replacement, directional parity symmetry |
| `T2-3` | [`session_lease_host_isolation/`](session_lease_host_isolation/) | Non-sticky `allowHostWindow` reset & host authority, single-writer lease + fencing epochs, overflow-free resource reserve, wall-projection non-rollback, idempotent CAS commit & `SEALED` review state machine |
| `T2-4` | [`extension_admission_abi/`](extension_admission_abi/) | Single unified gate for `auto_match` & `explicit_select`, Merkle trust pin, magic/ABI fail-closed check, TOCTOU warm-worker eviction, sandbox lattice monotonicity, absorbing terminal request outcomes |

## Consolidation & Atlas

- Existing `verification/` consolidation map: [`CONSOLIDATION_MAP.md`](CONSOLIDATION_MAP.md)
- Atlas generator: [`build_atlas.py`](build_atlas.py)
- Generated Visual Atlas: `../../dev-docs/rattle-t2-2865-atlas/` (`loop_map.html`, `escalation_matrix.md`, `storyboards.md`, `test_plan.md`)

## Reproduction (on isolated Linux x86-64 proof host)

```sh
for m in evidence_verdict_lattice capability_coverage_algebra session_lease_host_isolation extension_admission_abi; do
  python3 "verification/rebaseline_t2/$m/oracle.py" --self-test
  bash "verification/rebaseline_t2/$m/prove.sh" "$RATTLE_SOURCE" "/tmp/$m.bin"
  python3 "verification/rebaseline_t2/$m/oracle.py" --binary "/tmp/$m.bin"
  bash "verification/rebaseline_t2/$m/negative.sh" "$RATTLE_SOURCE"
  python3 "verification/rebaseline_t2/$m/oracle.py" --verify-frozen
done
```
