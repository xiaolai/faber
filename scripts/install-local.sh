#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE="dev"
FORCE=0
INSTALL_DIR="/Applications"
CLI_INSTALL_DIR="${HOME}/.local/bin"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dev)
            MODE="dev"
            shift
            ;;
        --stable)
            MODE="stable"
            shift
            ;;
        --force)
            FORCE=1
            shift
            ;;
        --install-dir)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --install-dir requires a path." >&2
                exit 1
            fi
            INSTALL_DIR="$2"
            shift 2
            ;;
        --cli-dir)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --cli-dir requires a path." >&2
                exit 1
            fi
            CLI_INSTALL_DIR="$2"
            shift 2
            ;;
        --help|-h)
            cat <<'USAGE'
Usage: scripts/install-local.sh [--dev | --stable [--force]] [--install-dir <dir>] [--cli-dir <dir>]

Modes:
  --dev       (default) Build & install Faber Dev.app + faber-dev + faberd-dev and recycle ONLY
              gui/$UID/review.faber.dev.daemon without touching stable Faber.app or review.faber.daemon.
  --stable    Promote to stable Faber.app + faber + faberd and recycle gui/$UID/review.faber.daemon.
              Aborts if active stable sessions exist unless --force is passed.
  --force     Bypass active stable session guard during --stable promote.
USAGE
            exit 0
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

UID_NUM="$(id -u)"
DOMAIN="gui/${UID_NUM}"

read_launchd_pid() {
    local label="$1"
    /bin/launchctl print "${DOMAIN}/${label}" 2>/dev/null \
        | awk '/^[[:space:]]*pid = / { print $3; exit }'
}

write_daemon_plist() {
    # Keep the same profile layout and launchd settings as DaemonLaunchAgent.job.
    python3 - "$@" <<'PYTHON'
import os
import plistlib
import sys
import tempfile
from pathlib import Path

path, label, executable, is_dev = sys.argv[1:]
plist = Path(path)
profile = plist.parent.parent
logs = profile / "logs"
os.umask(0o077)
for directory in (profile, plist.parent, logs):
    if directory.is_symlink():
        sys.exit(f"Refusing linked daemon directory {directory}")
    directory.mkdir(mode=0o700, exist_ok=True)
    if directory != profile:
        directory.chmod(0o700)

job = {
    "Label": label,
    "ProcessType": "Interactive",
    "ProgramArguments": [os.path.abspath(executable)],
    "RunAtLoad": False,
    "ThrottleInterval": 1,
    "Umask": 0o077,
}
if is_dev == "1":
    job["EnvironmentVariables"] = {"FABER_PROFILE": "dev"}
for key, name in (("StandardOutPath", "faberd.out.log"), ("StandardErrorPath", "faberd.err.log")):
    destination = logs / name
    if destination.is_symlink() or (destination.exists() and (not destination.is_file() or destination.stat().st_nlink != 1)):
        sys.exit(f"Refusing invalid daemon log {destination}")
    if destination.exists():
        destination.chmod(0o600)
    else:
        destination.touch(mode=0o600, exist_ok=False)
    job[key] = str(destination)

data = plistlib.dumps(job)
with tempfile.NamedTemporaryFile(dir=plist.parent, delete=False) as tmp:
    tmp.write(data)
os.replace(tmp.name, plist)
PYTHON
}

verify_share_stacks() {
    local share_dir="$1"
    local repo_root
    repo_root="$(cd "${SCRIPT_DIR}/.." && pwd)"
    local asset
    for asset in tools/faber-win-agent-ps/faber-win-agent.ps1 stacks/windows/Autounattend.xml stacks/linux/faber-linux-desktop.yaml \
        tools/faber-macos-guest/faber-macos-guest.swift tools/faber-macos-guest/GuestPolicy.h; do
        if ! cmp -s "${repo_root}/${asset}" "${share_dir}/${asset}"; then
            echo "ERROR: Missing or stale ${asset} after install." >&2
            exit 1
        fi
    done
    if ! cmp -s "${repo_root}/core/target/GuestPolicy.o" "${share_dir}/tools/faber-macos-guest/GuestPolicy.o"; then
        echo "ERROR: Missing or stale macOS guest policy after install." >&2
        exit 1
    fi
}

