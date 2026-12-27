#!/usr/bin/env python3
"""Anti-Regression Gate #1: verify zero user home-directory drift across test runs.

Snapshots file existence, size, mtime_ns, and SHA-256 across Faber's user directories
before and after executing a command (default: `swift test`). Fails non-zero if any
file or directory entry is created, modified, or deleted.
"""
import errno
import fcntl
from hashlib import sha256
import os
from pathlib import Path
import subprocess
import sys

WATCHED_RELATIVE_PATHS = (
    ".faber",
    ".faber-dev",
    ".config/faber",
    ".config/faber-dev",
    "Library/Application Support/Faber",
    "Library/Application Support/Faber Dev",
    "Library/Caches/com.lixiaolai.faber",
    "Library/Caches/review.faber.app",
    "Library/Caches/review.faber.app.dev",
)


def live_faberd_active(home: Path) -> bool:
    lock_path = home / ".faber" / "daemon" / "sockets.lock"
    if not lock_path.is_file():
        return False
    try:
        fd = os.open(lock_path, os.O_RDONLY)
    except OSError:
        return False
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as exc:
        return exc.errno in (errno.EWOULDBLOCK, errno.EAGAIN)
    else:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        return False
    finally:
        os.close(fd)


def snapshot(home: Path, *, skip_review_shm: bool = False) -> dict[str, tuple[str, int, int, str]]:
    state: dict[str, tuple[str, int, int, str]] = {}
    faber_dir = home / ".faber"
    for rel in WATCHED_RELATIVE_PATHS:
        root = home / rel
        if not root.exists() and not root.is_symlink():
            continue
        for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
            dp = Path(dirpath)
            if skip_review_shm and dp == faber_dir and "review-shm" in dirnames:
                dirnames.remove("review-shm")
            dirnames.sort()
            filenames.sort()
            for name in filenames:
                p = dp / name
                key = p.relative_to(home).as_posix()
                try:
                    st = p.lstat()
                    if p.is_symlink():
                        state[key] = ("symlink", st.st_size, st.st_mtime_ns, os.readlink(p))
                    elif p.is_file():
                        h = sha256()
                        with p.open("rb") as fh:
                            for chunk in iter(lambda: fh.read(1 << 20), b""):
                                h.update(chunk)
                        state[key] = ("file", st.st_size, st.st_mtime_ns, h.hexdigest())
                    else:
                        state[key] = ("other", st.st_size, st.st_mtime_ns, "")
                except OSError as exc:
                    state[key] = ("err", -1, -1, str(exc))
            for dname in dirnames:
                d = dp / dname
                if d.is_symlink():
                    key = d.relative_to(home).as_posix()
                    st = d.lstat()
                    state[key] = ("symlink", st.st_size, st.st_mtime_ns, os.readlink(d))
    return state


def main() -> int:
    cmd = sys.argv[1:] if len(sys.argv) > 1 else ["swift", "test"]
    home = Path.home()
    skip_review_shm = (
        os.environ.get("FABER_ZERO_HOME_DRIFT_STRICT") != "1"
        and live_faberd_active(home)
    )
    if skip_review_shm:
        print(
            "zero-home-drift: note: external live faberd holds sockets.lock; "
            "skipping .faber/review-shm/ live stream dir"
        )
    before = snapshot(home, skip_review_shm=skip_review_shm)
    proc = subprocess.run(cmd)
    after = snapshot(home, skip_review_shm=skip_review_shm)

    created = sorted(after.keys() - before.keys())
    deleted = sorted(before.keys() - after.keys())
    modified = sorted(k for k in (before.keys() & after.keys()) if before[k] != after[k])

    print(
        f"zero-home-drift: watched={len(WATCHED_RELATIVE_PATHS)} "
        f"files_before={len(before)} files_after={len(after)} "
        f"created={len(created)} modified={len(modified)} deleted={len(deleted)}"
    )
    if created or modified or deleted:
        for label, items in (("CREATED", created), ("MODIFIED", modified), ("DELETED", deleted)):
            for item in items[:20]:
                print(f"  {label}: ~/{item}")
        return 1
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main())
