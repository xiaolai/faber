//! Screen Sharing accepts an address, never a command or a URL supplied by the user.
//! One local viewer can authenticate against a separate QEMU display per lease.
use crate::desktop::faber_desktop_v1 as decide;
use std::{
    io::{self, Read, Write},
    net::{IpAddr, Ipv4Addr, Shutdown, TcpListener, TcpStream},
    os::{fd::BorrowedFd, unix::net::UnixStream},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    thread,
    time::{Duration, Instant},
};

fn endpoint(host: &str, port: i32) -> Option<String> {
    let address = host
        .strip_prefix('[')
        .and_then(|h| h.strip_suffix(']'))
        .unwrap_or(host);
    let name = match address.parse::<IpAddr>() {
        Ok(ip) => {
            let ip = ip.to_canonical();
            if ip.is_unspecified() || ip.is_multicast() || ip == Ipv4Addr::BROADCAST {
                return None;
            }
            if address != host && !address.contains(':') {
                return None;
            }
            if ip.is_ipv6() {
                format!("[{ip}]")
            } else {
                ip.to_string()
            }
        }
        Err(_) => {
            // Avoid ambiguous abbreviated, octal and hexadecimal IPv4 spellings.
            if host.len() > 253
                || host.split('.').any(|label| {
                    label.is_empty()
                        || label.len() > 63
                        || label.starts_with('-')
                        || label.ends_with('-')
                        || !label
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                })
                || host.split('.').all(|l| {
                    l.bytes().all(|b| b.is_ascii_digit())
                        || l.to_ascii_lowercase()
                            .strip_prefix("0x")
                            .is_some_and(|n| n.bytes().all(|b| b.is_ascii_hexdigit()))
                })
            {
                return None;
            }
            host.to_ascii_lowercase()
        }
    };
    (decide(2, true, !name.is_empty(), (1..=65535).contains(&port)) == 3)
        .then(|| format!("vnc://{name}:{port}"))
}

/// # Safety
/// Input and output buffers must span their stated lengths, without overlap.
#[no_mangle]
pub unsafe extern "C" fn faber_sharing_url_v1(
    host: *const u8,
    len: usize,
    port: i32,
    dst: *mut u8,
    capacity: usize,
) -> usize {
    if host.is_null() || dst.is_null() || len == 0 || len > 253 {
        return 0;
    }
    let Ok(host) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(host, len) }) else {
        return 0;
    };
    let Some(url) = endpoint(host, port) else {
        return 0;
    };
    if url.len() > capacity {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(url.as_ptr(), dst, url.len()) }
    url.len()
}

const TTL: Duration = Duration::from_secs(60);
const VERSION: &[u8; 12] = b"RFB 003.008\n";

/// Never forward an unprotected internal display, even if the two paths got swapped.
fn authenticated_display(mut socket: &UnixStream) -> io::Result<()> {
    let timeout = Some(Duration::from_secs(3));
    socket.set_read_timeout(timeout)?;
    socket.set_write_timeout(timeout)?;
    let mut version = [0; 12];
    socket.read_exact(&mut version)?;
    if &version != VERSION {
        return Err(io::ErrorKind::InvalidData.into());
    }
    socket.write_all(VERSION)?;
    let mut types = [0; 2];
    socket.read_exact(&mut types)?;
    if types != [1, 2] {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    socket.set_read_timeout(None)?;
    socket.set_write_timeout(None)
}

/// Unbound CLI handoffs are allowed only when no session owns the guest.
/// Bound handoffs require the same live session, process and unobstructed epoch.
#[no_mangle]
pub extern "C" fn faber_sharing_binding_v1(
    session: bool,
    epoch: bool,
    owners: usize,
    running: bool,
    same_guest: bool,
    direct: bool,
) -> bool {
    match (session, epoch, owners) {
        (false, false, 0) => true,
        (true, true, 1) => decide(1, same_guest, running, direct) == 2,
        _ => false,
    }
}

pub struct SharingLease {
    open: Arc<AtomicBool>,
    authenticated: Arc<AtomicBool>,
    guest: UnixStream,
    port: u16,
}
impl Drop for SharingLease {
    fn drop(&mut self) {
        self.open.store(false, Ordering::Release);
        let _ = self.guest.shutdown(Shutdown::Both);
    }
}
fn accept_viewer(
    listener: &TcpListener,
    open: &AtomicBool,
    deadline: Instant,
) -> io::Result<(TcpStream, bool)> {
    let mut client = loop {
        if decide(
            3,
            true,
            open.load(Ordering::Acquire),
            Instant::now() < deadline,
        ) != 4
        {
            return Err(io::ErrorKind::TimedOut.into());
        }
        match listener.accept() {
            Ok((s, peer)) if peer.ip().is_loopback() => break s,
            Ok(_) => continue,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(25))
            }
            Err(e) => return Err(e),
        }
    };

    client.set_nonblocking(false)?;
    client.set_nodelay(true)?;
    client.set_read_timeout(Some(deadline.saturating_duration_since(Instant::now())))?;
    client.write_all(VERSION)?;
    let mut version = [0; 12];
    client.read_exact(&mut version)?;
    // Apple's Screen Sharing may select RFB 3.3. In 3.3 the server
    // selects the authentication method as a big-endian 32-bit value.
    match &version {
        VERSION => {
            client.write_all(&[1, 2])?;
            let mut method = [0; 1];
            client.read_exact(&mut method)?;
            if method != [2] {
                return Err(io::ErrorKind::PermissionDenied.into());
            }
        }
        b"RFB 003.003\n" => client.write_all(&2u32.to_be_bytes())?,
        _ => return Err(io::ErrorKind::InvalidData.into()),
    }
    Ok((client, &version != VERSION))
}

