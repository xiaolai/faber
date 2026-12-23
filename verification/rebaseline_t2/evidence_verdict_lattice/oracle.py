"""Independent Python oracle for T2-1: evidence_verdict_lattice (#2865).

Derived strictly from the prose RFC contract in:
  dev-docs/FABER_CROSS_MODEL_ARCHITECTURE_REBASELINE_2026-12-23.md (Section 4.2)

Functions (kinds 0..7):
  0: evidence_accept(identity_match, seq_gt_fence, payload_valid, build_match, source_class, assertion_kind)
  1: evidence_freshness(receipt_valid, now_ts, expires_at, clock_valid)
  2: verdict_join(a, b)
  3: verdict_conj(a, b)
  4: observer_reconcile(primary_status, independent_status)
  5: retry_verdict(attempt_count, mandatory_assertions, has_pass, has_fail, has_inconclusive, has_cancelled, has_infra, quarantine_signed)
  6: retry_allow(is_idempotent, prev_ack_ambiguous, attempt_num, max_attempts, cancelled)
  7: trace_equiv_check(ev_a, ev_b, req_a, req_b, ignorable_a, ignorable_b)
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

# SourceClass: 0=RequestedEcho, 1=ActionAck, 2=PostureLookup, 3=CaptureOnly,
#              4=AccessibilityDOM, 5=AppStateProbe, 6=DurableReadback, 7=MeasuredVisual
# AssertionKind: 0=BehavioralOutcome, 1=PersistenceState, 2=VisualLayout
# Verdict: 0=Pass, 1=Fail, 2=Inconclusive
# ObsStatus: 0=Pass, 1=Fail, 2=Inconclusive, 3=Missing, 4=Expired, 5=InfraFault, 6=Cancelled


def ref_evidence_accept(identity_match, seq_gt_fence, payload_valid, build_match, source_class, assertion_kind):
    if identity_match != 1 or build_match != 1:
        return 0  # REJECT_IDENTITY_OR_BUILD
    if seq_gt_fence != 1:
        return 1  # REJECT_STALE_FENCE
    if payload_valid != 1:
        return 2  # REJECT_INVALID_PAYLOAD
    if source_class > 7 or assertion_kind > 2:
        return 3  # REJECT_INVALID_DOMAIN
    if source_class <= 3:
        return 4  # REJECT_INADMISSIBLE_SOURCE (echo/ack/posture/capture-only never sufficient)
    if assertion_kind == 1 and source_class != 6:
        return 4  # PersistenceState requires DurableReadback
    if assertion_kind == 2 and source_class not in (4, 7):
        return 4  # VisualLayout requires AccessibilityDOM or MeasuredVisual
    return 5  # ACCEPTED


def ref_evidence_freshness(receipt_valid, now_ts, expires_at, clock_valid):
    if receipt_valid != 1:
        return 0  # INVALID_RECEIPT
    if clock_valid != 1:
        return 1  # INCONCLUSIVE_CLOCK
    if expires_at == 0 or now_ts >= expires_at:
        return 2  # INCONCLUSIVE_EXPIRED
    return 3  # FRESH_VALID


def ref_verdict_join(a, b):
    # Flat conservative lattice join for conflicting observations on the same assertion.
    if a == 0 and b == 0:
        return 0
    if a == 1 and b == 1:
        return 1
    return 2


def ref_verdict_conj(a, b):
    # Kleene K3 conjunction across distinct mandatory assertions.
    if a > 2 or b > 2:
        return 2
    if a == 1 or b == 1:
        return 1
    if a == 2 or b == 2:
        return 2
    return 0


def ref_observer_reconcile(primary_status, independent_status):
    if primary_status > 6 or independent_status > 6:
        return 2
    if primary_status == 0 and independent_status == 0:
        return 0
    if primary_status == 1 and independent_status == 1:
        return 1
    return 2


def ref_retry_verdict(attempt_count, mandatory_assertions, has_pass, has_fail, has_inconclusive, has_cancelled, has_infra, quarantine_signed):
    if attempt_count == 0 or mandatory_assertions == 0:
        return 2
    if any(v > 1 for v in (has_pass, has_fail, has_inconclusive, has_cancelled, has_infra, quarantine_signed)):
        return 2
    if has_cancelled == 1 or has_infra == 1 or has_inconclusive == 1:
        return 2
    if has_pass == 1 and has_fail == 1:
        return 3 if quarantine_signed == 1 else 2  # FAIL_QUARANTINED or INCONCLUSIVE
    if has_fail == 1:
        return 1
    if has_pass == 1:
        return 0
    return 2


def ref_retry_allow(is_idempotent, prev_ack_ambiguous, attempt_num, max_attempts, cancelled):
    if cancelled != 0 or max_attempts == 0 or attempt_num >= max_attempts:
        return 0
    if is_idempotent > 1 or prev_ack_ambiguous > 1:
        return 0
    if is_idempotent == 0 and prev_ack_ambiguous == 1:
        return 0
    return 1


def _project(ev, req, ignorable):
    if req == 0 and ignorable == 1:
        return 0
    return ev


def ref_trace_equiv_check(ev_a, ev_b, req_a, req_b, ignorable_a, ignorable_b):
    if any(v > 1 for v in (req_a, req_b, ignorable_a, ignorable_b)):
        return 2  # DENY_INVALID_FLAG
    if (req_a == 1 and ignorable_a == 1) or (req_b == 1 and ignorable_b == 1):
        return 3  # DENY_REQUIRED_IGNORED
    if (req_a == 1 and ev_a == 0) or (req_b == 1 and ev_b == 0):
        return 2  # DENY_INVALID_FLAG
    return 1 if _project(ev_a, req_a, ignorable_a) == _project(ev_b, req_b, ignorable_b) else 0


FUNCS = {
    0: ref_evidence_accept,
    1: ref_evidence_freshness,
    2: ref_verdict_join,
    3: ref_verdict_conj,
    4: ref_observer_reconcile,
    5: ref_retry_verdict,
    6: ref_retry_allow,
    7: ref_trace_equiv_check,
}


def cases():
    rows = []
    # Kind 0: evidence_accept
    for id_m, fence, pay, bld, sc, ak in itertools.product((0, 1, 2), (0, 1), (0, 1), (0, 1), range(9), range(4)):
        if id_m == 2 and (fence == 0 or pay == 0 or bld == 0):
            continue
        rows.append([0, id_m, fence, pay, bld, sc, ak])
    # Kind 1: evidence_freshness
    for rv in (0, 1, 2):
        for now, exp in ((0, 0), (0, 1), (9, 10), (10, 10), (11, 10), (U64_MAX - 1, U64_MAX), (U64_MAX, U64_MAX)):
            for cv in (0, 1, 2):
                rows.append([1, rv, now, exp, cv])
    # Kind 2: verdict_join
    for a, b in itertools.product(range(5), range(5)):
        rows.append([2, a, b])
    # Kind 3: verdict_conj
    for a, b in itertools.product(range(5), range(5)):
        rows.append([3, a, b])
    # Kind 4: observer_reconcile
    for p, i in itertools.product(range(8), range(8)):
        rows.append([4, p, i])
    # Kind 5: retry_verdict
    for ac, ma, hp, hf, hi, hc, hinf, qs in itertools.product(
        (0, 1, 3), (0, 1), (0, 1), (0, 1), (0, 1), (0, 1), (0, 1), (0, 1)
    ):
        rows.append([5, ac, ma, hp, hf, hi, hc, hinf, qs])
    # Non-boolean flag probes
    rows.append([5, 1, 1, 2, 0, 0, 0, 0, 0])
    rows.append([5, 1, 1, 1, 1, 0, 0, 0, 2])
    # Kind 6: retry_allow
    for idem, amb, an, ma, can in itertools.product((0, 1, 2), (0, 1, 2), (0, 1, 2, 3), (0, 1, 3), (0, 1, 2)):
        if (idem == 2 or amb == 2 or can == 2) and an not in (0, 1):
            continue
        rows.append([6, idem, amb, an, ma, can])
    # Kind 7: trace_equiv_check
    for ea, eb, ra, rb, ia, ib in itertools.product((0, 1, 2), (0, 1, 2), (0, 1), (0, 1), (0, 1), (0, 1)):
        rows.append([7, ea, eb, ra, rb, ia, ib])
    rows.append([7, 1, 1, 2, 0, 0, 0])
    rows.append([7, 1, 1, 0, 0, 2, 0])
    return rows


def eval_row(row):
    kind = row[0]
    return [kind, FUNCS[kind](*row[1:])]


def distinguishing_traces():
    # RFC Section 4.2 decisive counterexamples
    traces = [
        {
            "id": "ce_fake_two_pane_posture_lookup",
            "desc": "Unfolded posture requested while AX tree reports 1 pane — PostureLookup must never be admitted",
            "input": [0, 1, 1, 1, 1, 2, 0],
            "expected": [0, 4],
        },
        {
            "id": "ce_capture_only_persistence",
            "desc": "CaptureOnly cannot satisfy a PersistenceState assertion",
            "input": [0, 1, 1, 1, 1, 3, 1],
            "expected": [0, 4],
        },
        {
            "id": "ce_cross_build_reuse",
            "desc": "Evidence from build Y != X rejected even with DurableReadback",
            "input": [0, 1, 1, 1, 0, 6, 1],
            "expected": [0, 0],
        },
        {
            "id": "ce_retry_majority_vote_fail_pass_pass",
            "desc": "Retry sequence [Fail, Pass, Pass] without quarantine yields Inconclusive (2), never Pass (0)",
            "input": [5, 3, 1, 1, 1, 0, 0, 0, 0],
            "expected": [5, 2],
        },
        {
            "id": "ce_required_event_in_ignorable_set",
            "desc": "Dropping a required event via ignorable set is denied (3)",
            "input": [7, 1, 2, 1, 1, 1, 0],
            "expected": [7, 3],
        },
        {
            "id": "ce_zero_mandatory_assertions",
            "desc": "Scenario with zero mandatory assertions can never claim Pass",
            "input": [5, 1, 0, 1, 0, 0, 0, 0, 0],
            "expected": [5, 2],
        },
    ]
    for t in traces:
        got = eval_row(t["input"])
        assert got == t["expected"], f"trace {t['id']}: want {t['expected']} got {got}"
    return traces


def self_test():
    # Algebraic laws for verdict_join, verdict_conj, and trace_equiv_check
    for a in range(3):
        assert ref_verdict_join(a, a) == a
        assert ref_verdict_conj(a, a) == a
        for b in range(3):
            assert ref_verdict_join(a, b) == ref_verdict_join(b, a)
            assert ref_verdict_conj(a, b) == ref_verdict_conj(b, a)
            for c in range(3):
                assert ref_verdict_join(ref_verdict_join(a, b), c) == ref_verdict_join(a, ref_verdict_join(b, c))
                assert ref_verdict_conj(ref_verdict_conj(a, b), c) == ref_verdict_conj(a, ref_verdict_conj(b, c))
    # Reflexivity, symmetry, transitivity on valid trace triples
    valid = [(e, r, i) for e, r, i in itertools.product((0, 1, 2, 3), (0, 1), (0, 1)) if not (r == 1 and (i == 1 or e == 0))]
    for a in valid:
        assert ref_trace_equiv_check(a[0], a[0], a[1], a[1], a[2], a[2]) == 1
        for b in valid:
            ab = ref_trace_equiv_check(a[0], b[0], a[1], b[1], a[2], b[2])
            ba = ref_trace_equiv_check(b[0], a[0], b[1], a[1], b[2], a[2])
            assert ab == ba
            if ab == 1:
                for c in valid:
                    if ref_trace_equiv_check(b[0], c[0], b[1], c[1], b[2], c[2]) == 1:
                        assert ref_trace_equiv_check(a[0], c[0], a[1], c[1], a[2], c[2]) == 1
    # Concatenation compositionality check on length-2 traces
    assert all(
        ref_trace_equiv_check(a1[0], b1[0], a1[1], b1[1], a1[2], b1[2]) == 1
        and ref_trace_equiv_check(a2[0], b2[0], a2[1], b2[1], a2[2], b2[2]) == 1
        for a1, b1, a2, b2 in [((1, 1, 0), (1, 1, 0), (2, 0, 1), (0, 0, 1))]
    )
    # TTL exact boundary
    assert ref_evidence_freshness(1, 9, 10, 1) == 3
    assert ref_evidence_freshness(1, 10, 10, 1) == 2
    assert ref_evidence_freshness(1, 11, 10, 1) == 2
    # Non-idempotent retry with ambiguous ack blocked
    assert ref_retry_allow(0, 1, 0, 3, 0) == 0
    assert ref_retry_allow(1, 1, 0, 3, 0) == 1
    assert ref_retry_allow(1, 0, 0, 3, 1) == 0
    traces = distinguishing_traces()
    rows = cases()
    return {"ok": True, "domain": "evidence_verdict_lattice", "cases": len(rows), "traces": len(traces)}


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
    return {"ok": True, "domain": "evidence_verdict_lattice", "cases": len(frozen), "traces": len(traces), "vectorsSha256": digest}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--self-test", action="store_true")
    p.add_argument("--binary", help="Compare compiled Rattle binary against independent oracle")
    p.add_argument("--freeze", action="store_true", help="Write vectors.json and vectors.json.sha256 after --binary passes")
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
