//! RFC 6143. One bounded, non-incremental transaction on a host-verified
//! private QEMU Unix socket. Never replay an input if the response is lost.
#![cfg(unix)]
use std::ffi::c_void;
use std::io::{Error, ErrorKind, Read, Result, Write};
use std::os::fd::FromRawFd;
use std::os::unix::net::UnixStream;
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

fn send_input(io: &mut Timed, a: &Action, text: &str) -> Result<()> {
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
                .set_write_timeout(Some(Duration::from_millis(100)))
                .is_ok()
            {
                let _ = pointer(stream, last, 0);
            }
        }
    }
    result
}

struct Timed {
    stream: UnixStream,
    deadline: Instant,
}
impl Timed {
    fn remaining(&self) -> Result<Duration> {
        self.deadline
            .checked_duration_since(Instant::now())
            .ok_or(ErrorKind::TimedOut.into())
    }
}
impl Read for Timed {
    fn read(&mut self, bytes: &mut [u8]) -> Result<usize> {
        self.remaining()?;
        self.stream.read(bytes)
    }
}
impl Write for Timed {
    fn write(&mut self, bytes: &[u8]) -> Result<usize> {
        self.remaining()?;
        self.stream.write(bytes)
    }
    fn flush(&mut self) -> Result<()> {
        Ok(())
    }
}
type Pixels = extern "C" fn(*mut c_void, u32, u32, *const u8) -> bool;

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
}
