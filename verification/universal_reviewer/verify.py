"""Real-target Rust replay & live source-mutant kill harness for Universal Reviewer (#2755).

Copies `core/` and `runtime/` into an isolated temp workspace, builds `ur-replay`
(which links Zone-1 `core/{anchor,blade-abi,review}` directly — zero mocks),
verifies 2,698/2,698 frozen vectors + 5/5 distinguishing traces, and compiles &
kills 14/14 live source mutants covering every proved function and all 5 invariants.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import oracle

# 14 surgical live source mutants — one per proved Zone-1 Rust function across all 5 invariants.
MUTATIONS = {
    "inv1_ambiguous_fail_open": (
        "core/anchor/src/reanchor.rs",
        "if ambiguous != 0 {\n        2\n    }",
        "if ambiguous == 1 {\n        2\n    }",
    ),
    "inv1_phantom_signoff": (
        "core/anchor/src/reanchor.rs",
        "} else if approved_sha != current_sha {\n        0\n    }",
        "} else if false {\n        0\n    }",
    ),
    "inv1_relocated_auto_approve": (
        "core/anchor/src/reanchor.rs",
        "} else if new_approval_signed == 0 {\n        1\n    }",
        "} else if new_approval_signed == 0 {\n        2\n    }",
    ),
    "inv2_silent_source_write": (
        "core/review/src/universal/action.rs",
        "if source_write_requested == 1 {\n        1\n    }",
        "if source_write_requested == 1 {\n        0\n    }",
    ),
    "inv2_same_candidate_sha": (
        "core/review/src/universal/action.rs",
        "} else if base_sha == candidate_sha {\n        0\n    }",
        "} else if false {\n        0\n    }",
    ),
    "inv2_stale_frame_accept": (
        "core/blade-abi/src/slot.rs",
        "} else if header_sha != expected_sha {\n        1\n    }",
        "} else if header_sha != expected_sha {\n        3\n    }",
    ),
    "inv3_ring_alias_tear": (
        "core/review/src/universal/ring.rs",
        "} else if consumer_slot == spare_slot {\n        0\n    } else if frame_epoch < live_epoch {",
        "} else if false {\n        0\n    } else if frame_epoch < live_epoch {",
    ),
    "inv3_ring_swap_alias": (
        "core/review/src/universal/ring.rs",
        "let next_p = if do_swap == 1 {\n            spare_slot",
        "let next_p = if do_swap == 1 {\n            consumer_slot",
    ),
    "inv3_fence_deadlock": (
        "core/review/src/universal/ring.rs",
        "} else if fence_elapsed_us >= fence_timeout_us {\n        2\n    }",
        "} else if false {\n        2\n    }",
    ),
    "inv3_seek_epoch_regress": (
        "core/review/src/universal/ring.rs",
        "if incoming_epoch > current_epoch {\n        incoming_epoch\n    }",
        "if incoming_epoch < current_epoch {\n        incoming_epoch\n    }",
    ),
    "inv3_unsealed_slab_sigbus": (
        "core/review/src/universal/ring.rs",
        "} else if grow_sealed != 1 {\n        0\n    }",
        "} else if false {\n        0\n    }",
    ),
    "inv4_publish_before_fsync": (
        "core/review/src/universal/cas.rs",
        "} else if fsync_ok != 1 {\n        1\n    }",
        "} else if fsync_ok != 1 {\n        5\n    }",
    ),
    "inv4_cache_ignores_params": (
        "core/review/src/universal/cas.rs",
        "} else if req_params != cached_params {\n        0\n    }",
        "} else if false {\n        0\n    }",
    ),
    "inv5_polyglot_allowed": (
        "core/blade-abi/src/capability.rs",
        "} else if polyglot_flag != 0 {\n        1\n    }",
        "} else if polyglot_flag != 0 {\n        2\n    }",
    ),
    "inv5_sandbox_fail_open": (
        "core/blade-abi/src/capability.rs",
        "} else if sandbox_ok != 1 {\n        3\n    }",
        "} else if sandbox_ok != 1 {\n        5\n    }",
    ),
}


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _copy_tree(src: Path, dst: Path) -> None:
    def ignore(_folder, names):
        return [n for n in names if n in ("target", ".git", "__pycache__")]

    shutil.copytree(src, dst, ignore=ignore)


def _cargo_build_replay(runtime_dir: Path, env: dict) -> Path:
    subprocess.run(
        ["cargo", "build", "--offline", "--quiet", "--bin", "ur-replay"],
        cwd=runtime_dir,
        env=env,
        check=True,
        timeout=180,
    )
    return Path(env["CARGO_TARGET_DIR"]) / "debug" / "ur-replay"


def verify_all() -> dict:
    # 1. Verify frozen vectors SHA-256 and match against independent Python oracle.
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())
    stdin_data = "".join(" ".join(map(str, r)) + "\n" for r in rows)

    with tempfile.TemporaryDirectory(prefix="faber-ur-replay-") as tmp:
        tmp_path = Path(tmp)
        core_copy = tmp_path / "core"
        runtime_copy = tmp_path / "runtime"
        _copy_tree(ROOT / "core", core_copy)
        _copy_tree(ROOT / "runtime", runtime_copy)

        env = dict(os.environ)
        env["CARGO_TARGET_DIR"] = str(runtime_copy / "target")
        env["RUSTFLAGS"] = "-Awarnings"

        # 2. Build unmodified real-target binary and replay all 2,698 frozen vectors + 5 traces.
        binary = _cargo_build_replay(runtime_copy, env)
        prod_bin_sha = sha256_bytes(binary.read_bytes())
        out_lines = subprocess.check_output(
            [str(binary), "--json"], input=stdin_data, text=True, timeout=60
        ).splitlines()
        if len(out_lines) != len(expected):
            raise SystemExit(
                f"universal_reviewer: truncated output ({len(out_lines)} != {len(expected)})"
            )
        actual = [json.loads(line) for line in out_lines]
        deltas = [i for i, (w, g) in enumerate(zip(expected, actual)) if w != g]
        if deltas:
            i = deltas[0]
            raise SystemExit(
                f"universal_reviewer: DIVERGENCE at case {i} ({rows[i]}): want={expected[i]} got={actual[i]}"
            )

        trace_out = json.loads(
            subprocess.check_output([str(binary), "--check-traces"], text=True, timeout=30)
        )
        if not trace_out.get("ok") or len(trace_out.get("traces", [])) != 5:
            raise SystemExit(f"universal_reviewer: trace failure: {trace_out}")

        # 3. Compile and kill 14/14 live source mutants across Zone-1 crates.
        rejected = {}
        for name, (rel_path, before, after) in MUTATIONS.items():
            target_file = tmp_path / rel_path
            original_text = target_file.read_text(encoding="utf-8")
            count = original_text.count(before)
            if count != 1:
                raise SystemExit(
                    f"Mutant {name}: expected 1 match in {rel_path}, found {count}"
                )
            mutated_text = original_text.replace(before, after, 1)
            if mutated_text == original_text:
                raise SystemExit(f"Mutant {name}: no-op mutation")
            try:
                target_file.write_text(mutated_text, encoding="utf-8")
                st = target_file.stat()
                os.utime(target_file, (st.st_atime, st.st_mtime + 2.0))
                mut_bin = _cargo_build_replay(runtime_copy, env)
                mut_bin_sha = sha256_bytes(mut_bin.read_bytes())
                mut_lines = subprocess.check_output(
                    [str(mut_bin), "--json"], input=stdin_data, text=True, timeout=60
                ).splitlines()
                mut_actual = [json.loads(line) for line in mut_lines]
                mut_deltas = [
                    i for i, (w, g) in enumerate(zip(expected, mut_actual)) if w != g
                ]
                killed_by = None
                if mut_deltas:
                    killed_by = "vectors"
                else:
                    # Also run the 5 distinguishing traces (catches e.g. ambiguous=2 with content_fp_match=1,
                    # which AnTT proves universally even though frozen vectors only probed ambiguous=2 with fp=0).
                    trace_proc = subprocess.run(
                        [str(mut_bin), "--check-traces"],
                        stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE,
                        text=True,
                        timeout=30,
                    )
                    if trace_proc.returncode != 0:
                        killed_by = f"trace:{trace_proc.stderr.strip()}"
                if not killed_by:
                    raise SystemExit(f"FAIL: surviving live source mutant '{name}'")
                entry = {
                    "file": rel_path,
                    "sourceSha256": sha256_bytes(mutated_text.encode("utf-8")),
                    "binarySha256": mut_bin_sha,
                    "killedBy": killed_by,
                }
                if mut_deltas:
                    entry["firstDifference"] = mut_deltas[0]
                    entry["differences"] = len(mut_deltas)
                rejected[name] = entry
            finally:
                target_file.write_text(original_text, encoding="utf-8")
                st = target_file.stat()
                os.utime(target_file, (st.st_atime, st.st_mtime + 2.0))

    return {
        "ok": True,
        "domain": "universal_reviewer",
        "vectorsSha256": oracle_receipt["vectorsSha256"],
        "binarySha256": prod_bin_sha,
        "cases": len(expected),
        "divergences": 0,
        "traces": len(trace_out["traces"]),
        "mutantsTotal": len(MUTATIONS),
        "mutantsKilled": len(rejected),
        "rejected": rejected,
    }


if __name__ == "__main__":
    print(json.dumps(verify_all(), sort_keys=True))
