# Faber Architecture

**Faber** (macOS App Store title: **`Faber - an icon smith`**, bundle ID: `com.lixiaolai.faber.macOS`) is structured as three strictly separated layers so that the macOS Studio UI and the headless CLI share the exact same document model and compilation pipeline.

```text
+-------------------------------------------------------------------+
| Layer 3: Surfaces                                                 |
|  - FaberApp (Pure SwiftUI macOS 26/27 Studio — Decision #210)     |
|    Permanent 3-column Studio, live Dock tile, Context Wall        |
|  - FaberCLI (`faber` headless CLI for CI & agents)                |
+-------------------------------------------------------------------+
                                 |
                                 v
+-------------------------------------------------------------------+
| Layer 2: Multi-Platform Compiler Engine (`FaberCore`)             |
|  - AppleCompiler     (.icon -> Assets.car via actool, .icns,      |
|                       .appiconset for macOS/iOS/iPadOS/watchOS)   |
|  - AndroidCompiler   (mipmap-*/ Adaptive foreground/bg/mono)      |
|  - WindowsCompiler   (multi-res .ico + MSIX/Fluent assets)        |
|  - LinuxCompiler     (Freedesktop hicolor PNG ladder + SVG)       |
|  - HarmonyCompiler   (HarmonyOS NEXT layered fg/bg resources)     |
|  - WebCompiler       (favicon.ico, apple-touch-icon, PWA manifest)|
|  - AssetPipeline     (Apple Vision foreground cutout, texture     |
|                       sampler, procedural materials)              |
+-------------------------------------------------------------------+
                                 |
                                 v
+-------------------------------------------------------------------+
| Layer 1: Core Document Model (`FaberCore`)                        |
|  - IconDocument      (faber.json + native Apple .icon             |
|                       icon.json & Assets/ bundle)                 |
|  - LayerStack        (background, fill, groups, foreground layers,|
|                       Liquid Glass & Light/Dark/Clear/Tinted)     |
|  - Validator         (keyline safe-zone, resolution, target checks)|
+-------------------------------------------------------------------+
```

## Design Principles

1. **Single Source of Truth:** Every platform export is derived deterministically from one `IconDocument` and its bundled `Assets/`.
2. **Native First, Portable Core:** `FaberCore` has zero AppKit/SwiftUI view dependencies so headless builds, unit tests, and CI pipelines run fast without a window server.
3. **Real Compiler Verification:** Apple targets invoke `xcrun actool` directly for `.icon` → `Assets.car` compilation instead of approximating Liquid Glass output.
4. **Factory-Ready Backlog:** Features ship incrementally through the `factory_board` orphan branch (`.factory/new/` → `review/` → `ready/` → `done/`).
