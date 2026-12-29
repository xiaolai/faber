//! RFC 6143. Supports both bounded non-incremental transactions on a
//! host-verified private QEMU Unix socket and external TCP / SSH-tunneled
//! VNC/RFB endpoints (RFB 3.3 / 3.7 / 3.8, None & VncAuth DES).
//! Never replay an input if the response is lost. Never log or persist credentials.
#![cfg(unix)]
use std::ffi::c_void;
use std::io::{Error, ErrorKind, Read, Result, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::os::fd::FromRawFd;
use std::os::unix::net::UnixStream;
use std::sync::atomic::{compiler_fence, Ordering};
use std::time::{Duration, Instant};

#[repr(C)]
pub struct Action {
    op: u32,
    width: u32,
    height: u32,
    duration: u32,
    x: f64,
    y: f64,
    end_x: f64,
    end_y: f64,
    text: *const u8,
    length: usize,
}

/// Structured result for external TCP / SSH-tunneled VNC/RFB exchanges.
pub const RFB_STATUS_OK: i32 = 0;
pub const RFB_STATUS_AUTH_REQUIRED: i32 = 2;
pub const RFB_STATUS_AUTH_FAILED: i32 = 3;
pub const RFB_STATUS_UNSUPPORTED_AUTH_APPLE_DH: i32 = 4;
pub const RFB_STATUS_UNSUPPORTED_AUTH_VENCRYPT: i32 = 5;
pub const RFB_STATUS_UNSUPPORTED_AUTH_OTHER: i32 = 6;
pub const RFB_STATUS_IO_ERROR: i32 = 7;
pub const RFB_STATUS_PROTOCOL_ERROR: i32 = 8;
pub const RFB_STATUS_INVALID_INPUT: i32 = 9;

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FaberRFBResult {
    pub status: i32,
    pub negotiated_auth: u8,
    pub rfb_minor: u8,
    pub width: u32,
    pub height: u32,
    pub suggest_screen_sharing: bool,
}

impl FaberRFBResult {
    fn error(status: i32, auth: u8, minor: u8, suggest_screen_sharing: bool) -> Self {
        Self {
            status,
            negotiated_auth: auth,
            rfb_minor: minor,
            width: 0,
            height: 0,
            suggest_screen_sharing,
        }
    }
}

/// Ephemeral buffer that wipes its memory on drop via volatile writes.
struct ZeroizingVec(Vec<u8>);
impl ZeroizingVec {
    fn from_slice(src: &[u8]) -> Self {
        Self(src.to_vec())
    }
    fn as_slice(&self) -> &[u8] {
        &self.0
    }
}
impl Drop for ZeroizingVec {
    fn drop(&mut self) {
        for byte in &mut self.0 {
            unsafe { std::ptr::write_volatile(byte, 0) };
        }
        compiler_fence(Ordering::SeqCst);
    }
}

struct ZeroizingArray<const N: usize>([u8; N]);
impl<const N: usize> Drop for ZeroizingArray<N> {
    fn drop(&mut self) {
        for byte in &mut self.0 {
            unsafe { std::ptr::write_volatile(byte, 0) };
        }
        compiler_fence(Ordering::SeqCst);
    }
}

// MARK: - Self-Contained RFC 6143 / FIPS 46-3 DES (VncAuth Challenge-Response)

const DES_IP: [u8; 64] = [
    58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
    62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
    57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
    61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7,
];

const DES_FP: [u8; 64] = [
    40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
    38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
    36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
    34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25,
];

const DES_E: [u8; 48] = [
    32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9,
    8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
    16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25,
    24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1,
];

const DES_P: [u8; 32] = [
    16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
    2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25,
];

const DES_PC1: [u8; 56] = [
    57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18,
    10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
    63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
    14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4,
];

const DES_PC2: [u8; 48] = [
    14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10,
    23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
    41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48,
    44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32,
];

const DES_SHIFTS: [u32; 16] = [1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1];

const DES_SBOX: [[[u8; 64]; 1]; 8] = [
    [[
        14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7,
        0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
        4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0,
        15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13,
    ]],
    [[
        15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10,
        3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
        0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15,
        13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9,
    ]],
    [[
        10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8,
        13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
        13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7,
        1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12,
    ]],
    [[
        7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15,
        13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
        10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4,
        3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14,
    ]],
    [[
        2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9,
        14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
        4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14,
        11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3,
    ]],
    [[
        12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11,
        10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
        9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6,
        4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13,
    ]],
    [[
        4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1,
        13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
        1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2,
        6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12,
    ]],
    [[
        13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7,
        1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
        7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8,
        2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11,
    ]],
];

fn permute(input: u64, table: &[u8], in_bits: u32) -> u64 {
    let mut out = 0u64;
    for &pos in table {
        let shift = in_bits - u32::from(pos);
        out = (out << 1) | ((input >> shift) & 1);
    }
    out
}

fn des_encrypt_block(block: u64, key: u64) -> u64 {
    let mut subkeys = [0u64; 16];
    let pc1 = permute(key, &DES_PC1, 64);
    let mut c = ((pc1 >> 28) & 0x0fff_ffff) as u32;
    let mut d = (pc1 & 0x0fff_ffff) as u32;
    for (round, &shift) in DES_SHIFTS.iter().enumerate() {
        c = ((c << shift) | (c >> (28 - shift))) & 0x0fff_ffff;
        d = ((d << shift) | (d >> (28 - shift))) & 0x0fff_ffff;
        let cd = (u64::from(c) << 28) | u64::from(d);
        subkeys[round] = permute(cd, &DES_PC2, 56);
    }

    let ip = permute(block, &DES_IP, 64);
    let mut l = (ip >> 32) as u32;
    let mut r = ip as u32;
    for &k in &subkeys {
        let expanded = permute(u64::from(r), &DES_E, 32) ^ k;
        let mut s_out = 0u32;
        for (i, sbox) in DES_SBOX.iter().enumerate() {
            let chunk = ((expanded >> (42 - i * 6)) & 0x3f) as usize;
            let row = ((chunk & 0x20) >> 4) | (chunk & 0x01);
            let col = (chunk >> 1) & 0x0f;
            s_out = (s_out << 4) | u32::from(sbox[0][row * 16 + col]);
        }
        let f = permute(u64::from(s_out), &DES_P, 32) as u32;
        let next_r = l ^ f;
        l = r;
        r = next_r;
    }

    // Zeroize subkeys before returning.
    for k in &mut subkeys {
        unsafe { std::ptr::write_volatile(k, 0) };
    }
    compiler_fence(Ordering::SeqCst);

    let pre_output = (u64::from(r) << 32) | u64::from(l);
    permute(pre_output, &DES_FP, 64)
}

/// RFC 6143 §7.2.2 VncAuth DES challenge-response with per-byte bit-reversed key.
fn vnc_auth_response(password: &[u8], challenge: &[u8; 16]) -> ZeroizingArray<16> {
    let mut key_bytes = ZeroizingArray([0u8; 8]);
    for (i, &b) in password.iter().take(8).enumerate() {
        key_bytes.0[i] = b.reverse_bits();
    }
    let key = u64::from_be_bytes(key_bytes.0);
    let b0 = u64::from_be_bytes(challenge[0..8].try_into().unwrap());
    let b1 = u64::from_be_bytes(challenge[8..16].try_into().unwrap());
    let mut out = ZeroizingArray([0u8; 16]);
    out.0[0..8].copy_from_slice(&des_encrypt_block(b0, key).to_be_bytes());
    out.0[8..16].copy_from_slice(&des_encrypt_block(b1, key).to_be_bytes());
    out
}

fn invalid() -> Error {
    ErrorKind::InvalidData.into()
}
fn check(ok: bool) -> Result<()> {
    if ok {
        Ok(())
    } else {
        Err(invalid())
    }
}
fn read<const N: usize>(io: &mut impl Read) -> Result<[u8; N]> {
    let mut b = [0; N];
    io.read_exact(&mut b)?;
    Ok(b)
}
fn word(io: &mut impl Read) -> Result<usize> {
    Ok(u16::from_be_bytes(read(io)?) as usize)
}
fn long(io: &mut impl Read) -> Result<usize> {
    Ok(u32::from_be_bytes(read(io)?) as usize)
}

fn parse_rfb_version(version: &[u8; 12]) -> Option<u8> {
    if &version[0..4] != b"RFB " || version[7] != b'.' || version[11] != b'\n' {
        return None;
    }
    let major = std::str::from_utf8(&version[4..7]).ok()?.parse::<u32>().ok()?;
    let minor = std::str::from_utf8(&version[8..11]).ok()?.parse::<u32>().ok()?;
    if major < 3 {
        return None;
    }
    if major > 3 {
        return Some(8);
    }
    if minor < 3 {
        return None;
    }
    if minor >= 8 {
        Some(8)
    } else if minor == 7 {
        Some(7)
    } else {
        Some(3)
    }
}

fn discard_reason(io: &mut impl Read) {
    if let Ok(len) = long(io) {
        let bounded = len.min(4096);
        let mut sink = vec![0u8; bounded];
        let _ = io.read_exact(&mut sink);
    }
}

struct ExternalHandshakeOk {
    width: usize,
    height: usize,
    negotiated_auth: u8,
    rfb_minor: u8,
}

fn handshake_external(
    io: &mut (impl Read + Write),
    password: Option<&ZeroizingVec>,
) -> std::result::Result<ExternalHandshakeOk, FaberRFBResult> {
    let version = read::<12>(io).map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, 0, false))?;
    let Some(minor) = parse_rfb_version(&version) else {
        return Err(FaberRFBResult::error(RFB_STATUS_PROTOCOL_ERROR, 0, 0, false));
    };
    let reply = match minor {
        8 => b"RFB 003.008\n",
        7 => b"RFB 003.007\n",
        _ => b"RFB 003.003\n",
    };
    io.write_all(reply)
        .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, minor, false))?;

    let negotiated_auth: u8;
    if minor == 3 {
        let sec_type = long(io).map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, minor, false))?;
        match sec_type {
            0 => {
                discard_reason(io);
                return Err(FaberRFBResult::error(RFB_STATUS_AUTH_FAILED, 0, minor, false));
            }
            1 => {
                negotiated_auth = 1;
            }
            2 => {
                let Some(pw) = password.filter(|p| !p.as_slice().is_empty()) else {
                    return Err(FaberRFBResult::error(RFB_STATUS_AUTH_REQUIRED, 2, minor, false));
                };
                let challenge = read::<16>(io)
                    .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 2, minor, false))?;
                let response = vnc_auth_response(pw.as_slice(), &challenge);
                io.write_all(&response.0)
                    .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 2, minor, false))?;
                let sec_result = long(io)
                    .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 2, minor, false))?;
                if sec_result != 0 {
                    return Err(FaberRFBResult::error(RFB_STATUS_AUTH_FAILED, 2, minor, false));
                }
                negotiated_auth = 2;
            }
            30 | 33 | 35 | 36 => {
                return Err(FaberRFBResult::error(
                    RFB_STATUS_UNSUPPORTED_AUTH_APPLE_DH,
                    sec_type as u8,
                    minor,
                    true,
                ));
            }
            18 | 19 => {
                return Err(FaberRFBResult::error(
                    RFB_STATUS_UNSUPPORTED_AUTH_VENCRYPT,
                    sec_type as u8,
                    minor,
                    true,
                ));
            }
            other => {
                return Err(FaberRFBResult::error(
                    RFB_STATUS_UNSUPPORTED_AUTH_OTHER,
                    other.min(255) as u8,
                    minor,
                    true,
                ));
            }
        }
    } else {
        let n = read::<1>(io).map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, minor, false))?[0] as usize;
        if n == 0 {
            discard_reason(io);
            return Err(FaberRFBResult::error(RFB_STATUS_AUTH_FAILED, 0, minor, false));
        }
        let mut auth = vec![0u8; n];
        io.read_exact(&mut auth)
            .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, minor, false))?;

        let has_pw = password.is_some_and(|p| !p.as_slice().is_empty());
        let selected: u8 = if has_pw && auth.contains(&2) {
            2
        } else if auth.contains(&1) {
            1
        } else if auth.contains(&2) {
            return Err(FaberRFBResult::error(RFB_STATUS_AUTH_REQUIRED, 2, minor, false));
        } else if let Some(&t) = auth.iter().find(|&&t| matches!(t, 30 | 33 | 35 | 36)) {
            return Err(FaberRFBResult::error(
                RFB_STATUS_UNSUPPORTED_AUTH_APPLE_DH,
                t,
                minor,
                true,
            ));
        } else if let Some(&t) = auth.iter().find(|&&t| matches!(t, 18 | 19)) {
            return Err(FaberRFBResult::error(
                RFB_STATUS_UNSUPPORTED_AUTH_VENCRYPT,
                t,
                minor,
                true,
            ));
        } else {
            return Err(FaberRFBResult::error(
                RFB_STATUS_UNSUPPORTED_AUTH_OTHER,
                auth[0],
                minor,
                true,
            ));
        };

        io.write_all(&[selected])
            .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, selected, minor, false))?;
        if selected == 2 {
            let pw = password.unwrap();
            let challenge = read::<16>(io)
                .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 2, minor, false))?;
            let response = vnc_auth_response(pw.as_slice(), &challenge);
            io.write_all(&response.0)
                .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 2, minor, false))?;
            let sec_result = long(io)
                .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 2, minor, false))?;
            if sec_result != 0 {
                if minor == 8 {
                    discard_reason(io);
                }
                return Err(FaberRFBResult::error(RFB_STATUS_AUTH_FAILED, 2, minor, false));
            }
        } else if minor == 8 {
            let sec_result = long(io)
                .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, 1, minor, false))?;
            if sec_result != 0 {
                discard_reason(io);
                return Err(FaberRFBResult::error(RFB_STATUS_AUTH_FAILED, 1, minor, false));
            }
        }
        negotiated_auth = selected;
    }

    // ClientInit (shared = 1)
    io.write_all(&[1])
        .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    let w = word(io).map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    let h = word(io).map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    if w == 0 || h == 0 || w * h > 16_777_216 {
        return Err(FaberRFBResult::error(RFB_STATUS_PROTOCOL_ERROR, negotiated_auth, minor, false));
    }
    read::<16>(io).map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    let name_len = long(io).map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    if name_len > 4096 {
        return Err(FaberRFBResult::error(RFB_STATUS_PROTOCOL_ERROR, negotiated_auth, minor, false));
    }
    io.read_exact(&mut vec![0; name_len])
        .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    // 32-bpp little-endian, RGBX byte order.
    io.write_all(&[
        0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 0, 8, 16, 0, 0, 0,
    ])
    .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    // SetEncodings: Raw (0)
    io.write_all(&[2, 0, 0, 1, 0, 0, 0, 0])
        .map_err(|_| FaberRFBResult::error(RFB_STATUS_IO_ERROR, negotiated_auth, minor, false))?;
    Ok(ExternalHandshakeOk {
        width: w,
        height: h,
        negotiated_auth,
        rfb_minor: minor,
    })
}

