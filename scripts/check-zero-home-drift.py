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
import stat
import subprocess
import sys

PROFILE_DIRS = (".faber", ".faber-dev")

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


def live_faberd_active(home: Path, profile: str = ".faber") -> bool:
    lock_path = home / profile / "daemon" / "sockets.lock"
    try:
        fd = os.open(lock_path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return False
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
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


def active_review_shm_profiles(home: Path) -> tuple[str, ...]:
    return tuple(profile for profile in PROFILE_DIRS if live_faberd_active(home, profile))


def running_live_faber_app_pids() -> list[int]:
    try:
        proc = subprocess.run(
            ["pgrep", "-x", "FaberApp"],
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError:
        return []
    if proc.returncode != 0:
        return []
    pids: list[int] = []
    for line in proc.stdout.splitlines():
        token = line.strip()
        if token.isdigit():
            pids.append(int(token))
    return pids


def snapshot(home: Path, *, skip_review_shm_profiles: tuple[str, ...] = ()) -> dict[str, tuple[str, int, int, str]]:
    state: dict[str, tuple[str, int, int, str]] = {}
    skip_dirs = {home / profile for profile in skip_review_shm_profiles}
    for rel in WATCHED_RELATIVE_PATHS:
        root = home / rel
        if not root.exists() and not root.is_symlink():
            continue
        for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
            dp = Path(dirpath)
            if dp in skip_dirs and "review-shm" in dirnames:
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
    strict = os.environ.get("FABER_ZERO_HOME_DRIFT_STRICT") == "1"
    skip_profiles = () if strict else active_review_shm_profiles(home)
    if skip_profiles:
        skipped = ", ".join(f"~/{profile}/review-shm/" for profile in skip_profiles)
        print(
            f"zero-home-drift: note: external live faberd holds sockets.lock; "
            f"skipping {skipped} live stream dir"
        )
    before = snapshot(home, skip_review_shm_profiles=skip_profiles)
    proc = subprocess.run(cmd)
    after = snapshot(home, skip_review_shm_profiles=skip_profiles)

    created = sorted(after.keys() - before.keys())
    deleted = sorted(before.keys() - after.keys())
    modified = sorted(k for k in (before.keys() & after.keys()) if before[k] != after[k])

    print(
        f"zero-home-drift: watched={len(WATCHED_RELATIVE_PATHS)} "
        f"files_before={len(before)} files_after={len(after)} "
        f"created={len(created)} modified={len(modified)} deleted={len(deleted)}"
    )
    if created or modified or deleted:
        pids = running_live_faber_app_pids()
        if pids:
            pid_list = ", ".join(str(pid) for pid in pids)
            print(
                f"zero-home-drift: note: concurrent live FaberApp process(es) detected (PID {pid_list}); "
                "external GUI/CLI activity on this host may have modified ~/.faber or "
                "~/Library/Caches/review.faber.app during the test run"
            )
        for label, items in (("CREATED", created), ("MODIFIED", modified), ("DELETED", deleted)):
            for item in items[:20]:
                print(f"  {label}: ~/{item}")
        return 1
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main())
