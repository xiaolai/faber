# Rust Plugin Template (`stdio-jsonrpc` / `blade-abi`)

Zero-dependency, `#![forbid(unsafe_code)]` Rust plugin implementing all 5 universal Faber hooks with real FIPS 180-4 SHA-256 digests.

## Build & Verify
```bash
cargo build --release
faber plugin check . --sample sample.custom --json
```

## Upgrading to Zero-Copy (`faber-blade-abi`)
Inside the Faber workspace, depend on `core/blade-abi` to adopt `Fbm2Slot`, `FBC2` frame headers, and `capability_gate` fail-closed magic classification.
