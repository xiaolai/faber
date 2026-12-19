# Design leases, pin verification and provisioning

The Rust decisions use snapshot facts provided by the host. The Swift ledger supplies decoded host inputs and error messages. Rust evaluates lease, dispatch, capture and query policies and executes database services.
The pin adapter matches stable native identities, checks for a new snapshot,
runs measurements only when eligible and records the resulting evidence.

The CLI accepts `--json` and fifteen binary flags per row in this order.

```text
closed expired frozen allow_frozen same_writer same_epoch_and_generation
unique_match visible enabled gradable has_rules same_route same_frame
any_measured_rule_failed all_rules_positively_satisfied
```

Send all fifteen flags on a single line. Each JSON array contains twenty-three integers followed by a nested provisioning and observation array.

| Index | Decision | Values |
| --- | --- | --- |
| 0 | Write authorization | 0 granted, 1 closed or expired, 2 frozen, 3 wrong writer, 4 stale |
| 1 | Receipt replay | 0 current, 1 closed, 2 frozen, 3 expired, 4 active with newer lease |
| 2 | Pin measurement eligibility | 0 skip, 1 measure |
| 3 | Pin verdict | 0 needs review, 1 still failing, 2 cleared |
| 4 | Matrix cell | 0 incomparable, 1 pass, 2 fail, 3 observed, 4 skipped |
| 5 | Matrix run | 0 incomparable, 1 pass, 2 fail, 3 observed, 4 incomplete |
| 6–7 | Matrix display and tally | Badge and count outcomes |
| 8–9 | Operation exposure and receipt verification | 1 allowed |
| 10 | Dispatch | 1 describe, 2 disabled, 3 preflight, 4 injected daemon, 5 injected coordinator, 6 daemon, 7 unavailable |
| 11 | Required preflight fields | 0 invalid, 1 open, 2 close, 3 capture |
| 12 | Status query | 0 invalid, 1 job, 2 session, 3 project, 4 missing |
| 13 | Inclusive interval | 1 inside |
| 14 | Frame source | 0 missing, 1 payload, 2 referenced, 3 test reference, 4 synthetic test |
| 15–16 | Evidence eligibility and query scope | 1 allowed |
| 17 | Async session | 0 invalid, 1 create, 2 explicit |
| 18 | Result query | 0 invalid, 1 job, 2 target operation, 3 operation |
| 19 | Executor result | 0 nonterminal, 1 terminal, 2 unknown |
| 20 | Describe | 0 ordinary, 1 profile mismatch, 2 unknown suite, 3 desktop web suite |
| 21 | Dry run rejection | 0 accepted, 1 invalid, 2 unsupported |
| 22 | Provenance | 0 missing, 1 matching session, 2 project only, 3 unrelated |

For exhaustive matrix comparisons, the harness also reads columns 1–6 and 14–15 as skip, missing, capture only, readable baseline, readable candidate, blocked, failed and passed. Columns 7, 3, 8, 14 and 15 supply nonempty, capture only, all observed, any failure and all complete for the run summary.

Expired sessions reject writes even when frozen. Replay reports a frozen
session before expiration. Skipped measurements cannot clear a pin. A known
failure wins over conflicting positive evidence.

The verification host builds the independent model with `prove.sh`. The
178 total functions have 1,570 postconditions. Run `check.py --model
MODEL --rust CLI` to compare all 32,768 Boolean inputs with both executables
and a Python reference. These checks assume valid snapshot facts and do not
establish end-to-end correctness of the host's measurements or transactions.

The last array contains 42 provisioning decisions followed by 40 observation, 42 daemon, and 31 replay and update decisions. The harness reuses
the input columns as independent Boolean facts for each function. The
argument mapping and output order appear in the model entry point and
the Python reference. They cover VM admission, desktop isolation, mobile
tool and device selection, Windows source selection, and guest lifecycle
checks. Each function sees every combination of its own input bits.
These proofs assume accurate host facts. Rust tests cover the string
parsers, arithmetic boundaries and package checks. Swift tests exercise
the host adapters against fixtures and recording executors. Running a
guest and checking its desktop still requires separate integration tests.

Observation decisions cover eligibility, guest ownership, mobile frame
framing and recovery, scene identity, and capture persistence. The Rust
tests separately exercise a split JPEG terminator, stale and oversized
RGBA records, fold rotation, identity cycles and capture planning order.
No live desktop or simulator is contacted by the differential checker.
