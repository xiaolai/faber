//! Umbrella static archive aggregating `faber-kernel-bridge` (microkernel)
//! and `faber-plugin-bridge` (first-party plugin crates) into one collision-free
//! `libfaber_bridge.a` for native hosts while keeping kernel and plugin boundaries
//! independently buildable and auditable.
pub use faber_kernel_bridge::*;
pub use faber_plugin_bridge::*;
