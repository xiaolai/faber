---
name: faber
description: Cross-platform UI craft, HIG compliance, icon compilation, and visual verification engine. Use before building or modifying any macOS, iOS, Android, Windows, Linux, HarmonyOS, or Web interface to scaffold faber.yaml, fetch JIT Design Atlas rules, run static/asset/visual verification, and promote recurring UI scars into permanent rules.
---

# Faber — Cross-Platform UI Craft & Verification Skill

Faber is an app-agnostic UI quality, HIG compliance, icon smith, and visual verification engine covering 7 platforms (`macos`, `ios`, `android`, `windows`, `linux`, `harmony`, `web`).

## 3-Command Agent Fast Path

1. **Scaffold project & shell** (`--archetype` / `--with-shell` arriving in Wave 1):
   ```bash
   faber init --archetype <split-workspace|media-player|web-app> --platform <macos|web> --with-shell --write
   # Current Wave 0 form: faber init --dir <repo> --write --json && faber spec lock --project <repo> --json
   ```
2. **Run unified honest check** (static AST + `faber.yaml` `token_prefixes` + suppression ratchet + built-binary asset gate + native OS hook):
   ```bash
   faber check [dir] [--native] [--json]
   ```
   Reports `coverageStatus` (`STATIC_AND_ASSETS_PARTIAL`, `STATIC_ONLY_PARTIAL`, or `FULL`), `unmeasuredTiers`, and `suppressionSummary` (`faber-allow` / allowlist budget). Never fakes `PASS` when runtime/native tiers are unmeasured.
3. **Capture & inspect multi-state visual matrix** (screenshots + perceptual diff + Founder review):
   ```bash
   faber matrix --manifest <dir>/faber.yaml --json
   ```

## Command Reference Table

| Command | Purpose |
| --- | --- |
| `faber target list\|up\|down\|set\|provision` | Manage isolated local VM, simulator, emulator, and browser targets |
| `faber app launch\|route\|kill` | Drive app lifecycle and deep-link routing on a running target |
| `faber inspect --target <id> [--som] [--logs] --json` | Capture AX tree, `@e` refs, clean/SoM frames, and redacted logs |
| `faber act --target <id> <op> --json` | Dispatch verified UI actions (`tap`, `type`, `key`, `swipe`, `scroll`, `--steps`) |
| `faber diff <before> <after> --json` | Perceptual SSIM + pixel diff + dHash comparison with contact sheet |
| `faber baseline save\|check\|list --json` | Manage canonical multi-platform visual baselines |
| `faber audit [source] [--static\|--live\|--rubric] [--max-suppressions <N>] [--require-full] --json` | Direct access to individual static, live, or rubric audit tiers |
| `faber audit --assets --path <dir> [--platform <os>] --json` | Direct binary and icon asset gate |
| `faber gate <target-dir> --strict --json` | Legacy CI conformance gate (Tier 0–2) |
| `faber hig brief\|list\|rule\|crosswalk\|search\|eras` | Pull JIT Design Atlas rules and era digests (`faber hig rule <id>`) |
| `faber hig learn\|promote` | Record recurring UI scars and promote permanent rules |
| `faber icon-discover\|icon-edit\|validate\|build\|import-foreground\|sample-background` | Cross-platform icon smith and `.icon` compiler |
| `faber spec list\|inspect\|status\|lock\|check-freshness\|harvest\|refresh` | Manage pinned living spec packs and freshness radar |
| `faber status\|doctor\|onboard\|machines\|logs\|pins\|permissions\|update` | Host health, onboarding, runners, error logs, and pins |
| `faber design\|review\|stage\|plugin\|mcp` | Design contracts, review packets, mock stage, plugins, and stdio MCP server |
| `faber live capture <route-id\|all> --repo <path> --platforms <csv> --out <dir> --json` | Legacy v3 live capture (requires `contracts/faber.routes.json`) |
| `faber routes` | **[DEPRECATED — use `faber.yaml`]** Legacy `contracts/faber.routes.json` helper |

## CLI `--json` Contract & Exit Codes

- Always pass `--json` for machine-readable output.
- Exit codes: `0` = PASS, `1` = validation/audit/budget failure, `2` = usage error, `3` = infrastructure unavailable.
- Never claim full verification when `coverageStatus != "FULL"` or `unmeasuredTiers` is non-empty.

## MCP Server (`faber mcp`)

Core MCP tools mirror the CLI 1:1, including `faber_check`, `faber_audit`, `faber_matrix`, `faber_inspect`, `faber_act`, `faber_diff`, `faber_baseline`, `faber_target`, `faber_app`, `faber_hig`, `faber_icon`, `faber_spec`, `faber_pins`, `faber_status`, `faber_doctor`, `faber_onboard`, `faber_design_read`, `faber_design_run`, `faber_review_read`, and `faber_review_run`.

## Strict Product Boundary

- Faber is strictly **app-agnostic**. Keep project-specific platforms, targets, routes, fixtures, `token_prefixes`, and `audit.max_suppressions` in each repository's own `faber.yaml`.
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
