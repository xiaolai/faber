# Compare Mochie’s Linux clients

Run the Direct build on a Mac with Lima. Use `faber-dev` throughout for Faber Dev. The development profile prefixes the guest names with `dev-` automatically and uses a separate daemon.

## Prepare the project

Work from the clients directory containing `core/`, `linux/gnome/` and `linux/kde/`. On a new project, run `faber init --dir . --json` to generate the manifest. Preserve an existing manifest and its route bindings. Run `faber spec lock --project . --json` once if there is no spec lock.

Both targets use `platform: linux`. The managed preview currently supports the Mochie build layout below. Ordinary Linux targets keep their existing behavior.

| Target ID | Desktop | Toolkit | Guest build command | Executable |
| --- | --- | --- | --- | --- |
| linux-gnome | gnome | gtk4 | `make -C linux/gnome build` | `linux/gnome/build/mochie-gnome` |
| linux-kde | kde | kirigami | `make -C linux/kde build` | `linux/kde/build/mochie-kde` |

Run setup for each guest. The same command upgrades an older managed Sway guest in place. Stop any active preview first. Setup preserves the guest disk and cached builds, and refuses an unrelated or host-mounted guest. Start both targets for a comparison. The first boot installs packages and compiles the clients, so allow time for downloads.

```sh
faber vm setup linux --name faber-linux-gnome --json
faber vm setup linux --name faber-linux-kde --json
faber target up --id linux-gnome --manifest faber.yaml --json
faber target up --id linux-kde --manifest faber.yaml --json
faber target list --json
```

## Review the same state

Open the project in **Compare → Devices**, choose the desktop class and click **GNOME + KDE**. This selects **Visible peers**. Choose a route, theme and size, then click **Apply Scenario**. A pin belongs to the client on which it was placed. Replay its command with that project’s session running. **Review → Run Matrix** captures the configured cases for running targets.

```sh
for target in linux-gnome linux-kde; do
  faber target set --id "$target" --route prefs --theme dark --width 960 --height 680 --json
  faber inspect --target "$target" --json
done
faber matrix --manifest faber.yaml --targets linux-gnome,linux-kde --json
faber audit --live --target linux-kde --json
```

The paired matrix covers `populated`, `empty`, `error`, `offline`, `prefs` and `narrow`. Each route opens the corresponding `demo:<scene>` in both clients. A source change rebuilds and relaunches the affected client in its guest. Shared core edits affect both. Unsaved in-process state may reset.

Each new guest runs a native Wayland compositor. GNOME Shell owns the GTK window through Mutter, and KWin manages the Kirigami window alongside Plasma Shell. Sway supplies a 1440×900 off-screen monitor for both desktops. The requested width and height are client launch arguments. Screenshots include the desktop panels, decorations and surrounding workspace. These nested sessions exercise desktop integration without testing a physical display, login manager or hardware acceleration.

In the inspection JSON, look for `nativeDesktop: true` with `observedDesktop: "gnome-shell"` or `"plasma"`. Faber checks the shell’s D-Bus identity and Wayland socket owner, the client process and loaded toolkit, and a visible AT-SPI window. It refuses a missing or mismatched native session. A legacy guest with `observedDesktop: "sway"` and `nativeDesktop: false` still supports window-only preview until setup upgrades it. For startup failures, inspect `journalctl --user -u faber-shell.service` inside the affected guest.

Agents can use `faber_target` with `op: up`, `id` and `manifest`, followed by `op: set` with `route`, `theme`, `width` and `height`. Use `faber_inspect`, `faber_matrix`, `faber_audit` and `faber_pins` for evidence and feedback.

Stop the two sessions when finished.

```sh
faber target down --id linux-kde --json
faber target down --id linux-gnome --json
```
