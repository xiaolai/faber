#!/usr/bin/env bash
set -euo pipefail

# Install faber-win-agent.ps1 onto a Windows 11 OpenSSH target at %USERPROFILE%\.faber\faber-win-agent.ps1
# Usage:
#   ./install-win-agent.sh --host faber@127.0.0.1 [--port 2222] [--proxy-jump <jump-host>]

HOST=""
PORT=""
PROXY_JUMP=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENT_SRC="${SCRIPT_DIR}/faber-win-agent.ps1"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --host)       HOST="$2"; shift 2 ;;
    --port|-p)    PORT="$2"; shift 2 ;;
    --proxy-jump|-J) PROXY_JUMP="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: $0 --host <user@host> [--port <port>] [--proxy-jump <jump-host>]"
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$HOST" ]]; then
  echo "Error: --host is required" >&2
  exit 2
fi

if [[ ! -f "$AGENT_SRC" ]]; then
  echo "Error: agent script not found at $AGENT_SRC" >&2
  exit 1
fi

SSH_ARGS=(-o BatchMode=yes -o ConnectTimeout=8)
if [[ -n "$PORT" ]]; then
  SSH_ARGS+=(-p "$PORT")
fi
if [[ -n "$PROXY_JUMP" ]]; then
  SSH_ARGS+=(-J "$PROXY_JUMP")
fi

# Create %USERPROFILE%\.faber and write faber-win-agent.ps1 via base64 over stdin (no cmdline length limit)
B64_SCRIPT="$(base64 < "$AGENT_SRC" | tr -d '\n')"
PS_INSTALL="\$dir = Join-Path \$env:USERPROFILE '.faber'; New-Item -ItemType Directory -Path \$dir -Force | Out-Null; \$dst = Join-Path \$dir 'faber-win-agent.ps1'; \$b64 = [Console]::In.ReadToEnd().Trim(); [System.IO.File]::WriteAllBytes(\$dst, [Convert]::FromBase64String(\$b64)); Write-Output \$dst"
ENC_INSTALL="$(python3 -c 'import base64, sys; print(base64.b64encode(sys.argv[1].encode("utf-16-le")).decode("ascii"))' "$PS_INSTALL")"

INSTALLED_PATH="$(printf '%s\n' "${B64_SCRIPT}" | ssh "${SSH_ARGS[@]}" -- "$HOST" "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ${ENC_INSTALL}")"
echo "Installed: ${INSTALLED_PATH}"

PS_HEALTH="& (Join-Path \$env:USERPROFILE '.faber\faber-win-agent.ps1') 'health'"
ENC_HEALTH="$(python3 -c 'import base64, sys; print(base64.b64encode(sys.argv[1].encode("utf-16-le")).decode("ascii"))' "$PS_HEALTH")"
ssh "${SSH_ARGS[@]}" -- "$HOST" "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ${ENC_HEALTH}"
