# Faber Review

*A workbench for producers*

Review a changing PNG, compare one page in three browsers, or inspect native clients in isolated guests. Pin a note to the version you saw. An agent can read it through the CLI or MCP and deliver a revision for review.

## Install and update

Faber Review includes Icon Studio in the same app and uses direct distribution only. The Mac App Store is outside the Review release and acceptance process.

Faber requires an Apple silicon Mac running macOS 26 or later. Homebrew installs the signed, notarized app, `faber` and `faberd`.

```sh
brew install --cask xiaolai/tap/faber
```

**Upgrading from 0.3.x** — The app identifier changed to `review.faber.app`. Close active previews, quit Faber and run `brew upgrade --cask xiaolai/tap/faber` once for existing cask installations. If you installed manually, move the old app out of Applications before installing the cask. Check `which -a faber faberd` for older copies on your path.

Starting with 0.4.0 build 11, use **Check for Updates** in Faber. Sparkle checks a signed feed. Choose **Update & Restart** when your sessions and guests are idle. To manage upgrades through Homebrew instead, use `brew upgrade --cask --greedy xiaolai/tap/faber`.

[Support](SUPPORT.md) · [Privacy](PRIVACY.md) · [Release process](docs/RELEASING.md)

---

## Unified Engine

### Remote desktops

Faber Review uses QEMU with Apple Hypervisor Framework (HVF) for new managed Windows 11 ARM64, GNOME Shell and KDE Plasma desktops. Lima manages Linux guest disks and startup. The embedded display and macOS Screen Sharing use separate private QEMU VNC endpoints. Keep older VZ guest disks intact. They need a separate QEMU guest for this handoff.

Use the embedded view for direct input and annotations. To open a running local guest in a separate window, choose **Open in Screen Sharing** from its context menu. Enter the temporary code in Screen Sharing with **Remember password** unchecked. Keep the sheet open during the connection. Disconnect before annotating.

Choose **Connect to Machine…** to open an existing VNC server on a computer you own. Enter its computer name or IP address and VNC port. Authentication stays in macOS Screen Sharing. This opens an external viewer and does not enroll the computer as a managed VM or an inspection target. Use a trusted network or a protected tunnel.

```sh
faber screen-sharing --host workstation.local --port 5900 --json
faber screen-sharing --guest windows --name faber-windows --json
```

Guest sharing requires a foreground terminal. For a guest already running in a Review session, also pass its current `--session` and `--epoch`. The one-time code appears only on the terminal. JSON for a physical machine reports application launch only.

### Compare GNOME and KDE

The Direct build can run Mochie’s GTK and Kirigami clients side by side in separate local Linux guests. [Set up both previews](examples/linux-desktops.md), apply the same scene, and pin feedback to one client. New guests run GNOME Shell and Plasma on virtual displays. Check the observed desktop to distinguish them from legacy Sway sessions.

### Review a PNG

Use **File → Open Project or PNG…** (⌘O) to watch a single PNG in Focus. Faber previews the file locally. A matching daemon stores versions and shares that file’s review with local clients of the same profile. Click the image to pin a note. Press ⌘Return to save it against the version you were viewing. **Show Latest** catches up after an edit. Use **Remove Access** to end the grant.

Agents can discover the contract offline with `faber review describe --json`. The [PNG walkthrough](examples/review-png.md) covers the command line, MCP, and the difference between reported delivery and a file Faber has actually observed. No project or VM is needed.

### Icon Smith (`FaberCore`, `FaberApp/IconStudio`, `faber`)
Authors a single layered icon source document (native Apple `.icon` bundle + `faber.json`) and compiles pixel-accurate, HIG-compliant icons for every major platform:
- **Apple:** macOS 26/27 `.icon` (Liquid Glass) → `Assets.car` via `xcrun actool`, iOS/iPadOS/watchOS `.appiconset`, `MenuBarIcon.imageset` (`@1x/@2x/@3x` + 18pt PDF), and `.icns` (via `iconutil`)
- **Android:** Adaptive Icons (`mipmap-*/`, foreground/background/monochrome)
- **Windows:** Multi-resolution `.ico` and MSIX / Fluent 2 assets
- **Linux:** Freedesktop `hicolor` PNG ladder + scalable SVG
- **HarmonyOS NEXT:** Layered foreground/background resources
- **Web / PWA:** `favicon.ico`, `apple-touch-icon.png`, and `manifest.webmanifest`

