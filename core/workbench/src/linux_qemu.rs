//! Lima owns the disk and lifecycle. Faber owns the two isolated displays.
use std::ffi::{c_char, CStr};
fn plan(base: &str, supported: bool, hvf: bool) -> Option<String> {
    let display = crate::qemu_display::display_args(base);
    if crate::desktop::faber_desktop_v1(0, supported, hvf, display.is_some()) != 1 {
        return None;
    }
    Some(format!(
        "qemu-system-aarch64 -device virtio-gpu-pci,xres=1440,yres=900 -device virtio-keyboard-pci -device virtio-tablet-pci {}",
        display?.join(" ")
    ))
}

/// # Safety
/// base is a C string, buffer is writable for capacity bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_linux_qemu_plan_v1(
    base: *const c_char,
    supported: bool,
    hvf: bool,
    buffer: *mut c_char,
    capacity: usize,
) -> bool {
    if base.is_null() || buffer.is_null() {
        return false;
    }
    let Ok(base) = CStr::from_ptr(base).to_str() else {
        return false;
    };
    let Some(args) = plan(base, supported, hvf) else {
        return false;
    };
    if args.len() >= capacity {
        return false;
    }
    std::ptr::copy_nonoverlapping(args.as_ptr().cast(), buffer, args.len());
    *buffer.add(args.len()) = 0;
    true
}

fn owned(base: &str, command: &str) -> bool {
    let Some(args) = plan(base, true, true) else {
        return false;
    };
    let Some((prefix, tail)) = command.split_once(&format!("{args} ")) else {
        return false;
    };
    if !prefix.is_empty()
        && (!prefix.starts_with('/')
            || !prefix.ends_with('/')
            || prefix.contains(char::is_whitespace))
    {
        return false;
    }
    let words: Vec<_> = tail.split_ascii_whitespace().collect();
    words
        .windows(2)
        .any(|pair| pair == ["-machine", "virt,accel=hvf"])
        && words.iter().filter(|word| **word == "-machine").count() == 1
        && !words.iter().enumerate().any(|(i, w)| match *w {
            "-display" => words.get(i + 1) != Some(&"none"),
            "-vnc" | "-accel" | "-M" | "--machine" | "--vnc" | "--accel" | "--display" | "--M"
            | "-set" | "--set" | "-readconfig" | "--readconfig" | "-spice" | "--spice" | "-sdl"
            | "--sdl" | "-curses" | "--curses" | "-qmp" | "--qmp" | "-qmp-pretty"
            | "--qmp-pretty" | "-monitor" | "--monitor" | "-chardev" | "--chardev" | "-mon"
            | "--mon" | "-serial" | "--serial" | "-incoming" | "--incoming" => true,
            other => {
                other.starts_with("-set=")
                    || other.starts_with("--set=")
                    || other.starts_with("-readconfig=")
                    || other.starts_with("--readconfig=")
                    || other.starts_with("-spice=")
                    || other.starts_with("--spice=")
                    || other.starts_with("-display=")
                    || other.starts_with("--display=")
                    || other.starts_with("-vnc=")
                    || other.starts_with("--vnc=")
                    || other.starts_with("-qmp=")
                    || other.starts_with("--qmp=")
                    || other.starts_with("-qmp-pretty=")
                    || other.starts_with("--qmp-pretty=")
                    || other.starts_with("-monitor=")
                    || other.starts_with("--monitor=")
                    || other.starts_with("-chardev=")
                    || other.starts_with("--chardev=")
                    || other.starts_with("-mon=")
                    || other.starts_with("--mon=")
                    || other.starts_with("-serial=")
                    || other.starts_with("--serial=")
                    || other.starts_with("-incoming=")
                    || other.starts_with("--incoming=")
            }
        })
}

