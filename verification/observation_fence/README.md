# Observation Fence Verification Model

Rattle/AnTT formal model of Faber's `(session_epoch, frame_rev, pin_epoch, input_epoch)` staleness fence.

## Encoding
- `op_kind`: `1=ClearVerdict`, `2=InjectInput`, `3=PinTarget`
- `route`: `0=Accepted`, `1=ReLaunchSession`, `2=ReCaptureFrame`, `3=ReObservePin`, `4=ReSyncInput`

## Proven Invariants (`4` `#[total]` functions, `16` `ensures` clauses)
1. **Zero false `cleared` verdicts from stale frames or pins:** `can_clear_verdict` returns `true` only when `live_session == req_session`, `live_frame == req_frame`, and `live_pin == req_pin`.
2. **Zero shifted clicks from stale frames or input epochs:** `can_inject_input` returns `true` only when `live_session == req_session`, `live_frame == req_frame`, and `live_input == req_input`.
3. **Explicit recovery route on every stale rejection:** Every epoch mismatch deterministically returns a non-zero re-launch/re-capture/re-observe/re-sync route (`1..4`).