fn relay(
    listener: TcpListener,
    guest: UnixStream,
    authenticated: &AtomicBool,
    open: &AtomicBool,
    deadline: Instant,
) -> io::Result<()> {
    let (mut client, apple) = accept_viewer(&listener, open, deadline)?;

    let mut peer = &guest;
    peer.write_all(&[2])?;
    let mut bytes = [0; 16];
    peer.set_read_timeout(Some(deadline.saturating_duration_since(Instant::now())))?;
    peer.read_exact(&mut bytes)?;
    client.write_all(&bytes)?;
    client.set_read_timeout(Some(deadline.saturating_duration_since(Instant::now())))?;
    // Screen Sharing closes its first 3.3 connection to ask for a password.
    // Permit exactly one empty probe, never a retry after any response byte.
    let n = client.read(&mut bytes)?;
    if n == 0 && apple {
        let (mut next, legacy) = accept_viewer(&listener, open, deadline)?;
        if !legacy {
            return Err(io::ErrorKind::InvalidData.into());
        }
        next.write_all(&bytes)?;
        client = next;
    } else if n == 0 {
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    drop(listener);
    client.read_exact(&mut bytes[n..])?;
    if Instant::now() >= deadline || !open.load(Ordering::Acquire) {
        return Err(io::ErrorKind::TimedOut.into());
    }
    peer.write_all(&bytes)?;
    let mut result = [0; 4];
    peer.set_read_timeout(Some(deadline.saturating_duration_since(Instant::now())))?;
    peer.read_exact(&mut result)?;
    client.write_all(&result)?;
    if result != [0; 4] {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    authenticated.store(true, Ordering::Release);
    peer.set_read_timeout(None)?;
    client.set_read_timeout(None)?;
    let mut reader = client.try_clone()?;
    let mut writer = guest.try_clone()?;
    thread::Builder::new().spawn(move || {
        let _ = io::copy(&mut reader, &mut writer);
        let _ = writer.shutdown(Shutdown::Both);
    })?;
    let result = io::copy(&mut &guest, &mut client);
    let _ = client.shutdown(Shutdown::Both);
    result.map(|_| ())
}
fn start(guest: UnixStream) -> io::Result<SharingLease> {
    authenticated_display(&guest)?;
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
    listener.set_nonblocking(true)?;
    let open = Arc::new(AtomicBool::new(true));
    let authenticated = Arc::new(AtomicBool::new(false));
    let lease = SharingLease {
        authenticated: authenticated.clone(),
        open: open.clone(),
        guest: guest.try_clone()?,
        port: listener.local_addr()?.port(),
    };
    let deadline = Instant::now() + TTL;
    thread::Builder::new().spawn(move || {
        let _ = relay(listener, guest, &authenticated, &open, deadline);
        open.store(false, Ordering::Release);
    })?;
    Ok(lease)
}

/// # Safety
/// Caller retains the verified connected socket through this call. No concurrent reads.
#[no_mangle]
pub unsafe extern "C" fn faber_sharing_begin_v1(fd: i32) -> *mut SharingLease {
    if fd < 0 {
        return std::ptr::null_mut();
    }
    unsafe { BorrowedFd::borrow_raw(fd) }
        .try_clone_to_owned()
        .ok()
        .and_then(|copy| start(UnixStream::from(copy)).ok())
        .map_or(std::ptr::null_mut(), |lease| Box::into_raw(Box::new(lease)))
}
/// # Safety
/// Borrow only a live handle returned by begin.
#[no_mangle]
pub unsafe extern "C" fn faber_sharing_port_v1(lease: *const SharingLease) -> u16 {
    unsafe { lease.as_ref() }
        .filter(|l| l.open.load(Ordering::Acquire))
        .map_or(0, |l| l.port)
}
/// # Safety
/// Borrow only a live handle returned by begin.
#[no_mangle]
pub unsafe extern "C" fn faber_sharing_authenticated_v1(lease: *const SharingLease) -> bool {
    unsafe { lease.as_ref() }.is_some_and(|l| l.authenticated.load(Ordering::Acquire))
}
/// # Safety
/// Pass an exclusively owned begin result exactly once.
#[no_mangle]
pub unsafe extern "C" fn faber_sharing_end_v1(lease: *mut SharingLease) {
    if !lease.is_null() {
        drop(unsafe { Box::from_raw(lease) })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn binding() {
        for bits in 0..32u8 {
            for count in 0..=2 {
                let got = faber_sharing_binding_v1(
                    bits & 1 != 0,
                    bits & 2 != 0,
                    count,
                    bits & 4 != 0,
                    bits & 8 != 0,
                    bits & 16 != 0,
                );
                assert_eq!(
                    got,
                    (bits & 3 == 0 && count == 0) || (bits == 31 && count == 1)
                );
            }
        }
    }

    #[test]
    fn explicit_machine() {
        for bad in [
            "",
            "a..b",
            "user@host",
            "host:5900",
            "vnc://host",
            "host/a",
            "a\0b",
            "host?x",
            "host%00",
            "0x7f000001",
            "127.1",
            "012.0.0.1",
            "::",
            "[host]",
            "255.255.255.255",
            "::ffff:224.1.2.3",
            "ff02::1",
            "-a",
        ] {
            assert_eq!(endpoint(bad, 5900), None, "{bad}");
        }
        for port in [-1, 0, 65536] {
            assert_eq!(endpoint("host", port), None);
        }
        for (host, name) in [
            ("Mac.local", "mac.local"),
            ("[::1]", "[::1]"),
            ("::1", "[::1]"),
            ("192.0.2.44", "192.0.2.44"),
        ] {
            assert_eq!(endpoint(host, 65535), Some(format!("vnc://{name}:65535")));
        }
    }

    fn display(types: &[u8]) -> (UnixStream, UnixStream) {
        let (guest, mut qemu) = UnixStream::pair().unwrap();
        qemu.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
        qemu.write_all(VERSION).unwrap();
        qemu.write_all(types).unwrap();
        (guest, qemu)
    }

    #[test]
    fn refuses_unprotected_or_ambiguous_display() {
        for types in [[1, 1], [2, 2], [0, 0]] {
            let (guest, _qemu) = display(&types);
            assert!(start(guest).is_err());
        }
    }

    #[test]
    fn expired_before_accept() {
        let (guest, _qemu) = display(&[1, 2]);
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        listener.set_nonblocking(true).unwrap();
        assert_eq!(
            relay(
                listener,
                guest,
                &AtomicBool::new(false),
                &AtomicBool::new(true),
                Instant::now()
            )
            .unwrap_err()
            .kind(),
            io::ErrorKind::TimedOut
        );
    }

    #[test]
    fn one_viewer_duplex_and_revoke() -> io::Result<()> {
        viewer(VERSION)?;
        viewer(b"RFB 003.003\n")
    }

    fn viewer(protocol: &[u8; 12]) -> io::Result<()> {
        let (guest, mut qemu) = display(&[1, 2]);
        let lease = start(guest)?;
        let addr = (Ipv4Addr::LOCALHOST, lease.port);
        let mut client = TcpStream::connect(addr)?;
        client.set_read_timeout(Some(Duration::from_secs(2)))?;
        let mut buf = [0; 16];
        client.read_exact(&mut buf[..12])?;
        assert_eq!(&buf[..12], VERSION);

        client.write_all(protocol)?;
        if protocol == VERSION {
            client.read_exact(&mut buf[..2])?;
            assert_eq!(buf[..2], [1, 2]);
            client.write_all(&[2])?;
        } else {
            client.read_exact(&mut buf[..4])?;
            assert_eq!(buf[..4], [0, 0, 0, 2]);
        }
        qemu.read_exact(&mut buf[..13])?;
        assert_eq!(&buf[..12], VERSION);
        assert_eq!(buf[12], 2);
        qemu.write_all(&[3; 16])?;
        client.read_exact(&mut buf)?;
        assert_eq!(buf, [3; 16]);
        if protocol != VERSION {
            drop(client);
            client = TcpStream::connect(addr)?;
            client.set_read_timeout(Some(Duration::from_secs(2)))?;
            client.read_exact(&mut buf[..12])?;
            client.write_all(protocol)?;
            client.read_exact(&mut buf[..4])?;
            client.read_exact(&mut buf)?;
            assert_eq!(buf, [3; 16]);
        }
        client.write_all(&[4; 16])?;
        qemu.read_exact(&mut buf)?;
        assert_eq!(buf, [4; 16]);
        assert!(TcpStream::connect(addr).is_err());
        qemu.write_all(&[0; 4])?;
        client.read_exact(&mut buf[..4])?;
        assert_eq!(buf[..4], [0; 4]);
        drop(lease);
        assert_eq!(client.read(&mut buf)?, 0);
        Ok(())
    }
}
