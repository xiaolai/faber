"""Transport numeric evidence to a single Rust worker for this Python process."""
from __future__ import annotations

import atexit
import functools
import json
from pathlib import Path
import subprocess
import threading


# Keep in sync with the faber-conformance protocol subcommand.
_PROTOCOL = 1


def _build(manifest: Path, *extra: str) -> Path:
    build = subprocess.check_output([
        "cargo", "build", "--frozen", "--quiet", "--manifest-path", str(manifest),
        "--bin", "faber-conformance", "--message-format=json", *extra,
    ], text=True, timeout=90)
    for line in build.splitlines():
        item = json.loads(line)
        if item.get("executable") and item["target"]["name"] == "faber-conformance":
            return Path(item["executable"])
    raise FileNotFoundError("Cargo did not produce the conformance helper")


def _compatible(helper: Path) -> bool:
    try:
        result = subprocess.run([str(helper), "protocol", "--json"], stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=5)
        return result.returncode == 0 and json.loads(result.stdout) == {"protocol": _PROTOCOL}
    except (ValueError, subprocess.TimeoutExpired, OSError):
        return False


@functools.lru_cache(maxsize=1)
def command(root: Path) -> tuple[str, ...]:
    manifest = root / "core/conformance/Cargo.toml"
    if manifest.is_file():
        helper = _build(manifest)
        if _compatible(helper):
            return (str(helper),)
        # Snapshot sync can retain an older binary with a newer mtime than the source.
        # Rebuild away from shared artifacts without deleting other workers' targets.
        target = root / "core/target" / f"conformance-protocol-{_PROTOCOL}"
        helper = _build(manifest, "--target-dir", str(target))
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
