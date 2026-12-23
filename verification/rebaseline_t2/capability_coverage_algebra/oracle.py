"""Independent Python oracle for T2-2: capability_coverage_algebra (#2865).

Derived strictly from the prose RFC contract in:
  dev-docs/FABER_CROSS_MODEL_ARCHITECTURE_REBASELINE_2026-12-23.md (Section 4.3)

Functions (kinds 0..7):
  0: classify_cell(commitment, declared, observed, waiver_valid, now_ts, waiver_expires_at, decl_ver, ev_decl_ver)
  1: partition_valid(r_count, p_count, f_count, g_count, d_count, u_count)
  2: strict_parity_pass(r_count, p_count, f_count, g_count, d_count, u_count)
  3: release_admissible(r_count, p_count, f_count, g_count, d_count, u_count, all_d_valid_unexpired)
  4: degradation_ratchet(prev_d, next_d, ratchet_approved_token)
  5: xpl003_ledger_check(ledger_present, key_present, r_count, p_count, target_match, is_duplicate_obs, decl_changed)
  6: cell_delta_route(bucket, duplicate_cell, target_in_r)
  7: directional_parity_check(fwd_pass, rev_pass)
"""
import argparse
import hashlib
import itertools
import json
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
U64_MAX = (1 << 64) - 1

# Commitment: 0=Required, 1=Optional, 2=Excluded
# Declared:   0=Native, 1=Equivalent, 2=Degraded, 3=Absent, 4=Unknown
# Observed:   0=Passed, 1=Failed, 2=EvidenceGap, 3=Blocked, 4=Stale, 5=Missing
# Bucket:     0=P, 1=F, 2=G, 3=D, 4=U, 5=EXCLUDED_OUT_OF_R, 6=OPTIONAL_OUT_OF_R


def ref_classify_cell(commitment, declared, observed, waiver_valid, now_ts, waiver_expires_at, decl_ver, ev_decl_ver):
    if commitment == 2:
        return 5  # EXCLUDED_OUT_OF_R
    if commitment == 1:
        return 6  # OPTIONAL_OUT_OF_R
    if commitment != 0:
        return 2  # invalid commitment fails closed into G
    if declared > 4 or observed > 5:
        return 2
    if declared == 4:
        return 2  # Unknown declared -> EvidenceGap (G)
    if declared == 3:
        if observed == 1:
            return 1  # F
        if observed in (0, 3):
            return 2  # Contradictory pass or blocked probe -> G
        return 4  # U (UnsupportedRequirement)
    if declared == 2:
        if waiver_valid == 1 and waiver_expires_at > 0 and now_ts < waiver_expires_at:
            return 3  # D (ApprovedDeviation)
        return 2  # Expired/invalid waiver decays to G
    # Native or Equivalent: check declaration version freshness first
    if decl_ver == 0 or ev_decl_ver == 0 or decl_ver != ev_decl_ver:
        return 2
    if observed == 0:
        return 0  # P
    if observed == 1:
        return 1  # F
    return 2  # EvidenceGap, Blocked, Stale, Missing -> G


def ref_partition_valid(r_count, p_count, f_count, g_count, d_count, u_count):
    if r_count == 0:
        return 0
    return int(p_count + f_count + g_count + d_count + u_count == r_count)


def ref_strict_parity_pass(r_count, p_count, f_count, g_count, d_count, u_count):
    return int(
        r_count > 0
        and p_count == r_count
        and f_count == 0
        and g_count == 0
        and d_count == 0
        and u_count == 0
    )


def ref_release_admissible(r_count, p_count, f_count, g_count, d_count, u_count, all_d_valid_unexpired):
    if ref_partition_valid(r_count, p_count, f_count, g_count, d_count, u_count) != 1:
        return 0
    if f_count != 0 or g_count != 0 or u_count != 0:
        return 0
    if d_count > 0 and all_d_valid_unexpired != 1:
        return 0
    return 1


