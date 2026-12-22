"""Independent Python oracle for Faber Universal Human Artifact Reviewer (Wave 1, T2_FORMAL).

Authoritative reference specification for all 5 invariants across 14 pure total functions:
  1. INV_ANCHOR_NO_PHANTOM_SIGNOFF  (kinds 0, 1, 2)
  2. INV_ZERO_SILENT_MUTATION       (kinds 3, 4, 5)
  3. INV_SHM_RING_NO_TEAR_NO_SIGBUS (kinds 6, 7, 8, 9)
  4. INV_CAS_IMMUTABILITY_AND_BINDING (kinds 10, 11)
  5. INV_CAPABILITY_FAIL_CLOSED     (kinds 12, 13)
"""
import argparse
import hashlib
import itertools
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
U64_MAX = (1 << 64) - 1


# ---------------------------------------------------------------------------
# Independent Reference Functions (do NOT import or mirror Rattle AST blindly)
# ---------------------------------------------------------------------------

def ref_anchor_reanchor_state(same_digest, exact_match, content_fp_match, ambiguous):
    # 0=EXACT, 1=RELOCATED_CANDIDATE, 2=ORPHANED
    if ambiguous != 0:
        return 2
    if same_digest == 1 and exact_match == 1:
        return 0
    if same_digest == 0 and content_fp_match == 1:
        return 1
    return 2


def ref_anchor_approval_valid(approved_sha, current_sha, approved_anchor, current_anchor, reanchor_state, human_actor):
    return int(
        approved_sha > 0
        and current_sha > 0
        and approved_sha == current_sha
        and approved_anchor > 0
        and current_anchor > 0
        and approved_anchor == current_anchor
        and reanchor_state == 0
        and human_actor == 1
    )


def ref_anchor_remap_decision(reanchor_state, human_confirmed, new_approval_signed):
    # 0=REJECT, 1=REMAP_COMMENT_ONLY, 2=REMAP_WITH_FRESH_SIGNOFF
    if reanchor_state == 1 and human_confirmed == 1:
        if new_approval_signed == 1:
            return 2
        if new_approval_signed == 0:
            return 1
    return 0


def ref_patch_op_route(op, blade_has_edit_cap, source_write_requested, dry_run, base_sha, live_sha, explicit_human_commit):
    if source_write_requested != 0:
        return 1  # DENY_SILENT_WRITE
    if op > 4:
        return 7  # DENY_INVALID_OP
    if op <= 3:
        return 0  # ALLOW_READ_ONLY
    if blade_has_edit_cap != 1:
        return 2  # DENY_NO_EDIT_CAP
    if base_sha == 0 or base_sha != live_sha:
        return 3  # DENY_STALE_BASE
    if dry_run == 1:
        return 4  # STAGE_CAS_DRY_RUN
    if dry_run != 0:
        return 6  # DENY_MISSING_CONFIRM
    return 5 if explicit_human_commit == 1 else 6


def ref_patch_candidate_distinct(base_sha, candidate_sha, committed):
    return int(committed == 1 and base_sha > 0 and candidate_sha > 0 and base_sha != candidate_sha)


def ref_frame_header_accept(header_sha, expected_sha, frame_epoch, view_epoch):
    if header_sha == 0 or expected_sha == 0:
        return 0
    if header_sha != expected_sha:
        return 1
    if frame_epoch != view_epoch:
        return 2
    return 3


def ref_ring_commit_action(producer_slot, consumer_slot, spare_slot, fence_elapsed_us, fence_timeout_us, frame_epoch, live_epoch):
    slots = (producer_slot, consumer_slot, spare_slot)
    if any(s > 2 for s in slots) or len(set(slots)) != 3:
        return 0
    if frame_epoch < live_epoch:
        return 1
    if fence_timeout_us == 0 or fence_elapsed_us >= fence_timeout_us:
        return 2
    if frame_epoch > live_epoch:
        return 3
    return 4


def ref_ring_swap_disjoint(producer_slot, consumer_slot, spare_slot, do_swap):
    slots = (producer_slot, consumer_slot, spare_slot)
    if any(s > 2 for s in slots) or len(set(slots)) != 3:
        return 0
    if do_swap == 1:
        next_slots = (spare_slot, consumer_slot, producer_slot)
    else:
        next_slots = slots
    return int(len(set(next_slots)) == 3 and all(s <= 2 for s in next_slots))


def ref_seek_epoch_next(current_epoch, incoming_epoch):
    return max(current_epoch, incoming_epoch)