/// # Safety
/// Both arguments must point to valid C strings.
#[no_mangle]
pub unsafe extern "C" fn faber_linux_qemu_owned_v1(
    base: *const c_char,
    command: *const c_char,
) -> bool {
    if base.is_null() || command.is_null() {
        return false;
    }
    match (
        CStr::from_ptr(base).to_str(),
        CStr::from_ptr(command).to_str(),
    ) {
        (Ok(base), Ok(command)) => owned(base, command),
        _ => false,
    }
}

/// An explicit console may have no project. A partial project may never fall
/// back to a console after validation failed.
#[no_mangle]
pub extern "C" fn faber_linux_console_only_v1(managed: bool, project: bool, bundle: bool) -> bool {
    managed && !project && !bundle
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn plain_console_must_be_explicit() {
        for mask in 0..8 {
            assert_eq!(
                faber_linux_console_only_v1(mask & 1 != 0, mask & 2 != 0, mask & 4 != 0),
                mask == 1
            );
        }
    }
    #[test]
    fn isolated_hvf_only() {
        for base in [
            "/tmp/foo,bar",
            "relative",
            "/tmp/a b",
            "/tmp/../x",
            "/x;ls",
            &format!("/{}", "a".repeat(98)),
        ] {
            assert!(plan(base, true, true).is_none())
        }
        let b = "/tmp/guest";
        assert!(plan(b, false, true).is_none() && plan(b, true, false).is_none());
        let cmd = format!(
            "/bin/{} -machine virt,accel=hvf",
            plan(b, true, true).unwrap()
        );
        assert!(owned(b, &cmd));
        assert!(owned(b, &format!("{cmd} -display none")));
        assert!(!owned("/tmp/other", &cmd));
        for bad in [
            cmd.replace("hvf", "tcg"),
            cmd.replace("password=on", "password=off"),
            format!("{cmd} -vnc :1"),
            format!("{cmd} -machine virt,accel=tcg"),
            format!("fake -name {cmd}"),
            format!("wrapper {cmd}"),
            format!("{cmd} -M virt,accel=tcg"),
            format!("{cmd} --accel tcg"),
            format!("{cmd} --vnc :1"),
            format!("{cmd} -display vnc=:1"),
            format!("{cmd} -set vnc.share.password=off"),
            format!("{cmd} --set machine.0.accel=tcg"),
            format!("{cmd} -readconfig /tmp/evil.cfg"),
            format!("{cmd} --readconfig=/tmp/evil.cfg"),
            format!("{cmd} -spice port=5900"),
            format!("{cmd} --spice port=5900"),
            format!("{cmd} -sdl"),
            format!("{cmd} --sdl"),
            format!("{cmd} -curses"),
            format!("{cmd} --curses"),
            format!("{cmd} -qmp tcp:0.0.0.0:4444,server=on,wait=off"),
            format!("{cmd} --qmp unix:/tmp/evil.qmp,server=on,wait=off"),
            format!("{cmd} -qmp-pretty tcp:127.0.0.1:4445,server=on,wait=off"),
            format!("{cmd} -qmp=unix:/tmp/evil.qmp"),
            format!("{cmd} -monitor tcp:127.0.0.1:4446,server=on,wait=off"),
            format!("{cmd} --monitor stdio"),
            format!("{cmd} -monitor=none"),
            format!("{cmd} -chardev socket,id=c,path=/tmp/evil.sock,server=on,wait=off"),
            format!("{cmd} --chardev stdio,id=c"),
            format!("{cmd} -chardev=stdio,id=c"),
            format!("{cmd} -mon chardev=c,mode=control"),
            format!("{cmd} --mon chardev=c,mode=readline"),
            format!("{cmd} -mon=chardev=c"),
            format!("{cmd} -serial tcp:127.0.0.1:4447,server=on,wait=off"),
            format!("{cmd} --serial stdio"),
            format!("{cmd} -serial=stdio"),
            format!("{cmd} -incoming tcp:0.0.0.0:4448"),
            format!("{cmd} --incoming defer"),
            format!("{cmd} -incoming=defer"),
        ] {
            assert!(!owned(b, &bad));
        }
    }
}
