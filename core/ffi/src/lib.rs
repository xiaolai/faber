//! Unified pure-core C-ABI crate (`faber-ffi`).
//! Replaces the 3 pass-through bridge crates (`kernel-bridge`, `plugin-bridge`, `bridge`)
//! with one single outward fan-in boundary over 12 acyclic, dependency-free domain crates.
mod coarse_ops;
mod design_lease;
#[path = "document.rs"]
mod document_abi;
mod history;
mod manifest_abi;
mod review;
#[path = "scheduling.rs"]
mod scheduling_abi;
mod storage;
mod universal;
mod visual;

pub use coarse_ops::*;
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
pub use review::*;
pub use visual::*;