def ref_slab_bounds_safe(shrink_sealed, grow_sealed, slab_size, offset, length):
    if shrink_sealed != 1 or grow_sealed != 1:
        return 0
    if slab_size == 0:
        return 1
    # Exact mathematical non-wrapping check (Python ints have arbitrary precision).
    if offset + length > slab_size:
        return 2
    return 3


def ref_cas_publish_state(staged, fsync_ok, digest_matches, target_exists, existing_sha_matches, b3t_present):
    # b3t_present is intentionally unused: .b3t Merkle index never forks identity.
    _ = b3t_present
    if staged != 1:
        return 0
    if fsync_ok != 1:
        return 1
    if digest_matches != 1:
        return 2
    if target_exists == 1:
        return 3 if existing_sha_matches == 1 else 4
    if target_exists == 0:
        return 5
    return 4


def ref_cas_cache_lookup(req_sha, cached_sha, req_ver, cached_ver, req_params, cached_params, b3t_differs):
    _ = b3t_differs
    return int(
        req_sha > 0
        and req_sha == cached_sha
        and req_ver > 0
        and req_ver == cached_ver
        and req_params > 0
        and req_params == cached_params
    )


def ref_magic_classify(magic_known, polyglot_flag, ext_matches):
    _ = ext_matches
    if magic_known != 1:
        return 0
    if polyglot_flag != 0:
        return 1
    return 2


def ref_capability_gate(magic_class, required_tier, granted_tier, sandbox_ok, producer_trust_pin):
    if magic_class != 2:
        return 0
    if required_tier > 2 or granted_tier > 2:
        return 1
    if granted_tier < required_tier:
        return 2
    if sandbox_ok != 1:
        return 3
    if required_tier == 2 and producer_trust_pin != 1:
        return 4
    return 5


DISPATCH = {
    0: ref_anchor_reanchor_state,
    1: ref_anchor_approval_valid,
    2: ref_anchor_remap_decision,
    3: ref_patch_op_route,
    4: ref_patch_candidate_distinct,
    5: ref_frame_header_accept,
    6: ref_ring_commit_action,
    7: ref_ring_swap_disjoint,
    8: ref_seek_epoch_next,
    9: ref_slab_bounds_safe,
    10: ref_cas_publish_state,
    11: ref_cas_cache_lookup,
    12: ref_magic_classify,
    13: ref_capability_gate,
}


# ---------------------------------------------------------------------------
# Case Generator (Exhaustive small domains + Boundary & Distinguishing sweeps)
# ---------------------------------------------------------------------------

