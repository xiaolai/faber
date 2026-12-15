# Windows 11 WinUI 3 Stack Cartridge (`stacks/windows`)

## 1. Platform Baseline & Design System
- **SDK Baseline:** Windows 11 (`10.0.22621`) / Windows App SDK `1.7.0` / WinUI 3 / `.NET 9.0`
- **Design System:** Fluent Design 2 (`MicaBackdrop`, `TitleBar`, `NavigationView`, `CommandBar`, `ThemeResource` / `DSResources.xaml`)
- **Token File:** `Generated/DSResources.xaml`
- **Supported Archetypes:** `studio.three-pane`, `list-detail`, `settings.grouped`
- **Unsupported Archetypes:** `utility.menu-bar` (returns explicit `UNSUPPORTED`)

## 2. Accessibility, Automation & WGC Capture (`XPL-001` / `TOK-004`)
- **UI Automation (FlaUI / UIA3):** Every interactive icon button must declare `AutomationProperties.Name` (`TOK-004`). FlaUI/UIA3 drives navigation across top-level tabs/panes, opens interactive popovers/inspectors, and dumps exact bounding rectangles (`midY <= 1pt` alignment check).
- **Windows.Graphics.Capture (WGC):** Captures real DWM-composited WinUI 3 frames including `MicaBackdrop` and native `TitleBar` at canonical `adaptive-layout-fixtures.json` viewports (`840×1100`, `1440×900`).
- **Unplated MSIX Icons:** App package manifest validates both plated and `targetsize-*-altform-unplated` assets.

## 3. Capture Harness (`stacks/windows/capture.py`)
- **Honest `SKIPPED (UNSUPPORTED_ENV)` Policy:** WinUI 3 cannot build or execute on macOS or Linux. On non-Windows hosts (or Windows hosts missing `dotnet`/`msbuild`/FlaUI/WGC), `capture.py` immediately emits `"verdict": "SKIPPED"` with `"status": "UNSUPPORTED_ENV"` and never fakes a `PASS`.

## 4. Compile Probe (`stacks/windows/probes/`)
- `WinUI3Probe.xaml` verifies Fluent Design 2 `NavigationView`, `TitleBar`, `ThemeResource` token bindings, and `AutomationProperties.Name` semantics.
