//! Typed `SurfaceTransport` trait (NO universal `SCM_RIGHTS` wrapper!).
//!
//! - macOS: Embedded XPC + `IOSurfaceCreateXPCObject` + `MTLSharedEvent`
//! - Linux: `memfd` (`F_SEAL_SHRINK | F_SEAL_GROW`) + `DMA-BUF` + `linux-drm-syncobj`
//! - Windows: `DXGI` Shared NT Handle + `ID3D12Fence` (matching adapter LUID)
//! - Fallback: CAS-backed byte-range loopback transport enforcing `slab_bounds_safe`

use crate::cas::{CasError, CasStore};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TransportKind {
    MacOsXpcIoSurface,
    LinuxMemfdDmaBuf,
    WindowsDxgiNtHandle,
    LoopbackRange,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SurfaceSpec {
    pub width: u32,
    pub height: u32,
    pub pixel_format: u32,
    pub expected_luid: u64,
    pub sha256: [u8; 32],
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SurfaceHandle {
    MacOsIoSurface {
        surface_id: u32,
        shared_event_id: u64,
        width: u32,
        height: u32,
    },
    LinuxDmaBuf {
        memfd_sealed: bool,
        drm_syncobj: u64,
        stride: u32,
        width: u32,
        height: u32,
    },
    WindowsDxgiNt {
        adapter_luid: u64,
        fence_handle: u64,
        width: u32,
        height: u32,
    },
    LoopbackRange {
        sha256: [u8; 32],
        total_len: u64,
    },
}

#[derive(Debug)]
pub enum TransportError {
    UnsupportedPlatform(TransportKind),
    UnsealedSurface,
    AdapterLuidMismatch,
    InvalidDimensions,
    Cas(CasError),
}

impl From<CasError> for TransportError {
    fn from(value: CasError) -> Self {
        Self::Cas(value)
    }
}

pub trait SurfaceTransport {
    fn kind(&self) -> TransportKind;
    fn validate_handle(&self, handle: &SurfaceHandle, spec: &SurfaceSpec) -> Result<(), TransportError>;
    fn range_read(&self, sha256: &[u8; 32], offset: u64, len: u64) -> Result<Vec<u8>, TransportError>;
}

/// macOS XPC + `IOSurfaceCreateXPCObject` + `MTLSharedEvent` contract adapter.
#[derive(Clone, Copy, Debug, Default)]
pub struct MacOsXpcSurfaceTransport;

impl SurfaceTransport for MacOsXpcSurfaceTransport {
    fn kind(&self) -> TransportKind {
        TransportKind::MacOsXpcIoSurface
    }

    fn validate_handle(&self, handle: &SurfaceHandle, spec: &SurfaceSpec) -> Result<(), TransportError> {
        match *handle {
            SurfaceHandle::MacOsIoSurface {
                surface_id,
                width,
                height,
                ..
            } => {
                if surface_id == 0 || width == 0 || height == 0 || width != spec.width || height != spec.height {
                    return Err(TransportError::InvalidDimensions);
                }
                Ok(())
            }
            _ => Err(TransportError::UnsupportedPlatform(self.kind())),
        }
    }

    fn range_read(&self, _sha256: &[u8; 32], _offset: u64, _len: u64) -> Result<Vec<u8>, TransportError> {
        Err(TransportError::UnsupportedPlatform(self.kind()))
    }
}

/// Linux `memfd` (`F_SEAL_SHRINK | F_SEAL_GROW`) + `DMA-BUF` + `linux-drm-syncobj` adapter.
#[derive(Clone, Copy, Debug, Default)]
pub struct LinuxMemfdDmaBufTransport;

impl LinuxMemfdDmaBufTransport {
    /// Creates a real immutable sealed `memfd` on Linux (`F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SEAL`)
    /// populated with `initial_bytes`.
    #[cfg(target_os = "linux")]
    pub fn create_sealed_memfd(name: &std::ffi::CStr, initial_bytes: &[u8]) -> Result<i32, TransportError> {
        use std::io::Write;
        use std::os::fd::{AsRawFd, FromRawFd, IntoRawFd};

        if libc::off_t::try_from(initial_bytes.len()).is_err() {
            return Err(TransportError::InvalidDimensions);
        }
        // SAFETY: Valid C string pointer and well-defined Linux syscall constants.
        let fd = unsafe {
            libc::memfd_create(
                name.as_ptr(),
                libc::MFD_CLOEXEC | libc::MFD_ALLOW_SEALING,
            )
        };
        if fd < 0 {
            return Err(TransportError::UnsealedSurface);
        }
        // SAFETY: `fd` is valid and exclusively owned; `File` guarantees close on any error path.
        let mut file = unsafe { std::fs::File::from_raw_fd(fd) };
        if !initial_bytes.is_empty() {
            file.write_all(initial_bytes)
                .map_err(|_| TransportError::UnsealedSurface)?;
        }
        let seals = libc::F_SEAL_SHRINK | libc::F_SEAL_GROW | libc::F_SEAL_WRITE | libc::F_SEAL_SEAL;
        let seal_rc = unsafe { libc::fcntl(file.as_raw_fd(), libc::F_ADD_SEALS, seals) };
        if seal_rc != 0 {
            return Err(TransportError::UnsealedSurface);
        }
        Ok(file.into_raw_fd())
    }

    #[cfg(not(target_os = "linux"))]
    pub fn create_sealed_memfd(_name: &std::ffi::CStr, _initial_bytes: &[u8]) -> Result<i32, TransportError> {
        Err(TransportError::UnsupportedPlatform(TransportKind::LinuxMemfdDmaBuf))
    }
}

impl SurfaceTransport for LinuxMemfdDmaBufTransport {
    fn kind(&self) -> TransportKind {
        TransportKind::LinuxMemfdDmaBuf
    }

    fn validate_handle(&self, handle: &SurfaceHandle, spec: &SurfaceSpec) -> Result<(), TransportError> {
        match *handle {
            SurfaceHandle::LinuxDmaBuf {
                memfd_sealed,
                width,
                height,
                stride,
                ..
            } => {
                if !memfd_sealed {
                    return Err(TransportError::UnsealedSurface);
                }
                if width == 0 || height == 0 || stride < width || width != spec.width || height != spec.height {
                    return Err(TransportError::InvalidDimensions);
                }
                Ok(())
            }
            _ => Err(TransportError::UnsupportedPlatform(self.kind())),
        }
    }

    fn range_read(&self, _sha256: &[u8; 32], _offset: u64, _len: u64) -> Result<Vec<u8>, TransportError> {
        Err(TransportError::UnsupportedPlatform(self.kind()))
    }
}

/// Windows DXGI Shared NT Handle + `ID3D12Fence` adapter enforcing matching GPU adapter LUID.
#[derive(Clone, Copy, Debug, Default)]
pub struct WindowsDxgiTransport;

impl SurfaceTransport for WindowsDxgiTransport {
    fn kind(&self) -> TransportKind {
        TransportKind::WindowsDxgiNtHandle
    }

    fn validate_handle(&self, handle: &SurfaceHandle, spec: &SurfaceSpec) -> Result<(), TransportError> {
        match *handle {
            SurfaceHandle::WindowsDxgiNt {
                adapter_luid,
                width,
                height,
                ..
            } => {
                if adapter_luid != spec.expected_luid {
                    return Err(TransportError::AdapterLuidMismatch);
                }
                if width == 0 || height == 0 || width != spec.width || height != spec.height {
                    return Err(TransportError::InvalidDimensions);
                }
                Ok(())
            }
            _ => Err(TransportError::UnsupportedPlatform(self.kind())),
        }
    }

    fn range_read(&self, _sha256: &[u8; 32], _offset: u64, _len: u64) -> Result<Vec<u8>, TransportError> {
        Err(TransportError::UnsupportedPlatform(self.kind()))
    }
}

/// Working loopback byte-range fallback over `CasStore`.
#[derive(Clone, Debug)]
pub struct LoopbackRangeTransport {
    cas: CasStore,
}

impl LoopbackRangeTransport {
    pub fn new(cas: CasStore) -> Self {
        Self { cas }
    }
}

impl SurfaceTransport for LoopbackRangeTransport {
    fn kind(&self) -> TransportKind {
        TransportKind::LoopbackRange
    }

    fn validate_handle(&self, handle: &SurfaceHandle, spec: &SurfaceSpec) -> Result<(), TransportError> {
        match *handle {
            SurfaceHandle::LoopbackRange { sha256, total_len } => {
                if sha256 != spec.sha256 || total_len == 0 {
                    return Err(TransportError::InvalidDimensions);
                }
                Ok(())
            }
            _ => Err(TransportError::UnsupportedPlatform(self.kind())),
        }
    }

    fn range_read(&self, sha256: &[u8; 32], offset: u64, len: u64) -> Result<Vec<u8>, TransportError> {
        Ok(self.cas.read_range(sha256, offset, len)?)
    }
}
