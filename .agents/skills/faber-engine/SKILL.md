---
name: faber-engine
description: >-
  Guides engineering inside the Faber repository itself (Swift 6 UI, Rust core/ffi,
  faberd, live VM adapters, and verification gates). Load when editing Faber's own
  codebase, distinct from the global faber CLI/MCP tool skill.
---

# Faber Engine (`com.lixiaolai.faber.macOS`)

## 1. Repo Layout & Worktree Rule

`faber` uses a `worktree-hub` layout (`main/` is the primary Git repository; `../dev-docs/` is separate). Create isolated worktrees via `../scripts/new-worktree.sh <name>` — never nest worktrees or merge the orphan `factory_board` (`.factory/`) branch into `main`.

- `Sources/FaberApp/` — Pure declarative SwiftUI (`@main struct FaberApp: App`, `WindowGroup`, `NavigationSplitView`, `Inspector`).
- `Sources/FaberCLI/`, `FaberCore/`, `FaberDaemonCore/`, `FaberRuntime/`, `FaberProtocol/`, `FaberConformance/`, `FaberSpecRegistry/`, `FaberPortableCore/` — CLI, daemon, VM/guest orchestration, and Swift FFI adapters.
- `core/` — Single acyclic Rust workspace (`ffi`, `review`, `project`, `evidence`, `visual`, `icon`, `parity`, `policy`, `resources`, `workbench`, `conformance`, `session-authority`, `plugin-trust`, `behavior-parity`, `blade-abi`, `evidence-lattice`, `anchor`, `target`).
- `runtime/`, `schemas/`, `conformance/`, `stacks/`, `guidelines/` — Live VM helpers, JSON schemas, icon/UI conformance checks, and design atlas specs.
- `verification/` — Real-impl checks (`check.py`, `rebaseline_t2/`, `run.py`, `ux_atlas.py`) and `review-shm` concurrency models.
- `skills/faber/` — App-agnostic global `faber` CLI/MCP tool skill (keep separate from this repo skill).

## 2. Verification & Build Commands

Run commands from `main/`:

```bash
# Swift + Rust FFI builds and unit suites
swift test
bash scripts/with-rust.sh test --scratch-path .build/direct
cd core && cargo test --workspace

# Core boundary & migration completeness gates (.legion/verification.yaml)
python3 scripts/audit-core-migration.py --require-complete
python3 scripts/check-core-boundaries.py
bash scripts/check-review-core.sh

# Behavioral & T2 zero-float kernel verifiers (.legion/verification.yaml)
for t in reopen comparison startup desktop editor console resources workbench policy icon storage history evidence parity live_reload universal_reviewer; do
  python3 "verification/$t/check.py"
done
for t in evidence_verdict_lattice capability_coverage_algebra session_lease_host_isolation extension_admission_abi; do
  python3 "verification/rebaseline_t2/$t/check.py"
done
```

When modifying `review-shm` shared-memory IPC, also run its `loom` and `miri` checks before merging.

## 3. Hard-Won Scars & Domain Invariants

- **Pure SwiftUI Mandate (Decision `#210`):** Zero hand-written AppKit `NSWindow`, `NSHostingView`, or `NSApplicationDelegate` chrome. The sole permitted AppKit touchpoint is the 1-line `NSApplication.shared.applicationIconImage` Dock-tile bridge, always squircle-masked via `actool` `.icon` (never a raw opaque `1024×1024` square).
- **Strictly CLI-First:** Every capability must ship synchronously via `faber ... --json` (`faber live state --json`, `faber live errors --json`, `faber live status --json`) backed by `~/.faber/live-wall-state.json`. Zero GUI-only state or hidden logic in `FaberApp` view models.
- **Local-First Isolated VMs (Decision `#254`):**
  - Default all live adapters to local isolated VMs/simulators (`faber-macos` via Tart/`Virtualization.framework`, `faber-linux` via Lima/VZ, `faber-windows` via QEMU+HVF/UTM). Remote SSH targets (`--host`) are strictly optional.
  - `MacOSLiveAdapter` must refuse host-desktop actions (launching apps, toggling Dark Mode, opening deep links, capturing windows) unless `--allow-host-window` is explicitly passed on that single call — never make `allowHostWindow` sticky across subsequent calls.
  - Missing local VMs must fail cleanly with actionable remediation (`faber vm setup <platform>`) persisted into `~/.faber/live-wall-state.json`.
- **Re-baseline Architecture (`#2865`):**
  - Keep `core/ffi` as the single acyclic Rust core (`<100` coarse FFI ops); `DirectStudio` and `FaberPluginRegistry` are retired.
  - Python is an observation provider only — never emit authoritative verdicts or state mutations from Python.
  - `faberd` is the single SQLite writer and unified live-session owner (zero split-brain state files), paired with warm persistent guest helpers and multiplexed mobile shells.
  - Never return `committed: true` in `ReviewV2Engine` / `review-shm` before persisting bytes, and always compute CAS digests host-side (never trust blade-supplied digests). Keep `faber_blade_magic_gate_v2` wired to live Swift call sites.
  - Never fake foldable two-pane counts from requested posture, treat caller-supplied `parityLedgerAligned` as `XPL-003` pass, stub `ui.diff` without real pixel delta/SSIM, or let `verification/run.py` and `parity/check.py` case counts drift.
- **macOS 26/27 `.icon` HIG:**
  - `.icon` bundles (`icon.json` + `Assets/`) use full-bleed `1024×1024` layers ordered top-to-bottom (`groups[0]` = frontmost foreground, last group = opaque full-bleed background), compiled via `xcrun actool --minimum-deployment-target 26.0` into `Assets.car`.
  - Trim foreground geometry (`max(w, h) == 1024`) inside the HIG optical keyline safe zone without baking drop shadows or clipped squircles; test Light / Dark / Clear / Tinted modes explicitly without suppressing user toggles.

## 4. Boundaries & Hygiene

- Keep `factory_board` (`.factory/`) strictly off `main`; keep `.env` at the workspace hub root outside `main/` and `dev-docs/`.
- Never commit tokens, private IPs, SSH host aliases, or personal user home paths.
- Never run GUI/E2E or host-window tests on the active workstation; offload GUI verification to an idle remote Apple GUI runner. Never `git push` or publish releases without explicit owner approval.

## 5. Cross-References

- Architecture & Rust migration boundaries: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/RUST-CORE.md](docs/RUST-CORE.md)
- Releasing, guidelines lock & resource governor: [docs/RELEASING.md](docs/RELEASING.md), [docs/GUIDELINES-LOCK.md](docs/GUIDELINES-LOCK.md), [docs/RESOURCE-GOVERNOR.md](docs/RESOURCE-GOVERNOR.md)
