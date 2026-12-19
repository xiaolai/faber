---
name: faber
description: Cross-platform UI craft, HIG compliance, icon compilation, and visual verification engine. Use before building or modifying any macOS, iOS, Android, Windows, Linux, HarmonyOS, or Web interface to scaffold faber.yaml, fetch JIT Design Atlas rules, run static/asset/visual verification, and promote recurring UI scars into permanent rules.
---

# Faber — Cross-Platform UI Craft & Verification Skill

Faber is an app-agnostic UI quality, HIG compliance, icon smith, and visual verification engine covering 7 platforms (`macos`, `ios`, `android`, `windows`, `linux`, `harmony`, `web`).

## Canonical 4-Step Faber Loop

Follow this loop whenever creating, refactoring, or reviewing UI across any repository:

### 1. Analyze & Scaffold (`faber init`)
Inspect the repository to detect platforms, design token prefixes, deep-link schemes, and route manifests before writing UI code:

```bash
# Dry-run inspection with deterministic JSON output
faber init --dir <repo> --json

# Write faber.yaml (refuses to overwrite existing file without --force)
faber init --dir <repo> --write --json

# Lock the guideline release pin (creates faber.lock.json required by faber audit)
faber spec lock --project <repo> --json
```

### 2. Pull JIT Design Atlas Rules (`faber hig brief`)
Before implementing a screen, toolbar, sheet, modal, or navigation surface, fetch the platform-specific HIG rules and surface constraints:

```bash
faber hig brief --platform <macos|ios|android|windows|linux|harmony|web> --surface <id>[,<id>] --json
```

Use `faber hig list --platform <os> --json` to browse available rules, `faber hig rule <id> [--platform <os>] --json` for rationale and remediation details, and `faber hig crosswalk <pattern> --json` to compare native constructs across all 7 OSes.

### 3. Verify Static, Asset-Binary & Live Visuals (`audit` / `gate` / `capture` / `compare`)
Run automated checks across static code, compiled asset binaries, and live rendered surfaces before claiming a UI change is complete:

```bash
# Static HIG and design-token audit
faber audit <source-dir> --static --platform <os> --json

# Asset-binary / icon-bundle audit
faber audit --assets --path <dir> [--platform <os>] --json

# Conformance gate (CI / pre-merge check)
faber gate <target-dir> --strict --json

# Live capture & visual matrix (manifest-native workflow via faber.yaml)
faber matrix --manifest faber.yaml --json
faber inspect --target <id> [--som] [--logs] --json

# Visual comparison against canonical baselines (SSIM + pixel diff)
faber diff <before.png> <after.png> --out <diff-sheet.png> --json

# Legacy v3 live capture (requires contracts/faber.routes.json)
faber live capture <route-id|all> --repo <path> --platforms <csv> --out <dir> --json
faber live snapshot --platform <os> --out <png> --json
```

### 4. Promote Recurring UI Scars (`faber hig learn` & `promote`)
When visual review or real-device testing uncovers a repeatable UI defect, record the scar and promote it into a permanent rule so the same regression never ships twice:

```bash
faber hig learn --id <scar> --inbox <dir> --platform <os> --tier <assets|static> --note "<short note>" --detect "<pattern>" --json
faber hig promote --id <scar> --inbox <dir> [--apply --rules <file>] --json
```

## CLI `--json` Contract & Exit Codes

- Always pass `--json` when invoking `faber` from an agent or automation script for machine-readable output.
- Errors with `--json` emit a structured envelope: `{ "ok": false, "error": { "code", "message", "hint", "retryable" }, "exitCode": <n> }`.
- Exit codes:
  - `0`: Success / gate passed.
  - `1`: Validation, audit, or runtime failure.
  - `2`: CLI usage error (invalid flags or arguments).
  - `3`: Infrastructure unavailable (missing runtime target, daemon, or device).

## MCP Server Usage

Faber also exposes its orthogonal tool surface over Model Context Protocol (`stdio` JSON-RPC):

```bash
faber mcp
```

Core MCP tool families:
- `faber_status`, `faber_doctor`, `faber_target`, `faber_app` — environment, target provisioning, and app lifecycle
- `faber_hig`, `faber_audit`, `faber_spec`, `faber_pins` — JIT Design Atlas rules, static/live/asset audits, and versioned specs
- `faber_inspect`, `faber_act`, `faber_matrix`, `faber_diff`, `faber_baseline` — live observation, interaction, matrix capture, and visual diffing
- `faber_icon` — cross-platform app icon project init, validation, and compilation
- `faber_design_read`, `faber_design_run` — structured design-contract inspection and execution

## Strict Product Boundary

- Faber is strictly **app-agnostic**. Never hardcode product-specific names, business logic, private hostnames, or credentials into Faber configs, skills, or rules.
- Project-specific platforms, targets, routes, fixtures, and `token_prefixes` belong in each repository's own `faber.yaml`.
- Run live GUI/device captures on designated test targets or remote runners — avoid disrupting active user sessions.

## Managing This Skill

```bash
faber skill print [--json]
faber skill status [--target agy|codex|claude|cursor|all] [--json]
faber skill install [--target agy|codex|claude|cursor|all] [--force] [--json]
```

## Remote console annotations

Use `faber_target` with `op` and a `request` object, or `faber target <op> --request - --json` with that object on stdin. Get the session and epoch from the running target. Pass both on every request.

1. Check `overlay.status`. Leave existing human annotations undisturbed.
2. Send `overlay.activate` to freeze the current image. Supply `seq` when matching a specific frame. Check the returned image before marking it.
3. With the returned token, send `annotation.create` with normalized x and y, optional positive width and height, and a note up to 4096 UTF-8 bytes. Visual marks do not establish an accessibility result.
4. Use `annotation.list` for recent notes and `annotation.replay` with the saved token for the original image. Dismiss your own layer with `overlay.dismiss` and its token. The guest can change behind a frozen image. Inspect a fresh frame before resuming input.
