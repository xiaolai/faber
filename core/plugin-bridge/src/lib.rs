//! First-party plugin C-ABI archive (`faber-plugin-bridge`).
//! Isolates plugin crates (`icon`, `conformance`, `policy`, `visual`, `resources`,
//! `workbench`, `parity`, `project`, `evidence`) from `faber-kernel-bridge` so
//! Waves 1 & 2 can peel individual plugins into standalone modules cleanly.
mod design_lease;
#[path = "document.rs"]
mod document_abi;
mod manifest_abi;
#[path = "scheduling.rs"]
mod scheduling_abi;
mod visual;

pub use design_lease::*;
pub use faber_conformance;
pub use faber_evidence;
pub use faber_icon;
pub use faber_parity;
pub use faber_policy;
pub use faber_project;
pub use faber_resources;
pub use faber_visual;
pub use faber_visual::pixel_util as faber_pixel_util;
pub use faber_workbench;
pub use visual::*;
