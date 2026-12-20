//! Windows desktop launch rules. Paths are passed as UTF-8 fields. No shell.
use crate::{desktop::faber_desktop_v1, qemu_display::display_args};
use std::ffi::{c_char, CStr};

fn escaped(path: &str) -> String {
    path.replace(',', ",,")
}

fn plan(input: &str, hvf: bool) -> Option<Vec<String>> {
    let fields: Vec<_> = input.split('\n').collect();
    let [arch, accelerator, cpus, ram, port, disk, code, vars, optical, drivers, mode, pid, monitor, tag] =
        fields.as_slice()
    else {
        return None;
    };
    let secure = !vars.is_empty();
    let supported = *arch == "aarch64"
        && *accelerator == "hvf"
        && matches!(*mode, "usb" | "legacy")
        && cpus.parse::<u16>().ok()? > 0
        && ram.parse::<u32>().ok()? > 0
        && port.parse::<u16>().ok()? > 0
        && !disk.is_empty()
        && !pid.is_empty()
        && (!secure || (!code.is_empty() && tag.is_empty()));
    let prefix = monitor.strip_suffix(".qmp")?;
    let displays = display_args(prefix);
    if input.chars().any(|c| c.is_control() && c != '\n')
        || faber_desktop_v1(0, supported, hvf, displays.is_some()) != 1
    {
        return None;
    }
    let mut args = vec![];
    macro_rules! push { ($($v:expr),* $(,)?) => { $(args.push(($v).to_string());)* }; }
    push!(
        "-M",
        "virt",
        "-accel",
        "hvf",
        "-cpu",
        "host",
        "-smp",
        cpus,
        "-m",
        ram,
        "-device",
        "qemu-xhci",
        "-device",
        "usb-kbd",
        "-device",
        "usb-tablet",
        "-device",
        "ramfb"
    );
    if secure {
        // The optional PPI mapping fails on 16 KiB HVF hosts. The TIS TPM remains enabled.
        push!(
            "-drive",
            format!(
                "if=pflash,unit=0,format=raw,file={},readonly=on",
                escaped(code)
            ),
            "-drive",
            format!("if=pflash,unit=1,format=raw,file={}", escaped(vars)),
            "-drive",
            format!("if=none,id=nvm,file={},format=qcow2", escaped(disk)),
            "-device",
            "nvme,drive=nvm,serial=FaberWindows",
            "-chardev",
            format!("socket,id=chrtpm,path={prefix}.tpm"),
            "-tpmdev",
            "emulator,id=tpm0,chardev=chrtpm",
            "-device",
            "tpm-tis-device,tpmdev=tpm0,ppi=off"
        );
    } else {
        if !code.is_empty() {
            push!("-bios", code);
        }
        push!(
            "-drive",
            format!("if=virtio,file={},format=qcow2", escaped(disk))
        );
    }
    push!(
        "-netdev",
        format!("user,id=net0,hostfwd=tcp:127.0.0.1:{port}-:22"),
        "-device",
        "virtio-net-pci,netdev=net0",
        "-display",
        "none",
        "-daemonize"
    );
    if !optical.is_empty() {
        if *mode == "usb" {
            for (idx, path) in [optical, drivers]
                .into_iter()
                .enumerate()
                .filter(|(_, p)| !p.is_empty())
            {
                push!(
                    "-drive",
                    format!(
                        "if=none,id=install{idx},file={},format=raw,media=cdrom,readonly=on",
                        escaped(path)
                    ),
                    "-device",
                    format!("usb-storage,drive=install{idx}")
                );
            }
        } else {
            push!("-cdrom", optical);
        }
    }
    if !tag.is_empty() {
        push!("-loadvm", tag);
    }
    args.extend(displays?);
    push!("-pidfile", pid);
    Some(args)
}

fn owned(base: &str, command: &str) -> bool {
    let Some(displays) = display_args(base) else {
        return false;
    };
    let words: Vec<_> = command.split_ascii_whitespace().collect();
    let values = |flag: &str| -> Vec<_> {
        words
            .windows(2)
            .filter(|p| p[0] == flag)
            .map(|p| p[1])
            .collect()
    };
    let accelerated = values("-accel") == ["hvf"] && !words.iter().any(|w| w.contains("accel="));
    let isolated = values("-vnc") == [displays[1].as_str(), displays[3].as_str()]
        && values("-qmp") == [displays[5].as_str()];
    faber_desktop_v1(1, values("-cpu") == ["host"], accelerated, isolated) == 2
}

/// # Safety
/// base and command must be NUL-terminated strings.
#[no_mangle]
pub unsafe extern "C" fn faber_windows_qemu_owned_v1(
    base: *const c_char,
    command: *const c_char,
) -> bool {
    if base.is_null() || command.is_null() {
        return false;
    }
    match (
        unsafe { CStr::from_ptr(base) }.to_str(),
        unsafe { CStr::from_ptr(command) }.to_str(),
    ) {
        (Ok(base), Ok(command)) => owned(base, command),
        _ => false,
    }
}

/// # Safety
/// Input and output must be disjoint buffers valid for len and capacity bytes respectively.
#[no_mangle]
pub unsafe extern "C" fn faber_windows_qemu_v1(
    src: *const u8,
    len: usize,
    hvf: bool,
    dst: *mut u8,
    capacity: usize,
) -> usize {
    if src.is_null() || dst.is_null() || len > 65536 {
        return 0;
    }
    let Ok(input) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(src, len) }) else {
        return 0;
    };
    let Some(args) = plan(input, hvf) else {
        return 0;
    };
    let output = args.join("\n");
    if output.len() > capacity {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(output.as_ptr(), dst, output.len()) };
    output.len()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn hvf_gate_and_per_guest_displays() {
        let input="aarch64\nhvf\n4\n4096\n2222\n/drive,1\n/code\n/vars\n/win.iso\n\nusb\n/test.pid\n/tmp/t.qmp\n";
        let args = plan(input, true).unwrap();
        for value in [
            "unix:/tmp/t.share,id=share,password=on",
            "unix:/tmp/t.rfb,id=console",
            "tpm-tis-device,tpmdev=tpm0,ppi=off",
            "if=none,id=nvm,file=/drive,,1,format=qcow2",
        ] {
            assert!(args.iter().any(|s| s == value));
        }
        let cmd = args.join(" ");
        assert!(owned("/tmp/t", &cmd));
        assert!(!owned("/tmp/x", &cmd));
        for suffix in [
            " -accel tcg",
            " -M virt,accel=tcg",
            " -vnc :0",
            " -qmp stdio",
        ] {
            assert!(!owned("/tmp/t", &(cmd.clone() + suffix)));
        }
        assert!(!owned("/tmp/t", &cmd.replace(",password=on", "")));
        assert!(plan(input, false).is_none());
        for (from, to) in [
            ("hvf", "tcg"),
            ("2222", "65536"),
            ("/code", ""),
            (".qmp", ",foo.qmp"),
            ("aarch64", "invalid"),
            ("test.pid", "test\npid"),
        ] {
            assert!(plan(&input.replace(from, to), true).is_none());
        }
        assert!(plan(&(input.to_owned() + "restore"), true).is_none());
    }
}
