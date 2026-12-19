#!/usr/bin/env bash
# Print the distribution root for both build-app.sh and release signing tools.
set -euo pipefail

# Keep in sync with the Sparkle binary target in Package.swift.
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
cache="${FABER_SPARKLE_CACHE:-${HOME}/Library/Caches/faber/sparkle}"
archive="Sparkle-${version}.tar.xz"
distribution="${cache}/${version}"

mkdir -p "${cache}"
stage="$(mktemp -d "${cache}/.${version}.XXXXXXXX")"
trap 'rm -rf "${stage}"' EXIT
if [[ ! -f "${cache}/${archive}" ]]; then
    curl --fail --location --proto '=https' --silent --show-error --retry 2 \
        "https://github.com/sparkle-project/Sparkle/releases/download/${version}/${archive}" \
        -o "${stage}/${archive}"
    mv "${stage}/${archive}" "${cache}/${archive}"
fi
if [[ "$(shasum -a 256 "${cache}/${archive}" | awk '{print $1}')" != "${digest}" ]]; then
    echo "ERROR: SHA-256 mismatch for ${cache}/${archive}. Remove the cached archive and retry." >&2
    exit 1
fi

if [[ ! -d "${distribution}" ]]; then
    tar -xf "${cache}/${archive}" -C "${stage}" Sparkle.framework LICENSE bin
    # A concurrent build may have published the same distribution first.
    python3 - "${stage}" "${distribution}" <<'PY'
import errno
import os
import sys

try:
    os.rename(sys.argv[1], sys.argv[2])
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY):
        raise
PY
fi
if [[ ! -s "${distribution}/LICENSE" || ! -x "${distribution}/Sparkle.framework/Sparkle" ||
      ! -x "${distribution}/bin/sign_update" || ! -x "${distribution}/bin/generate_keys" ||
      ! -x "${distribution}/bin/generate_appcast" ]]; then
    echo "ERROR: Incomplete Sparkle distribution at ${distribution}" >&2
    exit 1
fi
printf '%s\n' "${distribution}"
