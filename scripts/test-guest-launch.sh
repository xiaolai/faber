#!/usr/bin/env bash
# Exercise the standalone helper's real argv builder without running open or touching the desktop.
set -euo pipefail
cd "$(dirname "$0")/.."
helper=tools/faber-macos-guest/faber-macos-guest.swift
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
header=tools/faber-macos-guest/GuestPolicy.h
bash scripts/build-guest-policy.sh "$tmp/GuestPolicy.o"
swiftc -import-objc-header "$header" "$helper" "$tmp/GuestPolicy.o" -o "$tmp/guest"
{
    echo 'import Foundation'
    sed -n '/^func forwardedArguments(/,/^func performCleanLaunch(/{ /^func performCleanLaunch(/!p; }' "$helper"
    cat <<'SWIFT'
let path = "/Applications/Faber.app"
let bundle = "review.faber.app"
func build(_ input: [String]?) -> [String]? {
    openArguments(bundleId: bundle, appPath: path, launch: input)
}
let payload = ["sceneID": "icon-studio.export-sheet", "fixtureAppName": "One argument",
               "fixtureAppearance": "dark", "fixtureSelection": "apple,web"]
let launch = ["--design-scene", "icon-studio.export-sheet", "--design-fixture-app-name", "One argument",
              "--design-fixture-appearance", "dark", "--design-fixture-selection", "apple,web"]
let cli = launch.flatMap { ["--launch-arg", $0] }
precondition(build(forwardedArguments(cli[...])) == ["-n", path, "--args"] + launch)
precondition(build(mailboxArguments(payload)) == ["-n", path, "--args"] + launch)
precondition(build([]) == ["-n", path])
precondition(build(forwardedArguments(cli.dropLast())) == nil)
precondition(build(mailboxArguments(["unknown": "value"])) == nil)
precondition(openArguments(bundleId: "other", appPath: path, launch: launch) == nil)
for index in [1,3,5,7] {
    var copy = launch
    copy[index] = "--invalid"
    precondition(build(copy) == nil)
}
precondition(build(launch + ["--another", "value"]) == nil)
SWIFT
} >"$tmp/main.swift"
swiftc -import-objc-header "$header" "$tmp/main.swift" "$tmp/GuestPolicy.o" -o "$tmp/check"
"$tmp/check"