fn handshake(io: &mut (impl Read + Write)) -> Result<(usize, usize)> {
    let version = read::<12>(io)?;
    check(&version == b"RFB 003.008\n")?;
    io.write_all(&version)?;
    let n = read::<1>(io)?[0] as usize;
    let mut auth = vec![0; n];
    io.read_exact(&mut auth)?;
    check(auth.contains(&1))?;
    io.write_all(&[1])?;
    check(long(io)? == 0)?;
    io.write_all(&[1])?; // share the display
    let w = word(io)?;
    let h = word(io)?;
    check(w > 0 && h > 0 && w * h <= 16_777_216)?;
    read::<16>(io)?;
    let n = long(io)?;
    check(n <= 4096)?;
    io.read_exact(&mut vec![0; n])?;
    // 32-bpp little-endian, RGBX byte order.
    io.write_all(&[
        0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 0, 8, 16, 0, 0, 0,
    ])?;
    io.write_all(&[2, 0, 0, 1, 0, 0, 0, 0])?;
    Ok((w, h))
}

/// Ignore bounded asynchronous traffic. The console never imports the peer
/// clipboard. Refuse excessive messages and unknown types before decoding.
fn update_header(io: &mut impl Read) -> Result<usize> {
    let mut budget = 1024 * 1024;
    for _ in 0..=16 {
        match read::<1>(io)?[0] {
            0 => {
                read::<1>(io)?;
                return word(io);
            }
            1 => {
                // SetColourMapEntries: 1 padding + 2 first-colour + 2 num-colours + 6*num-colours
                read::<3>(io)?;
                let count = word(io)?;
                let len = count.checked_mul(6).ok_or_else(invalid)?;
                check(len <= budget)?;
                budget -= len;
                let mut discard = io.take(len as u64);
                check(std::io::copy(&mut discard, &mut std::io::sink())? == len as u64)?;
            }
            2 => {}
            3 => {
                read::<3>(io)?;
                let len = long(io)?;
                check(len <= budget)?;
                budget -= len;
                let mut discard = io.take(len as u64);
                check(std::io::copy(&mut discard, &mut std::io::sink())? == len as u64)?;
            }
            _ => return Err(invalid()),
        }
    }
    Err(invalid())
}

