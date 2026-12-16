# Faber Architecture (Unified v1 + v2 + v3)

**Faber** (macOS App Store title: **`Faber - an icon smith`**, bundle ID: `com.lixiaolai.faber.macOS`) unifies three tightly coupled capabilities on one shared Swift + Python core so the macOS SwiftUI Studio and the headless `faber` CLI execute the exact same pipelines.

```text
+-----------------------------------------------------------------------------+
| Surfaces (Layer 4)                                                          |
|  - FaberApp (Pure SwiftUI macOS 26/27 Studio — Decision #210)               |
|    • Direct Build: Icon Studio | UI Spike Workbench | Audit Matrix | LiveWall|
|    • App Store (-DFABER_APP_STORE): Sandboxed Icon Studio only (0 Process())|
|  - FaberCLI (`faber` headless CLI: build, validate, tokens, spike, gate,    |
|    audit, routes, spec, live run|capture|diff|runners)                      |
+-----------------------------------------------------------------------------+
                    |                                     |
                    v                                     v
+---------------------------------------+  +----------------------------------+
| v1 Icon Engine (`FaberCore`)          |  | v3 Live & Runner (`FaberRuntime`)|
|  - IconDocument / LayerStack          |  |  - LiveAdapters: macOS/iOS/      |
|  - AppleIconCompiler (.icon, actool,  |  |    Android/Linux/Windows/Web     |
|    pure-CG .icns under APP_STORE)     |  |  - Capture drivers (--bundle-id, |
|  - Android/Windows/Linux/Harmony/Web  |  |    --settle-ms) & Pixel/SSIM Diff|
|  - Vision cutout & procedural layers  |  |  - Multi-host Runners registry   |
+---------------------------------------+  |  - tools/faber-win-agent (Win11) |
                    |                      +----------------------------------+
                    v                                     |
+-----------------------------------------------------------------------------+
| v2 UI Spike Compiler & 21-Scar Conformance Gate                             |
|  - FaberTokens      (W3C Design Tokens -> SwiftUI/Compose/WinUI/GTK4/CSS)   |
|  - FaberUICompiler  (UIModel + routes -> native platform UI spikes)         |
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

1. **Single Source of Truth:** Both icon exports (`faber.json` / `.icon`) and UI spikes (`UIModel` + `tokens.json`) compile deterministically from canonical specs shared between `FaberApp` and `faber`.
2. **Pure SwiftUI Mandate (Decision `#210`):** `FaberApp` uses pure declarative SwiftUI (`@main struct FaberApp: App`, `NavigationSplitView`, `Inspector`, macOS 26/27 Liquid Glass). No hand-written AppKit window chrome.
3. **Strict Mac App Store Sandbox Split (`#if FABER_APP_STORE`):**
   - Zero `Process()` instantiations compile into App Store targets (`FaberCore`, `FaberSpecRegistry`, `FaberConformance`, `FaberRuntime`, `FaberApp`), enforced continuously by a static source audit in `AppleCompilerTests`.
   - Icon export under `-DFABER_APP_STORE` uses pure-CoreGraphics `.icon`, `.appiconset`, `MenuBarIcon.imageset`, and binary PNG-chunk `.icns` encoding without invoking `xcrun actool`, `ictool`, or `iconutil`.
4. **21-Scar AST Conformance Gate & Ratchet:** `conformance/gate.py` combines `tree-sitter` AST parsing with platform-specific rules (including Apple HIG checks) and ratchet baselines so regressions fail CI immediately.
5. **CLI-First Multi-OS Verification:** Every live launch, screenshot capture (`--bundle-id`, `--settle-ms`), perceptual diff, and remote runner probe is executable headlessly via `faber live ... --json` and surfaced in the Direct Studio's Live Wall and Audit Matrix.
6. **Read-Only Spec Drift Harvesting:** `conformance/harvest.py --check` runs monthly (1st at 02:30 local time via `packaging/com.lixiaolai.faber.harvest.plist` and `.github/workflows/spec-harvest.yml`) to report SDK/spec drift without mutating `stacks/*/pins.lock.json`.
