# Inspect the macOS export sheet

Install the direct Faber build at `/Applications/Faber.app` **inside** the local macOS Tart guest. Install the matching v3 guest helper with Accessibility and Screen Recording access. Start with an unlocked guest and no running Faber instance. Use the direct build of faberd on the controller.

```sh
export FABER_CONTROL_MODE=daemon
faber target up --manifest examples/export-sheet.yaml --id export --json
faber design open --project export-pilot --target export --operation-id open-1 --owner demo --writer demo --json
```

Use the returned session, epoch, lease generation and revision for the capture. For a first session with epoch 1, lease generation 1 and revision 0, set `SESSION` to the design session ID and run

```sh
faber design capture --project export-pilot --operation-id frame-1 --session "$SESSION" --writer demo --epoch 1 --lease-generation 1 --base-revision 0 --json
faber target down --id export --json
```

Omitting the digest requests a fresh observation. A supplied digest must match a current or previously authorized frame for this session. The daemon checks the process, binary, foreground sheet, route, subtitle and six toggle values. The resulting frame is evidence, not a formal comparison. Use fresh operation IDs for subsequent sessions.

The [manifest](export-sheet.yaml) opens a partial selection. Remove the selection option and value to select all six platforms or use `none` to clear them. Change the manifest only between sessions. The scene never opens a host window. Test the standalone helper's argument handling without a VM with `scripts/test-guest-launch.sh`.
