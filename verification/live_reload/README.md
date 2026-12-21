# Live Icon Studio Reload & Live Workbench Switching

The [atlas](atlas.html) documents the state machines for:
- `faber_icon_external_event_v1` (64 exhaustive rows)
- `faber_icon_autosave_outcome_v1` (8 exhaustive rows)
- `faber_workbench_switch_v1` (80 exhaustive boundary rows)

All 8 `#[total]` functions and 40 AnTT postconditions were proved with the pinned Rattle toolchain (`3237c1496bb7566637d2bacf51c67d8c984d4e56`, Bazel 9.3.1 server) and verified against the independent Python `oracle.py` before freezing `vectors.json`. A negative control (`incoming_seq <= last_applied_seq` mutated to `<`) was rejected during theorem checking.

```sh
set -eu
out=$(mktemp -d)
bash verification/prove-model.sh verification/live_reload live_reload 8 40 "$RATTLE_SOURCE" "$out/model"
python3 verification/live_reload/oracle.py --binary "$out/model" > "$out/verified.json"
cmp "$out/verified.json" verification/live_reload/vectors.json
python3 verification/live_reload/check.py
```
