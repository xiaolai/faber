# Review lease reference model

This directory belongs only to verification. The reference executable has no
place in a product build or distribution. The product never loads it.

Use an isolated x86-64 Linux machine with a local checkout of
[Anthropic Rattle](https://github.com/anthropics/rattle/tree/3237c1496bb7566637d2bacf51c67d8c984d4e56)
at that revision and the upstream build prerequisites installed. We used
Bazel 9.3.1. From the Faber repository root, set `RATTLE_SOURCE` to the
checkout's `rattle` subdirectory containing `MODULE.bazel`. The script creates
and removes a temporary Bazel package there. Use a dedicated output path.

```sh
out=$(mktemp -d)
bash verification/rattle/prove.sh "$RATTLE_SOURCE" "$out/review"
printf '%s\n' '0 0 0 1 1 2 0 0' '2 1 90001 4 90001 2 1 0' | "$out/review"
# 1 2 1 90001 0
# 0 2 1 90001 0
```

Each input line has eight unsigned decimal 64-bit integers separated by spaces.
Supply valid input only. Parsing is outside the total functions.

```text
owner generation expiry_ms operation now_ms agent expected_generation digest_matches
accepted next_owner next_generation next_expiry_ms observed
```

Zero denotes no owner. Operations 1 through 6 mean claim, renew, release,
deliver, observe and reply respectively. Only observation tests digest equality,
represented by a precomputed 0 or 1. The caller is responsible for authenticating
the observer and comparing the actual content. Each input supplies a complete
starting state. Rejected actions preserve that state, including expired metadata.

## Assurance and reproduction

The checked Bazel build discharges the AnTT contracts in `src/main.rt` using
the upstream automatic tactic selected by `proofs/Lib.antt`. The 9 total
functions carry 34 postconditions. They cover the exclusive lease deadline,
generation and owner checks, the claim and renewal arithmetic bounds, release,
retention of lease data on delivery, and the distinction between delivery and
observation. The comparison uses the supplied clock. It cannot establish clock
monotonicity, database serialization, idempotency or process recovery.

The checked functions are composed by a small input/output driver. No theorem
covers that composition, Rust equivalence or the real daemon. Differential
tests exercise those model and Rust outputs separately from the proof.
Rattle and AnTT are research previews with known soundness limitations.

On 2026-12-19 the pinned toolchain verified the model and the executable passed
a depth-8 differential run. For a negative control, copy this directory to a
temporary location and change `generation == expected` in `held` to
`generation != expected`. Run the copy of `prove.sh` with a fresh output
path. The tested mutation failed during theorem checking with unsolved
goals for `held`. The guard against proof escapes in the script is a basic
source check. Review changes to the contracts, tactic and Bazel rule together.
