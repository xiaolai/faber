# Android Stack Cartridge (`stacks/android`)

## 1. Platform Baseline & Design System
- **SDK Baseline:** Android 16 (API 36) / Jetpack Compose BOM `2025.10.00` / Material 3 Expressive (`1.4.0`) / Jetpack WindowManager (`1.4.0`) / Kotlin `2.1`
- **Token File:** `Generated/DSTokens.kt`
- **Supported Archetypes:** `studio.three-pane`, `list-detail`, `settings.grouped`
- **Unsupported Archetypes:** `utility.menu-bar` (returns explicit `UNSUPPORTED`)

## 2. Adaptive Layout, Foldables & Distinct Display IDs (`XPL-001` / `XPL-002`)
- **WindowSizeClass & Navigation Suite:** Uses `NavigationSuiteScaffold` transitioning automatically between Bottom Navigation Bar (`cover`, `phone-portrait`), Navigation Rail (`phone-landscape`, `duo-foldable`, `unfolded-tablet`), and Permanent Navigation Drawer (`desktop`).
- **Distinct Cover vs. Inner Display IDs:** Foldable AVDs and physical foldables expose separate logical display IDs for the folded cover screen (`360×780`) and unfolded inner display (`840×1100`). `capture.py` queries `adb shell dumpsys SurfaceFlinger --display-id` / `dumpsys display` and passes explicit `-d <display_id>` to `adb exec-out screencap -p -d <display_id>`.
- **FoldingFeature Posture Console:** Drives hinge angle and fold state via `adb emu sensor set hinge-angle <deg>` and `adb shell cmd device_state state <state>` (`CLOSED` = `0°` cover, `HALF_OPENED` = `110°` tabletop horizontal hinge, `FLAT` = `180°` unfolded).
- **Safe-Area & IME Insets (`XPL-002`):** Root scaffolds and bottom composers MUST apply `WindowInsets.safeDrawing`, `navigationBarsPadding()`, and `imePadding()` so system bars and CJK IME keyboards never occlude controls.

## 3. Capture Harness (`stacks/android/capture.py`)
- **Transport:** `adb` + ARM64 Foldable AVD (or attached physical device via `--serial`).
- **Honest `SKIPPED` Policy:** When `adb` is missing, no AVD/device is booted/attached, or `ANDROID_HOME`/`ANDROID_SDK_ROOT` is unset, `capture.py` emits `"verdict": "SKIPPED"` with `"status": "UNSUPPORTED_ENV"` and explicit `missing` list.

## 4. Compile Probe (`stacks/android/probes/`)
- `ComposeM3EProbe.kt` verifies Material 3 Expressive Compose primitives, `FoldingFeature` hinge-aware layout splitting, `navigationBarsPadding()`, and `imePadding()`.
