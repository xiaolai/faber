#!/usr/bin/env bash
# Only advance the cask once the final published image and local file agree.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(tr -d '[:space:]' < VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 2
build="$(sed -nE 's/^APP_BUILD="([1-9][0-9]*)"$/\1/p' scripts/build-app.sh)"
[[ "$build" =~ ^[1-9][0-9]*$ ]] || exit 2
name="Faber-$version-arm64.dmg"
if [[ $# -ne 1 || ! -f "$1" || "$(basename "$1")" != "$name" ]]; then
    echo "Usage: scripts/pin-cask.sh /absolute/path/to/$name" >&2
    exit 2
fi
local_digest="$(shasum -a 256 < "$1" | awk '{print $1}')"
remote_digest="$(curl -fsSL --proto '=https' --proto-redir '=https' \
    "https://github.com/xiaolai/faber/releases/download/v$version-build.$build/$name" | shasum -a 256 | awk '{print $1}')"
if [[ "$remote_digest" != "$local_digest" || ! "$remote_digest" =~ ^[a-f0-9]{64}$ || ! -s "$1" ]]; then
    echo "Published image did not match the local final DMG." >&2
    exit 1
fi
# The URL template in the cask uses the two version fields for the release tag.
grep -Fq '  url "https://github.com/xiaolai/faber/releases/download/v#{version.csv.first}-build.#{version.csv.second}/Faber-#{version.csv.first}-arm64.dmg"' packaging/faber.rb
sed -i '' -E "s/^  version .*/  version \"$version,$build\"/;s/^  sha256 .*/  sha256 \"$remote_digest\"/" packaging/faber.rb
