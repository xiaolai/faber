# Releasing Faber Review

Ship one Developer ID build for Apple silicon. Homebrew installs the app and links the embedded CLI and daemon. Sparkle checks the signed feed in GitHub's latest stable release. Icon Studio ships inside Faber Review. Both features share one version, one application bundle and one update feed. There is no standalone Icon Studio or App Store release.

## Build and sign

1. Update `VERSION`, the CLI version and the core fallback version. Increase `APP_BUILD` in `scripts/build-app.sh` on every release, including a rebuild of the same marketing version. Run `swift test`, `bash scripts/with-rust.sh test` and `bash scripts/check-review-core.sh`. Build from a clean checkout with Cargo using `scripts/build-app.sh`. SwiftPM uses the offline Rust plugin. For custom scratch paths and packaging, use the wrapper to supply a content-addressed static library.
2. Use the release Mac with the `Developer ID Application: XIAOLAI LI` signing identity (not `PANDO K.K.`), notary profile and existing Sparkle signing account in Keychain. `scripts/build-app.sh` rejects `PANDO K.K.`/`HANDO K.K.` identities unless `FABER_ALLOW_NON_XIAOLAI_SIGNING=1`, and passes `--no-s3-acceleration` to `xcrun notarytool submit`. Preserve the signing key across releases. The script checks the embedded public key before signing.
3. Use a fresh output directory and a plain text file for in-app notes.

```sh
version="$(cat VERSION)"
scripts/build-app.sh --profile stable --no-cli --sign "$IDENTITY" \
  --notarize "$NOTARY_PROFILE" --dmg "$OUT/Faber-$version-arm64.dmg" "$OUT/app"
scripts/sign-appcast.py "$OUT/app/Faber.app" --output "$OUT" --notes-file "$NOTES"
```

Verify the app and disk image with Gatekeeper and `xcrun stapler validate`. Extract the ZIP with `ditto` and verify its app as well. Both archives must contain the same signed bundle. Generate SHA-256 checksums for the DMG, ZIP and appcast.

## Publish

Use the exact tag printed by the signing script, such as `v0.4.0-build.11`. Preserve existing tags. Attach the DMG, ZIP, signed `appcast.xml` and checksums to a single stable GitHub release and mark it latest. Editing the XML after signing invalidates it. Check the public `releases/latest/download/appcast.xml` and its enclosure against the local files before updating the tap.

Run `scripts/pin-cask.sh "$OUT/Faber-$version-arm64.dmg"`. The script checks the public DMG against the local image. Verify the version, build, URL and hash in `packaging/faber.rb`, then synchronize it to `Casks/faber.rb` in `xiaolai/homebrew-tap`. Keep the two latest releases and any release still pinned by a cask. Retain tags.

## Update behavior

Faber requests a Sparkle information check on its existing schedule and on demand. It checks the signed enclosure's length, Ed25519 signature and SHA-256 digest before extraction. Faber then checks the app identifier, version, build, helpers and Apple signing team. The user chooses when to restart. The installer checks for active work, preserves recovery state, replaces the app and matching tools, verifies daemon health and rolls back on failure.