def cases():
    rows = []

    # Kind 0: exhaustive anchor_reanchor_state (2^4 = 16) + invalid value probes
    for vals in itertools.product((0, 1), repeat=4):
        rows.append([0, *vals])
    rows.extend([[0, 2, 1, 1, 0], [0, 1, 2, 0, 0], [0, 0, 0, 2, 0], [0, 0, 0, 0, 2]])

    # Kind 1: anchor_approval_valid (SHA/anchor identity, zero, U64_MAX, state, actor)
    sha_pairs = [(0, 0), (0, 1), (1, 0), (1, 1), (1, 2), (U64_MAX, U64_MAX), (U64_MAX, U64_MAX - 1)]
    anc_pairs = [(0, 1), (1, 0), (10, 10), (10, 11), (U64_MAX, U64_MAX)]
    for (s1, s2), (a1, a2) in itertools.product(sha_pairs, anc_pairs):
        for st, actor in itertools.product((0, 1, 2), (0, 1)):
            rows.append([1, s1, s2, a1, a2, st, actor])

    # Kind 2: exhaustive anchor_remap_decision (4 x 3 x 3 = 36)
    for st, conf, signed in itertools.product((0, 1, 2, 3), (0, 1, 2), (0, 1, 2)):
        rows.append([2, st, conf, signed])

    # Kind 3: patch_op_route
    for op in (0, 1, 2, 3, 4, 5, U64_MAX):
        for cap, sw, dry, commit in itertools.product((0, 1), (0, 1), (0, 1), (0, 1)):
            for b, l in ((0, 0), (1, 1), (1, 2), (U64_MAX, U64_MAX)):
                rows.append([3, op, cap, sw, dry, b, l, commit])
    # Extra non-boolean flag probes
    rows.extend([
        [3, 4, 1, 2, 1, 1, 1, 1],
        [3, 4, 1, 0, 2, 1, 1, 1],
        [3, 4, 2, 0, 0, 1, 1, 1],
    ])

    # Kind 4: patch_candidate_distinct
    vals = (0, 1, 2, U64_MAX - 1, U64_MAX)
    for b, c, com in itertools.product(vals, vals, (0, 1, 2)):
        rows.append([4, b, c, com])

    # Kind 5: frame_header_accept
    svals = (0, 1, 2, U64_MAX)
    evals = (0, 1, 2, U64_MAX)
    for hs, es, fe, ve in itertools.product(svals, svals, evals, evals):
        rows.append([5, hs, es, fe, ve])

    # Kind 6: ring_commit_action (all slot triples 0..3 filtered to key topologies + epoch/fence boundaries)
    topologies = [
        (0, 1, 2), (2, 0, 1), (1, 2, 0),  # valid permutations
        (0, 0, 1), (0, 1, 0), (1, 0, 0),  # aliasing bugs
        (3, 1, 2), (0, 3, 2), (0, 1, 3),  # out-of-range
    ]
    fences = [(0, 2000), (1999, 2000), (2000, 2000), (2001, 2000), (0, 0), (U64_MAX, U64_MAX)]
    ep_pairs = [(0, 0), (0, 1), (1, 1), (2, 1), (U64_MAX - 1, U64_MAX), (U64_MAX, U64_MAX)]
    for (p, c, s), (el, to), (fe, le) in itertools.product(topologies, fences, ep_pairs):
        rows.append([6, p, c, s, el, to, fe, le])

    # Kind 7: ring_swap_disjoint (exhaustive 4^3 x 2 = 128)
    for p, c, s, sw in itertools.product((0, 1, 2, 3), (0, 1, 2, 3), (0, 1, 2, 3), (0, 1)):
        rows.append([7, p, c, s, sw])

    # Kind 8: seek_epoch_next
    ep_vals = (0, 1, 2, 99, U64_MAX - 1, U64_MAX)
    for cur, inc in itertools.product(ep_vals, ep_vals):
        rows.append([8, cur, inc])

    # Kind 9: slab_bounds_safe (includes overflow-wrap attack at U64_MAX!)
    sizes = (0, 1, 64, 4096, U64_MAX)
    offsets = (0, 1, 64, 65, 4096, U64_MAX - 1, U64_MAX)
    lengths = (0, 1, 64, 4096, U64_MAX)
    for sh, gr in itertools.product((0, 1), (0, 1)):
        for sz, off, ln in itertools.product(sizes, offsets, lengths):
            rows.append([9, sh, gr, sz, off, ln])
    # Non-boolean seal flag probes
    rows.extend([[9, 2, 1, 64, 0, 1], [9, 1, 2, 64, 0, 1]])

    # Kind 10: exhaustive cas_publish_state (2^6 = 64) + non-boolean target_exists
    for bits in itertools.product((0, 1), repeat=6):
        rows.append([10, *bits])
    rows.extend([[10, 1, 1, 1, 2, 1, 0], [10, 1, 1, 1, 2, 0, 1]])

    # Kind 11: cas_cache_lookup
    key_pairs = [(0, 0), (1, 1), (1, 2), (U64_MAX, U64_MAX)]
    for sp, vp, pp, b3t in itertools.product(key_pairs, key_pairs, key_pairs, (0, 1)):
        rows.append([11, sp[0], sp[1], vp[0], vp[1], pp[0], pp[1], b3t])

    # Kind 12: exhaustive magic_classify (2^3 = 8) + non-boolean probes
    for bits in itertools.product((0, 1), repeat=3):
        rows.append([12, *bits])
    rows.extend([[12, 2, 0, 1], [12, 1, 2, 1]])

    # Kind 13: exhaustive capability_gate (4 x 4 x 4 x 2 x 2 = 256)
    for mc, rt, gt, sb, pin in itertools.product((0, 1, 2, 3), (0, 1, 2, 3), (0, 1, 2, 3), (0, 1), (0, 1)):
        rows.append([13, mc, rt, gt, sb, pin])

    return rows


# ---------------------------------------------------------------------------
# Distinguishing Traces (multi-step end-to-end invariant checks)
# ---------------------------------------------------------------------------

