# Guest capacity and checkpoints

Use the direct build and a running `faberd`. To create a separate checkpoint-capable Linux guest, choose the QEMU backend during setup. The default Lima backend remains VZ. Existing VZ guests are never converted.

```sh
faber vm setup linux --checkpointable --name faber-linux-qemu --memory-gib 4 --json
export FABER_CONTROL_MODE=daemon
faber daemon status --json
faber target up --platform linux --device faber-linux-qemu --id desktop --json
faber target snapshot --id desktop --json
faber target restore --id desktop --json
faber target suspend --id desktop --json
faber target list --json
faber target resume --id desktop --json
faber target down --id desktop --json
```

When a target has several sessions, pass the exact session ID from `target list`. A VM checkpoint needs exclusive ownership. A user snapshot and a suspend image occupy separate slots. Restore, suspend and resume invalidate earlier observation references. Inspect again before sending input.

The desktop drivers support suspendable Tart guests, Lima guests with QEMU snapshot support, and managed Windows QEMU guests with a verified monitor and process identity. Unsupported backends fail before changing the VM. The Web snapshot command still returns a page observation.

## Admission

The daemon limits managed RAM to the smaller of 60% of physical memory or physical memory minus 10 GiB. It reserves 2 GiB for itself and shared tools. A VM costs its configured RAM plus 1 GiB. A simulator or emulator costs guest RAM plus 512 MiB. At most two desktop VMs can run concurrently. On a 32 GiB host, two 8 GiB VMs would consume 20 GiB against a 19.2 GiB limit. Two 6 GiB guests fit.

Before provisioning, cloning or starting, Faber checks available capacity for important usage on the destination volume. It protects 16 GiB plus 10 GiB of copy-on-write growth per desktop guest and 4 GiB per simulator or emulator. Unknown capacity and insufficient headroom return exit 3. Daemon status includes the limits, current reservations, memory pressure and last eviction error.

Pausing retains the full reservation. A verified disk suspension releases RAM while preserving disk headroom. Resume reacquires the original charge before dispatch. If the daemon cannot establish whether a resume succeeded, the session stays `unverified` and charged across restarts. Use `target down` to obtain a verified stop.

## Memory pressure

Sessions start in the foreground. Opt an idle guest into eviction with `faber target set --id desktop --background --priority 10 --json`. Use `--foreground` when it becomes interactive again. Activity resets recency. A memory warning requests disk suspension of the least recently used background guest. Critical pressure blocks admissions and requests shutdown of the lowest-priority background guest. Smaller priority numbers go first. A failed save or shutdown never refunds RAM.
