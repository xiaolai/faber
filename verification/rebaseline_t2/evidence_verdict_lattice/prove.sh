#!/usr/bin/env bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
exec bash "$here/../../prove-model.sh" "$here" evidence_verdict_lattice 8 66 "$@"
