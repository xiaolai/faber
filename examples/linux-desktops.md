# Compare Mochie’s Linux clients

Run the Direct build on a Mac with Lima. Use `faber-dev` throughout for Faber Dev. The development profile prefixes the guest names with `dev-` automatically and uses a separate daemon. The App Store build cannot start these guests.

## Prepare the project

Work from the clients directory containing `core/`, `linux/gnome/` and `linux/kde/`. On a new project, run `faber init --dir . --json` to generate the manifest. Preserve an existing manifest and its route bindings. Run `faber spec lock --project . --json` once if there is no spec lock.

Both targets use `platform: linux`. The managed preview currently supports the Mochie build layout below. Ordinary Linux targets keep their existing behavior.

| Target ID | Desktop | Toolkit | Guest build command | Executable |
| --- | --- | --- | --- | --- |
| linux-gnome | gnome | gtk4 | `make -C linux/gnome build` | `linux/gnome/build/mochie-gnome` |
| linux-kde | kde | kirigami | `make -C linux/kde build` | `linux/kde/build/mochie-kde` |

Provision each guest once. Start both targets for a comparison. The first boot installs packages and compiles the clients, so allow time for downloads.

```sh
faber target provision linux --name faber-linux-gnome --json
faber target provision linux --name faber-linux-kde --json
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

The guest runs the actual GTK or Kirigami app under headless Sway. An observed frame with `nativeDesktop: false` provides evidence about the app window. GNOME Shell and Plasma integration require separate desktop sessions. Check any layout findings against the captured frame and accessibility tree.

Agents can use `faber_target` with `op: up`, `id` and `manifest`, followed by `op: set` with `route`, `theme`, `width` and `height`. Use `faber_inspect`, `faber_matrix`, `faber_audit` and `faber_pins` for evidence and feedback.

Stop the two sessions when finished.

```sh
faber target down --id linux-kde --json
faber target down --id linux-gnome --json
```
