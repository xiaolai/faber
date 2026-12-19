use super::{faber_provision_linux_isolation_v1, owned, text};
use std::ffi::c_char;
const GIB: u64 = 1 << 30;
#[no_mangle]
pub extern "C" fn faber_provision_ram_v1(ceiling: u64, baseline: u64, overhead: u64) -> usize {
    let share = ceiling.saturating_sub(baseline) / 2;
    (share.saturating_sub(overhead) / GIB).clamp(1, 4) as usize
}
#[repr(C)]
pub struct Capacity {
    cpu: isize,
    memory: isize,
    disk: isize,
}
#[no_mangle]
pub extern "C" fn faber_provision_capacity_v1(
    cpu: isize,
    memory: isize,
    disk: isize,
    managed: bool,
) -> Capacity {
    Capacity {
        cpu: cpu.clamp(1, 16),
        memory: memory.clamp(if managed { 1 } else { 2 }, 64),
        disk: disk.clamp(16, 512),
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_headroom_v1(
    heavy: bool,
    clones: isize,
    baseline: i64,
    each: i64,
) -> i64 {
    let additional = (clones.max(0) as i64).saturating_add(i64::from(heavy));
    baseline.saturating_add(each.saturating_mul(additional))
}
/// # Safety
/// Both strings must be NUL terminated for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_desktop_v1(
    instance: *const c_char,
    dev: *const c_char,
) -> u8 {
    let (instance, dev) = unsafe { (text(instance), text(dev)) };
    match instance.strip_prefix(dev).unwrap_or(instance) {
        "faber-linux-gnome" => 1,
        "faber-linux-kde" => 2,
        _ => 0,
    }
}
fn render(template: &str, desktop: &str, ram: isize) -> Option<String> {
    if !matches!(desktop, "gnome" | "kde")
        || missing(template, desktop).is_some()
        || !faber_provision_linux_isolation_v1(
            template.contains("@FABER_DESKTOP@"),
            template.contains("/etc/faber-desktop"),
            template.contains("mounts: []"),
            template.contains("forwardAgent: false"),
        )
    {
        return None;
    }
    Some(
        template
            .replace("@FABER_DESKTOP@", desktop)
            .replace("memory: \"1GiB\"", &format!("memory: \"{ram}GiB\"")),
    )
}
/// # Safety
/// Both strings must be NUL terminated. Release output with faber_provision_release_v1.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_render_v1(
    template: *const c_char,
    desktop: *const c_char,
    ram: isize,
) -> *mut c_char {
    owned(unsafe { render(text(template), text(desktop), ram) })
}
fn tart(line: &str) -> Option<(&str, String)> {
    let fields: Vec<_> = line.split_ascii_whitespace().collect();
    if fields.len() < 2 {
        return None;
    }
    let index = usize::from(matches!(
        fields[0].to_ascii_lowercase().as_str(),
        "local" | "oci"
    ));
    let name = fields[index];
    if matches!(name.to_ascii_lowercase().as_str(), "name" | "source") {
        return None;
    }
    let state = fields
        .iter()
        .rev()
        .map(|v| v.to_ascii_lowercase())
        .find(|s| matches!(s.as_str(), "running" | "paused" | "suspended" | "stopped"))
        .unwrap_or_else(|| "unknown".to_string());
    Some((name, state))
}
/// # Safety
/// Input must be a NUL terminated line. Free with faber_provision_release_v1.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_tart_v1(line: *const c_char) -> *mut c_char {
    owned(tart(unsafe { text(line) }).map(|(name, state)| format!("{name}\t{state}")))
}
/// # Safety
/// Input must be a NUL terminated platform name.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_target_v1(platform: *const c_char) -> u8 {
    match unsafe { text(platform) } {
        "web" => 1,
        "linux" => 2,
        "macos" => 3,
        "windows" => 4,
        "ios" => 5,
        "android" => 6,
        "harmony" => 7,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_provision_guest_memory_v1(
    count: usize,
    valid: bool,
    measured: bool,
    ram: u64,
) -> bool {
    count == 1 && valid && (!measured || (1..=1024 * GIB).contains(&ram))
}
#[test]
fn resource_boundaries() {
    assert_eq!(faber_provision_ram_v1(0, GIB, GIB), 1);
    assert_eq!(faber_provision_ram_v1(10 * GIB, 2 * GIB, GIB), 3);
    assert_eq!(
        faber_provision_headroom_v1(true, isize::MAX, 16, 10),
        i64::MAX
    );
    assert!(render("@FABER_DESKTOP@", "gnome", 4).is_none());
    assert_eq!(
        tart("local guest hvf running").unwrap(),
        ("guest", "running".into())
    );
    assert!(tart("Source Name Size").is_none());
}

fn missing(yaml: &str, desktop: &str) -> Option<String> {
    let common = ["sway", "grim", "ydotool", "python3-gi", "fonts-noto-cjk"];
    let required: &[&str] = match desktop {
        "gnome" => &[
            "ExecStart=/usr/bin/gnome-shell ",
            "faber-shell.service",
            "/etc/faber-native-shell",
            "org.gnome.Shell",
        ],
        "kde" => &[
            "ExecStart=/usr/bin/kwin_wayland ",
            "faber-shell.service",
            "/etc/faber-native-shell",
            "/usr/bin/plasmashell",
        ],
        _ => &[],
    };
    let absent = |item: &&&str| !yaml.contains(**item);
    let mut missing: Vec<_> = common.iter().filter(absent).copied().collect();
    let shared = missing.is_empty();
    missing.extend(required.iter().filter(absent).copied());
    let valid = super::faber_provision_vm_required_v1(
        shared,
        desktop == "gnome",
        desktop == "kde",
        missing.is_empty(),
    );
    (!valid).then(|| missing.join(", "))
}
/// # Safety
/// The YAML and profile are NUL terminated. Release the optional result once.
#[no_mangle]
pub unsafe extern "C" fn faber_provision_missing_v1(
    yaml: *const c_char,
    desktop: *const c_char,
) -> *mut c_char {
    owned(unsafe { missing(text(yaml), text(desktop)) })
}
#[test]
fn desktop_packages() {
    let common = "sway grim ydotool python3-gi fonts-noto-cjk";
    assert!(missing(common, "").is_none());
    assert!(missing(common, "gnome").unwrap().contains("gnome-shell"));
    assert!(missing(common, "kde").unwrap().contains("plasmashell"));
}
