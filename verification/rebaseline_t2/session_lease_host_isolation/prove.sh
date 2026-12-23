#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
exec bash "$here/../../prove-model.sh" "$here" session_lease_host_isolation 9 56 "$@"
