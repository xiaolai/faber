//! Unified pure-core C-ABI crate (`faber-ffi`).
//! Replaces the 3 pass-through bridge crates (`kernel-bridge`, `plugin-bridge`, `bridge`)
//! with one single outward fan-in boundary over 16 acyclic, dependency-free domain crates.
mod coarse_ops;
mod design_lease;
#[path = "document.rs"]
mod document_abi;
mod history;
mod manifest_abi;
mod rebaseline_t2;
mod connection_matrix;
mod stage_mock;
mod review;
#[path = "scheduling.rs"]
mod scheduling_abi;
mod storage;
mod universal;
mod visual;

pub use coarse_ops::*;
pub use design_lease::*;
pub use faber_behavior_parity;
pub use faber_conformance;
pub use faber_evidence;
pub use faber_evidence_lattice;
pub use faber_icon;
pub use faber_parity;
pub use faber_plugin_trust;
pub use connection_matrix::*;
pub use faber_connection_matrix;
pub use faber_stage_mock;
pub use faber_policy;
pub use faber_project;
pub use faber_resources;
pub use faber_session_authority;
pub use faber_visual;
pub use faber_visual::pixel_util as faber_pixel_util;
pub use faber_workbench;
pub use rebaseline_t2::*;
pub use stage_mock::*;
pub use review::*;
pub use visual::*;

/// # Safety
/// Same contract as `faber_rfb_tcp_exchange_v1`, except `allow_loopback` explicitly permits
/// dialing resolved loopback/unspecified addresses (used strictly for daemon-owned SSH tunnels
/// or explicit per-request `allowHostWindow` opt-in).
#[cfg(unix)]
#[no_mangle]
pub unsafe extern "C" fn faber_rfb_tcp_exchange_v2(
    host: *const u8,
    host_len: usize,
    port: u16,
    password: *const u8,
    password_len: usize,
    allow_loopback: bool,
    action: faber_workbench::rfb::Action,
    context: *mut std::ffi::c_void,
    pixels: Option<faber_workbench::rfb::Pixels>,
) -> faber_workbench::rfb::FaberRFBResult {
    unsafe {
        faber_workbench::rfb::rfb_tcp_exchange_with_loopback(
            host,
            host_len,
            port,
            password,
            password_len,
            allow_loopback,
            action,
            context,
            pixels,
        )
    }
}
