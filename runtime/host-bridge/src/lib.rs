//! Unified static archive linking pure `core/ffi` (`faber-ffi`)
//! alongside Zone-2 `runtime/review-shm` C-ABI symbols without duplicating Rust's runtime symbols.

pub use faber_ffi::*;
pub use review_shm::ffi::*;
