//! Pure microkernel C-ABI archive (`faber-kernel-bridge`).
//! Contains ONLY domain-agnostic kernel crates: `faber-review-core`, `review-anchor`,
//! and `review-blade-abi`. Zero plugin crates (`icon`, `conformance`, `parity`,
//! `evidence`, `policy`, `project`, `resources`, `visual`, `workbench`) may be linked here.
mod history;
mod review;
mod storage;
mod universal;

pub use review::*;