def ref_degradation_ratchet(prev_d, next_d, ratchet_approved_token):
    if next_d <= prev_d:
        return 1
    return 1 if ratchet_approved_token == 1 else 0


def ref_xpl003_ledger_check(ledger_present, key_present, r_count, p_count, target_match, is_duplicate_obs, decl_changed):
    if (
        ledger_present == 1
        and key_present == 1
        and r_count > 0
        and p_count == r_count
        and target_match == 1
        and is_duplicate_obs == 0
        and decl_changed == 0
    ):
        return 1
    return 0


def ref_cell_delta_route(bucket, duplicate_cell, target_in_r):
    # 0=IGNORE_DUPLICATE, 1=REJECT_UNDECLARED_TARGET, 2..6=COUNT_{P,F,G,D,U}, 7=REJECT_INVALID_BUCKET
    if duplicate_cell != 0:
        return 0
    if target_in_r != 1:
        return 1
    if bucket <= 4:
        return bucket + 2
    return 7


def ref_directional_parity_check(fwd_pass, rev_pass):
    return int(fwd_pass == 1 and rev_pass == 1)


FUNCS = {
    0: ref_classify_cell,
    1: ref_partition_valid,
    2: ref_strict_parity_pass,
    3: ref_release_admissible,
    4: ref_degradation_ratchet,
    5: ref_xpl003_ledger_check,
    6: ref_cell_delta_route,
    7: ref_directional_parity_check,
}


def cases():
    rows = []
    # Kind 0: classify_cell
    for com, dec, obs in itertools.product((0, 1, 2, 3), range(6), range(7)):
        if com != 0 and (dec > 2 or obs > 2):
            continue
        for wv, now, exp, dv, evd in [
            (1, 5, 10, 1, 1),
            (1, 10, 10, 1, 1),
            (0, 5, 10, 1, 1),
            (1, 5, 0, 1, 1),
            (1, 5, 10, 2, 1),
            (1, 5, 10, 0, 0),
        ]:
            rows.append([0, com, dec, obs, wv, now, exp, dv, evd])
    # Kind 1: partition_valid
    for r, p, f, g, d, u in [
        (0, 0, 0, 0, 0, 0),
        (1, 1, 0, 0, 0, 0),
        (5, 1, 1, 1, 1, 1),
        (5, 2, 1, 1, 1, 1),
        (5, 1, 1, 1, 1, 0),
        (2, 2, 0, 0, 0, 0),
        (2, 1, 0, 1, 0, 0),
        (2, 0, 0, 0, 2, 0),
        (U64_MAX, U64_MAX, 1, 0, 0, 0),
        (U64_MAX, U64_MAX - 1, 1, 0, 0, 0),
        (10, U64_MAX, 11, 0, 0, 0),
        (4, 1, 1, 1, 0, 1),
    ]:
        rows.append([1, r, p, f, g, d, u])
    for r, p, f, g, d, u in itertools.product((0, 1, 2), (0, 1, 2), (0, 1), (0, 1), (0, 1), (0, 1)):
        rows.append([1, r, p, f, g, d, u])
    # Kind 2: strict_parity_pass
    for r, p, f, g, d, u in itertools.product((0, 1, 2), (0, 1, 2), (0, 1), (0, 1), (0, 1), (0, 1)):
        rows.append([2, r, p, f, g, d, u])
    # Kind 3: release_admissible
    for r, p, f, g, d, u, adv in itertools.product((0, 2), (0, 1, 2), (0, 1), (0, 1), (0, 1, 2), (0, 1), (0, 1, 2)):
        if adv == 2 and d == 0:
            continue
        rows.append([3, r, p, f, g, d, u, adv])
    # Kind 4: degradation_ratchet
    for prev, nxt, tok in itertools.product((0, 1, 2, 5, U64_MAX), (0, 1, 2, 5, U64_MAX), (0, 1, 2)):
        rows.append([4, prev, nxt, tok])
    # Kind 5: xpl003_ledger_check
    for lp, kp, rc, pc, tm, dup, dc in itertools.product((0, 1), (0, 1), (0, 2), (0, 1, 2), (0, 1), (0, 1), (0, 1)):
        rows.append([5, lp, kp, rc, pc, tm, dup, dc])
    rows.append([5, 2, 1, 2, 2, 1, 0, 0])
    # Kind 6: cell_delta_route
    for bkt, dup, tir in itertools.product(range(7), (0, 1, 2), (0, 1, 2)):
        rows.append([6, bkt, dup, tir])
    # Kind 7: directional_parity_check
    for fwd, rev in itertools.product((0, 1, 2), (0, 1, 2)):
        rows.append([7, fwd, rev])
    return rows