### Living Spec Registry & 21-Scar Conformance Gate (`FaberSpecRegistry`, `FaberConformance`, `conformance/`)
Enforces native platform fidelity across 7 target OS families (macOS, iOS/iPadOS, Android, Windows 11, Linux GTK4/Libadwaita, HarmonyOS NEXT, and Modern Web):
- **21-Scar Conformance Gate (`conformance/gate.py`):** Hybrid `tree-sitter` AST + structural analyzer catching cross-platform anti-patterns, Apple HIG violations, hardcoded colors/radii, and regressions via ratchet baselines
- **Structured-SDK Spec Harvester (`conformance/harvest.py`):** Read-only drift detector comparing `.swiftinterface`, `.gir`, Maven metadata, and MDN BCD against `stacks/*/pins.lock.json` without ever auto-mutating lockfiles

### CLI-First Multi-OS Live Verifier & Operate Workbench (`FaberRuntime`, `FaberDaemonCore`, `FaberCLI`, `tools/`)
Runs, captures, inspects, diffs, and grades real native apps across local and remote OS targets:
- **Live Adapters & Guest Agents:** macOS (`Virtualization.framework` + `tools/faber-macos-guest`), iOS Simulator (`simctl`), Android Emulator (`adb`), Linux desktops (Lima / QEMU + HVF / Wayland), Windows 11 (`tools/faber-win-agent`, `tools/faber-win-agent-ps`), HarmonyOS (`tools/faber-oh-capture`), and Web (`playwright` / headless)
- **CLI-First Workflows:** `faber target`, `faber app`, `faber inspect`, `faber act`, `faber matrix`, `faber hig`, `faber pins`, `faber gate`, `faber audit`, `faber diff`, `faber baseline`, `faber contact-sheet`, `faber spec`, and `faber mcp`

---

## Package Targets

| Target | Role |
| --- | --- |
| `FaberSpecRegistry` | Canonical platform specs, stack lock pins (`stacks/`), and SDK freshness auditor |
| `FaberProtocol` | Wire protocol types, manifest/route schemas, and JSON-RPC contracts |
| `FaberConformance` | Swift bridge to `conformance/` 21-scar gate, provenance ledger, and grading reports |
| `FaberRuntime` | Live OS adapters, capture drivers, perceptual diff engine, and remote runner registry |
| `FaberDaemonCore` | Persistent `faberd` session ledger, media hub, checkpointing, and RPC services |
| `FaberDaemon` | `faberd` background daemon executable |
| `FaberCore` | Icon document model, layer normalizer, compositor, and 6-platform icon compilers |
| `FaberCLI` | Headless `faber` CLI & MCP server for agents, Makefiles, and CI/CD pipelines |
| `FaberApp` | Pure SwiftUI macOS 26/27 Studio (`@main struct FaberApp: App`, Decision `#210`) |

---

## Build from source

All builds require a recent stable Rust toolchain with Cargo on the build machine. The [Rust workspace](docs/RUST-CORE.md) links statically into the Swift host. The [model verification workflow](verification/README.md) runs separately. Users need neither toolchain.

```bash
# Exercise SwiftPM plugin and packaged builds with the same Rust core
swift test
bash scripts/with-rust.sh test
bash scripts/check-review-core.sh

# Run Python conformance & capture driver test suite
pytest conformance/tests -q

# Build & install local ~/Applications/Faber.app + ~/.local/bin/faber
./scripts/build-app.sh

# Inspect CLI commands & live runners
faber --help
faber live runners --json
```

---

## Architecture & Packaging

- [Capture the macOS export sheet from a manifest](examples/export-sheet.md)
- [Review one live page side by side in three browsers and pin evidence](examples/web-parity.md)
- [Compare two local builds in Safari, Chrome and Firefox](examples/web-matrix.md)
- The cask stays on the last pinned release until the final public DMG matches the local copy. After publication, run `scripts/pin-cask.sh /absolute/path/to/Faber-<version>-arm64.dmg` with the release filename.

- [Guest capacity, checkpoints and memory pressure](docs/RESOURCE-GOVERNOR.md)
- [Runtime doctor and verified fallbacks](docs/RUNTIME-DOCTOR.md)
- [Project eras and reproducible guideline releases](docs/GUIDELINES-LOCK.md)
- Architecture overview: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- Entitlements & distribution templates: `packaging/FaberDirect.entitlements`, `packaging/faber.rb`, `packaging/review.faber.daemon.plist`, `packaging/review.faber.radar.plist`, `packaging/review.faber.harvest.plist`
- CI & monthly spec drift workflows: `.github/workflows/ci.yml`, `.github/workflows/spec-harvest.yml`