if [[ "${MODE}" == "dev" ]]; then
    STABLE_LABEL="review.faber.daemon"
    DEV_LABEL="review.faber.dev.daemon"
    STABLE_PID_BEFORE="$(read_launchd_pid "${STABLE_LABEL}" || true)"

    if [[ -n "${STABLE_PID_BEFORE}" ]]; then
        echo "==> Guard: stable ${STABLE_LABEL} is running (PID ${STABLE_PID_BEFORE}); will assert unchanged."
    fi

    "${SCRIPT_DIR}/build-app.sh" --dev --cli-dir "${CLI_INSTALL_DIR}" "${INSTALL_DIR}"
    verify_share_stacks "$(cd "${CLI_INSTALL_DIR}/.." && pwd)/share/faber-dev"

    DEV_PLIST="${HOME}/.faber-dev/daemon/${DEV_LABEL}.plist"
    DEV_HELPER="${INSTALL_DIR}/Faber Dev.app/Contents/Helpers/faberd-dev"

    write_daemon_plist "${DEV_PLIST}" "${DEV_LABEL}" "${DEV_HELPER}" "1"
    echo "==> Recycling ${DOMAIN}/${DEV_LABEL}..."
    /bin/launchctl bootout "${DOMAIN}/${DEV_LABEL}" 2>/dev/null || true
    # bootout can return before launchd releases the old label.
    for attempt in 1 2 3 4 5 6; do
        if /bin/launchctl bootstrap "${DOMAIN}" "${DEV_PLIST}"; then
            break
        fi
        if [[ "${attempt}" == 6 ]]; then
            echo "ERROR: could not register ${DEV_LABEL} after bootout." >&2
            exit 1
        fi
        sleep 1
    done
    /bin/launchctl kickstart -k "${DOMAIN}/${DEV_LABEL}"

    echo "==> Verifying faber-dev daemon health..."
    STATUS_JSON=""
    for _ in $(seq 1 25); do
        if STATUS_JSON="$("${CLI_INSTALL_DIR}/faber-dev" daemon status --json 2>/dev/null)"; then
            if python3 -c 'import json,sys; d=json.loads(sys.argv[1]); sys.exit(0 if d.get("profile")=="dev" and int(d.get("pid",0))>0 else 1)' "${STATUS_JSON}"; then
                break
            fi
        fi
        sleep 0.2
    done

    if ! python3 -c 'import json,sys; d=json.loads(sys.argv[1]); sys.exit(0 if d.get("profile")=="dev" and int(d.get("pid",0))>0 else 1)' "${STATUS_JSON:-"{}"}"; then
        echo "ERROR: faber-dev daemon failed health verification. Last output: ${STATUS_JSON}" >&2
        exit 1
    fi

    if [[ -n "${STABLE_PID_BEFORE}" ]]; then
        STABLE_PID_AFTER="$(read_launchd_pid "${STABLE_LABEL}" || true)"
        if [[ "${STABLE_PID_BEFORE}" != "${STABLE_PID_AFTER}" ]]; then
            echo "ERROR: Isolation violation! Stable ${STABLE_LABEL} PID changed (${STABLE_PID_BEFORE} -> ${STABLE_PID_AFTER:-none})." >&2
            exit 1
        fi
        echo "OK: Stable ${STABLE_LABEL} untouched (PID ${STABLE_PID_AFTER})."
    fi

    echo "OK: Installed Faber Dev (${INSTALL_DIR}/Faber Dev.app) and verified ${DEV_LABEL}: ${STATUS_JSON}"
else
    STABLE_LABEL="review.faber.daemon"
    if [[ "${FORCE}" -ne 1 && -x "${CLI_INSTALL_DIR}/faber" ]]; then
        if STATUS_JSON="$("${CLI_INSTALL_DIR}/faber" status --json 2>/dev/null)"; then
            if ! ACTIVE_COUNT="$(python3 -c '
import json, sys
d = json.loads(sys.argv[1])
if not isinstance(d, dict) or "sessions" not in d or not isinstance(d["sessions"], list):
    sys.exit("missing or invalid sessions list")
if d.get("sessionListAvailable") is False:
    sys.exit("session list unavailable")
print(len(d["sessions"]))
' "${STATUS_JSON}")"; then
                echo "ERROR: Could not determine active stable Faber sessions from 'faber status --json'; resolve or pass --force." >&2
                exit 1
            fi
            if [[ "${ACTIVE_COUNT}" -gt 0 ]]; then
                echo "ERROR: Active stable Faber sessions detected (${ACTIVE_COUNT}); finish audit or pass --force." >&2
                exit 1
            fi
        fi
    fi

    "${SCRIPT_DIR}/build-app.sh" --profile stable --cli-dir "${CLI_INSTALL_DIR}" "${INSTALL_DIR}"
    verify_share_stacks "$(cd "${CLI_INSTALL_DIR}/.." && pwd)/share/faber"

    STABLE_PLIST="${HOME}/.faber/daemon/${STABLE_LABEL}.plist"
    STABLE_HELPER="${INSTALL_DIR}/Faber.app/Contents/Helpers/faberd"

    write_daemon_plist "${STABLE_PLIST}" "${STABLE_LABEL}" "${STABLE_HELPER}" "0"
    echo "==> Recycling ${DOMAIN}/${STABLE_LABEL}..."
    /bin/launchctl bootout "${DOMAIN}/${STABLE_LABEL}" 2>/dev/null || true
    # bootout can return before launchd releases the old label.
    for attempt in 1 2 3 4 5 6; do
        if /bin/launchctl bootstrap "${DOMAIN}" "${STABLE_PLIST}"; then
            break
        fi
        if [[ "${attempt}" == 6 ]]; then
            echo "ERROR: could not register ${STABLE_LABEL} after bootout." >&2
            exit 1
        fi
        sleep 1
    done
    /bin/launchctl kickstart -k "${DOMAIN}/${STABLE_LABEL}"

    echo "==> Verifying faber daemon health..."
    STATUS_JSON=""
    for _ in $(seq 1 25); do
        if STATUS_JSON="$("${CLI_INSTALL_DIR}/faber" daemon status --json 2>/dev/null)"; then
            if python3 -c 'import json,sys; d=json.loads(sys.argv[1]); sys.exit(0 if d.get("profile")=="stable" and int(d.get("pid",0))>0 else 1)' "${STATUS_JSON}"; then
                break
            fi
        fi
        sleep 0.2
    done

    if ! python3 -c 'import json,sys; d=json.loads(sys.argv[1]); sys.exit(0 if d.get("profile")=="stable" and int(d.get("pid",0))>0 else 1)' "${STATUS_JSON:-"{}"}"; then
        echo "ERROR: faber daemon failed health verification. Last output: ${STATUS_JSON}" >&2
        exit 1
    fi

    echo "OK: Promoted stable Faber (${INSTALL_DIR}/Faber.app) and verified ${STABLE_LABEL}: ${STATUS_JSON}"
fi
