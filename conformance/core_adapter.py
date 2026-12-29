"""Transport numeric evidence to a single Rust worker for this Python process."""
from __future__ import annotations

import atexit
import functools
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading


# Keep in sync with the faber-conformance protocol subcommand.
_PROTOCOL = 19


def _build(manifest: Path, *extra: str) -> Path:
    build = subprocess.check_output([
        "cargo", "build", "--frozen", "--quiet", "--manifest-path", str(manifest),
        "--bin", "faber-conformance", "--message-format=json", *extra,
    ], text=True, timeout=90, stderr=subprocess.PIPE)
    for line in build.splitlines():
        item = json.loads(line)
        if item.get("executable") and item["target"]["name"] == "faber-conformance":
            return Path(item["executable"])
    raise FileNotFoundError("Cargo did not produce the conformance helper")


def _snapshot_build(manifest: Path, *extra: str) -> Path:
    # Cargo can unlink target/debug/<name> during another process's build.
    # Validate and execute exactly the same content-addressed copy.
    for attempt in range(3):
        artifact = _build(manifest, *extra)
        try:
            binary = artifact.read_bytes()
        except FileNotFoundError:
            if attempt == 2:
                raise
            continue
        folder = manifest.parents[1] / "target/faber-workers" / hashlib.sha256(binary).hexdigest()
        folder.mkdir(parents=True, exist_ok=True)
        helper = folder / ("faber-conformance.exe" if os.name == "nt" else "faber-conformance")
        if not helper.is_file():
            with tempfile.NamedTemporaryFile(dir=folder, delete=False) as out:
                temp = Path(out.name)
                out.write(binary)
            try:
                temp.chmod(0o555)
                try:
                    os.link(temp, helper)
                except FileExistsError:
                    pass  # A concurrent worker already published the identical digest.
            finally:
                temp.unlink(missing_ok=True)
        if helper.is_symlink() or helper.read_bytes() != binary:
            raise RuntimeError("Rust worker snapshot failed content verification")
        return helper
    raise FileNotFoundError("Missing Cargo helper")


def _compatible(helper: Path) -> bool:
    try:
        result = subprocess.run([str(helper), "protocol", "--json"], stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=5)
        return result.returncode == 0 and json.loads(result.stdout) == {"protocol": _PROTOCOL}
    except (ValueError, subprocess.TimeoutExpired, OSError):
        return False


def _prebuilt_candidates(root: Path) -> list[Path]:
    exe_name = "faber-conformance.exe" if os.name == "nt" else "faber-conformance"
    candidates = [
        root / "core/target/release" / exe_name,
        root / "core/target/debug" / exe_name,
    ]
    home = os.environ.get("HOME")
    if home:
        candidates.append(Path(home) / ".local/bin" / exe_name)
    return candidates


@functools.lru_cache(maxsize=1)
def command(root: Path) -> tuple[str, ...]:
    env_bin = os.environ.get("FABER_CONFORMANCE_BIN")
    if env_bin:
        helper = Path(os.path.abspath(env_bin))
        if helper.is_file() and _compatible(helper):
            return (str(helper),)
        raise RuntimeError(f"FABER_CONFORMANCE_BIN '{env_bin}' is missing or incompatible with protocol {_PROTOCOL}")
    manifest = root / "core/conformance/Cargo.toml"
    if manifest.is_file():
        for candidate in _prebuilt_candidates(root):
            if candidate.is_file() and _compatible(candidate):
                return (str(candidate),)
        if os.environ.get("FABER_ALLOW_RUNTIME_CARGO_BUILD") != "1":
            raise FileNotFoundError(
                "No compatible prebuilt faber-conformance helper found "
                "(checked core/target/{release,debug} and ~/.local/bin). "
                "Build core/conformance or set FABER_ALLOW_RUNTIME_CARGO_BUILD=1."
            )
        # rsync can leave shared artifacts newer than a changed library. An incompatible
        # binary may link successfully or Cargo may reject a stale rlib during linking.
        try:
            helper = _snapshot_build(manifest)
        except (FileNotFoundError, subprocess.CalledProcessError):
            pass
        else:
            if _compatible(helper):
                return (str(helper),)
        digest = hashlib.sha256(manifest.read_bytes())
        for source in sorted((manifest.parent / "src").rglob("*.rs")):
            digest.update(str(source.relative_to(manifest.parent)).encode())
            digest.update(source.read_bytes())
        target = root / "core/target" / f"conformance-{_PROTOCOL}-{digest.hexdigest()[:16]}"
        try:
            helper = _snapshot_build(manifest, "--target-dir", str(target))
        except subprocess.CalledProcessError as exc:
            raise RuntimeError(f"Rust conformance build failed: {exc.stderr}") from exc
    else:
        helper = _packaged(root)
    if not _compatible(helper):
        raise RuntimeError(f"Incompatible faber-conformance helper, expected protocol {_PROTOCOL}")
    return (str(helper),)


def _packaged(root: Path) -> Path:
    if (root / "faber-conformance").is_file():
        return root / "faber-conformance"
    if root.name == "Resources":
        helpers = root.parent / "Helpers"
        candidates = [helpers / name for name in ("faber-conformance", "faber-conformance-dev")]
    elif root.parent.name == "share" and root.name in {"faber", "faber-dev"}:
        suffix = "-dev" if root.name == "faber-dev" else ""
        candidates = [root.parent.parent / "bin" / ("faber-conformance" + suffix)]
    else:
        candidates = []
    for path in candidates:
        if path.is_file():
            return path
    raise FileNotFoundError("Missing packaged faber-conformance helper")


_worker = None
_lock = threading.Lock()


@atexit.register
def _close():
    global _worker
    if _worker is not None:
        _worker.stdin.close()
        _worker.stdout.close()
        try:
            _worker.wait(timeout=2)
        except subprocess.TimeoutExpired:
            _worker.kill()
            _worker.wait()
        _worker = None


def evaluate(operation, *args):
    global _worker
    line = " ".join([operation] + [str(int(x)) if isinstance(x, bool) else str(x) for x in args])
    if "\n" in line or "\r" in line:
        raise ValueError("Invalid conformance record")
    with _lock:
        if _worker is None:
            args = command(Path(__file__).resolve().parents[1])
            _worker = subprocess.Popen([*args, "grade", "--json"], text=True,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        _worker.stdin.write(line + "\n")
        _worker.stdin.flush()
        response = _worker.stdout.readline()
        if not response:
            _close()
            raise RuntimeError("Rust conformance worker closed without a result")
    value = json.loads(response)
    if value is None:
        raise ValueError("Invalid conformance evidence for " + operation)
    return value
