# Native Linux desktop checks

Use a disposable profile on an idle Mac with Lima, QEMU with HVF and network access to Ubuntu archives. Keep the active workstation out of interactive testing. The managed template disables host mounts and SSH agent forwarding. The guest runs the client's build, so use a trusted project.

1. Select the real GNOME and KDE native clients. For historical Mochie tests use the clients repository at `4041c9f87fa2e59b18cc6ff4da392f03e520a5dc`, including `core`, `linux/gnome` and `linux/kde`. The newer unified WebKitGTK client uses a different build recipe. Its placeholder web distribution cannot establish desktop coverage.
2. Declare two Linux targets in `faber.yaml`. Each requires the matching desktop, toolkit, binary, exactly its own client source directory and `core`, and an on-target make command. Use a development build for demo routes. Declare a shared route with a `demo:populated` opener for both targets and a second shared route such as `demo:prefs`.
3. Select the project in Faber Review (the Faber Dev build during development). Provision each target in Focus. Dev instances are `dev-faber-linux-gnome` and `dev-faber-linux-kde`. The corresponding release names omit the prefix. Each VM uses a separate systemd user service for the client and desktop shell. No Xcode project or launchd agent is generated for either Linux client.
4. Confirm that GNOME Shell owns its bus name and inner compositor socket. For KDE check KWin's bus name and socket, and the separate Plasma Shell process. The GTK or Kirigami client must belong to the declared project and own a visible, showing AT-SPI window on the inner Wayland display. In either guest, inspect `systemctl --user status faber-shell.service` and `journalctl --user -u faber-shell.service` for diagnosis.
5. Confirm the output visually in Focus and Compare. The outer Sway monitor carries pixels and pointer input. A Sway-only process, provision receipt, named slot or screenshot cannot certify a native shell. The template uses nested shells on a virtual monitor. It does not start GDM or SDDM login sessions.
6. Change each route and appearance, inspect a fresh frame and accessible nodes, trigger input and observe its effect, audit and check actual findings, then create a pin and replay it. Stop and restart each client. Confirm a new observation and rejection of stale input. Record separate evidence for each desktop and report missing evidence as a failure.


## Console and external targets

For each local desktop, check that Lima reports QEMU and verify the running
HVF process and its private built-in VNC display. Open the live console,
click and type in a guest window, then use **Open in Screen Sharing** and
verify the same window changes there. Disconnect before starting an annotation.
A legacy VZ guest with a working shell does not satisfy this check. Preserve
its disk separately.

Test an explicitly configured, user-owned remote Linux runner separately.
Confirm that the live stream advances after a change made inside the guest,
without input from Faber Review. Verify the registered host and instance
before and after disconnecting. Do not count this as local HVF coverage.
