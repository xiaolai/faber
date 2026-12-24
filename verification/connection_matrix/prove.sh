#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
exec bash "$here/../prove-model.sh" "$here" connection_matrix 7 109 "$@"
