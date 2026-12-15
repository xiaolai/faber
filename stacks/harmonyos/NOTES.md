# HarmonyOS NEXT ArkUI Stack Cartridge (`stacks/harmonyos`)

## 1. Platform Baseline & Design System
- **SDK Baseline:** HarmonyOS NEXT SDK `API 12+` / `ArkTS 5.0` / `hvigorw` / `hdc`
- **Design System:** HarmonyOS Design System (`$r('sys.color.*')`, `$r('sys.float.*')`, `Navigation` / `SideBarContainer`, `GridRow` breakpoints `sm`/`md`/`lg`/`xl`)
- **Token File:** `Generated/DSTokens.ets`
- **Supported Archetypes:** `studio.three-pane`, `list-detail`, `settings.grouped`
- **Unsupported Archetypes:** `utility.menu-bar` (returns explicit `UNSUPPORTED`)

## 2. Responsive Breakpoints, Foldables & Safe Area (`XPL-001` / `XPL-002`)
- **Multi-Device Breakpoints:** Maps `adaptive-layout-fixtures.json` onto HarmonyOS `sm` (`cover`, `phone-portrait`), `md` (`phone-landscape`, `duo-foldable`), `lg` (`unfolded-tablet`, `tabletop-hinge`), and `xl` (`desktop` / 2-in-1).
- **Foldable Crease Avoidance:** Uses `FolderStack` / `display.getCurrentFoldCreaseRegion()` on `tabletop-hinge` (`HALF_OPENED` horizontal fold) so top stage and bottom controls never overlap the hinge crease.
- **Safe-Area Enforcement (`XPL-002`):** Root containers apply `.expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])` while interactive bottom docks respect system navigation bar and keyboard insets.
- **System Resources:** Prefer `$r('sys.color.ohos_id_color_background')` and `Generated/DSTokens.ets` — zero raw hex colors (`TOK-002`).

## 3. Capture Harness (`stacks/harmonyos/capture.py`)
- **Transport:** `hdc` (`hdc list targets`, `hdc install`, `hdc shell aa start`, `hdc shell snapshot_display -f /data/local/tmp/<cell>.jpeg`, `hdc file recv`) against a connected physical HarmonyOS NEXT device or qualified DevEco emulator.
- **Honest `SKIPPED (UNSUPPORTED_ENV)` Policy:** Whenever `hdc`, `hvigorw`, `DEVECO_SDK_HOME`/`OHOS_SDK_HOME`, or a connected target is absent, `capture.py` emits `"verdict": "SKIPPED"` with `"status": "UNSUPPORTED_ENV"`.

## 4. Compile Probe (`stacks/harmonyos/probes/`)
- `ArkUIProbe.ets` verifies ArkUI API 12+ `Navigation`, `SideBarContainer`, `$r('sys.*')` system resources, and `.expandSafeArea(...)`.
