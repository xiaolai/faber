# Runtime doctor

Run `faber doctor --platform web --json` to check one runtime. Omit the platform or use `all` to check all seven. A verified report exits 0. Missing evidence, unavailable resources and timeouts exit 3. An incompatible runtime or an explicitly failed operation exits 5. Use `--deep` to repeat a canary even when the fingerprint matches. `--fix` creates the artifact directory and forces a recheck. It never installs software, downloads an image or switches to the host desktop.

Doctor hashes the executable, SDK build, host OS build, guest agent and image before consulting the cache. The daemon and CLI share the SQLite receipt and the matching `runtimeCapabilities` entry in `live-wall-state.json`. A changed or incomplete fingerprint invalidates both views before discovery. Missing or failed checks appear under `quarantined`. Successful checks remain visible under `passed`. Only a complete, matching verification can skip the disposable canary.

Each platform keeps APFS clones in `~/.faber/vms/<platform>/verified-current/`. When an installation changes, the prior set moves to `verified-prev/` before the new canary runs. A failed upgrade leaves that fallback intact. Doctor verifies each clone before publishing the pair. It never silently switches the active installation.

After the first check, the daemon requires evidence for each operation it dispatches. For example, a failed screen capture prevents inspection while leaving a separately verified input path available. Shutdown remains available for recovery. A pending or damaged receipt blocks affected operations. Installations without a doctor history keep the previous preview path. A preview alone cannot establish a verified capability.

## Web

Install Node, Playwright, its matching Chromium revision and axe-core together. Doctor discovers installed modules or takes absolute installation paths from `FABER_NODE_BIN` and `NODE_PATH`. It skips the current project's module directory and temporary npm caches during automatic discovery. It opens a headless, offline browser context, checks a CDP screencast frame and DOM and accessibility nodes, runs axe-core, then closes the browser. The in-memory test transport cannot qualify a browser.

## Native driver contract

Native runtime providers supply this layout under `~/.faber/vms/<platform>/doctor/`. An ordinary VM installation without these inputs remains unverified.

| File | Contents |
| --- | --- |
| `faber-canary` | User-owned executable with no write access for group or others |
| `toolchain` | Runtime executable |
| `sdk-build` | SDK build ID in UTF-8 |
| `agent` | Guest agent binary |
| `image` | Immutable source image for disposable guests |

The provider runs from that directory with a reduced environment. It must launch only isolated guests from those inputs. It must refuse host windows, physical devices and existing interactive sessions. Each invocation has the following form.

```text
./faber-canary <discover|canary|teardown> --platform <platform> --instance <uuid> --disposable --json
```

Discovery is read-only. Canary and teardown share a fresh instance ID. Teardown must be idempotent and run even after a partial boot. Doctor calls it after a nonzero exit, malformed reply or timeout. Discovery and teardown each have 20 seconds. Canary has 180 seconds. Each response must be a single JSON object of at most 16 KiB on stdout. This example shows the discovery response for Linux.

```json
{"platform":"linux","instance":"<echoed uuid>","isolated":true,"passed":["limaJSONInventory"],"failed":[]}
```

Echo the exact platform and UUID. List only operations directly observed in this invocation. An omitted operation is unknown. Use exit 0 for a structured receipt, 3 for unavailable infrastructure and 5 for a known incompatibility.

| Platform | Discover | Canary | Teardown |
| --- | --- | --- | --- |
| macos | tart | clone, boot, screenCaptureKit, axUIElement | verifiedStop |
| ios | runtimeBuildMatch | boot, wdaMJPEG, xcTestTree | verifiedStop |
| windows | qemuHVF | qmpQueryCommands, agentHealth, wgc, uia | verifiedProcessExit |
| linux | limaJSONInventory | grimPNG, atSPI2, notoSansCJKSC | verifiedStop |
| android | avdMatch | emulatorSerial, bootCompleted, scrcpy, uiAutomation, posture | verifiedStop |
| harmony | devEco61, emulatorList, emulatorStart | hdcEmulator, uiTestScreenCap, dumpLayout | verifiedStop |

The Windows canary and teardown replies must include the same numeric QEMU `pid`. Doctor independently requires the process to be gone. Android must return an `emulator-<digits>` serial in the canary reply. Harmony discovery must include a dotted numeric `devEcoVersion` of at least 6.1 and prove support for both headless commands.
