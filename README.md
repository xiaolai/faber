# Faber

**Native UI verification, live review, icon studio, and rapid native UX mocking — built CLI- and MCP-first for AI agents and founders.**

Faber lets AI coding agents and humans inspect, compare, audit, mock, and verify real native applications across **7 target platforms** — **macOS, iOS, Android, Windows 11, Linux (GTK4/Libadwaita & KDE/Kirigami), HarmonyOS NEXT, and Web** — without hijacking your active desktop.

- **~99% AI-Agent Traffic:** Headless `faberd` daemon, `--json` CLI, and a locked **19-tool MCP server** (`faber mcp`) with deterministic receipts, bounded deltas, and warm guest helpers.
- **~1% Founder Control Glass (`Faber.app`):** Pure declarative SwiftUI macOS 26/27 app for visual A/B review, frozen-frame pinning (`⇧⌘A`), Icon Studio, Faber Stage (`⌘6`), and 1-page **Onboarding & Health (`⇧⌘D`)**.

---

## Install & Update

Requires an **Apple silicon Mac running macOS 26 (Tahoe) or later**. Distributed directly via signed, notarized DMG, Homebrew Cask, and Sparkle.

```sh
brew install --cask xiaolai/tap/faber
```

This installs `/Applications/Faber.app`, the `faber` CLI, and the `faberd` background daemon.

- **In-app updates (Sparkle):** Choose **Check for Updates** in `Faber.app`. Faber verifies the Ed25519 signature and SHA-256 checksum, coordinates a daemon-safe atomic swap, and restarts cleanly.
- **Homebrew updates:** `brew upgrade --cask --greedy xiaolai/tap/faber`

[Support](SUPPORT.md) · [Privacy](PRIVACY.md) · [Architecture](docs/ARCHITECTURE.md) · [Release Process](docs/RELEASING.md)

---

## Quick Start (Human & Agent)

### 1. Onboard Your Machine (Zero Manual JSON Editing)

Faber stores all local VM provision settings and paired LAN machines in one centralized, atomic `0600` config file: **`~/.faber/machines.json`**.

- **In `Faber.app`:** Open **Setup & Health** from the toolbar or press **`⇧⌘D`** (`Onboarding & Health…`) to view 5-layer readiness, switch any platform between **Local VM / Native** and **LAN Machine (SSH)**, scan Bonjour / `~/.ssh/config` / Tailscale peers, configure optional local/cloud AI providers, or inspect & repair `faber.yaml`.
- **In CLI / AI Agents:**

```sh
# Fast 5-layer health & readiness report (daemon, local VMs, LAN/SSH, AI, project)
faber doctor --json
faber doctor --fix --json

# Guided, non-interactive onboarding (detect-before-download; never forces 15 GB VMs)
faber onboard status --json
faber onboard apply --dir /path/to/repo --auto-accept-local --skip-downloads --fix-safe --json

# Inspect, switch, add, test, or provision local VMs and LAN machines
faber machines list --json
faber machines use macos --mode lan_ssh --host my-mac-mini --json
faber machines test macos --json
faber machines provision linux --dry-run --json
```

### 2. Inspect a Project or Review a PNG

Open any project with a `faber.yaml` (or let `faber onboard project --dir <repo> --dry-run --json` auto-discover targets and propose repairs), or open a standalone PNG via **File → Open Project or PNG… (`⌘O`)** to watch revisions and pin structured notes back to your agent.

```sh
# Discover and preview project targets without mutating faber.yaml
faber onboard project --dir /path/to/repo --dry-run --json

# Run static HIG & conformance audit
faber audit --dir /path/to/repo --json

# Start the 19-tool MCP server for AI agents (Antigravity, Codex, Claude, Cursor)
faber mcp
```

---

## Core Capabilities

### 1. Live Multi-OS Workbench & Warm Guest Helpers
Runs, captures, inspects, diffs, and drives real native apps across local isolated VMs and LAN machines while keeping your host desktop untouched by default:

