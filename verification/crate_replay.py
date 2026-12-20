"""Shared real-implementation Rust crate replay and live source-mutation harness."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CORE_DIR = ROOT / "core"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _copy_core(dst: Path) -> None:
    def ignore(_src, names):
        return [n for n in names if n in ("target", ".git", "__pycache__")]

    shutil.copytree(CORE_DIR, dst, ignore=ignore)


def _cargo_build(workspace: Path, bin_name: str, env: dict) -> Path:
    subprocess.run(
        ["cargo", "build", "--offline", "--quiet", "--bin", bin_name],
        cwd=workspace,
        env=env,
        check=True,
        timeout=120,
    )
    return workspace / "target" / "debug" / bin_name


def _run_bin(binary: Path, cli_args: list[str], stdin_data: str, timeout: int = 60) -> list[str]:
    out = subprocess.check_output(
        [str(binary), *cli_args],
        input=stdin_data,
        text=True,
        timeout=timeout,
    )
    return out.splitlines()


def replay_and_mutate(
    *,
    domain: str,
    bin_name: str,
    cli_args: list[str],
    source_rel: str,
    vectors_sha256: str,
    stdin_data: str,
    expected: list,
    parse_line,
    mutations: dict[str, tuple],
) -> dict:
    """Build real `core/` binary, verify 0 divergences, and kill 100% of live mutants."""
    primary_source = ROOT / source_rel
    primary_bytes = primary_source.read_bytes()
    with tempfile.TemporaryDirectory(prefix=f"faber-replay-{domain}-") as tmp:
        workspace = Path(tmp) / "core"
        _copy_core(workspace)
        env = dict(os.environ)
        env["CARGO_TARGET_DIR"] = str(workspace / "target")
        env["RUSTFLAGS"] = "-Awarnings"
        # Build unmodified production binary
        binary = _cargo_build(workspace, bin_name, env)
        prod_bin_sha = sha256_bytes(binary.read_bytes())
        prod_lines = _run_bin(binary, cli_args, stdin_data)
        if len(prod_lines) != len(expected):
            raise ValueError(
                f"{domain}: truncated Rust output ({len(prod_lines)} != {len(expected)})"
            )
        prod_actual = [parse_line(line) for line in prod_lines]
        prod_deltas = [
            i for i, (want, got) in enumerate(zip(expected, prod_actual)) if want != got
        ]
        if prod_deltas:
            idx = prod_deltas[0]
            raise ValueError(
                f"{domain}: unmodified Rust diverged at case {idx}: want={expected[idx]} got={prod_actual[idx]}"
            )

        rejected = {}
        for name, spec in mutations.items():
            if len(spec) == 2:
                rel_path, before, after = source_rel, spec[0], spec[1]
            else:
                rel_path, before, after = spec
            rel_in_core = Path(rel_path).relative_to("core")
            target_file = workspace / rel_in_core
            original_text = target_file.read_text(encoding="utf-8")
            if original_text.count(before) != 1:
                raise ValueError(
                    f"{domain}: mutation '{name}' expected 1 match in {rel_path}, found {original_text.count(before)}"
                )
            mutated_text = original_text.replace(before, after, 1)
            if mutated_text == original_text:
                raise ValueError(f"{domain}: no-op mutation '{name}'")
            try:
                target_file.write_text(mutated_text, encoding="utf-8")
                # Bump mtime forward to guarantee cargo detects the change on fast filesystems
                st = target_file.stat()
                os.utime(target_file, (st.st_atime, st.st_mtime + 2.0))
                mut_bin = _cargo_build(workspace, bin_name, env)
                mut_bin_sha = sha256_bytes(mut_bin.read_bytes())
                killed_by = None
                try:
                    mut_lines = _run_bin(mut_bin, cli_args, stdin_data)
                    if len(mut_lines) != len(expected):
                        deltas = [min(len(mut_lines), len(expected))]
                    else:
                        mut_actual = [parse_line(line) for line in mut_lines]
                        deltas = [
                            i
                            for i, (want, got) in enumerate(zip(expected, mut_actual))
                            if want != got
                        ]
                except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ValueError) as exc:
                    killed_by = type(exc).__name__
                    deltas = [0]
                if not deltas:
                    raise ValueError(f"{domain}: surviving live source mutant '{name}'")
                entry = dict(
                    sourceSha256=sha256_bytes(mutated_text.encode("utf-8")),
                    binarySha256=mut_bin_sha,
                    firstDifference=deltas[0],
                    differences=len(expected) if killed_by else len(deltas),
                )
                if killed_by:
                    entry["killedBy"] = killed_by
                rejected[name] = entry
            finally:
                target_file.write_text(original_text, encoding="utf-8")
                st = target_file.stat()
                os.utime(target_file, (st.st_atime, st.st_mtime + 2.0))

    return dict(
        domain=domain,
        sourceSha256=sha256_bytes(primary_bytes),
        vectorsSha256=vectors_sha256,
        binarySha256=prod_bin_sha,
        cases=len(expected),
        divergences=0,
        rejected=rejected,
    )
