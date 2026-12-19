#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
exec bash "$here/../prove-model.sh" "$here" host 107 376 "$@"
