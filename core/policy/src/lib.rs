//! The host measures pixels and renders messages. Policy sees only normalized measurements.
//!
//! Wave 2 boundary split:
//! - `kernel`: domain-agnostic policy cores (capabilities, digests, logs, MCP, routes, runners, smoke, spec registry, updates, stream, workflow).
//! - `ui_craft`: UI/OS/VM/guest/DOM/native inspection policy slices consumed by `FaberPluginUICraft`.
//! - Legacy optical rule re-exports remain forwarded from `faber_icon` for `faber-policy` CLI & verification compatibility.
pub mod host;
pub mod native;
pub mod operations;
pub mod stream;
pub use faber_icon::{faber_optical_limit_v1, faber_optical_warnings_v1};
pub mod capability;
pub mod contour;
pub mod digest;
pub mod dom;
pub mod guest;
pub mod inspection;
pub mod inventory;
pub mod logs;
pub mod mcp;
pub mod observation;
pub mod portable;
pub mod routes;
pub mod runners;
pub mod smoke;
pub mod spec_registry;
pub mod update;
pub mod workflow;

/// Domain-agnostic microkernel policy slices (zero UI/OS-guest/icon dependencies).
pub mod kernel {
    pub use crate::{
        capability, digest, logs, mcp, operations, portable, routes, runners, smoke,
        spec_registry, stream, update, workflow,
    };
}

/// UI-Craft, DOM, native-guest, and host-observation policy slices (`FaberPluginUICraft`).
pub mod ui_craft {
    pub use crate::{contour, dom, guest, host, inspection, inventory, native, observation};
}
