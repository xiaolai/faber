"""Independent Python oracle for Faber 7x5 connection_matrix (#3074).

Derived strictly from the prose RFC contract in:
  dev-docs/FABER_7X5_CONNECTION_MATRIX_RFC_2026-12-25.md
"""
import argparse
import hashlib
import itertools
import json
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent

ALLOWED_MODES = {
    0: {0, 3, 4},   # macos
    1: {1, 2, 3},   # ios
    2: {1, 2, 3},   # android
    3: {0, 3},      # windows
    4: {0, 3},      # linux
    5: {1, 2, 3},   # harmony
    6: {1, 3},      # web
}

EMULATOR_ONLY_PROBES = {10, 11, 26, 27, 28, 29, 38}
LOCAL_HYPERVISOR_PROBES = {0, 16, 22}


def ref_cm_mode_allowed(platform, mode):
    return 1 if mode in ALLOWED_MODES.get(platform, set()) else 0


def ref_cm_subkind_check(platform, mode, linux_rk, web_rk, dev_tr):
    if not ref_cm_mode_allowed(platform, mode):
        return 1
    if linux_rk > 2:
        return 2
    if web_rk > 2:
        return 3
    if dev_tr > 4:
        return 4
    if mode == 3:
        if platform == 4:
            return 0 if linux_rk in (1, 2) and web_rk == 0 and dev_tr == 0 else 5
        if platform == 6:
            return 0 if web_rk in (1, 2) and linux_rk == 0 and dev_tr == 0 else 5
        return 0 if linux_rk == 0 and web_rk == 0 and dev_tr == 0 else 5
    if mode == 2:
        if linux_rk != 0 or web_rk != 0:
            return 5
        if platform == 1:
            return 0 if dev_tr == 4 else 5
        if platform == 2:
            return 0 if dev_tr in (1, 2) else 5
        if platform == 5:
            return 0 if dev_tr in (1, 3) else 5
        return 5
    return 0 if linux_rk == 0 and web_rk == 0 and dev_tr == 0 else 5


def _probe_table(platform, mode, linux_rk, web_rk):
    # Returns dict[probe_id -> set[op]]
    if mode == 0:
        if platform == 0:
            return {0: {0, 4, 7, 8}, 1: {0, 4, 8}, 2: {0, 4, 8}, 3: {1, 2, 8}, 4: {2, 3, 8}, 5: {0, 4, 8}}
        if platform == 3:
            return {16: {0, 4, 7, 8}, 17: {4, 8}, 18: {0, 1, 2, 3, 8}, 19: {1, 2, 8}, 20: {2, 3, 8}, 21: {0, 4, 8}}
        return {22: {0, 4, 7, 8}, 23: {1, 2, 8}, 24: {2, 3, 8}, 25: {6, 8}, 5: {0, 4, 8}}
    if mode == 1:
        if platform == 1:
            return {6: {0, 7, 8}, 38: {0, 7, 8}, 2: {0, 8}, 7: {1, 2, 8}, 8: {2, 3, 8}, 5: {0, 8}}
        if platform == 2:
            return {10: {0, 7, 8}, 11: {0, 1, 2, 3, 5, 8}, 12: {0, 8}, 13: {1, 2, 8}, 14: {2, 3, 8}, 15: {5, 8}, 5: {0, 8}}
        if platform == 5:
            return {26: {0, 7, 8}, 27: {0, 7, 8}, 28: {0, 7, 8}, 29: {0, 1, 2, 3, 8}, 30: {1, 2, 8}, 31: {2, 3, 8}, 5: {0, 8}}
        return {32: {0, 7, 8}, 33: {0, 1, 2, 3, 8}, 34: {1, 2, 8}, 35: {2, 3, 8}, 36: {2, 3, 8}, 37: {6, 8}, 5: {0, 8}}
    if mode == 2:
        if platform == 1:
            return {41: {0, 1, 2, 3, 7, 8}, 7: {1, 2, 8}, 8: {2, 3, 8}}
        if platform == 2:
            return {39: {0, 1, 2, 3, 7, 8}, 13: {1, 2, 8}, 14: {2, 3, 8}}
        return {40: {0, 1, 2, 3, 7, 8}, 30: {1, 2, 8}, 31: {2, 3, 8}}
    if mode == 3:
        if platform == 4:
            disp = 23 if linux_rk == 1 else 43
            return {42: {0, 1, 2, 3, 7, 8}, disp: {1, 2, 8}, 24: {2, 3, 8}, 25: {6, 8}}
        if platform == 6:
            if web_rk == 1:
                return {44: {0, 1, 2, 3, 7, 8}, 32: {0, 1, 7, 8}, 33: {0, 1, 2, 3, 8}, 34: {1, 2, 8}, 35: {2, 3, 8}, 36: {2, 3, 8}, 37: {6, 8}}
            return {42: {0, 1, 2, 3, 7, 8}, 32: {0, 7, 8}, 33: {0, 1, 2, 3, 8}, 34: {1, 2, 8}, 35: {2, 3, 8}, 36: {2, 3, 8}, 37: {6, 8}}
        extras = {
            0: {3: {1, 2, 8}, 4: {2, 3, 8}},
            1: {7: {1, 2, 8}, 8: {2, 3, 8}},
            2: {13: {1, 2, 8}, 14: {2, 3, 8}},
            3: {18: {0, 1, 2, 3, 8}, 19: {1, 2, 8}, 20: {2, 3, 8}},
            5: {30: {1, 2, 8}, 31: {2, 3, 8}},
        }[platform]
        table = {42: {0, 1, 2, 3, 7, 8}}
        table.update(extras)
        return table
    return {45: {0, 1, 2, 3, 7, 8}, 3: {1, 2, 8}, 4: {2, 3, 8}}


