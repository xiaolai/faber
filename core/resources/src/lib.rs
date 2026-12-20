//! Deterministic host resource decisions. The caller holds the inventory lock.
pub mod budget;
pub mod interaction;
pub mod lease_workflow;
pub mod lifecycle;
pub mod scheduling;
pub mod startup;
pub use lifecycle::*;
#[no_mangle]
pub extern "C" fn faber_admission_v1(
    pressure: u8,
    heavy: u8,
    active: u64,
    slots: u64,
    reserved: u64,
    request: u64,
    limit: u64,
    disk: u8,
    available: u64,
    required: u64,
) -> u8 {
    if pressure >= 2 {
        1
    } else if heavy != 0 && active >= slots {
        2
    } else if reserved.saturating_add(request) > limit {
        3
    } else if disk == 0 {
        0
    } else if disk != 2 {
        4
    } else if available < required {
        5
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn faber_evictable_v1(pressure: u8, background: u8, suspended: u8, web: u8) -> u8 {
    u8::from(matches!(pressure, 1 | 2) && background == 1 && suspended == 0 && web == 0)
}

#[no_mangle]
pub extern "C" fn faber_evict_before_v1(
    pressure: u8,
    priority: u64,
    last_use: u64,
    other_priority: u64,
    other_last_use: u64,
) -> u8 {
    if pressure == 2 {
        u8::from((priority, last_use) < (other_priority, other_last_use))
    } else {
        u8::from(last_use < other_last_use)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn priority_and_boundaries() {
        let evaluate = |p, h, ram, disk, available| {
            faber_admission_v1(p, h, 1, 1, 10, ram, 20, disk, available, 30)
        };
        assert_eq!(evaluate(2, 1, 11, 1, 0), 1);
        assert_eq!(evaluate(1, 1, 11, 1, 0), 2);
        assert_eq!(evaluate(0, 0, u64::MAX, 1, 0), 3);
        assert_eq!(evaluate(0, 0, 10, 1, 0), 4);
        assert_eq!(evaluate(0, 0, 10, 2, 29), 5);
        assert_eq!(evaluate(0, 0, 10, 2, 30), 0);
        assert_eq!(evaluate(0, 0, 10, 0, 0), 0);
    }
    #[test]
    fn foreground_web_suspended_and_lru() {
        for bits in 0..8 {
            let allowed = faber_evictable_v1(1, bits & 1, (bits >> 1) & 1, bits >> 2);
            assert_eq!(allowed, u8::from(bits == 1));
        }
        assert_eq!(faber_evict_before_v1(1, 0, 9, u64::MAX, 8), 0);
        assert_eq!(faber_evict_before_v1(2, 0, 9, u64::MAX, 8), 1);
        assert_eq!(faber_evict_before_v1(2, 0, 9, 0, 9), 0);
    }
}
