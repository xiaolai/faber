# Faber Review decision core

The library evaluates one authorized issue at a time. The host supplies a trusted clock in milliseconds, maps agent identities to stable positive integers and compares the actual file digest before observation. It owns authorization, input validation, durable operation lookup, file capture and transactional persistence.

When the authorized operation ID already exists, call `Receipt::replay` with the full request fingerprint. Return the original result with updated currency or report a conflict. Only fresh operations go through `Lease::apply`. Serialize the read, decision and commit for the issue. Persist the new lease, event and receipt together. Keep expired leases until the next successful claim so that generations survive takeover. A delivery alone never confirms observation.

## Try a decision

Run from the Cargo workspace with standard Rust and Cargo.

```sh
cargo test --locked --offline
printf '0 0 0 1 10 7 0 0\n' | cargo run --locked --offline --quiet -- --json
```

The result `[1,7,1,90010,0]` grants agent 7 generation 1 until millisecond 90010, with no observation.

Each input line is independent. Supply eight decimal unsigned 64-bit integers separated by spaces. The maximum row length is 256 bytes including the newline.

```text
owner generation expiry op now agent expected_generation digest_matches
```

- Use owner 0 and expiry 0 together for a free lease. The initial generation is 0.
- Operations are 1 claim, 2 renew, 3 release, 4 deliver, 5 observe and 6 reply.
- The lease is active strictly before expiry. Claim and renew set expiry to now plus 90,000 ms. Overflow rejects the operation.
- Use 0 for unused arguments. For observation set digest_matches to 1 only after the host accepts the captured bytes. A value of 0 rejects the observation.

The CLI emits one numeric JSON array per row. Use `--plain` for space-separated output.

```text
accepted owner generation expiry observed
```

Rejection preserves lease state. Observed means the capture passed the digest check. Revision creation or deduplication belongs to the host. Malformed input stops the batch with a nonzero exit. Consumers must parse integers exactly, including values above the JavaScript safe integer limit.