def ref_cm_probe_required(platform, mode, op, linux_rk, web_rk, dev_tr, probe_id):
    if op > 8 or probe_id > 45:
        return 0
    if ref_cm_subkind_check(platform, mode, linux_rk, web_rk, dev_tr) != 0:
        return 0
    ops = _probe_table(platform, mode, linux_rk, web_rk).get(probe_id, set())
    return 1 if op in ops else 0


def ref_cm_start_route(platform, mode, linux_rk, web_rk, has_sessions, linux_preview_kind, win_qemu_match, allow_host_window):
    if not ref_cm_mode_allowed(platform, mode) or linux_rk > 2 or web_rk > 2:
        return 0
    if mode == 4:
        if linux_rk != 0 or web_rk != 0:
            return 0
        return 8 if allow_host_window == 1 else 9
    if mode == 2:
        return 7 if linux_rk == 0 and web_rk == 0 else 0
    if mode == 3:
        if platform == 4:
            if web_rk != 0:
                return 0
            if linux_rk == 1:
                return 4 if has_sessions == 1 and linux_preview_kind == 2 else 5
            if linux_rk == 2:
                return 11
            return 0
        if platform == 6:
            if linux_rk != 0:
                return 0
            if web_rk == 1:
                return 10
            if web_rk == 2:
                return 5
            return 0
        return 5 if linux_rk == 0 and web_rk == 0 else 0
    if mode == 0:
        if linux_rk != 0 or web_rk != 0:
            return 0
        if has_sessions != 1:
            return 1
        if platform == 4:
            if linux_preview_kind == 1:
                return 2
            if linux_preview_kind == 2:
                return 3
            return 1
        if platform == 3 and win_qemu_match == 1:
            return 6
        return 1
    return 1 if linux_rk == 0 and web_rk == 0 else 0


def ref_cm_session_route(platform, mode, op, then_inspect, has_sessions, live_kind, linux_preview_ok, linux_console_only):
    if op > 8 or not ref_cm_mode_allowed(platform, mode):
        return 0
    if mode == 4:
        return 6
    if mode == 2:
        return 5
    if mode == 3:
        return 4
    if mode == 0 and has_sessions == 1:
        if op == 1 and then_inspect == 0 and live_kind == 2:
            if platform == 3 or (platform == 4 and linux_console_only == 1):
                return 2
        if platform == 4 and linux_preview_ok == 1 and op in (1, 2, 3, 6):
            return 3
    return 1


def ref_cm_isolation_verdict(platform, mode, explicit_opt_in, serial_is_emulator, device_selected):
    if not ref_cm_mode_allowed(platform, mode):
        return 3
    if mode == 4:
        return 2 if explicit_opt_in == 1 else 4
    if mode == 2:
        if device_selected != 1:
            return 5
        if serial_is_emulator != 0:
            return 6
        return 1
    if mode == 1 and platform in (2, 5) and device_selected == 1 and serial_is_emulator == 0 and explicit_opt_in != 1:
        return 5
    return 0


def ref_cm_machine_kind_compatible(kind, mode):
    return 1 if {0: 0, 1: 3, 2: 1, 3: 1, 4: 2}.get(kind) == mode else 0