- **Local-First Isolation:** macOS (Tart / `Virtualization.framework`), iOS (`simctl`), Android (Emulator / `adb`), Linux (Lima / QEMU+HVF GNOME & KDE), Windows 11 ARM64 (QEMU+HVF), HarmonyOS NEXT (DevEco / `hdc`), and Web (Playwright Chromium/WebKit).
- **LAN / Remote Offload & Screen Sharing:** Pair existing Macs, Linux boxes, or Windows machines over `BatchMode=yes` SSH (`faber onboard pair`, `faber machines`), or open an interactive view via `faber screen-sharing`.
- **Persistent Warm Guest Helpers:** `faber-macos-guest --serve`, `faber-win-agent serve` (C# / PowerShell), and multiplexed `adb`/`hdc` shell pools eliminate cold-spawn latency across agent loops.
- **Freeze & Pin (`⇧⌘A`):** Freeze any live frame, drop rational-coordinate pins bound to the exact observed version, and route structured feedback back to an agent.

### 2. Faber Stage — Instant Native UX/UI Mocking (`⌘6`)
Rapidly mock native macOS UX/UI with **100% real SwiftUI & Liquid Glass controls** — zero HTML and zero fake wireframes:

- **`stage.mock.v1` Declarative Native Screens:** Define A/B/C layout variants in JSON/YAML, validate them through the formally proved `core/stage-mock` Rust kernel, and render crisp `@2x` native Light / Dark / CJK previews in under a second.
- **Deterministic SwiftUI Codegen:** Export any winning variant directly to clean, token-compliant, compilable SwiftUI source (`faber stage export`).
- **Sandboxed Single-File Hot-Swap:** Preview standalone SwiftUI views safely under `sandbox-exec` (`faber stage hot-swap <View.swift> --trust-local-swift`).

```sh
faber stage validate examples/stage-demos/faber-health-studio.mock.json --json
faber stage export examples/stage-demos/faber-health-studio.mock.json --variant C --out View.swift --json
```

### 3. Icon Studio (6-Platform Native Icon Compiler)
Authors a single layered icon source document (`.icon` bundle + `faber.json`) and compiles pixel-accurate, HIG-compliant icons for every platform:

- **Apple:** macOS 26/27 `.icon` (Liquid Glass) → `Assets.car` via `xcrun actool`, iOS/iPadOS/watchOS `.appiconset`, `MenuBarIcon.imageset`, and `.icns`.
- **Android:** Adaptive Icons (`mipmap-*/`, foreground/background/monochrome).
- **Windows:** Multi-resolution `.ico` & MSIX / Fluent 2 assets.
- **Linux:** Freedesktop `hicolor` PNG ladder + SVG.
- **HarmonyOS NEXT:** Layered foreground/background resources.
- **Web / PWA:** `favicon.ico`, `apple-touch-icon.png`, and `manifest.webmanifest`.

### 4. Conformance Gate, Behavioral Parity & `blade.v1` Bus
- **Cross-Platform HIG & Scar Gate (`conformance/`):** Structural & `tree-sitter` AST checks enforcing platform-native rules, strict design tokens, and ratchet baselines (`faber audit`, `faber gate`).
- **Behavioral Parity & Fault-Injection Gate:** `faber smoke --behavioral-parity --json` runs 5 cross-platform pilot journeys and 10 fault-injection fixtures (`5/5 FAIL` on real app faults, `5/5 INCONCLUSIVE` on infra noise).
- **Out-of-Process `blade.v1` Verifiers:** Attach domain-specific stdio verifiers (see `examples/custom-blade` and `conformance/blades/stage_mock`) behind a single fail-closed admission gate without recompiling `Faber.app`.
- **Living Spec Registry (`stacks/`):** Read-only SDK drift detection comparing `.swiftinterface`, `.gir`, Maven metadata, and MDN BCD against pinned lockfiles (`faber spec check-freshness`).

---

## Architecture Overview

Faber splits deterministic logic and host integration cleanly across **acyclic Rust crates** (`core/`, `runtime/`) and **modular Swift packages** (`Sources/`):

| Layer | Modules | Responsibility |
| --- | --- | --- |
| **Rust Core (`core/`, `runtime/`)** | `anchor`, `blade-abi`, `conformance`, `evidence`, `icon`, `parity`, `policy`, `project`, `review`, `stage-mock`, `visual`, `workbench`, `ffi`, `review-shm` | Zero-float formally proved decision kernels (`<100` coarse C-ABI ops in single `core/ffi`), `loom`/`miri`-verified shared-memory ring buffer, icon compositor, and policy evaluators. |
| **Protocol & Environment** | `FaberSpecRegistry`, `FaberProtocol`, `FaberCore`, `FaberRust`, `FaberShm` | Single `FaberEnvironment` path authority, `SafeSubprocess`, `AtomicLockedJSONStore`, `FaberVersion`, `FaberErrorCatalog`, `MachinesConfigDocument`, and `DoctorReport` v2. |
| **Runtime & Daemon** | `FaberRuntime`, `FaberDaemonCore`, `FaberDaemon`, `FaberConformance` | Live OS adapters, warm guest pools, LAN discovery & Keychain-backed AI probes, single-writer `SQLiteLedger`, O(1) `<1 ms` `daemon.health`, and `faberd` JSON-RPC/media server. |
| **CLI & MCP** | `FaberCLI` | Headless `faber` CLI (`doctor`, `onboard`, `machines`, `stage`, `target`, `app`, `inspect`, `act`, `audit`, `gate`, `icon`, `review`, `smoke`, `spec`) and locked **19-tool MCP server** (`faber_onboard`, `faber_doctor`, `faber_target`, etc.). |
| **macOS Studio UI** | `FaberApp`, `FaberPluginHostUI`, `FaberPluginUICraft`, `FaberPluginIconStudio`, `FaberPluginConformance`, `FaberStage` | Pure declarative SwiftUI macOS 26/27 app (`@main struct FaberApp: App`) with isolated 1st-party module lenses (`Workbench`, `Icon Studio`, `Stage`, `Onboarding & Health`). |

---

## Build & Verify From Source

Building from source requires **Xcode / Swift 6+** and a **stable Rust toolchain (`cargo`)**. End users installing via Homebrew or DMG need neither.

```sh
# 1. Run Rust workspace tests (core + review-shm runtime)
cargo test --workspace --manifest-path core/Cargo.toml
cargo test --workspace --manifest-path runtime/Cargo.toml

# 2. Run Swift tests with zero-home-drift verification (ensures tests never touch ~/.faber)
python3 scripts/check-zero-home-drift.py ./scripts/with-rust.sh test

# 3. Run boundary, migration, and Python conformance gates
python3 scripts/check-core-boundaries.py
python3 scripts/audit-core-migration.py --require-complete
pytest conformance/tests -q

# 4. Build & install locally to /Applications/Faber.app + ~/.local/bin/faber*
./scripts/install-local.sh --stable --force
```

---

## Guides & Reference Docs

- [Architecture Overview](docs/ARCHITECTURE.md) · [Rust Core](docs/RUST-CORE.md) · [Formal Verification (`verification/`)](verification/README.md)
- [Runtime Doctor & Fallbacks](docs/RUNTIME-DOCTOR.md) · [Resource Governor](docs/RESOURCE-GOVERNOR.md) · [Guidelines Lock](docs/GUIDELINES-LOCK.md)
- [Mobile Provisioning](docs/MOBILE-PROVISIONING.md) · [Linux Desktop Acceptance](docs/LINUX-DESKTOP-ACCEPTANCE.md) · [Release Process](docs/RELEASING.md)
- **Walkthroughs:** [Review a PNG](examples/review-png.md) · [Web Parity](examples/web-parity.md) · [Web Matrix](examples/web-matrix.md) · [Linux Desktops](examples/linux-desktops.md) · [macOS Export Sheet](examples/export-sheet.md)