def distinguishing_traces():
    traces = []

    # Trace 1: Relocated anchor must NOT auto-transfer prior signoff.
    s_exact = ref_anchor_reanchor_state(1, 1, 1, 0)
    assert s_exact == 0
    assert ref_anchor_approval_valid(100, 100, 7, 7, s_exact, 1) == 1
    s_reloc = ref_anchor_reanchor_state(0, 1, 1, 0)
    assert s_reloc == 1  # Changed artifact digest -> RELOCATED_CANDIDATE, never EXACT!
    assert ref_anchor_approval_valid(100, 200, 7, 7, s_reloc, 1) == 0
    assert ref_anchor_remap_decision(s_reloc, 1, 0) == 1  # comment only
    assert ref_anchor_remap_decision(s_reloc, 1, 1) == 2  # fresh signoff on new rev
    s_ambig = ref_anchor_reanchor_state(0, 0, 1, 1)
    assert s_ambig == 2  # ambiguous -> ORPHANED
    assert ref_anchor_remap_decision(s_ambig, 1, 1) == 0  # orphaned cannot signoff
    traces.append("T1_ANCHOR_NO_PHANTOM_SIGNOFF")

    # Trace 2: Patch dry-run vs silent write vs fresh CAS candidate vs stale frame header.
    assert ref_patch_op_route(0, 0, 1, 1, 10, 10, 0) == 1  # open cannot write source
    assert ref_patch_op_route(4, 1, 1, 0, 10, 10, 1) == 1  # patch cannot write source
    assert ref_patch_op_route(4, 1, 0, 1, 10, 10, 0) == 4  # dry-run staged
    assert ref_patch_op_route(4, 1, 0, 0, 10, 10, 0) == 6  # missing confirm rejected
    assert ref_patch_op_route(4, 1, 0, 0, 10, 10, 1) == 5  # new CAS candidate
    assert ref_patch_candidate_distinct(10, 10, 1) == 0  # identical digest rejected
    assert ref_patch_candidate_distinct(10, 11, 1) == 1  # distinct CAS digest ok
    assert ref_frame_header_accept(10, 11, 5, 5) == 1  # stale revision rejected
    assert ref_frame_header_accept(11, 11, 4, 5) == 2  # stale view_epoch rejected
    assert ref_frame_header_accept(11, 11, 5, 5) == 3  # matching frame accepted
    traces.append("T2_ZERO_SILENT_MUTATION")

    # Trace 3: Triple-buffer swap + 2ms fence timeout + monotonic seek + sealed slab overflow attack.
    assert ref_ring_commit_action(0, 0, 1, 100, 2000, 3, 3) == 0  # alias denied
    assert ref_ring_commit_action(0, 1, 2, 2000, 2000, 3, 3) == 2  # timeout fallback
    assert ref_ring_commit_action(0, 1, 2, 1999, 2000, 3, 3) == 4  # atomic swap ok
    assert ref_ring_swap_disjoint(0, 1, 2, 1) == 1
    assert ref_seek_epoch_next(5, 3) == 5  # stale seek ignored
    assert ref_seek_epoch_next(5, 8) == 8  # forward seek wins
    assert ref_slab_bounds_safe(1, 0, 4096, 0, 64) == 0  # missing F_SEAL_GROW
    assert ref_slab_bounds_safe(1, 1, 4096, U64_MAX, 1) == 2  # wraparound denied
    assert ref_slab_bounds_safe(1, 1, 4096, 4032, 64) == 3  # exact fit ok
    traces.append("T3_SHM_RING_NO_TEAR_NO_SIGBUS")

    # Trace 4: CAS staging unreachable until fsync+digest match; .b3t non-interference.
    assert ref_cas_publish_state(1, 0, 1, 0, 0, 1) == 1  # un-fsynced denied
    assert ref_cas_publish_state(1, 1, 0, 0, 0, 1) == 2  # bad digest quarantined
    assert ref_cas_publish_state(1, 1, 1, 1, 0, 0) == 4  # collision denied
    assert ref_cas_publish_state(1, 1, 1, 0, 0, 0) == ref_cas_publish_state(1, 1, 1, 0, 0, 1) == 5
    assert ref_cas_cache_lookup(9, 9, 2, 2, 7, 7, 0) == ref_cas_cache_lookup(9, 9, 2, 2, 7, 7, 1) == 1
    assert ref_cas_cache_lookup(9, 9, 2, 2, 7, 8, 0) == 0  # params_hash mismatch -> miss
    traces.append("T4_CAS_IMMUTABILITY_AND_BINDING")

    # Trace 5: Polyglot/extension spoof + capability lattice + sandbox failure fail-closed.
    assert ref_magic_classify(0, 0, 1) == 0  # ext match ignored when magic unknown
    assert ref_magic_classify(1, 1, 1) == 1  # polyglot denied
    mc = ref_magic_classify(1, 0, 0)
    assert mc == 2  # magic wins even if extension mismatches
    assert ref_capability_gate(mc, 1, 0, 1, 0) == 2  # T0 cannot run T1
    assert ref_capability_gate(mc, 1, 1, 0, 1) == 3  # sandbox failure -> deny
    assert ref_capability_gate(mc, 2, 2, 1, 0) == 4  # T2 without trust pin -> deny
    assert ref_capability_gate(mc, 2, 2, 1, 1) == 5  # T2 pinned + sandboxed -> allow
    traces.append("T5_CAPABILITY_FAIL_CLOSED")

    return traces