FUNCS = {
    0: ref_cm_mode_allowed,
    1: ref_cm_subkind_check,
    2: ref_cm_probe_required,
    3: ref_cm_start_route,
    4: ref_cm_session_route,
    5: ref_cm_isolation_verdict,
    6: ref_cm_machine_kind_compatible,
}


def cases():
    rows = []
    # 0: exhaustive 7x5 (+ out-of-range) mode admission
    for p, m in itertools.product(range(8), range(6)):
        rows.append([0, p, m])
    # 1: subkind check across valid + boundary combos
    for p, m in itertools.product(range(8), range(6)):
        rows.append([1, p, m, 0, 0, 0])
    for lrk, wrk, dtr in itertools.product(range(4), range(4), range(6)):
        if wrk == 0 and dtr == 0:
            rows.append([1, 4, 3, lrk, wrk, dtr])
        if lrk == 0 and dtr == 0:
            rows.append([1, 6, 3, lrk, wrk, dtr])
        if lrk == 0 and wrk == 0:
            for p in (1, 2, 5):
                rows.append([1, p, 2, lrk, wrk, dtr])
    rows.extend([
        [1, 4, 3, 1, 1, 0],
        [1, 4, 3, 2, 0, 1],
        [1, 6, 3, 1, 1, 0],
        [1, 6, 3, 0, 2, 4],
        [1, 1, 2, 1, 0, 4],
        [1, 2, 2, 0, 1, 1],
        [1, 0, 0, 1, 0, 0],
        [1, 0, 4, 0, 1, 0],
        [1, 6, 1, 0, 0, 1],
    ])
    # 2: probe requirements — cover ALL key valid configs x ops x representative + all forbidden probes
    valid_configs = [
        (0, 0, 0, 0, 0),
        (0, 3, 0, 0, 0),
        (0, 4, 0, 0, 0),
        (1, 1, 0, 0, 0),
        (1, 2, 0, 0, 4),
        (1, 3, 0, 0, 0),
        (2, 1, 0, 0, 0),
        (2, 2, 0, 0, 1),
        (2, 2, 0, 0, 2),
        (2, 3, 0, 0, 0),
        (3, 0, 0, 0, 0),
        (3, 3, 0, 0, 0),
        (4, 0, 0, 0, 0),
        (4, 3, 1, 0, 0),
        (4, 3, 2, 0, 0),
        (5, 1, 0, 0, 0),
        (5, 2, 0, 0, 1),
        (5, 2, 0, 0, 3),
        (5, 3, 0, 0, 0),
        (6, 1, 0, 0, 0),
        (6, 3, 0, 1, 0),
        (6, 3, 0, 2, 0),
    ]
    focus_probes = sorted({
        0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15,
        16, 17, 18, 19, 20, 21, 22, 23, 24, 25,
        26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37,
        38, 39, 40, 41, 42, 43, 44, 45, 46,
    })
    for p, m, lrk, wrk, dtr in valid_configs:
        for op in (0, 1, 2, 3, 4, 5, 6, 7, 8, 9):
            for pr in focus_probes:
                rows.append([2, p, m, op, lrk, wrk, dtr, pr])
    # 3: start_route
    for p, m, lrk, wrk, hs, lpk, wqm, ahw in itertools.product(
        (0, 1, 2, 3, 4, 5, 6, 7),
        (0, 1, 2, 3, 4, 5),
        (0, 1, 2, 3),
        (0, 1, 2, 3),
        (0, 1),
        (0, 1, 2),
        (0, 1),
        (0, 1),
    ):
        if p not in (4, 6) and (lrk > 1 or wrk > 1):
            continue
        if p == 4 and wrk > 1:
            continue
        if p == 6 and lrk > 1:
            continue
        if lpk > 0 and p != 4:
            continue
        if wqm == 1 and p != 3:
            continue
        if ahw == 1 and m != 4:
            continue
        rows.append([3, p, m, lrk, wrk, hs, lpk, wqm, ahw])
    # 4: session_route
    for p, m, op, ti, hs, lk, lpo, lco in itertools.product(
        (0, 1, 2, 3, 4, 5, 6, 7),
        (0, 1, 2, 3, 4, 5),
        (0, 1, 2, 3, 4, 6, 9),
        (0, 1),
        (0, 1),
        (0, 1, 2),
        (0, 1),
        (0, 1),
    ):
        if p != 4 and (lpo == 1 or lco == 1):
            continue
        if m in (1, 2, 3, 4) and (ti == 1 or lk > 0 or lpo == 1 or lco == 1):
            continue
        rows.append([4, p, m, op, ti, hs, lk, lpo, lco])
    # 5: isolation_verdict
    for p, m, opt, emu, sel in itertools.product(range(8), range(6), (0, 1), (0, 1), (0, 1)):
        rows.append([5, p, m, opt, emu, sel])
    # 6: machine_kind_compatible
    for k, m in itertools.product(range(6), range(6)):
        rows.append([6, k, m])
    return rows


