# Project eras and guideline releases

A project pins two independent inputs. `faber.yaml` declares which platform versions the project targets. `faber.lock.json` identifies the exact guideline release used for evaluation.

## Set up a project

Keep the existing project and targets. Add the relevant entries under `platforms`. Use `apple` for a shared Apple era, or `macos` and `ios` separately when they differ. Quote dotted versions and use integers for Android SDK levels.

```yaml
version: 1
project: {id: demo, name: Demo}
targets:
  desktop: {platform: web}
platforms:
  apple:   {minOS: "26.0", targetOS: "27.0"}
  windows: {minOS: "10.0.19041", targetOS: "10.0.26100", winAppSDK: "1.8"}
  android: {minSdk: 34, targetSdk: 36, compileSdk: 36, material: "1.5"}
  harmony: {compatible: "6.0.0(20)", target: "26.0.0", compile: "26.0.0"}
  linux:   {gtk: "4.16", libadwaita: "1.8"}
  web:     {baseline: "2026", wcag: "2.2"}
```

```sh
faber spec status --json
faber spec lock --project . --json
faber spec status --project . --json
faber audit . --platform web --static --json
```

The first command inspects the bundled release. The second writes `guidelinesRelease` and `guidelinesSHA256` while preserving existing provenance. Repeating it keeps the same pin. Commit the lock with the manifest. Project status checks both fields against the aggregate and verifies referenced files by content. A newer Faber binary never silently upgrades a pinned project.

Faber saves the original release objects by SHA-256 under `~/.faber/radar/objects/` before writing a new pin. Back up this directory to replay historical releases offline. Another machine needs either a matching Faber binary or those objects. Missing or altered content blocks replay.

## Evaluation

Every target needs a declared era. Deployment floors must be at or below the target, and compile SDK levels must cover it. The Swift loader compares numeric components and checks cross-references beyond the [manifest schema](../schemas/faber-manifest.v1.schema.json).

Project audits use only the guideline IDs and aliases in the pinned rule pack. Core provenance, token, and evidence checks remain active across releases. Faber applies inclusive `since` and `until` bounds before allowlists and baseline budgets. Bounds use the target OS, Android target SDK, Harmony target, GTK version, or Web baseline year. Existing Wave 1 rules without bounds apply throughout their pack. Standalone source checks and legacy routing remain usable without a project manifest.

Project evaluation exits with code 3 when an era, pin, rule pack, or release object is missing. Malformed manifest fields return exit 2 from `spec lock` and `spec status`. A successful lock records an identity only. It does not certify a runtime or promote a release.

## Release inputs

[The v2 aggregate](../guidelines/pins.lock.json) binds the exact bytes of the seven stack pins, [icon and UI records](../guidelines/registry.json), and every available rule pack. The wire key `harmony` maps to the existing `stacks/harmonyos` directory. The Web rule pack is present. Other platforms show `PARTIAL` until curated packs ship. Null image, toolchain, corpus, and verification digests explicitly indicate missing evidence.

SwiftPM embeds the original files through relative links in `Sources/FaberSpecRegistry/Bundled`. Both the CLI and sandboxed app can read them without a source checkout, subprocess, or network access. Changes to tracked inputs require a matching [v2 lock](../schemas/guidelines-lock.v2.schema.json). The registry tests verify parity between bundled data and the checkout and reject digest drift.

## Read-only drift checks

Pass local evidence to `faber spec harvest --check --json` using `--swiftinterface`, `--gir`, `--maven` or `--mdn-bcd`. Each file flag is repeatable. The scheduled macOS check uses `python3 conformance/harvest.py --platform macos --xcode-sdk macosx --check --json`. A check with no usable evidence returns `UNKNOWN` and exits 3. Drift exits 2 under `--check`. Maven coordinates resolve through the Android stack's `pinKeyMap`. A harvest never rewrites a project or registry lock.
