"""Independent Python oracle for T2-3: session_lease_host_isolation (#2865).

Derived strictly from the prose RFC contract in:
  dev-docs/FABER_CROSS_MODEL_ARCHITECTURE_REBASELINE_2026-12-23.md (Section 4.4)

Functions (kinds 0..8):
  0: host_authority_decision(op_mutates, target_kind, session_meta_allow_host, req_explicit_host_consent, authority_permits, current_gen, req_gen, revoked)
  1: next_session_allow_host(prev_meta_allow_host, req_explicit_host_consent)
  2: lease_expired(now_ts, expires_at)
  3: lease_transition(state, op, owner_matches, gen_matches, now_ts, expires_at, has_active_writer, wall_proj_ok)
  4: resource_reserve(capacity, reserved, allocated, request)
  5: wall_proj_commit_state(db_committed, db_next_state, wall_proj_ok)
  6: cas_idempotency_gate(key_seen, prev_state, input_digest_matches, dry_run, base_rev, current_rev)
  7: cas_commit_verify(candidate_exists, stored_digest, computed_digest, receipt_digest, external_atomic)
  8: review_seal_transition(cur_state, event, blocking_unresolved, blocking_waived_unauth, next_finding_id, last_finding_id)
"""
import argparse
import hashlib
import itertools
import json
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
U64_MAX = (1 << 64) - 1


def ref_host_authority_decision(op_mutates, target_kind, session_meta_allow_host, req_explicit_host_consent, authority_permits, current_gen, req_gen, revoked):
    # Returns: 0=Deny, 1=Guest, 2=Remote, 3=Host
    if revoked != 0 or current_gen == 0 or req_gen != current_gen:
        return 0
    if authority_permits != 1 or op_mutates > 1:
        return 0
    if session_meta_allow_host > 1 or req_explicit_host_consent > 1:
        return 0
    if target_kind == 0:
        return 1  # Guest
    if target_kind == 1:
        return 2  # Remote
    if target_kind == 2 and req_explicit_host_consent == 1:
        return 3  # Host (ignores sticky session_meta_allow_host completely!)
    return 0  # HostBound without explicit consent, GuestMissing, or invalid target -> Deny


def ref_next_session_allow_host(prev_meta_allow_host, req_explicit_host_consent):
    # Non-sticky reset invariant: never carries over prev_meta_allow_host!
    return 1 if req_explicit_host_consent == 1 else 0


def ref_lease_expired(now_ts, expires_at):
    return int(now_ts >= expires_at)


def ref_lease_transition(state, op, owner_matches, gen_matches, now_ts, expires_at, has_active_writer, wall_proj_ok):
    # state: 0=Absent, 1=Reserved, 2=Starting, 3=Ready, 4=Stopping, 5=Recovering
    # op: 0=Reserve, 1=Start, 2=MarkReady, 3=Renew, 4=Stop, 5=FinishStop, 6=BeginRecover, 7=CompleteRecover
    # ret: 0..5 next state, 6=DENY_STALE_OR_WRONG_OWNER, 7=DENY_EXPIRED,
    #      8=DENY_CONFLICT_WRITER, 9=DENY_INVALID_TRANSITION,
    #      10=RESERVED_WALL_WARN, 11=STARTING_WALL_WARN, 12=READY_WALL_WARN
    if state > 5 or op > 7:
        return 9
    if op == 0:  # Reserve
        if state != 0:
            return 9
        if has_active_writer != 0:
            return 8
        return 1 if wall_proj_ok == 1 else 10
    if op == 1:  # Start
        if state != 1:
            return 9
        if owner_matches != 1 or gen_matches != 1:
            return 6
        if now_ts >= expires_at:
            return 7
        return 2 if wall_proj_ok == 1 else 11
    if op == 2:  # MarkReady
        if state != 2:
            return 9
        if owner_matches != 1 or gen_matches != 1:
            return 6
        if now_ts >= expires_at:
            return 7
        return 3 if wall_proj_ok == 1 else 12
    if op == 3:  # Renew
        if state not in (1, 2, 3):
            return 9
        if owner_matches != 1 or gen_matches != 1:
            return 6
        if now_ts >= expires_at:
            return 7
        return state
    if op == 4:  # Stop
        if state not in (1, 2, 3):
            return 9
        if owner_matches != 1 or gen_matches != 1:
            return 6
        return 4
    if op == 5:  # FinishStop
        if state != 4:
            return 9
        if owner_matches != 1 or gen_matches != 1:
            return 6
        return 0
    if op == 6:  # BeginRecover (idempotent from Recovering)
        if state in (2, 3, 4, 5):
            return 5
        return 9
    # op == 7: CompleteRecover
    if state != 5:
        return 9
    if owner_matches != 1 or gen_matches != 1:
        return 6
    return 0