def eval_row(row):
    kind = row[0]
    return [kind, FUNCS[kind](*row[1:])]


def distinguishing_traces():
    traces = [
        {"id": "ce_host_window_non_macos_denied", "desc": "host_window_opt_in denied on windows", "input": [0, 3, 4], "expected": [0, 0]},
        {"id": "ce_physical_device_web_denied", "desc": "physical_device denied on web", "input": [0, 6, 2], "expected": [0, 0]},
        {"id": "ce_local_vm_ios_denied", "desc": "local_vm denied on ios", "input": [0, 1, 0], "expected": [0, 0]},
        {"id": "ce_android_physical_no_avd_probe", "desc": "android physical_device never requires avdMatch", "input": [2, 2, 2, 0, 0, 0, 1, 10], "expected": [2, 0]},
        {"id": "ce_ios_physical_no_simctl_probe", "desc": "ios physical_device never requires simctl", "input": [2, 1, 2, 0, 0, 0, 4, 38], "expected": [2, 0]},
        {"id": "ce_ios_physical_requires_devicectl", "desc": "ios physical_device requires devicectlUDID", "input": [2, 1, 2, 0, 0, 0, 4, 41], "expected": [2, 1]},
        {"id": "ce_harmony_physical_no_deveco", "desc": "harmony physical_device never requires devEco61", "input": [2, 5, 2, 0, 0, 0, 3, 26], "expected": [2, 0]},
        {"id": "ce_linux_bare_metal_no_lima", "desc": "linux bare_metal_ssh never requires limaJSONInventory", "input": [2, 4, 3, 0, 2, 0, 0, 22], "expected": [2, 0]},
        {"id": "ce_linux_bare_metal_requires_remote_display", "desc": "linux bare_metal_ssh capture requires remoteDisplay", "input": [2, 4, 3, 1, 2, 0, 0, 43], "expected": [2, 1]},
        {"id": "ce_web_remote_url_no_ssh", "desc": "web remote_url never requires sshReachable", "input": [2, 6, 3, 0, 0, 1, 0, 42], "expected": [2, 0]},
        {"id": "ce_web_remote_browser_requires_ssh", "desc": "web remote_browser requires sshReachable", "input": [2, 6, 3, 0, 0, 2, 0, 42], "expected": [2, 1]},
        {"id": "ce_windows_rfb_then_inspect_blocked", "desc": "then_inspect=1 forbids qemu-rfb capture bypass", "input": [4, 3, 0, 1, 1, 1, 2, 0, 0], "expected": [4, 1]},
        {"id": "ce_host_window_without_consent_denied", "desc": "Decision #254 refuses host_window_opt_in without explicit consent", "input": [5, 0, 4, 0, 0, 0], "expected": [5, 4]},
        {"id": "ce_emulator_in_physical_mode_denied", "desc": "physical_device rejects emulator serial", "input": [5, 2, 2, 1, 1, 1], "expected": [5, 6]},
    ]
    for t in traces:
        got = eval_row(t["input"])
        assert got == t["expected"], f"trace {t['id']}: want {t['expected']} got {got}"
    return traces


def self_test():
    # Every physical_device config never requires emulator-only probes across all ops.
    for p, dtr in ((1, 4), (2, 1), (2, 2), (5, 1), (5, 3)):
        for op in range(9):
            for pr in EMULATOR_ONLY_PROBES:
                assert ref_cm_probe_required(p, 2, op, 0, 0, dtr, pr) == 0
    # Every lan_ssh config never requires local hypervisor probes across all ops.
    for p, lrk, wrk in ((0, 0, 0), (1, 0, 0), (2, 0, 0), (3, 0, 0), (4, 1, 0), (4, 2, 0), (5, 0, 0), (6, 0, 1), (6, 0, 2)):
        for op in range(9):
            for pr in LOCAL_HYPERVISOR_PROBES:
                assert ref_cm_probe_required(p, 3, op, lrk, wrk, 0, pr) == 0
    traces = distinguishing_traces()
    return {"ok": True, "domain": "connection_matrix", "cases": len(cases()), "traces": len(traces)}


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
    return {"ok": True, "domain": "connection_matrix", "cases": len(frozen), "traces": len(traces), "vectorsSha256": digest}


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
