# Linux · GNOME 47

This pack targets GTK 4.16 and Libadwaita 1.6. The project era uses the GTK version. The stack lock also pins the Rust bindings and the guest CJK font.

## Build the shell

Start with an AdwApplicationWindow containing an AdwToolbarView and an AdwHeaderBar. Put destinations in a navigation split view and optional tools in an overlay split view. Let each collapse at a content-driven breakpoint. Preserve the desktop's window buttons and keyboard behavior.

Use AdwPreferencesDialog with pages and groups for settings. Existing AdwPreferencesWindow code can keep its groups. Present decisions with AdwAlertDialog. Give one action emphasis, reserve destructive styling for irreversible choices, and pair symbolic buttons with a tooltip and an accessible name.

## Check the implementation

Run `faber audit . --platform linux --static --json` on Rust and GTK CSS. Treat unscoped widget overrides, Latin-only fonts and fixed palette values as regressions. Review GtkTreeView, manual dark-mode settings, manual separators and button minimum heights below the 1.6 theme's 24px default. Document a justified exception beside the affected line.

## Check the running application

Capture settled Wayland frames and AT-SPI geometry in light, dark and high contrast. Faber checks button allocation, a one-pixel tolerance in declared header rows excluding AdwWindowTitle, popover containment and window restoration within two pixels. Missing Noto Sans CJK SC is a guest setup error. Restore the font before recapturing.

Use `--rubric` to review sidebar density, header clutter and foreign controls. Quote the affected region for each observation. These judgments stay advisory even in strict mode.

The [GNOME HIG](https://developer.gnome.org/hig/) and [Libadwaita API](https://gnome.pages.gitlab.gnome.org/libadwaita/doc/1.6/) describe the native components. Faber supplies the numeric tolerances, token policy and guest prerequisites.