fn capture(io: &mut (impl Read + Write), w: usize, h: usize) -> Result<Vec<u8>> {
    let mut request = vec![3, 0, 0, 0, 0, 0];
    request.extend((w as u16).to_be_bytes());
    request.extend((h as u16).to_be_bytes());
    io.write_all(&request)?;
    let count = update_header(io)?;
    check((1..=4096).contains(&count))?;
    let mut pixels = vec![0; w * h * 4];
    let mut covered = vec![false; w * h];
    let mut remaining = w * h;
    for _ in 0..count {
        let (x, y, rw, rh) = (word(io)?, word(io)?, word(io)?, word(io)?);
        check(
            long(io)? == 0
                && rw > 0
                && rh > 0
                && x + rw <= w
                && y + rh <= h
                && rw * rh <= remaining,
        )?;
        remaining -= rw * rh;
        for row in y..y + rh {
            let start = row * w + x;
            check(!covered[start..start + rw].contains(&true))?;
            covered[start..start + rw].fill(true);
            io.read_exact(&mut pixels[start * 4..(start + rw) * 4])?;
        }
    }
    check(remaining == 0)?;
    Ok(pixels)
}

fn point(x: f64, y: f64, w: u32, h: u32) -> Result<[u8; 4]> {
    check(x >= 0. && y >= 0. && x < w as f64 && y < h as f64)?;
    let [a, b] = (x as u16).to_be_bytes();
    let [c, d] = (y as u16).to_be_bytes();
    Ok([a, b, c, d])
}
fn pointer(io: &mut impl Write, p: [u8; 4], mask: u8) -> Result<()> {
    io.write_all(&[5, mask, p[0], p[1], p[2], p[3]])
}
fn symbol(c: char) -> u32 {
    match c {
        '\n' | '\r' => 0xff0d,
        '\t' => 0xff09,
        c if c as u32 <= 255 => c as u32,
        c => 0x1000000 | c as u32,
    }
}
fn key(name: &str) -> Result<u32> {
    Ok(match name.to_ascii_lowercase().as_str() {
        "enter" | "return" => 0xff0d,
        "esc" | "escape" => 0xff1b,
        "tab" => 0xff09,
        "space" => 32,
        "backspace" => 0xff08,
        "delete" => 0xffff,
        "home" => 0xff50,
        "end" => 0xff57,
        "left" | "arrowleft" => 0xff51,
        "up" | "arrowup" => 0xff52,
        "right" | "arrowright" => 0xff53,
        "down" | "arrowdown" => 0xff54,
        _ if name.chars().count() == 1 => symbol(name.chars().next().ok_or_else(invalid)?),
        _ => return Err(invalid()),
    })
}

