# Linux GTK4 / Libadwaita Stack Cartridge (`stacks/linux`)

## 1. Platform Baseline & Design System
- **SDK Baseline:** GTK `4.16` / Libadwaita `1.6` / `gtk4-rs 0.9` / `libadwaita-rs 0.7` / `rustc 1.85`
- **Design System:** GNOME HIG + Libadwaita adaptive navigation (`AdwNavigationSplitView`, `AdwOverlaySplitView`, `AdwHeaderBar`, `AdwPreferencesGroup`)
- **Token File:** `Generated/ds_tokens.rs`
- **Supported Archetypes:** `studio.three-pane`, `list-detail`, `settings.grouped`
- **Unsupported Archetypes:** `utility.menu-bar` (returns explicit `UNSUPPORTED`)

## 2. Headless Wayland & CJK Typography (`XPL-001`)
- **Execution Environment:** On macOS ARM64 hosts, builds and captures run inside a **Lima ARM64** Linux VM (`limactl`). On native Linux hosts, captures run directly under headless Wayland (`WLR_BACKENDS=headless`).
- **Headless Wayland Compositor:** Uses `cage` or `labwc` (`WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1`) with `grim` capturing full-window PNGs at exact `adaptive-layout-fixtures.json` dimensions (`840×1100`, `1440×900`).
- **CJK Font Contract:** Requires `Noto Sans CJK SC` installed in Fontconfig (`fc-list : family | grep -i "Noto Sans CJK SC"`) so Chinese/CJK glyphs never fall back to tofu boxes during contrast and truncation grading.
- **No Stray Separators (`TOK-003`):** Use Libadwaita surface elevation and `AdwPreferencesGroup` spacing instead of raw `GtkSeparator` hairlines.

## 3. Capture Harness (`stacks/linux/capture.py`)
- **Honest `SKIPPED` Policy:** When neither a native Wayland capture stack (`cage`/`labwc` + `grim` + `Noto Sans CJK SC`) nor a running Lima ARM64 instance (`limactl`) is present, `capture.py` returns `"verdict": "SKIPPED"` with `"status": "UNSUPPORTED_ENV"`.

## 4. Compile Probe (`stacks/linux/probes/`)
- `gtk4_adw_probe.rs` verifies `gtk4` + `libadwaita` (`adw::Application`, `adw::NavigationSplitView`, `adw::HeaderBar`, `gtk::CssProvider`) compiles cleanly against the pinned Rust crate versions.
