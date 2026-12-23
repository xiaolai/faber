"""Independent Python oracle for T2-4: extension_admission_abi (#2865).

Derived strictly from the prose RFC contract in:
  dev-docs/FABER_CROSS_MODEL_ARCHITECTURE_REBASELINE_2026-12-23.md (Section 4.5)

Functions (kinds 0..6):
  0: extension_bundle_trust(entry_mode, single_binding, merkle_match, revoked, magic_ok, abi_ver, min_abi, max_abi)
  1: extension_sandbox_allow(trust_state, req_read, req_write, req_net, grant_read, grant_write, grant_net, isolation_ok)
  2: extension_invoke_allow(sandbox_state, op_is_mutating, grant_write, in_flight, max_in_flight, budget_ok)
  3: worker_pool_evict(warm_worker_present, bundle_digest_match, revoked, abi_compatible)
  4: request_terminal_transition(cur_state, event, req_id_matches, schema_valid, size_ok)
  5: host_response_commit(req_state)
  6: sandbox_monotonic(parent_tier, child_tier)
"""
import argparse
import hashlib
import itertools
import json
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent


def ref_extension_bundle_trust(entry_mode, single_binding, merkle_match, revoked, magic_ok, abi_ver, min_abi, max_abi):
    # entry_mode: 0=auto_match, 1=explicit_select (both enforce the exact same fail-closed gate)
    # ret: 0=DENY_INVALID_MODE, 1=DENY_AMBIGUOUS_BINDING, 2=DENY_DIGEST_MISMATCH,
    #      3=DENY_REVOKED, 4=DENY_BAD_MAGIC, 5=DENY_ABI_INCOMPATIBLE, 6=TRUSTED_IDENTITY_VALIDATED
    if entry_mode > 1:
        return 0
    if single_binding != 1:
        return 1
    if merkle_match != 1:
        return 2
    if revoked != 0:
        return 3
    if magic_ok != 1:
        return 4
    if min_abi == 0 or max_abi == 0 or min_abi > max_abi or abi_ver < min_abi or abi_ver > max_abi:
        return 5
    return 6


def ref_extension_sandbox_allow(trust_state, req_read, req_write, req_net, grant_read, grant_write, grant_net, isolation_ok):
    # 0=DENY_UNTRUSTED, 1=DENY_INVALID_CAP, 2=DENY_CAP_ESCALATION, 3=DENY_ISOLATION_FAIL, 4=AUTHORIZED_ISOLATED
    if trust_state != 6:
        return 0
    if any(v > 1 for v in (req_read, req_write, req_net, grant_read, grant_write, grant_net)):
        return 1
    if req_read > grant_read or req_write > grant_write or req_net > grant_net:
        return 2
    if isolation_ok != 1:
        return 3
    return 4


def ref_extension_invoke_allow(sandbox_state, op_is_mutating, grant_write, in_flight, max_in_flight, budget_ok):
    # 0=DENY_NOT_ISOLATED, 1=DENY_READONLY_MUTATION, 2=DENY_IN_FLIGHT_FULL, 3=DENY_BUDGET, 4=ALLOW_INVOKE
    if sandbox_state != 4:
        return 0
    if op_is_mutating > 1 or grant_write > 1:
        return 1
    if op_is_mutating == 1 and grant_write != 1:
        return 1
    if max_in_flight == 0 or in_flight >= max_in_flight:
        return 2
    if budget_ok != 1:
        return 3
    return 4


def ref_worker_pool_evict(warm_worker_present, bundle_digest_match, revoked, abi_compatible):
    # 0=NO_WORKER, 1=EVICT_AND_DENY, 2=REUSE_OK
    if warm_worker_present != 1:
        return 0
    if bundle_digest_match != 1 or revoked != 0 or abi_compatible != 1:
        return 1
    return 2


def ref_request_terminal_transition(cur_state, event, req_id_matches, schema_valid, size_ok):
    # cur_state: 0=InFlight, 1=Response, 2=Error, 3=Timeout, 4=Crash, 5=RejectedResponse
    # event:     0=ResponseEvent, 1=ErrorEvent, 2=TimeoutEvent, 3=CrashEvent
    if cur_state > 5:
        return 5
    if cur_state != 0:
        return cur_state  # All terminal outcomes are strictly absorbing
    if event == 1:
        return 2
    if event == 2:
        return 3
    if event == 3:
        return 4
    if event > 3:
        return 5
    if req_id_matches == 1 and schema_valid == 1 and size_ok == 1:
        return 1
    return 5


def ref_host_response_commit(req_state):
    return 1 if req_state == 1 else 0


def ref_sandbox_monotonic(parent_tier, child_tier):
    # Lattice T0(0) < T1(1) < T2(2); child may never exceed parent
    return int(parent_tier <= 2 and child_tier <= parent_tier)


FUNCS = {
    0: ref_extension_bundle_trust,
    1: ref_extension_sandbox_allow,
    2: ref_extension_invoke_allow,
    3: ref_worker_pool_evict,
    4: ref_request_terminal_transition,
    5: ref_host_response_commit,
    6: ref_sandbox_monotonic,
}