fn input(io: &mut impl Write, a: &Action, text: &str) -> Result<()> {
    match a.op {
        1 | 2 => {
            let p = point(a.x, a.y, a.width, a.height)?;
            let end = if a.op == 2 {
                point(a.end_x, a.end_y, a.width, a.height)?
            } else {
                p
            };
            check(a.duration <= 2000)?;
            pointer(io, p, 0)?;
            pointer(io, p, 1)?;
            if a.op == 2 {
                for i in 1..=16 {
                    std::thread::sleep(Duration::from_millis(a.duration as u64 / 16));
                    let t = i as f64 / 16.;
                    pointer(
                        io,
                        point(
                            a.x + (a.end_x - a.x) * t,
                            a.y + (a.end_y - a.y) * t,
                            a.width,
                            a.height,
                        )?,
                        1,
                    )?;
                }
            }
            pointer(io, end, 0)
        }
        5 => {
            // RFB wheel pulses are complete button transitions. Map a CSS-like
            // positive vertical delta to wheel-down. Never send a stuck button.
            check(
                a.width > 0
                    && a.height > 0
                    && (0.0..=1.).contains(&a.x)
                    && (0.0..=1.).contains(&a.y)
                    && a.end_x.is_finite()
                    && a.end_y.is_finite()
                    && (a.end_x != 0. || a.end_y != 0.),
            )?;
            let x = (a.x * a.width as f64).min((a.width - 1) as f64);
            let y = (a.y * a.height as f64).min((a.height - 1) as f64);
            let p = point(x, y, a.width, a.height)?;
            pointer(io, p, 0)?;
            for (delta, negative, positive) in [(a.end_y, 8, 16), (a.end_x, 32, 64)] {
                if delta == 0. {
                    continue;
                }
                let count = (delta.abs() / 40.).round().clamp(1., 16.) as usize;
                for _ in 0..count {
                    pointer(io, p, if delta < 0. { negative } else { positive })?;
                    pointer(io, p, 0)?;
                }
            }
            Ok(())
        }
        3 | 4 => {
            check(
                !text.is_empty()
                    && text
                        .chars()
                        .all(|c| !c.is_control() || matches!(c, '\t' | '\n' | '\r')),
            )?;
            let mut data = Vec::new();
            let mut append = |code: u32| {
                // Send explicit Shift_L transitions for the US ASCII layer.
                // A keysym alone need not synthesize a modifier in QEMU.
                const SHIFT: u32 = 0xffe1;
                let shifted = char::from_u32(code).is_some_and(|c| {
                    c.is_ascii_uppercase() || r##"~!@#$%^&*()_+{}|:"<>?"##.contains(c)
                });
                let mut event = |keysym: u32, down: u8| {
                    data.extend([4, down, 0, 0]);
                    data.extend(keysym.to_be_bytes());
                };
                if shifted {
                    event(SHIFT, 1)
                }
                event(code, 1);
                event(code, 0);
                if shifted {
                    event(SHIFT, 0)
                }
            };
            if a.op == 4 {
                append(key(text)?)
            } else {
                text.replace("\r\n", "\n")
                    .chars()
                    .map(symbol)
                    .for_each(append)
            }
            io.write_all(&data)
        }
        _ => Err(invalid()),
    }
}

/// Track complete pointer packets. After a partial packet, another event
/// would be interpreted as its tail, so the only safe action is to close.
struct PointerPackets<'a, W> {
    out: &'a mut W,
    pending: [u8; 6],
    used: usize,
    held: Option<[u8; 4]>,
}
impl<W: Write> Write for PointerPackets<'_, W> {
    fn write(&mut self, bytes: &[u8]) -> Result<usize> {
        let n = self.out.write(&bytes[..bytes.len().min(6 - self.used)])?;
        self.pending[self.used..self.used + n].copy_from_slice(&bytes[..n]);
        self.used += n;
        if self.used == 6 {
            let [_, mask, x1, x2, y1, y2] = self.pending;
            self.held = (mask != 0).then_some([x1, x2, y1, y2]);
            self.used = 0;
        }
        Ok(n)
    }
    fn flush(&mut self) -> Result<()> {
        self.out.flush()
    }
}

trait TimeoutStream: Read + Write {
    fn set_write_timeout_opt(&self, dur: Option<Duration>) -> Result<()>;
}
impl TimeoutStream for UnixStream {
    fn set_write_timeout_opt(&self, dur: Option<Duration>) -> Result<()> {
        self.set_write_timeout(dur)
    }
}
impl TimeoutStream for TcpStream {
    fn set_write_timeout_opt(&self, dur: Option<Duration>) -> Result<()> {
        self.set_write_timeout(dur)
    }
}

fn send_input<S: TimeoutStream>(io: &mut Timed<S>, a: &Action, text: &str) -> Result<()> {
    if !matches!(a.op, 1 | 2 | 5) {
        return input(io, a, text);
    }
    let drag_ms = if a.op == 2 { u64::from(a.duration) } else { 0 };
    check(io.remaining()? > Duration::from_millis(drag_ms + 500))?;
    let mut packets = PointerPackets {
        out: io,
        pending: [0; 6],
        used: 0,
        held: None,
    };
    let result = input(&mut packets, a, text);
    if result.is_err() && packets.used == 0 {
        if let Some(last) = packets.held {
            // Attempt release once at the last complete position. Never
            // repeat a press or append to a truncated message.
            let stream = &mut packets.out.stream;
            if stream
                .set_write_timeout_opt(Some(Duration::from_millis(100)))
                .is_ok()
            {
                let _ = pointer(stream, last, 0);
            }
        }
    }
    result
}

struct Timed<S> {
    stream: S,
    deadline: Instant,
}
impl<S> Timed<S> {
    fn remaining(&self) -> Result<Duration> {
        self.deadline
            .checked_duration_since(Instant::now())
            .ok_or(ErrorKind::TimedOut.into())
    }
}
impl<S: Read> Read for Timed<S> {
    fn read(&mut self, bytes: &mut [u8]) -> Result<usize> {
        self.remaining()?;
        self.stream.read(bytes)
    }
}
impl<S: Write> Write for Timed<S> {
    fn write(&mut self, bytes: &[u8]) -> Result<usize> {
        self.remaining()?;
        self.stream.write(bytes)
    }
    fn flush(&mut self) -> Result<()> {
        Ok(())
    }
}
pub type Pixels = extern "C" fn(*mut c_void, u32, u32, *const u8) -> bool;

/// Validate an external VNC/RFB host string (no whitespace, NUL, credentials, or URL schemes).
fn validate_tcp_host(host: &str) -> bool {
    let trimmed = host.trim();
    if trimmed.is_empty() || trimmed.len() > 253 {
        return false;
    }
    if trimmed.contains("://") || trimmed.contains('@') || trimmed.contains('/') {
        return false;
    }
    trimmed
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b':' | b'[' | b']'))
}

/// # Safety
/// fd is an exclusively transferred, connected and peer-verified Unix socket.
/// On Darwin, the caller sets F_SETNOSIGPIPE before transferring ownership.
/// text spans length readable bytes. pixels copies RGBX synchronously.
#[no_mangle]
pub unsafe extern "C" fn faber_rfb_exchange_v1(
    fd: i32,
    a: Action,
    context: *mut c_void,
    pixels: Option<Pixels>,
) -> bool {
    if fd < 0 {
        return false;
    }
    let mut io = Timed {
        stream: unsafe { UnixStream::from_raw_fd(fd) },
        deadline: Instant::now() + Duration::from_secs(6),
    };
    let timeout = Some(Duration::from_secs(3));
    if io.stream.set_read_timeout(timeout).is_err() || io.stream.set_write_timeout(timeout).is_err()
    {
        return false;
    }
    let Ok((w, h)) = handshake(&mut io) else {
        return false;
    };
    if a.op != 0 {
        if (w, h) != (a.width as usize, a.height as usize)
            || a.length > 4096
            || (a.length > 0 && a.text.is_null())
        {
            return false;
        }
        let bytes = if a.length == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(a.text, a.length) }
        };
        let Ok(text) = std::str::from_utf8(bytes) else {
            return false;
        };
        if send_input(&mut io, &a, text).is_err() {
            return false;
        }
    }
    // Waiting for the server response keeps the socket open until it has
    // consumed the event. A failure here must never trigger a second send.
    let Ok(data) = capture(&mut io, w, h) else {
        return false;
    };
    pixels.is_none_or(|copy| copy(context, w as u32, h as u32, data.as_ptr()))
}