def ref_resource_reserve(capacity, reserved, allocated, request):
    # 0=DENY_INVALID_STATE, 1=DENY_INSUFFICIENT_CAPACITY, 2=RESERVE_OK
    if reserved > capacity or allocated > capacity or reserved + allocated > capacity:
        return 0
    if request == 0:
        return 0
    if request > capacity - (reserved + allocated):
        return 1
    return 2


def ref_wall_proj_commit_state(db_committed, db_next_state, wall_proj_ok):
    # 0=UNCOMMITTED_ABSENT, 1=COMMITTED_PROJECTED, 2=COMMITTED_WALL_WARN
    if db_committed != 1 or db_next_state == 0:
        return 0
    return 1 if wall_proj_ok == 1 else 2


def ref_cas_idempotency_gate(key_seen, prev_state, input_digest_matches, dry_run, base_rev, current_rev):
    # prev_state: 0=Unseen, 1=Prepared, 2=EffectPending, 3=Committed, 4=Failed, 5=Indeterminate
    # ret: 0=PROCEED_PREPARE, 1=REPLAY_ORIGINAL_RECEIPT, 2=DENY_IDEMPOTENCY_CONFLICT,
    #      3=NOOP_DRY_RUN, 4=DENY_STALE_BASE_REV, 5=DENY_IN_FLIGHT_OR_INDETERMINATE, 6=DENY_INVALID_STATE
    if prev_state > 5:
        return 6
    if key_seen > 1 or input_digest_matches > 1 or dry_run > 1:
        return 6
    if dry_run == 1:
        return 3
    if key_seen == 1 and input_digest_matches == 0:
        return 2
    if key_seen == 1 and prev_state == 3:
        return 1
    if key_seen == 1 and prev_state in (2, 5):
        return 5
    if base_rev == 0 or base_rev != current_rev:
        return 4
    return 0


def ref_cas_commit_verify(candidate_exists, stored_digest, computed_digest, receipt_digest, external_atomic):
    # 0=FAIL_PRESERVE_PRIOR, 1=INDETERMINATE_NON_ATOMIC, 2=COMMIT_OK
    if candidate_exists != 1:
        return 0
    if stored_digest == 0 or computed_digest == 0 or receipt_digest == 0:
        return 0
    if stored_digest != computed_digest or receipt_digest != stored_digest:
        return 0
    if external_atomic != 1:
        return 1
    return 2


def ref_review_seal_transition(cur_state, event, blocking_unresolved, blocking_waived_unauth, next_finding_id, last_finding_id):
    # cur_state: 0=Draft, 1=InReview, 2=Sealed
    # event: 0=OpenReview, 1=AddFinding, 2=PassSeal, 3=Block
    # ret: 0=Draft, 1=InReview, 2=Sealed, 3=DENY_SEALED_ABSORBING, 4=DENY_UNRESOLVED_BLOCKING,
    #      5=DENY_NON_MONOTONIC_FINDING, 6=DENY_INVALID
    if cur_state > 2 or event > 3:
        return 6
    if cur_state == 2:
        return 3
    if event == 0:
        return 1 if cur_state == 0 else 6
    if event == 1:
        if cur_state != 1:
            return 6
        if next_finding_id <= last_finding_id:
            return 5
        return 1
    if event == 2:
        if cur_state != 1:
            return 6
        if blocking_unresolved != 0 or blocking_waived_unauth != 0:
            return 4
        return 2
    return 1 if cur_state == 1 else 6


FUNCS = {
    0: ref_host_authority_decision,
    1: ref_next_session_allow_host,
    2: ref_lease_expired,
    3: ref_lease_transition,
    4: ref_resource_reserve,
    5: ref_wall_proj_commit_state,
    6: ref_cas_idempotency_gate,
    7: ref_cas_commit_verify,
    8: ref_review_seal_transition,
}


