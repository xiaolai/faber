# Design leases and pin verification

The Rust decisions use snapshot facts provided by the host. The Swift ledger
owns authentication, project lookup, clock comparisons, SQL and error messages.
The pin adapter matches stable native identities, checks for a new snapshot,
runs measurements only when eligible and records the resulting evidence.

The CLI accepts `--json` and fifteen binary flags per row in this order.

```text
closed expired frozen allow_frozen same_writer same_epoch_and_generation
unique_match visible enabled gradable has_rules same_route same_frame
any_measured_rule_failed all_rules_positively_satisfied
```

Send all fifteen flags on a single line. Each JSON array contains six integers.

| Index | Decision | Values |
| --- | --- | --- |
| 0 | Write authorization | 0 granted, 1 closed or expired, 2 frozen, 3 wrong writer, 4 stale |
| 1 | Receipt replay | 0 current, 1 closed, 2 frozen, 3 expired, 4 active with newer lease |
| 2 | Pin measurement eligibility | 0 skip, 1 measure |
| 3 | Pin verdict | 0 needs review, 1 still failing, 2 cleared |
| 4 | Matrix cell | 0 incomparable, 1 pass, 2 fail, 3 observed, 4 skipped |
| 5 | Matrix run | 0 incomparable, 1 pass, 2 fail, 3 observed, 4 incomplete |

For exhaustive matrix comparisons, the harness also reads columns 1–6 and 14–15 as skip, missing, capture only, readable baseline, readable candidate, blocked, failed and passed. Columns 7, 3, 8, 14 and 15 supply nonempty, capture only, all observed, any failure and all complete for the run summary.

Expired sessions reject writes even when frozen. Replay reports a frozen
session before expiration. Skipped measurements cannot clear a pin. A known
failure wins over conflicting positive evidence.

The verification host builds the independent model with `prove.sh`. The
six total functions have twenty-six postconditions. Run `check.py --model
MODEL --rust CLI` to compare all 32,768 Boolean inputs with both executables
and a Python reference. These checks assume valid snapshot facts and do not
establish end-to-end correctness of the host's measurements or transactions.