/// Parses legacy POSIX `inet_aton`-style IPv4 forms (1-4 dot-separated parts in decimal,
/// `0`-prefixed octal, or `0x`-prefixed hex) so obfuscated loopback literals fail closed with
/// `RFB_STATUS_INVALID_INPUT` before any DNS lookup.
fn parse_legacy_ipv4(host: &str) -> Option<std::net::Ipv4Addr> {
    if host.is_empty() {
        return None;
    }
    let parts: Vec<&str> = host.split('.').collect();
    if parts.is_empty() || parts.len() > 4 {
        return None;
    }
    let mut vals = Vec::with_capacity(parts.len());
    for part in &parts {
        if part.is_empty() {
            return None;
        }
        let val: u64 = if let Some(hex) = part
            .strip_prefix("0x")
            .or_else(|| part.strip_prefix("0X"))
        {
            if hex.is_empty() || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
                return None;
            }
            u64::from_str_radix(hex, 16).ok()?
        } else if part.len() > 1 && part.starts_with('0') {
            if !part.bytes().all(|b| matches!(b, b'0'..=b'7')) {
                return None;
            }
            u64::from_str_radix(part, 8).ok()?
        } else if part.bytes().all(|b| b.is_ascii_digit()) {
            part.parse::<u64>().ok()?
        } else {
            return None;
        };
        vals.push(val);
    }
    let last = *vals.last()?;
    for &v in &vals[..vals.len() - 1] {
        if v > 0xff {
            return None;
        }
    }
    let ip_u32: u32 = match vals.len() {
        1 => u32::try_from(last).ok()?,
        2 => {
            if last > 0x00ff_ffff {
                return None;
            }
            ((vals[0] as u32) << 24) | (last as u32)
        }
        3 => {
            if last > 0x0000_ffff {
                return None;
            }
            ((vals[0] as u32) << 24) | ((vals[1] as u32) << 16) | (last as u32)
        }
        4 => {
            if last > 0xff {
                return None;
            }
            ((vals[0] as u32) << 24)
                | ((vals[1] as u32) << 16)
                | ((vals[2] as u32) << 8)
                | (last as u32)
        }
        _ => return None,
    };
    Some(std::net::Ipv4Addr::from(ip_u32))
}

fn is_loopback_or_unspecified_host(clean_host: &str) -> bool {
    let lower = clean_host.to_ascii_lowercase();
    let stripped = lower.trim_end_matches('.');
    if stripped == "localhost" || stripped.ends_with(".localhost") {
        return true;
    }
    if let Some(v4) = parse_legacy_ipv4(stripped) {
        return v4.is_loopback() || v4.is_unspecified();
    }
    let zone_stripped = stripped.split('%').next().unwrap_or(stripped);
    if let Ok(ip) = zone_stripped.parse::<std::net::IpAddr>() {
        return is_loopback_or_unspecified_ip(ip);
    }
    false
}

/// Returns true for IPv4/IPv6 loopback, unspecified, and IPv4-mapped loopback/unspecified addresses.
fn is_loopback_or_unspecified_ip(ip: std::net::IpAddr) -> bool {
    match ip {
        std::net::IpAddr::V4(v4) => v4.is_loopback() || v4.is_unspecified(),
        std::net::IpAddr::V6(v6) => {
            v6.is_loopback()
                || v6.is_unspecified()
                || v6.to_ipv4_mapped()
                    .is_some_and(|v4| v4.is_loopback() || v4.is_unspecified())
        }
    }
}

/// # Safety
/// `host` spans `host_len` valid UTF-8 bytes.
/// If `password_len > 0`, `password` spans `password_len` readable bytes; the secret is copied
/// into an ephemeral zeroized buffer and never logged or persisted.
/// `action.text` spans `action.length` readable bytes when `action.length > 0`.
/// `pixels` copies RGBX synchronously if non-null.
/// Fails closed (`RFB_STATUS_INVALID_INPUT`) if DNS or literal parsing yields any loopback/unspecified address.
#[no_mangle]
pub unsafe extern "C" fn faber_rfb_tcp_exchange_v1(
    host: *const u8,
    host_len: usize,
    port: u16,
    password: *const u8,
    password_len: usize,
    a: Action,
    context: *mut c_void,
    pixels: Option<Pixels>,
) -> FaberRFBResult {
    unsafe {
        rfb_tcp_exchange_with_loopback(
            host,
            host_len,
            port,
            password,
            password_len,
            false,
            a,
            context,
            pixels,
        )
    }
}