def check_invariants(rows, out):
    for row, got in zip(rows, out):
        kind = row[0]
        val = got[1]
        assert got[0] == kind
        if kind == 1:
            _, s1, s2, a1, a2, st, actor = row
            if val == 1:
                assert s1 > 0 and s1 == s2 and a1 > 0 and a1 == a2 and st == 0 and actor == 1
        elif kind == 2:
            _, st, conf, signed = row
            if val == 2:
                assert st == 1 and conf == 1 and signed == 1
            if st == 2 or conf != 1:
                assert val == 0
        elif kind == 3:
            _, op, cap, sw, dry, b, l, commit = row
            if sw != 0:
                assert val == 1
            if val in (4, 5):
                assert op == 4 and cap == 1 and sw == 0 and b > 0 and b == l
            if val == 5:
                assert dry == 0 and commit == 1
        elif kind == 5:
            _, hs, es, fe, ve = row
            if val == 3:
                assert hs > 0 and hs == es and fe == ve
        elif kind == 6:
            _, p, c, s, el, to, fe, le = row
            if val == 4:
                assert p <= 2 and c <= 2 and s <= 2 and len({p, c, s}) == 3
                assert to > 0 and el < to and fe == le
        elif kind == 8:
            _, cur, inc = row
            assert val >= cur and val >= inc
        elif kind == 9:
            _, sh, gr, sz, off, ln = row
            if val == 3:
                assert sh == 1 and gr == 1 and sz > 0 and off + ln <= sz
        elif kind == 10:
            _, staged, fsync_ok, dm, tex, em, b3t = row
            if val == 5:
                assert staged == 1 and fsync_ok == 1 and dm == 1 and tex == 0
            assert val == ref_cas_publish_state(staged, fsync_ok, dm, tex, em, 1 - b3t)
        elif kind == 11:
            _, s1, s2, v1, v2, p1, p2, b3t = row
            assert val == ref_cas_cache_lookup(s1, s2, v1, v2, p1, p2, 1 - b3t)
        elif kind == 12:
            _, mk, pg, ext = row
            assert val == ref_magic_classify(mk, pg, 1 - ext)
            if val == 2:
                assert mk == 1 and pg == 0
        elif kind == 13:
            _, mc, rt, gt, sb, pin = row
            if val == 5:
                assert mc == 2 and rt <= gt <= 2 and sb == 1
                if rt == 2:
                    assert pin == 1


def reference_table():
    rows = cases()
    out = [[r[0], DISPATCH[r[0]](*r[1:])] for r in rows]
    check_invariants(rows, out)
    return out


def verify_binary(binary: str):
    rows = cases()
    traces = distinguishing_traces()
    stdin_data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
    output = subprocess.check_output([binary], input=stdin_data, text=True, timeout=60)
    actual = [list(map(int, line.split())) for line in output.splitlines()]
    expected = reference_table()
    if len(actual) != len(expected):
        raise SystemExit(f"universal_reviewer binary returned {len(actual)} rows, expected {len(expected)}")
    for idx, (row, got, want) in enumerate(zip(rows, actual, expected)):
        if got != want:
            raise SystemExit(f"DIVERGENCE at case {idx} {row}: got={got} want={want}")
    print(f"ORACLE_OK cases={len(expected)} traces={len(traces)} ({','.join(traces)})", file=sys.stderr)
    return expected


def verify_frozen():
    distinguishing_traces()
    raw = (HERE / "vectors.json").read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    pinned = (HERE / "vectors.json.sha256").read_text().split()[0]
    if digest != pinned:
        raise ValueError(f"universal_reviewer vector checksum mismatch: {digest} != {pinned}")
    frozen = json.loads(raw)
    expected = reference_table()
    if frozen != expected:
        raise ValueError("universal_reviewer frozen vectors diverged from independent Python oracle")
    return {"cases": len(expected), "traces": len(distinguishing_traces()), "vectorsSha256": digest}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", help="Proved Rattle binary to check before freezing vectors")
    parser.add_argument("--verify-frozen", action="store_true")
    parser.add_argument("--self-check", action="store_true")
    args = parser.parse_args()
    if args.binary:
        print(json.dumps(verify_binary(args.binary)))
    elif args.verify_frozen:
        print(json.dumps(verify_frozen(), sort_keys=True))
    elif args.self_check:
        traces = distinguishing_traces()
        out = reference_table()
        print(json.dumps({"ok": True, "cases": len(out), "traces": traces}, sort_keys=True))
    else:
        print(json.dumps(reference_table()))