def eval_row(row):
    kind = row[0]
    return [kind, FUNCS[kind](*row[1:])]


def distinguishing_traces():
    traces = [
        {
            "id": "ce_empty_universe_strict_pass",
            "desc": "Empty required universe R = 0 must NEVER report strict_parity_pass",
            "input": [2, 0, 0, 0, 0, 0, 0],
            "expected": [2, 0],
        },
        {
            "id": "ce_xpl003_missing_json_key",
            "desc": "Missing parityLedgerAligned key fails closed into EvidenceGap (0), never Pass",
            "input": [5, 1, 0, 2, 2, 1, 0, 0],
            "expected": [5, 0],
        },
        {
            "id": "ce_duplicate_obs_does_not_count_p",
            "desc": "Duplicate passing observation for c1 when c2 is missing is ignored (0), never increments |P|",
            "input": [6, 0, 1, 1],
            "expected": [6, 0],
        },
        {
            "id": "ce_expired_degraded_waiver_decays_to_g",
            "desc": "Degraded cell with expired review_by (now=10 >= exp=10) decays to EvidenceGap (2)",
            "input": [0, 0, 2, 0, 1, 10, 10, 1, 1],
            "expected": [0, 2],
        },
        {
            "id": "ce_required_native_blocked_stays_g",
            "desc": "(Required, Native, Blocked) maps to G (2), never U (4) or Excluded (5)",
            "input": [0, 0, 0, 3, 0, 5, 10, 1, 1],
            "expected": [0, 2],
        },
        {
            "id": "ce_degradation_ratchet_blocked",
            "desc": "Increasing |D| without approved ratchet token is rejected (0)",
            "input": [4, 2, 3, 0],
            "expected": [4, 0],
        },
    ]
    for t in traces:
        got = eval_row(t["input"])
        assert got == t["expected"], f"trace {t['id']}: want {t['expected']} got {got}"
    return traces


def self_test():
    # Total disjoint partition over all (declared, observed) when Required
    for dec, obs in itertools.product(range(5), range(6)):
        b = ref_classify_cell(0, dec, obs, 1, 5, 10, 1, 1)
        assert b in (0, 1, 2, 3, 4)
    # strict_parity_pass implies release_admissible, not vice versa
    assert ref_strict_parity_pass(3, 2, 0, 0, 1, 0) == 0
    assert ref_release_admissible(3, 2, 0, 0, 1, 0, 1) == 1
    assert ref_release_admissible(3, 2, 0, 0, 1, 0, 0) == 0
    # Overflow safety in partition_valid
    assert ref_partition_valid(U64_MAX, U64_MAX, 1, 0, 0, 0) == 0
    # Directional parity symmetry
    assert ref_directional_parity_check(1, 0) == 0
    assert ref_directional_parity_check(0, 1) == 0
    assert ref_directional_parity_check(1, 1) == 1
    traces = distinguishing_traces()
    return {"ok": True, "domain": "capability_coverage_algebra", "cases": len(cases()), "traces": len(traces)}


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
    return {"ok": True, "domain": "capability_coverage_algebra", "cases": len(frozen), "traces": len(traces), "vectorsSha256": digest}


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