def cases():
    rows = []
    # Kind 0: host_authority_decision
    for om, tk, sm, rc, ap, cg, rg, rev in itertools.product(
        (0, 1), (0, 1, 2, 3, 4), (0, 1), (0, 1), (0, 1), (1,), (0, 1, 2), (0, 1)
    ):
        rows.append([0, om, tk, sm, rc, ap, cg, rg, rev])
    rows.append([0, 0, 2, 1, 1, 1, 0, 0, 0])
    rows.append([0, 2, 2, 0, 1, 1, 1, 1, 0])
    rows.append([0, 0, 2, 2, 1, 1, 1, 1, 0])
    rows.append([0, 0, 2, 0, 2, 1, 1, 1, 0])
    # Kind 1: next_session_allow_host
    for prev, req in itertools.product((0, 1, 2), (0, 1, 2)):
        rows.append([1, prev, req])
    # Kind 2: lease_expired
    for now, exp in ((0, 0), (0, 1), (99, 100), (100, 100), (101, 100), (U64_MAX - 1, U64_MAX), (U64_MAX, U64_MAX), (U64_MAX, U64_MAX - 1)):
        rows.append([2, now, exp])
    # Kind 3: lease_transition
    for st, op, om, gm, (now, exp), haw, wp in itertools.product(
        range(7), range(9), (0, 1), (0, 1), ((9, 10), (10, 10)), (0, 1), (0, 1)
    ):
        if st == 6 and op > 0:
            continue
        if op == 8 and st > 0:
            continue
        rows.append([3, st, op, om, gm, now, exp, haw, wp])
    # Kind 4: resource_reserve
    for cap, res, alloc, req in [
        (10, 0, 0, 0), (10, 0, 0, 1), (10, 3, 4, 3), (10, 3, 4, 4),
        (10, 6, 5, 1), (10, 11, 0, 1), (10, 0, 11, 1), (0, 0, 0, 1),
        (U64_MAX, U64_MAX - 1, 2, 1), (U64_MAX, U64_MAX - 1, 1, 1),
        (U64_MAX, U64_MAX - 2, 1, 1), (U64_MAX, U64_MAX - 2, 1, 2),
        (U64_MAX, 0, 0, U64_MAX),
    ]:
        rows.append([4, cap, res, alloc, req])
    # Kind 5: wall_proj_commit_state
    for dc, dns, wp in itertools.product((0, 1, 2), (0, 1, 3), (0, 1, 2)):
        rows.append([5, dc, dns, wp])
    # Kind 6: cas_idempotency_gate
    for ks, ps, dm, dr, br, cr in itertools.product((0, 1), range(7), (0, 1), (0, 1), (0, 1), (1,)):
        rows.append([6, ks, ps, dm, dr, br, cr])
    rows.append([6, 0, 0, 1, 0, 2, 1])
    rows.append([6, 2, 0, 1, 0, 1, 1])
    rows.append([6, 0, 0, 1, 2, 1, 1])
    # Kind 7: cas_commit_verify
    for ce, sd, cd, rd, ea in itertools.product((0, 1, 2), (0, 1, 2), (0, 1, 2), (0, 1, 2), (0, 1, 2)):
        if (ce == 2 or ea == 2) and (sd != 1 or cd != 1 or rd != 1):
            continue
        rows.append([7, ce, sd, cd, rd, ea])
    # Kind 8: review_seal_transition
    for cs, ev, bu, bwu, (nf, lf) in itertools.product(range(4), range(5), (0, 1), (0, 1), ((1, 1), (2, 1), (0, 1))):
        if (cs == 3 or ev == 4) and (bu == 1 or bwu == 1):
            continue
        rows.append([8, cs, ev, bu, bwu, nf, lf])
    return rows


def eval_row(row):
    kind = row[0]
    return [kind, FUNCS[kind](*row[1:])]


def distinguishing_traces():
    traces = [
        {
            "id": "ce_sticky_allow_host_window_leak",
            "desc": "LiveSessionStore.swift:193 leak: meta allowHostWindow=1 with request consent=false MUST NOT yield Host (3)",
            "input": [0, 1, 2, 1, 0, 1, 1, 1, 0],
            "expected": [0, 0],
        },
        {
            "id": "ce_non_sticky_host_reset",
            "desc": "Next session metadata clears allowHostWindow when explicit request consent is 0",
            "input": [1, 1, 0],
            "expected": [1, 0],
        },
        {
            "id": "ce_missing_guest_never_elevates",
            "desc": "GuestMissing (3) never falls back to Host even with sticky meta",
            "input": [0, 0, 3, 1, 1, 1, 1, 1, 0],
            "expected": [0, 0],
        },
        {
            "id": "ce_review_v2_missing_cas_bytes",
            "desc": "ReviewV2Engine.swift:354 bug: blade candidateDigest with no stored bytes MUST NOT commit",
            "input": [7, 0, 1, 1, 1, 1],
            "expected": [7, 0],
        },
        {
            "id": "ce_review_v2_discarded_put_digest",
            "desc": "Mismatched stored vs computed/receipt digest MUST NOT commit",
            "input": [7, 1, 2, 1, 2, 1],
            "expected": [7, 0],
        },
        {
            "id": "ce_stale_gen_stop_rejected",
            "desc": "Stale daemon gen g1 sending stop after replacement g2 is rejected (6)",
            "input": [3, 3, 4, 1, 0, 5, 10, 1, 1],
            "expected": [3, 6],
        },
        {
            "id": "ce_wall_proj_throw_does_not_rollback",
            "desc": "LiveSessionManager.swift:330 bug: wall projection failure keeps session committed with warn (2)",
            "input": [5, 1, 3, 0],
            "expected": [5, 2],
        },
        {
            "id": "ce_sealed_review_absorbing",
            "desc": "Sealed review state rejects reopening (3)",
            "input": [8, 2, 0, 0, 0, 2, 1],
            "expected": [8, 3],
        },
    ]
    for t in traces:
        got = eval_row(t["input"])
        assert got == t["expected"], f"trace {t['id']}: want {t['expected']} got {got}"
    return traces


