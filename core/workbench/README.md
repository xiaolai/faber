# Compare and posture decisions

Run `cargo run --frozen --manifest-path core/Cargo.toml -p faber-workbench -- --json` with eight
unsigned integers per input line.

```text
count duplicate same_class cross_class platform declared selected current
```

The count is the number of existing columns. The next three fields are 0 or 1.
Platform 1 means Android, 2 means HarmonyOS, 0 covers other platforms.
Declared is the number of postures on the target. The host maps desktop, phone,
tablet, folded, unfolded and half-open to 1 through 6. Current may be 0 for absent.

A duplicate or an unapproved class mismatch yields admission 0. Admission 1
appends a column and 2 opens an overflow window. Scope 0 hides posture controls,
1 enables only the focused control and 2 also enables column controls and
broadcast. Broadcast 0 means no action. Desktop requests retain the existing
posture or use phone if absent. The host looks up the target before invoking
the policy and applies the returned decision.

For example, `3 0 1 0 1 6 1 4` gives `{"admission":2,"scope":2,"broadcast":4}`.

The verification runner appends three binary flags A, B, C to request twelve
additional decisions in the policy array. Frame ordering uses duplicate as held,
platform as minimum generation, declared and selected as the prior generation
and sequence, and current and count as the incoming generation and sequence.
Queue eligibility uses same, cross and count. Pin commit uses duplicate, same,
cross, A and B. Board replacement uses A, B, C and cross. Scenario eligibility
uses duplicate, same, cross, A, B and C. The original eight-column input remains
available with its original output.

The next four policy fields are inspection, target response, matrix mode and
session binding. They use respectively (current, duplicate, same, cross),
(A, B, C, duplicate, declared, count), (A, B, C, platform, cross), and
(duplicate, same, cross, declared, count, A).

The final three fields are synchronization (current, duplicate, same, cross),
lifecycle (current, duplicate, same, cross, A, B) and runtime failure
(A, B, C, duplicate). Each asynchronous transition consumes fresh observations
from the caller and returns one effect. The caller performs the RPC, checks
the current project generation and session identity, then submits the reply.
A stop rejection permits reconciliation only, even during restart.
