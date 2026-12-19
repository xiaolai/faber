//! Guest costs and preflight ordering. The host supplies a locked snapshot.
const MIB: u64 = 1 << 20;
const GIB: u64 = 1 << 30;
#[repr(C)]
#[derive(Debug, PartialEq)]
pub struct Cost {
    pub ram: u64,
    pub disk: u64,
}

pub fn charge(platform: u8, remote: bool) -> u8 {
    match platform {
        1 | 4 if remote => 0,
        1 | 4 | 5 => 1,
        7 => 3,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_workload_cost_v1(kind: u8) -> Cost {
    let (ram, disk) = match kind {
        0 => (256, 256),
        1 => (512, 256),
        5 => (768, 384),
        _ => (1024, 512),
    };
    Cost {
        ram: ram * MIB,
        disk: disk * MIB,
    }
}
#[no_mangle]
pub extern "C" fn faber_guest_cost_v1(
    platform: u8,
    remote: bool,
    custom: bool,
    bytes: u64,
) -> Cost {
    let ram = |base| if custom { bytes } else { base };
    match charge(platform, remote) {
        0 => Cost { ram: 0, disk: 0 },
        1 => Cost {
            ram: ram(8 * GIB).saturating_add(GIB),
            disk: 10 * GIB,
        },
        2 => Cost {
            ram: ram(2 * GIB).saturating_add(GIB / 2),
            disk: 4 * GIB,
        },
        _ => {
            let default = faber_workload_cost_v1(5);
            Cost {
                ram: ram(default.ram),
                disk: default.disk,
            }
        }
    }
}
#[no_mangle]
pub extern "C" fn faber_guest_heavy_v1(platform: u8, bytes: u64) -> bool {
    bytes > 0 && charge(platform, false) == 1
}
#[no_mangle]
pub extern "C" fn faber_guest_ceiling_v1(ram: u64) -> u64 {
    (ram / 5 * 3 + ram % 5 * 3 / 5).min(ram.saturating_sub(10 * GIB))
}
#[no_mangle]
pub extern "C" fn faber_guest_slots_v1(ceiling: u64, maximum: i64) -> usize {
    (ceiling.saturating_sub(2 * GIB) / (9 * GIB)).min(maximum.clamp(0, 2) as u64) as usize
}
pub fn reuse(existing: bool, suspended: bool) -> u8 {
    if !existing {
        2
    } else {
        u8::from(suspended)
    }
}
pub fn budget(unknown: bool, ram: bool, slots: bool, internal: bool, disk: bool) -> u8 {
    [unknown, ram, slots, internal, disk]
        .iter()
        .position(|v| *v)
        .map_or(0, |i| i as u8 + 1)
}
pub fn queue(
    disk: u8,
    pressure: bool,
    foreground: bool,
    slots: bool,
    ram: bool,
    internal: bool,
    storage: bool,
) -> u8 {
    [
        disk == 1,
        disk != 0,
        pressure,
        foreground,
        slots,
        ram,
        internal,
        storage,
    ]
    .iter()
    .position(|v| *v)
    .map_or(0, |i| i as u8 + 6)
}
#[repr(C)]
pub struct Request {
    existing: bool,
    suspended: bool,
    heavy: bool,
    measured: bool,
    conflict: bool,
    host: Cost,
    guest: Cost,
    used: Cost,
    limits: Cost,
    ceiling: u64,
    growth: u64,
    slots: u64,
}
#[repr(C)]
pub struct Plan {
    pub incremental: Cost,
    pub usable: u64,
    pub required: u64,
    pub heavy: bool,
    pub decision: u8,
    pub conflict: bool,
    pub busy_ram: bool,
    pub busy_disk: bool,
}
#[no_mangle]
pub extern "C" fn faber_budget_plan_v1(r: Request) -> Plan {
    let use_mode = reuse(r.existing, r.suspended);
    let incremental = Cost {
        ram: if use_mode > 0 { r.host.ram } else { 0 },
        disk: if use_mode == 2 { r.host.disk } else { 0 },
    };
    let usable = r.ceiling.saturating_sub(2 * GIB);
    let required = (16 * GIB)
        .saturating_add(r.growth)
        .saturating_add(incremental.disk)
        .saturating_add(r.guest.disk);
    let decision = budget(
        !r.measured && (r.guest.ram == 0 || r.guest.disk == 0),
        !r.existing && r.host.ram > usable,
        !r.existing && r.heavy && r.slots == 0,
        r.guest.ram > r.limits.ram,
        r.guest.disk > r.limits.disk,
    );
    Plan {
        incremental,
        usable,
        required,
        heavy: r.heavy && use_mode > 0,
        decision,
        conflict: r.conflict,
        busy_ram: r.used.ram.saturating_add(r.guest.ram) > r.limits.ram,
        busy_disk: r.used.disk.saturating_add(r.guest.disk) > r.limits.disk,
    }
}
#[no_mangle]
pub extern "C" fn faber_budget_result_v1(p: Plan, known: bool, free: u64, admission: u8) -> u8 {
    if p.decision != 0 {
        return p.decision;
    }
    let disk = if !known {
        1
    } else if free < p.required {
        2
    } else {
        0
    };
    queue(
        disk,
        admission == 1,
        p.conflict,
        admission == 2,
        admission == 3,
        p.busy_ram,
        p.busy_disk,
    )
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn remote_desktops_are_not_local_vms() {
        for platform in [1, 4] {
            assert_eq!(
                faber_guest_cost_v1(platform, true, true, u64::MAX),
                Cost { ram: 0, disk: 0 }
            );
            assert_eq!(
                faber_guest_cost_v1(platform, false, true, u64::MAX).ram,
                u64::MAX
            );
        }
        assert_eq!(faber_guest_cost_v1(5, true, false, 0).ram, 9 * GIB);
    }
    #[test]
    fn desktop_capacity() {
        assert_eq!(
            [16, 24, 32, 48, 64, 128]
                .map(|n| faber_guest_slots_v1(faber_guest_ceiling_v1(n * GIB), 2)),
            [0, 1, 1, 2, 2, 2]
        );
    }
}

#[no_mangle]
pub extern "C" fn faber_capacity_fits_v1(limit: u64, a: u64, b: u64, c: u64, d: u64) -> bool {
    [a, b, c, d]
        .into_iter()
        .try_fold(limit, u64::checked_sub)
        .is_some()
}

#[no_mangle]
pub extern "C" fn faber_capacity_v1(
    ram: bool,
    disk: bool,
    local: bool,
    platform: u8,
    full: bool,
    guest: bool,
    storage: bool,
) -> u8 {
    if !ram {
        1
    } else if !disk {
        2
    } else if local && full && charge(platform, false) == 1 {
        3
    } else if !guest {
        4
    } else if !storage {
        5
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn faber_retained_v1(holds: bool, prior: u64, requested: u64) -> u64 {
    if holds {
        prior.max(requested)
    } else {
        requested
    }
}

#[test]
fn reservation_rejects_overflow_and_ignores_local_slots_for_remote_desktops() {
    assert!(!faber_capacity_fits_v1(u64::MAX, u64::MAX, 0, 0, 1));
    assert!(faber_capacity_fits_v1(u64::MAX, u64::MAX - 3, 1, 1, 1));
    for id in [1, 4, 5] {
        assert_eq!(
            faber_capacity_v1(true, true, false, id, true, true, true),
            0
        );
        assert_eq!(faber_capacity_v1(true, true, true, id, true, true, true), 3);
        assert_eq!(
            faber_capacity_v1(true, true, false, id, true, false, true),
            4
        );
    }
}
#[no_mangle]
pub extern "C" fn faber_placement_v1(platform: u8, browser: bool, device: bool) -> u8 {
    match charge(platform, false) {
        3 if browser => 2,
        3 if device => 3,
        3 => 4,
        1 => 1,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_memory_source_v1(instance: bool, record: bool, legacy: bool) -> u8 {
    if instance {
        1
    } else if record {
        2
    } else if legacy {
        3
    } else {
        0
    }
}
pub fn memory(bytes: u64, overhead: u64) -> u64 {
    bytes.saturating_sub(overhead)
}
#[no_mangle]
pub extern "C" fn faber_guest_memory_v1(platform: u8, bytes: u64, defaults: bool) -> u64 {
    let cost = faber_guest_cost_v1(platform, false, !defaults, 0);
    let overhead = faber_guest_cost_v1(platform, false, true, 0).ram;
    memory(if defaults { cost.ram } else { bytes }, overhead)
}
