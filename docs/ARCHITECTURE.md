# Faber Architecture

**Faber Review** (`review.faber.app`) unifies Icon Studio, Conformance Gate / Design Atlas, and the CLI-first Multi-OS Operate Workbench through Swift host services, portable Rust decisions and Python analysis tools. The [Rust migration inventory](RUST-CORE.md) tracks the responsibilities that still live in clients. Product builds call the static archive through versioned C functions. The application owns platform effects and the daemon owns ledger commits.

```text
+-----------------------------------------------------------------------------+
| Surfaces (Layer 4)                                                          |
|  - FaberApp (Pure SwiftUI macOS 26/27 Studio — Decision #210)               |
|    • Direct Build: Workbench | Icon Studio | Design Atlas                   |
|    • Homebrew installation and signed Sparkle update checks                |
|  - FaberCLI (`faber` headless CLI + MCP server) & FaberDaemon (`faberd`)    |
+-----------------------------------------------------------------------------+
                    |                                     |
                    v                                     v
+---------------------------------------+  +----------------------------------+
| Icon Engine (`FaberCore`)             |  | Live & Daemon (`FaberRuntime`,   |
|  - IconDocument / LayerStack          |  |  `FaberDaemonCore`, `tools/`)    |
|  - AppleIconCompiler (.icon, actool,  |  |  - LiveAdapters: macOS/iOS/      |
|    pure-CG .icns under APP_STORE)     |  |    Android/Linux/Windows/Web     |
|  - Android/Windows/Linux/Harmony/Web  |  |  - Capture drivers, SSIM diff,   |
|  - Vision cutout & procedural layers  |  |    SQLite ledger & checkpoints   |
+---------------------------------------+  |  - Guest agents under `tools/`   |
                    |                      +----------------------------------+
                    v                                     |
+-----------------------------------------------------------------------------+
| Conformance Gate & Protocol (`FaberProtocol`, `FaberConformance`)           |
|  - FaberProtocol    (Manifests, routes, platform eras, JSON-RPC wire codec) |
|  - FaberConformance (Swift bridge <-> Python `conformance/` 21-scar gate)   |
|  - conformance/     (tree-sitter AST analyzers, Apple HIG rules, ratchet    |
|                      baselines, visual grader, provenance ledger)           |
+-----------------------------------------------------------------------------+
                                      |
                                      v
+-----------------------------------------------------------------------------+
| Spec Registry & Drift Prevention (`FaberSpecRegistry`, `stacks/`)           |
|  - Authoritative per-OS pins (`stacks/*/pins.lock.json`)                    |
|  - SpecFreshnessAuditor (Xcode/SDK/actool probes; disabled in APP_STORE)    |
|  - conformance/harvest.py (--check read-only SDK drift detector; monthly    |
|    LaunchAgent + GitHub Action; NEVER auto-mutates lockfiles)               |
+-----------------------------------------------------------------------------+
```

## Core Architectural Invariants

1. **Single Source of Truth:** Icon exports (`faber.json` / `.icon`), guideline rules, and live verification state share canonical models and storage between `FaberApp`, `faber`, and `faberd`.
2. **Pure SwiftUI Mandate (Decision `#210`):** `FaberApp` uses pure declarative SwiftUI (`@main struct FaberApp: App`, `NavigationSplitView`, `Inspector`, macOS 26/27 Liquid Glass). No hand-written AppKit window chrome.
3. **Legacy sandbox regression tests (`#if FABER_APP_STORE`)**
   - The only release target is the Developer ID build distributed through Homebrew and Sparkle. The sandbox configuration remains a test fixture.
   - Zero `Process()` instantiations compile into App Store targets (`FaberCore`, `FaberSpecRegistry`, `FaberConformance`, `FaberRuntime`, `FaberApp`), enforced continuously by static source audits in `AppleCompilerTests` and `WorkbenchTests`.
   - Icon export under `-DFABER_APP_STORE` uses pure-CoreGraphics `.icon`, `.appiconset`, `MenuBarIcon.imageset`, and binary PNG-chunk `.icns` encoding without invoking `xcrun actool`, `ictool`, or `iconutil`.
4. **21-Scar AST Conformance Gate & Ratchet:** `conformance/gate.py` combines `tree-sitter` AST parsing with platform-specific rules (including Apple HIG checks) and ratchet baselines so regressions fail CI immediately.
5. **CLI-First Multi-OS Verification:** Every live launch, screenshot capture, inspect/act cycle, perceptual diff, and remote runner probe is executable headlessly via `faber ... --json` and surfaced in the Direct Studio's unified **Workbench**.
6. **Read-Only Spec Drift Harvesting:** `conformance/harvest.py --check` runs monthly (1st at 02:30 local time via `packaging/review.faber.harvest.plist` and `.github/workflows/spec-harvest.yml`) to report SDK/spec drift without mutating `stacks/*/pins.lock.json`.