/// # Safety
/// Same contract as `faber_rfb_tcp_exchange_v1`, except `allow_loopback` explicitly permits
/// dialing resolved loopback/unspecified addresses (used strictly for daemon-owned SSH tunnels
/// or explicit per-request `allowHostWindow` opt-in). Re-exported as `faber_rfb_tcp_exchange_v2`
/// from `core/ffi`.
#[allow(clippy::too_many_arguments)]
pub unsafe fn rfb_tcp_exchange_with_loopback(
    host: *const u8,
    host_len: usize,
    port: u16,
    password: *const u8,
    password_len: usize,
    allow_loopback: bool,
    a: Action,
    context: *mut c_void,
    pixels: Option<Pixels>,
) -> FaberRFBResult {
    if host.is_null() || host_len == 0 || host_len > 255 || port == 0 {
        return FaberRFBResult::error(RFB_STATUS_INVALID_INPUT, 0, 0, false);
    }
    if password_len > 1024 || (password_len > 0 && password.is_null()) {
        return FaberRFBResult::error(RFB_STATUS_INVALID_INPUT, 0, 0, false);
    }
    let host_bytes = unsafe { std::slice::from_raw_parts(host, host_len) };
    let Ok(host_str) = std::str::from_utf8(host_bytes) else {
        return FaberRFBResult::error(RFB_STATUS_INVALID_INPUT, 0, 0, false);
    };
    let host_trimmed = host_str.trim();
    if !validate_tcp_host(host_trimmed) {
        return FaberRFBResult::error(RFB_STATUS_INVALID_INPUT, 0, 0, false);
    }

    // Copy password into a zeroizing buffer immediately so it is wiped on all exit paths.
    let secret = if password_len > 0 {
        Some(ZeroizingVec::from_slice(unsafe {
            std::slice::from_raw_parts(password, password_len)
        }))
    } else {
        None
    };

    let clean_host = host_trimmed.trim_start_matches('[').trim_end_matches(']');
    if !allow_loopback && is_loopback_or_unspecified_host(clean_host) {
        return FaberRFBResult::error(RFB_STATUS_INVALID_INPUT, 0, 0, false);
    }
    let Ok(addrs) = (clean_host, port).to_socket_addrs() else {
        return FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, 0, false);
    };
    let resolved: Vec<std::net::SocketAddr> = addrs.collect();
    let Some(&addr) = resolved.first() else {
        return FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, 0, false);
    };
    if !allow_loopback
        && resolved
            .iter()
            .any(|sa| is_loopback_or_unspecified_ip(sa.ip()))
    {
        return FaberRFBResult::error(RFB_STATUS_INVALID_INPUT, 0, 0, false);
    }
    let Ok(stream) = TcpStream::connect_timeout(&addr, Duration::from_secs(3)) else {
        return FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, 0, false);
    };
    let _ = stream.set_nodelay(true);
    let timeout = Some(Duration::from_secs(3));
    if stream.set_read_timeout(timeout).is_err() || stream.set_write_timeout(timeout).is_err() {
        return FaberRFBResult::error(RFB_STATUS_IO_ERROR, 0, 0, false);
    }

    let mut io = Timed {
        stream,
        deadline: Instant::now() + Duration::from_secs(8),
    };
    let hs = match handshake_external(&mut io, secret.as_ref()) {
        Ok(ok) => ok,
        Err(err) => return err,
    };
    // Drop ephemeral secret immediately after auth completes.
    drop(secret);

    if a.op != 0 {
        if (hs.width, hs.height) != (a.width as usize, a.height as usize)
            || a.length > 4096
            || (a.length > 0 && a.text.is_null())
        {
            return FaberRFBResult::error(
                RFB_STATUS_INVALID_INPUT,
                hs.negotiated_auth,
                hs.rfb_minor,
                false,
            );
        }
        let bytes = if a.length == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(a.text, a.length) }
        };
        let Ok(text) = std::str::from_utf8(bytes) else {
            return FaberRFBResult::error(
                RFB_STATUS_INVALID_INPUT,
                hs.negotiated_auth,
                hs.rfb_minor,
                false,
            );
        };
        if send_input(&mut io, &a, text).is_err() {
            return FaberRFBResult::error(
                RFB_STATUS_IO_ERROR,
                hs.negotiated_auth,
                hs.rfb_minor,
                false,
            );
        }
    }

    let Ok(data) = capture(&mut io, hs.width, hs.height) else {
        return FaberRFBResult::error(
            RFB_STATUS_IO_ERROR,
            hs.negotiated_auth,
            hs.rfb_minor,
            false,
        );
    };
    let ok = pixels.is_none_or(|copy| copy(context, hs.width as u32, hs.height as u32, data.as_ptr()));
    if !ok {
        return FaberRFBResult::error(
            RFB_STATUS_IO_ERROR,
            hs.negotiated_auth,
            hs.rfb_minor,
            false,
        );
    }
    FaberRFBResult {
        status: RFB_STATUS_OK,
        negotiated_auth: hs.negotiated_auth,
        rfb_minor: hs.rfb_minor,
        width: hs.width as u32,
        height: hs.height as u32,
        suggest_screen_sharing: false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::fd::IntoRawFd;

    fn action(op: u32) -> Action {
        Action {
            op,
            width: 2,
            height: 1,
            duration: 0,
            x: 1.,
            y: 0.,
            end_x: 0.,
            end_y: 0.,
            text: std::ptr::null(),
            length: 0,
        }
    }
    #[test]
    fn local_socket_round_trip() {
        let (client, mut server) = UnixStream::pair().unwrap();
        let worker = std::thread::spawn(move || {
            server.write_all(b"RFB 003.008\n").unwrap();
            assert_eq!(&read::<12>(&mut server).unwrap(), b"RFB 003.008\n");
            server.write_all(&[1, 1]).unwrap();
            assert_eq!(read::<1>(&mut server).unwrap(), [1]);
            server.write_all(&[0; 4]).unwrap();
            assert_eq!(read::<1>(&mut server).unwrap(), [1]);
            server.write_all(&[0, 2, 0, 1]).unwrap();
            server.write_all(&[0; 20]).unwrap();
            let fmt = read::<20>(&mut server).unwrap();
            assert_eq!(&fmt[4..8], &[32, 24, 0, 1]);
            assert_eq!(read::<8>(&mut server).unwrap(), [2, 0, 0, 1, 0, 0, 0, 0]);
            for mask in [0, 1, 0] {
                assert_eq!(read::<6>(&mut server).unwrap(), [5, mask, 0, 1, 0, 0]);
            }
            assert_eq!(
                read::<10>(&mut server).unwrap(),
                [3, 0, 0, 0, 0, 0, 0, 2, 0, 1]
            );
            server.write_all(&[0, 0, 0, 2]).unwrap();
            for x in [1, 0] {
                server
                    .write_all(&[0, x, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, x, 1, 2, 0])
                    .unwrap();
            }
        });
        extern "C" fn copy(_: *mut c_void, w: u32, h: u32, p: *const u8) -> bool {
            (w, h) == (2, 1)
                && unsafe { std::slice::from_raw_parts(p, 8) } == [0, 1, 2, 0, 1, 1, 2, 0]
        }
        assert!(unsafe {
            faber_rfb_exchange_v1(
                client.into_raw_fd(),
                action(1),
                std::ptr::null_mut(),
                Some(copy),
            )
        });
        worker.join().unwrap();
    }
    #[test]
    fn refuses_overlap_partial_and_unknown_encodings() {
        for (count, x, encoding) in [(2, 0, 0), (1, 0, 0), (1, 1, 7), (1, 2, 0)] {
            let (mut a, mut b) = UnixStream::pair().unwrap();
            b.write_all(&[0, 0, 0, count]).unwrap();
            for _ in 0..count {
                b.write_all(&[0, x, 0, 0, 0, 1, 0, 1, 0, 0, 0, encoding, 1, 2, 3, 0])
                    .unwrap()
            }
            b.shutdown(std::net::Shutdown::Write).unwrap();
            assert!(capture(&mut a, 2, 1).is_err());
        }
    }
    #[test]
    fn asynchronous_events_are_bounded_and_skipped_before_pixels() {
        let data = [2, 3, 0, 0, 0, 0, 0, 0, 3, 97, 98, 99, 2, 0, 0, 0, 7, 42];
        let mut io = &data[..];
        assert_eq!(update_header(&mut io).unwrap(), 7);
        assert_eq!(io, &[42]);
        for bytes in [
            &[2; 17][..],
            &[3, 0, 0, 0, 0, 16, 0, 1],
            &[3, 0, 0, 0, 0, 0, 0, 2, 42],
            &[99],
        ] {
            assert!(update_header(&mut &bytes[..]).is_err());
        }
    }

    #[test]
    fn crlf_sends_a_single_return() {
        for newline in ["\r", "\n", "\r\n"] {
            let mut data = Vec::new();
            input(&mut data, &action(3), newline).unwrap();
            assert_eq!(data.len(), 16);
            assert_eq!(&data[6..8], &[0xff, 0x0d]);
        }
    }

    #[test]
    fn shifts_are_bracketed_even_next_to_unshifted_text() {
        let mut buf = Vec::new();
        input(&mut buf, &action(3), "A!b").unwrap();
        let (events, tail) = buf.as_chunks::<8>();
        assert!(tail.is_empty());
        let codes = events
            .iter()
            .map(|e| (e[1], u16::from_be_bytes([e[6], e[7]])))
            .collect::<Vec<_>>();
        assert_eq!(
            codes,
            [
                (1, 0xffe1),
                (1, 65),
                (0, 65),
                (0, 0xffe1),
                (1, 0xffe1),
                (1, 33),
                (0, 33),
                (0, 0xffe1),
                (1, 98),
                (0, 98)
            ]
        );
    }

    #[test]
    fn wheel_maps_bottom_edge_and_releases_buttons() {
        let mut a = action(5);
        a.y = 1.;
        a.end_y = -80.;
        let mut buf = Vec::new();
        input(&mut buf, &a, "").unwrap();
        let (packets, extra) = buf.as_chunks::<6>();
        assert!(extra.is_empty());
        assert!(packets.iter().all(|p| p[0] == 5 && p[2..] == [0, 1, 0, 0]));
        assert_eq!(
            packets.iter().map(|p| p[1]).collect::<Vec<_>>(),
            [0, 8, 0, 8, 0]
        );
        for (x, y) in [(1., f64::NAN), (1.1, 30.), (0.5, 0.)] {
            a.x = x;
            a.end_y = y;
            let mut output = Vec::new();
            assert!(input(&mut output, &a, "").is_err());
            assert!(output.is_empty());
        }
    }
    #[test]
    fn slow_handshake_leaves_buttons_up() {
        let (client, mut peer) = UnixStream::pair().unwrap();
        let mut io = Timed {
            stream: client,
            deadline: Instant::now() + Duration::from_millis(800),
        };
        let mut drag = action(2);
        drag.duration = 1000;
        assert!(send_input(&mut io, &drag, "").is_err());
        drop(io);
        assert_eq!(peer.read(&mut [0; 1]).unwrap(), 0);
    }
    #[test]
    fn pointer_release_requires_a_complete_packet() {
        let mut bytes = Vec::new();
        let mut packets = PointerPackets {
            out: &mut bytes,
            pending: [0; 6],
            used: 0,
            held: None,
        };
        packets.write_all(&[5, 1, 0]).unwrap();
        assert!(packets.held.is_none());
        packets.write_all(&[1, 0, 2]).unwrap();
        assert_eq!(packets.held, Some([0, 1, 0, 2]));
        pointer(&mut packets, [0, 1, 0, 2], 0).unwrap();
        assert!(packets.held.is_none());
    }
    #[test]
    fn unsupported_controls_reject_the_entire_event() {
        for (op, text) in [(3, "A\0B"), (4, "\u{7f}"), (3, "\u{85}")] {
            let mut bytes = Vec::new();
            assert!(input(&mut bytes, &action(op), text).is_err());
            assert!(bytes.is_empty());
        }
    }
    #[test]
    fn rejects_invalid_input_before_writing() {
        let mut buf = Vec::new();
        let mut a = action(2);
        a.end_y = 1.;
        assert!(input(&mut buf, &a, "").is_err());
        assert!(input(&mut buf, &action(4), "no such key").is_err());
        assert!(buf.is_empty());
        input(&mut buf, &action(4), "Enter").unwrap();
        assert_eq!(buf, [4, 1, 0, 0, 0, 0, 255, 13, 4, 0, 0, 0, 0, 0, 255, 13]);
    }

    #[test]
    fn des_matches_nist_fips_46_3_vector() {
        let key: u64 = 0x1334_5779_9BBC_DFF1;
        let plaintext: u64 = 0x0123_4567_89AB_CDEF;
        let ciphertext = des_encrypt_block(plaintext, key);
        assert_eq!(ciphertext, 0x85E8_1354_0F0A_B405);
    }

    #[test]
    fn tcp_rfb_38_vnc_auth_and_input_round_trip() {
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let password = b"faber123";
        let challenge = [
            0x10, 0x21, 0x32, 0x43, 0x54, 0x65, 0x76, 0x87,
            0x98, 0xA9, 0xBA, 0xCB, 0xDC, 0xED, 0xFE, 0x0F,
        ];
        let expected_resp = vnc_auth_response(password, &challenge);
        let expected_bytes = expected_resp.0;

        let server = std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            s.write_all(b"RFB 003.008\n").unwrap();
            assert_eq!(&read::<12>(&mut s).unwrap(), b"RFB 003.008\n");
            // Offer VncAuth (2) only
            s.write_all(&[1, 2]).unwrap();
            assert_eq!(read::<1>(&mut s).unwrap(), [2]);
            s.write_all(&challenge).unwrap();
            let got = read::<16>(&mut s).unwrap();
            assert_eq!(got, expected_bytes);
            s.write_all(&[0, 0, 0, 0]).unwrap(); // SecurityResult OK
            assert_eq!(read::<1>(&mut s).unwrap(), [1]); // ClientInit shared
            // ServerInit: 2x1
            s.write_all(&[0, 2, 0, 1]).unwrap();
            s.write_all(&[0; 16]).unwrap(); // PixelFormat
            s.write_all(&[0, 0, 0, 4]).unwrap(); // Name length
            s.write_all(b"test").unwrap();
            let _ = read::<20>(&mut s).unwrap(); // SetPixelFormat
            let _ = read::<8>(&mut s).unwrap(); // SetEncodings
            // Expect tap pointer events (move, down, up)
            for mask in [0, 1, 0] {
                assert_eq!(read::<6>(&mut s).unwrap(), [5, mask, 0, 1, 0, 0]);
            }
            // Expect FramebufferUpdateRequest
            assert_eq!(read::<10>(&mut s).unwrap(), [3, 0, 0, 0, 0, 0, 0, 2, 0, 1]);
            // Reply with 1 Raw rect covering 2x1
            s.write_all(&[0, 0, 0, 1]).unwrap();
            s.write_all(&[0, 0, 0, 0, 0, 2, 0, 1, 0, 0, 0, 0]).unwrap();
            s.write_all(&[10, 20, 30, 0, 40, 50, 60, 0]).unwrap();
        });

        extern "C" fn check_pixels(_: *mut c_void, w: u32, h: u32, p: *const u8) -> bool {
            (w, h) == (2, 1)
                && unsafe { std::slice::from_raw_parts(p, 8) } == [10, 20, 30, 0, 40, 50, 60, 0]
        }
        let host = b"127.0.0.1";
        let res = unsafe {
            rfb_tcp_exchange_with_loopback(
                host.as_ptr(),
                host.len(),
                port,
                password.as_ptr(),
                password.len(),
                true,
                action(1),
                std::ptr::null_mut(),
                Some(check_pixels),
            )
        };
        assert_eq!(res.status, RFB_STATUS_OK);
        assert_eq!(res.negotiated_auth, 2);
        assert_eq!(res.rfb_minor, 8);
        assert_eq!((res.width, res.height), (2, 1));
        assert!(!res.suggest_screen_sharing);
        server.join().unwrap();
    }

    #[test]
    fn tcp_rfb_33_none_auth_round_trip() {
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let server = std::thread::spawn(move || {
            let (mut s, _) = listener.accept().unwrap();
            s.write_all(b"RFB 003.003\n").unwrap();
            assert_eq!(&read::<12>(&mut s).unwrap(), b"RFB 003.003\n");
            s.write_all(&1u32.to_be_bytes()).unwrap(); // Auth None (no SecurityResult in 3.3)
            assert_eq!(read::<1>(&mut s).unwrap(), [1]);
            s.write_all(&[0, 1, 0, 1]).unwrap();
            s.write_all(&[0; 20]).unwrap();
            let _ = read::<20>(&mut s).unwrap();
            let _ = read::<8>(&mut s).unwrap();
            let _ = read::<10>(&mut s).unwrap();
            s.write_all(&[0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 7, 8, 9, 0]).unwrap();
        });
        let host = b"127.0.0.1";
        let res = unsafe {
            rfb_tcp_exchange_with_loopback(
                host.as_ptr(),
                host.len(),
                port,
                std::ptr::null(),
                0,
                true,
                action(0),
                std::ptr::null_mut(),
                None,
            )
        };
        assert_eq!(res.status, RFB_STATUS_OK);
        assert_eq!(res.negotiated_auth, 1);
        assert_eq!(res.rfb_minor, 3);
        assert_eq!((res.width, res.height), (1, 1));
        server.join().unwrap();
    }

    #[test]
    fn tcp_rfb_reports_structured_errors_for_apple_dh_vencrypt_and_missing_password() {
        use std::net::TcpListener;
        for (offered, expected_status, expected_fallback) in [
            (vec![30u8], RFB_STATUS_UNSUPPORTED_AUTH_APPLE_DH, true),
            (vec![19u8], RFB_STATUS_UNSUPPORTED_AUTH_VENCRYPT, true),
            (vec![2u8], RFB_STATUS_AUTH_REQUIRED, false),
        ] {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let port = listener.local_addr().unwrap().port();
            let offered_clone = offered.clone();
            let server = std::thread::spawn(move || {
                let (mut s, _) = listener.accept().unwrap();
                s.write_all(b"RFB 003.889\n").unwrap();
                assert_eq!(&read::<12>(&mut s).unwrap(), b"RFB 003.008\n");
                let mut msg = vec![offered_clone.len() as u8];
                msg.extend(offered_clone);
                s.write_all(&msg).unwrap();
            });
            let host = b"127.0.0.1";
            let res = unsafe {
                rfb_tcp_exchange_with_loopback(
                    host.as_ptr(),
                    host.len(),
                    port,
                    std::ptr::null(),
                    0,
                    true,
                    action(0),
                    std::ptr::null_mut(),
                    None,
                )
            };
            assert_eq!(res.status, expected_status);
            assert_eq!(res.suggest_screen_sharing, expected_fallback);
            server.join().unwrap();
        }
    }

    #[test]
    fn tcp_rfb_rejects_credentials_in_host_and_zero_port() {
        let bad = b"user:secret@127.0.0.1";
        let res = unsafe {
            faber_rfb_tcp_exchange_v1(
                bad.as_ptr(),
                bad.len(),
                5900,
                std::ptr::null(),
                0,
                action(0),
                std::ptr::null_mut(),
                None,
            )
        };
        assert_eq!(res.status, RFB_STATUS_INVALID_INPUT);

        let ok_host = b"127.0.0.1";
        let res2 = unsafe {
            faber_rfb_tcp_exchange_v1(
                ok_host.as_ptr(),
                ok_host.len(),
                0,
                std::ptr::null(),
                0,
                action(0),
                std::ptr::null_mut(),
                None,
            )
        };
        assert_eq!(res2.status, RFB_STATUS_INVALID_INPUT);
    }

    #[test]
    fn tcp_rfb_rejects_loopback_aliases_and_mapped_addresses_without_opt_in() {
        for candidate in [
            "127.0.0.1",
            "127.1",
            "0177.0.0.1",
            "2130706433",
            "0x7f000001",
            "0",
            "0.0.0.0",
            "::1",
            "::",
            "::ffff:127.0.0.1",
            "localhost",
            "localhost.",
            "vnc.localhost.",
        ] {
            let bytes = candidate.as_bytes();
            let res_v1 = unsafe {
                faber_rfb_tcp_exchange_v1(
                    bytes.as_ptr(),
                    bytes.len(),
                    5999,
                    std::ptr::null(),
                    0,
                    action(0),
                    std::ptr::null_mut(),
                    None,
                )
            };
            assert_eq!(
                res_v1.status, RFB_STATUS_INVALID_INPUT,
                "v1 must reject loopback {candidate}"
            );
            let res_v2 = unsafe {
                rfb_tcp_exchange_with_loopback(
                    bytes.as_ptr(),
                    bytes.len(),
                    5999,
                    std::ptr::null(),
                    0,
                    false,
                    action(0),
                    std::ptr::null_mut(),
                    None,
                )
            };
            assert_eq!(
                res_v2.status, RFB_STATUS_INVALID_INPUT,
                "v2(allow_loopback=false) must reject loopback {candidate}"
            );
        }
        assert!(is_loopback_or_unspecified_ip(
            "::ffff:127.0.0.1".parse().unwrap()
        ));
        assert!(is_loopback_or_unspecified_ip(
            "::ffff:0.0.0.0".parse().unwrap()
        ));
        assert!(!is_loopback_or_unspecified_ip(
            "198.51.100.10".parse().unwrap()
        ));
    }

    #[test]
    fn rfb_version_downgrades_major_above_3_to_3_8() {
        assert_eq!(parse_rfb_version(b"RFB 004.001\n"), Some(8));
        assert_eq!(parse_rfb_version(b"RFB 005.000\n"), Some(8));
        assert_eq!(parse_rfb_version(b"RFB 006.000\n"), Some(8));
        assert_eq!(parse_rfb_version(b"RFB 003.008\n"), Some(8));
        assert_eq!(parse_rfb_version(b"RFB 003.007\n"), Some(7));
        assert_eq!(parse_rfb_version(b"RFB 003.003\n"), Some(3));
        assert_eq!(parse_rfb_version(b"RFB 003.002\n"), None);
        assert_eq!(parse_rfb_version(b"RFB 002.008\n"), None);
    }
}
