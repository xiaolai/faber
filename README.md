# Faber

**Unified All-Platform Icon Studio (v1), Multi-OS UI Spike Compiler & 21-Scar Conformance Gate (v2), and CLI-First Live Verifier / Diff / Remote Runner Engine (v3).**

- **App Name:** `Faber`
- **macOS App Store Title:** `Faber - an icon smith` (sandboxed Icon Studio only, `-DFABER_APP_STORE`, zero subprocess spawns)
- **macOS Bundle ID:** `com.lixiaolai.faber.macOS`

---

## Three Generations, One Unified Engine

### v1 — Universal All-Platform Icon Smith (`FaberCore`, `FaberApp`, `faber`)
Authors a single layered icon source document (native Apple `.icon` bundle + `faber.json`) and compiles pixel-accurate, HIG-compliant icons for every major platform:
- **Apple:** macOS 26/27 `.icon` (Liquid Glass) → `Assets.car` via `xcrun actool`, iOS/iPadOS/watchOS `.appiconset`, `MenuBarIcon.imageset` (`@1x/@2x/@3x` + 18pt PDF), and `.icns` (via `iconutil` in direct builds or pure-CoreGraphics PNG-chunk `.icns` in Mac App Store sandbox builds)
- **Android:** Adaptive Icons (`mipmap-*/`, foreground/background/monochrome)
- **Windows:** Multi-resolution `.ico` and MSIX / Fluent 2 assets
- **Linux:** Freedesktop `hicolor` PNG ladder + scalable SVG
- **HarmonyOS NEXT:** Layered foreground/background resources
- **Web / PWA:** `favicon.ico`, `apple-touch-icon.png`, and `manifest.webmanifest`

### v2 — Multi-OS UI Spike Compiler & 21-Scar Conformance Gate (`FaberSpecRegistry`, `FaberTokens`, `FaberUICompiler`, `FaberConformance`, `conformance/`)
Compiles declarative `UIModel` + W3C Design Tokens (`tokens.json`) into native platform UI spikes and enforces native platform fidelity before shipping:
- **Targets:** macOS 26/27 SwiftUI (Liquid Glass), iOS/iPadOS 26/27 SwiftUI, Android Jetpack Compose Material 3 Expressive, Windows 11 WinUI 3 Fluent 2, Linux GTK4 + Libadwaita, HarmonyOS NEXT ArkUI, and Modern Web
- **21-Scar Conformance Gate (`conformance/gate.py`):** Hybrid `tree-sitter` AST + structural analyzer catching cross-platform anti-patterns, Apple HIG violations, hardcoded colors/radii, and regressions via ratchet baselines
- **Structured-SDK Spec Harvester (`conformance/harvest.py`):** Read-only drift detector comparing `.swiftinterface`, `.gir`, Maven metadata, and MDN BCD against `stacks/*/pins.lock.json` without ever auto-mutating lockfiles

### v3 — CLI-First Multi-OS Live / Diff / Remote Runner Engine (`FaberRuntime`, `FaberCLI`, `tools/faber-win-agent`)
Runs, captures, diffs, and grades real native apps across local and remote OS targets:
- **Live Adapters:** macOS (`Virtualization.framework` + local), iOS Simulator (`simctl`), Android Emulator (`adb`), Linux (`Virtualization.framework` / Wayland), Windows 11 (`tools/faber-win-agent` + RDP/HTTP), and Web (`playwright` / headless)
- **CLI-First Workflows:** `faber live flow`, `faber live capture` (`--bundle-id`, `--settle-ms`), `faber live diff` (perceptual pixel/dHash diff), `faber live runners --json` (multi-host capability discovery), `faber gate`, `faber audit`, `faber spike`, `faber tokens`, and `faber spec`
- **Dual Distribution Split (`#if FABER_APP_STORE`):**
  - **Direct / Developer ID (`Faber.app` + `faber`):** Full 4-mode Studio (Icon Studio, UI Spike Workbench, Conformance Audit Matrix, Live Wall) + CLI
  - **Mac App Store (`Faber - an icon smith`):** Sandboxed Icon Studio only with pure-CoreGraphics `.icon` / `.appiconset` / `.icns` export and zero `Process()` calls

---

## Package Targets

| Target | Role |
| --- | --- |
| `FaberSpecRegistry` | Canonical platform specs, stack lock pins (`stacks/`), and SDK freshness auditor |
| `FaberTokens` | W3C Design Token loader, resolver, and multi-platform token emitters |
| `FaberUICompiler` | `UIModel` parser, route graph validator, and multi-OS native UI spike compilers |
| `FaberConformance` | Swift bridge to `conformance/` 21-scar gate, provenance ledger, and grading reports |
| `FaberRuntime` | Live OS adapters, capture drivers, perceptual diff engine, and remote runner registry |
| `FaberCore` | Icon document model, layer normalizer, compositor, and 6-platform icon compilers |
| `FaberCLI` | Headless `faber` CLI for agents, Makefiles, and CI/CD pipelines |
| `FaberApp` | Pure SwiftUI macOS 26/27 Studio (`@main struct FaberApp: App`, Decision `#210`) |

---

## Quick Start

```bash
# Run all Swift tests
swift test

# Verify sandboxed Mac App Store build (zero Process() spawns)
swift build -Xswiftc -DFABER_APP_STORE

# Run Python conformance & capture driver test suite
pytest conformance/tests -q

# Build & install local ~/Applications/Faber.app + ~/.local/bin/faber
./scripts/build-app.sh

# Build sandbox-entitled Mac App Store bundle
./scripts/build-app.sh --app-store /tmp/faber-mas

# Inspect CLI commands & live runners
faber --help
faber live runners --json
```

---

## Architecture & Packaging

- [Guest capacity, checkpoints and memory pressure](docs/RESOURCE-GOVERNOR.md)
- [Runtime doctor and verified fallbacks](docs/RUNTIME-DOCTOR.md)
- [Project eras and reproducible guideline releases](docs/GUIDELINES-LOCK.md)
- Architecture overview: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Entitlements & distribution templates: `packaging/FaberAppStore.entitlements`, `packaging/FaberDirect.entitlements`, `packaging/faber.rb`, `packaging/com.lixiaolai.faber.harvest.plist`
- CI & monthly spec drift workflows: `.github/workflows/ci.yml`, `.github/workflows/spec-harvest.yml`
