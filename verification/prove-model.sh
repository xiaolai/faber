#!/usr/bin/env bash
# Run only in an isolated verification checkout on Linux x86-64.
set -euo pipefail
if [[ $# != 6 ]]; then
    echo "usage: prove-model.sh MODEL_DIR TARGET FUNCTION_COUNT CLAUSE_COUNT RATTLE_SOURCE_DIRECTORY OUTPUT_BINARY" >&2
    exit 2
fi
here=$(cd "$1" && pwd -P)
name=$2
functions=$3
clauses=$4
[[ "$name" =~ ^[a-z_]+$ ]]
root=$(cd "$5" && pwd -P)
out=$(realpath -m "$6")
revision=3237c1496bb7566637d2bacf51c67d8c984d4e56
actual=$(git -C "$root" rev-parse HEAD)
echo "Rattle upstream $actual"
[[ "$actual" == "$revision" ]] || { echo 'Unexpected toolchain revision' >&2; exit 1; }
git -C "$root" diff --quiet HEAD -- :/ || { echo 'Modified upstream sources' >&2; exit 1; }
cd "$root"
pkg=$(mktemp -d "faber_${name}_XXXXXXXX")
trap 'rm -rf -- "$pkg"' EXIT
mkdir "$pkg/src" "$pkg/proofs"
cp "$here"/BUILD.bazel "$pkg/"
cp "$here"/src/main.rt "$pkg/src/"
cp "$here"/proofs/Lib.antt "$pkg/proofs/"
# Never opt out of checking or quietly replace the proof tactic with an axiom.
if grep -Ein '(^|[^[:alnum:]_])(admit|admitted|sorry|axiom|postulate|unproved|unchecked|assume|partial|unsafe|extern|proved)([^[:alnum:]_]|$)' \
        "$pkg"/{BUILD.bazel,src/main.rt,proofs/Lib.antt}; then
    echo 'Unsupported proof escape or build override' >&2
    exit 1
fi
[[ $(grep -c '^#\[total\]$' "$pkg/src/main.rt") -eq "$functions" ]]
[[ $(grep -c '^    ensures ' "$pkg/src/main.rt") -eq "$clauses" ]]
bazel --version
bazel build --jobs=4 "//$pkg:$name"
install -m 755 "bazel-bin/$pkg/$name" "$out"
sha256sum "$out"