def self_test():
    # Overflow safety on U64_MAX
    assert ref_resource_reserve(U64_MAX, U64_MAX - 1, 2, 1) == 0
    assert ref_resource_reserve(U64_MAX, U64_MAX - 2, 1, 1) == 2
    assert ref_resource_reserve(U64_MAX, U64_MAX - 2, 1, 2) == 1
    # Exact expiry boundary
    assert ref_lease_expired(99, 100) == 0
    assert ref_lease_expired(100, 100) == 1
    # Recovery idempotent
    assert ref_lease_transition(5, 6, 0, 0, 5, 10, 1, 1) == 5
    # Idempotency conflict vs replay
    assert ref_cas_idempotency_gate(1, 3, 1, 0, 1, 1) == 1
    assert ref_cas_idempotency_gate(1, 3, 0, 0, 1, 1) == 2
    # Dry-run never mutates
    assert ref_cas_idempotency_gate(0, 0, 1, 1, 1, 2) == 3
    traces = distinguishing_traces()
    return {"ok": True, "domain": "session_lease_host_isolation", "cases": len(cases()), "traces": len(traces)}


def verify_binary(binary_path: str):
    rows = cases()
    stdin_data = "".join(" ".join(map(str, r)) + "\n" for r in rows)
    out = subprocess.check_output([binary_path], input=stdin_data, text=True, timeout=120).splitlines()
    if len(out) != len(rows):
        raise SystemExit(f"truncated output: {len(out)} != {len(rows)}")
    expected = [eval_row(r) for r in rows]
    actual = [[int(x) for x in line.split()] for line in out]
    for i, (r, w, g) in enumerate(zip(rows, expected, actual)):
        if w != g:
            raise SystemExit(f"DIVERGENCE at case {i} ({r}): oracle={w} binary={g}")
    return expected


def verify_frozen():
    vec_path = HERE / "vectors.json"
    sha_path = HERE / "vectors.json.sha256"
    raw = vec_path.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    recorded = sha_path.read_text().strip().split()[0]
    if digest != recorded:
        raise SystemExit(f"SHA mismatch: computed={digest} recorded={recorded}")
    frozen = json.loads(raw)
    expected = [eval_row(r) for r in cases()]
    if frozen != expected:
        raise SystemExit("Frozen vectors diverge from independent oracle")
    traces = distinguishing_traces()
    return {"ok": True, "domain": "session_lease_host_isolation", "cases": len(frozen), "traces": len(traces), "vectorsSha256": digest}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--self-test", action="store_true")
    p.add_argument("--binary")
    p.add_argument("--freeze", action="store_true")
    p.add_argument("--verify-frozen", action="store_true")
    p.add_argument("--emit-traces", action="store_true")
    args = p.parse_args()
    if args.self_test:
        print(json.dumps(self_test(), indent=2))
    elif args.emit_traces:
        print(json.dumps(distinguishing_traces(), indent=2))
    elif args.binary:
        self_test()
        expected = verify_binary(args.binary)
        if args.freeze:
            payload = (json.dumps(expected, separators=(",", ":")) + "\n").encode("utf-8")
            (HERE / "vectors.json").write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()
            (HERE / "vectors.json.sha256").write_text(f"{digest}  vectors.json\n")
            print(json.dumps({"ok": True, "frozen": True, "cases": len(expected), "vectorsSha256": digest}))
        else:
            print(json.dumps(expected, separators=(",", ":")))
    elif args.verify_frozen:
        print(json.dumps(verify_frozen(), indent=2))
    else:
        print(json.dumps([eval_row(r) for r in cases()], separators=(",", ":")))


if __name__ == "__main__":
    main()
