# Review decision verification

The [Rust library and CLI](../core/review/README.md) evaluate a single issue's lease and observation decisions. The shipping Swift daemon still owns the live review ledger. It does not load the pilot library. The Rust crate has no external dependencies, generated proof files, build scripts or calls into the verification tools. Product builds, signing and packaging work without this directory.

## Product checks

Run `bash scripts/check-review-core.sh` from the repository root. The CI job checks out just the core, the script and one example. It builds a fresh scratch copy of the core with an empty Cargo home, an offline dependency resolver and a restricted tool path. It tests, builds in release mode, packages the crate and lets Cargo rebuild the archive. The release CLI then replays [the compatibility trace](../examples/review-lease-trace.json).

Run `swift test --filter sharedReviewLeaseTrace` on macOS to run the same trace through the Swift engine using a temporary SQLite ledger and a PNG. Each row contains the operation number, clock in milliseconds, agent, expected generation and digest match flag, followed by the five expected response fields documented for the CLI. The trace starts without a holder. It covers the last valid millisecond, expiration, takeover by the same agent, stale writes, a new owner and an observation gap.

## Verification server

On an isolated Linux verification host, prepare the [pinned Rattle checkout](rattle/README.md). From the repository root run

```sh
python3 verification/run.py --upstream "$RATTLE_SOURCE" > review-report.json
python3 verification/run.py --check-inputs review-report.json
```

The first command checks the model contracts, builds both executables, tests the Rust code and differential runner, and runs [bounded comparison](differential/README.md). It emits JSON on success. Store the report outside the source directories. Preserve any counterexample emitted in the working directory, review its expected behavior and turn it into a regression case before fixing the implementation. Rerun after editing either implementation, the runner, contracts or toolchain.

The second command checks input freshness only. It compares file hashes in core and verification, excluding Markdown, target and Python caches. It does not authenticate a report. Keep the original report in a trusted build archive. The proof job is independent of the product pipeline.

## Interpretation

The model's contracts apply to its pure functions. The bounded search checks the Rust CLI against the executable model on sampled inputs. Neither result proves equivalence to Rust. The Rust receipt replay helper has separate unit tests. The host supplies time, stable agent IDs, file digest comparisons and serialized access. The model does not prove the correctness of those inputs, concurrent SQLite transactions, crash recovery, PNG decoding or transport. The research toolchain itself may contain errors.