def cases():
    rows = []
    # Kind 0: extension_bundle_trust (same behavior for auto=0 and explicit=1)
    for em, sb, mm, rev, mg, (av, mn, mx) in itertools.product(
        (0, 1, 2), (0, 1), (0, 1), (0, 1), (0, 1),
        ((0, 1, 2), (1, 1, 2), (2, 1, 2), (3, 1, 2), (1, 0, 2), (1, 3, 2))
    ):
        if em == 2 and (sb == 0 or mm == 0):
            continue
        rows.append([0, em, sb, mm, rev, mg, av, mn, mx])
    # Kind 1: extension_sandbox_allow
    for ts, rr, rw, rn, gr, gw, gn, iso in itertools.product(
        (0, 5, 6), (0, 1), (0, 1), (0, 1), (0, 1), (0, 1), (0, 1), (0, 1)
    ):
        if ts == 5 and (rr == 1 or rw == 1 or rn == 1):
            continue
        rows.append([1, ts, rr, rw, rn, gr, gw, gn, iso])
    rows.append([1, 6, 2, 0, 0, 1, 0, 0, 1])
    rows.append([1, 6, 0, 0, 0, 2, 0, 0, 1])
    # Kind 2: extension_invoke_allow
    for ss, om, gw, inf, maxf, bgt in itertools.product(
        (0, 3, 4), (0, 1, 2), (0, 1), (0, 1, 2), (0, 2), (0, 1)
    ):
        if ss == 3 and (om > 0 or inf > 0):
            continue
        rows.append([2, ss, om, gw, inf, maxf, bgt])
    # Kind 3: worker_pool_evict
    for wp, bm, rev, abi in itertools.product((0, 1, 2), (0, 1, 2), (0, 1, 2), (0, 1, 2)):
        rows.append([3, wp, bm, rev, abi])
    # Kind 4: request_terminal_transition
    for cs, ev, rid, sch, sz in itertools.product(range(7), range(5), (0, 1), (0, 1), (0, 1)):
        rows.append([4, cs, ev, rid, sch, sz])
    rows.append([4, 0, 0, 2, 1, 1])
    # Kind 5: host_response_commit
    for rs in range(8):
        rows.append([5, rs])
    # Kind 6: sandbox_monotonic
    for pt, ct in itertools.product(range(4), range(4)):
        rows.append([6, pt, ct])
    return rows


def eval_row(row):
    kind = row[0]
    return [kind, FUNCS[kind](*row[1:])]


def distinguishing_traces():
    traces = [
        {
            "id": "ce_explicit_untrusted_blade_denied",
            "desc": "Explicit selection of digest-mismatched blade is Denied (2) before spawn",
            "input": [0, 1, 1, 0, 0, 1, 1, 1, 2],
            "expected": [0, 2],
        },
        {
            "id": "ce_warm_worker_revoked_evicted",
            "desc": "Warm worker revoked between requests triggers immediate eviction (1)",
            "input": [3, 1, 1, 1, 1],
            "expected": [3, 1],
        },
        {
            "id": "ce_late_response_after_timeout_dropped",
            "desc": "Late valid response after Timeout (3) cannot flip outcome to Response (1)",
            "input": [4, 3, 0, 1, 1, 1],
            "expected": [4, 3],
        },
        {
            "id": "ce_unknown_abi_fail_closed",
            "desc": "Unknown ABI version (3 outside [1,2]) fails closed (5)",
            "input": [0, 0, 1, 1, 0, 1, 3, 1, 2],
            "expected": [0, 5],
        },
        {
            "id": "ce_bad_magic_fail_closed",
            "desc": "Unrecognized magic bytes fail closed (4) — wires real magic gate into both modes",
            "input": [0, 1, 1, 1, 0, 0, 1, 1, 2],
            "expected": [0, 4],
        },
        {
            "id": "ce_child_privilege_escalation_denied",
            "desc": "Child worker requesting T2 under T1 parent fails sandbox monotonicity (0)",
            "input": [6, 1, 2],
            "expected": [6, 0],
        },
        {
            "id": "ce_invalid_response_leaves_cas_unchanged",
            "desc": "RejectedResponse (5) never commits CAS or mints Pass receipt (0)",
            "input": [5, 5],
            "expected": [5, 0],
        },
    ]
    for t in traces:
        got = eval_row(t["input"])
        assert got == t["expected"], f"trace {t['id']}: want {t['expected']} got {got}"
    return traces


def self_test():
    # Auto-match and explicit-select parity across all combinations
    for sb, mm, rev, mg, av, mn, mx in itertools.product((0, 1), (0, 1), (0, 1), (0, 1), (0, 1, 3), (1,), (2,)):
        assert ref_extension_bundle_trust(0, sb, mm, rev, mg, av, mn, mx) == ref_extension_bundle_trust(1, sb, mm, rev, mg, av, mn, mx)
    # Absorbing terminal states
    for terminal in (1, 2, 3, 4, 5):
        for ev in range(5):
            assert ref_request_terminal_transition(terminal, ev, 1, 1, 1) == terminal
    # Monotonicity reflexivity + transitivity
    for p in range(3):
        assert ref_sandbox_monotonic(p, p) == 1
        for c in range(3):
            if ref_sandbox_monotonic(p, c) == 1:
                assert c <= p
    traces = distinguishing_traces()
    return {"ok": True, "domain": "extension_admission_abi", "cases": len(cases()), "traces": len(traces)}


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
    return {"ok": True, "domain": "extension_admission_abi", "cases": len(frozen), "traces": len(traces), "vectorsSha256": digest}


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
