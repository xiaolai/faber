# Compare the single-issue Review model with the Rust implementation

Run on a verification machine with Python 3.9+, the checked Rattle executable and
the Rust CLI. The product does not invoke this runner. From the repository root,
set `MODEL` to the executable built from the matching checkout, then run

```sh
cargo build --release --locked --offline --manifest-path core/Cargo.toml
python3 -m unittest discover -s verification/differential
python3 verification/differential/check.py --model "$MODEL" \
  --rust core/target/release/faber-review-core --depth 8 \
  --counterexamples verification/differential/failures
```

Each process consumes whitespace-separated unsigned integers. A row contains
`owner generation expiry_ms op now_ms agent expected_generation digest_matches`.
Operations 1 through 6 are claim, renew, release, deliver, observe and reply.
Owner zero denotes a vacant lease. The runner compares every value in
`accepted owner generation expiry_ms observed`, including the state after rejection.

The runner first replays manually specified examples in `regressions.json`,
so identical mistakes in both implementations can still fail these cases.
It probes unsigned integer boundaries and then searches breadth first from
a vacant issue. Each reached state is expanded once up to the depth bound
(default 4, maximum 8). Both agents, adjacent generations and clock readings
0, 89999, 90000 and 90001 ms are explored. Clocks may go backwards in these
synthetic inputs. This samples the transition relation and does not establish
Rust equivalence, file integrity, concurrency guarantees or end-to-end behavior.
The trace digest covers the ordered inputs and expected outputs, not executable
identity. Record executable hashes separately for build provenance.

A transition mismatch exits nonzero and writes a unique JSON file containing
the shortest discovered prefix to that state, failing input and both results.
The generated expected result is provisional. Check the specification before
accepting it, since either implementation might be wrong. For replay, set
`CASE` to the saved file and run

```sh
python3 verification/differential/check.py --model "$MODEL" \
  --rust core/target/release/faber-review-core --replay "$CASE"
```

Replay checks the saved expectations and skips fresh exploration. Promote the
reviewed trace into `regressions.json` and add a Rust-only regression test in
the crate. Executable errors, malformed output and missing rows fail the run
without classifying a process failure as a semantic counterexample.
