# Faber

**Universal All-Platform Icon Design Studio & Headless Factory.**

- **App Name:** `Faber`
- **macOS App Store Title:** `Faber - an icon smith`
- **macOS Bundle ID:** `com.lixiaolai.faber.macOS`

Faber authors a single layered icon source document (native Apple `.icon` bundle + `faber.json` project metadata) and compiles pixel-accurate, HIG-compliant application icons for every major platform:

- **Apple:** macOS 26/27 `.icon` (Liquid Glass) → `Assets.car` via `xcrun actool`, iOS/iPadOS/watchOS, plus legacy `.appiconset` and `.icns`
- **Android:** Adaptive Icons (`mipmap-*/`, `ic_launcher_foreground`, `ic_launcher_background`, and monochrome themed icons)
- **Windows:** Multi-resolution `.ico` and MSIX / Fluent 2 package assets
- **Linux:** Freedesktop `hicolor` PNG ladder + scalable SVG
- **HarmonyOS NEXT:** Layered foreground/background app icon resources
- **Web / PWA:** `favicon.ico`, `apple-touch-icon.png`, and `manifest.webmanifest` icon sets

## Targets

| Target | Role |
| --- | --- |
| `FaberCore` | Portable Swift library for `.icon` / `faber.json` document models, validation, and platform compilers |
| `FaberCLI` | Headless `faber` CLI for agents, Makefiles, and CI/CD pipelines |
| `FaberApp` | Native macOS 26/27 pure SwiftUI Studio with live Dock preview and Context Wall |

## Quick Start

```bash
swift test
swift run faber --help
```

## Architecture

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the 3-layer system design.
