//! Unified static archive linking pure `core/bridge` (`faber-kernel-bridge` + `faber-plugin-bridge`)
//! alongside Zone-2 `runtime/review-shm` C-ABI symbols without duplicating Rust's runtime symbols.

pub use faber_bridge::*;
pub use review_shm::ffi::*;
