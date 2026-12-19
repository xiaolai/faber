# Resource governor decisions

Use the [pinned proof host setup](../rattle/README.md) and run from the repository root.

```sh
out=$(mktemp -d)
bash verification/resources/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --release --frozen -p faber-resources
python3 verification/resources/check.py --model "$out/model" --rust core/target/release/faber-resources
```

The admission contract covers critical pressure, a heavy guest at the slot limit, RAM accounting, missing disk measurements and insufficient space. The Rattle model compares a request with the remaining budget. Rust adds bytes with saturation, matching Swift. At the maximal unsigned ceiling this convention admits a saturated sum. Real host ceilings stay below that sentinel. Swift supplies the already calculated disk requirement.

Eviction requires elevated pressure, background status and an active or paused non-web guest. Warning pressure prefers the oldest last-use token. Critical pressure first considers lower priority. Priorities enter the interface as unsigned ranks in signed priority order. Swift holds the inventory lock, probes disk space, applies guest-specific checks and revalidates tokens before acting. Contracts cover individual pure decisions. They do not establish correctness of the inventory, clock, guest lifecycle, locking or effects.

For a negative control in a temporary copy change `a >= s` to `a > s`. The admission contract failed theorem checking at the equality boundary on the pinned toolchain.

The additional lease contracts cover restart probes, durable cancellation, verified release, host retention for queued or active peers, and FIFO promotion fences. The comparison exercises all combinations of the finite lease inputs. Rust drives SQLite commits and reports occupancy per lease. The host still probes processes, supplies freshness facts and invokes hypervisors. For a refund negative control, invert the unverified path from 0 to 1 in a temporary copy.

The checkpoint contract covers snapshot, restore, suspend and resume, including every effect outcome. In particular, a failed resume invokes ledger, lease and RAM compensation in order. Unverified resume skips all refunds. The differential checks every operation, initial status, effect and outcome against independent sequences.

The final occupancy result encodes active (1), charged (2), and foreground (4). Queued leases hold only a place in the queue and suspended leases retain their storage reservation. Unknown state codes conservatively retain all three flags.

The 37-field reservation rows append phase, durable coordinator presence,
temporary status, and error tag. For a stop receipt the last two values encode
stopped and successful. The tenth output selects retention, confirmation,
release or recovery. The extra 224 cases cover each phase, both flags and all
14 tags. The host maps backend errors into tags and executes the selected effect.
A failed confirmation after a successful launch always requires a probe.
Run `bash verification/resources/negative.sh "$RATTLE_SOURCE"` to check that
the proof rejects a refund at that point. The proof covers the effect selection.
It relies on the adapter correctly distinguishing refusals from uncertain
launch outcomes and on a later recovery probe when persistence fails.

## Lease and guest transitions

The model has 68 functions with 459 postconditions. For 37-field inputs
the final JSON element is an array of 48 lease and guest decisions.
The checker projects the independent lease flags onto each function's
truth table and compares all 168,602 rows with the model and Python
reference. Coverage includes ownership and boot generation, queue
promotion, checkpoint validation, process observations and mobile
canary readiness. The Rust tests separately cover contradictory probe
evidence. SQLite change counts and OS probe results are host facts.
A successful proof does not verify a running guest or SQLite transaction.
