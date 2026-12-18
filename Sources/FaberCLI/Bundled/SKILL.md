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
```

### 2. Pull JIT Design Atlas Rules (`faber hig brief`)
Before implementing a screen, toolbar, sheet, modal, or navigation surface, fetch the platform-specific HIG rules and surface constraints:

```bash
faber hig brief --platform <macos|ios|android|windows|linux|harmony|web> --surface <kind> --json
```

Use `faber hig list --platform <os> --json` to browse available rules and `faber hig explain <rule-id> --json` for rationale and remediation details.

### 3. Verify Static, Asset-Binary & Live Visuals (`audit` / `gate` / `capture` / `compare`)
Run automated checks across static code, compiled asset binaries, and live rendered surfaces before claiming a UI change is complete:

```bash
# Static HIG and design-token audit
faber audit --static --platform <os> --path <repo-or-dir> --json

# Asset-binary / icon-bundle audit
faber audit --asset <path-to-bundle-or-app> --json

# Conformance gate (CI / pre-merge check)
faber gate <target-path> --strict --json

# Live capture (inspect rendered UI tree + screenshot evidence)
faber inspect --platform <os> --target <target-id> --json
faber live capture --platform <os> --out <dir> --json

# Visual comparison against canonical baselines (SSIM + pixel diff)
faber diff <before.png> <after.png> --out <diff-sheet.png> --json
faber matrix --manifest <faber.yaml> --json
```

### 4. Promote Recurring UI Scars (`faber hig learn`)
When visual review or real-device testing uncovers a repeatable UI defect, promote it into a permanent local HIG rule so the same regression never ships twice:

```bash
faber hig learn --platform <os> --id <rule-id> --title "<short title>" --pattern "<regex-or-check>" --json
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
- `faber_design_read`, `faber_design_mutate` — structured design-contract inspection and mutations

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
