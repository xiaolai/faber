//! Native audit and harvest receipt policy. The caller owns file and process I/O.
#[no_mangle]
pub extern "C" fn faber_harvest_exit_v1(unknown: bool, drift: bool, dry: bool) -> i32 {
    match (unknown, drift, dry) {
        (true, _, _) => 3,
        (false, true, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_harvest_consistent_v1(
    exit: bool,
    mode: bool,
    unknown: bool,
    coverage: bool,
    sources: bool,
) -> bool {
    exit && mode && (unknown || (coverage && sources))
}
#[no_mangle]
pub extern "C" fn faber_harvest_decodable_v1(exit: i32, output: bool) -> bool {
    output && matches!(exit, 0 | 2 | 3)
}
#[no_mangle]
pub extern "C" fn faber_missing_pack_exit_v1(rubric: bool, source: bool, live: bool) -> i32 {
    if rubric && !source && !live {
        0
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_grade_v1(pass: bool, fail: bool, infra: bool) -> u8 {
    if fail || infra {
        2
    } else {
        u8::from(pass)
    }
}
#[no_mangle]
pub extern "C" fn faber_rule_rank_v1(id: bool, alias: bool, scoped: bool, engine: bool) -> u8 {
    if id || alias {
        2
    } else {
        u8::from(scoped && engine)
    }
}
#[no_mangle]
pub extern "C" fn faber_rule_scope_v1(start: bool, end: bool, valid: bool, applies: bool) -> u8 {
    if !valid || (!start && end) {
        0
    } else if start && !applies {
        2
    } else {
        1
    }
}

/// # Safety
/// Each input points to a readable UTF-8 buffer of the given length for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_rule_search_v1(
    value: *const u8,
    n: usize,
    term: *const u8,
    m: usize,
) -> bool {
    if m == 0 {
        return true;
    }
    if n == 0 {
        return false;
    }
    if value.is_null() || term.is_null() || n > isize::MAX as usize || m > isize::MAX as usize {
        return false;
    }
    let v = unsafe { std::slice::from_raw_parts(value, n) };
    let t = unsafe { std::slice::from_raw_parts(term, m) };
    match (std::str::from_utf8(v), std::str::from_utf8(t)) {
        (Ok(v), Ok(t)) => v.to_lowercase().contains(&t.trim().to_lowercase()),
        _ => false,
    }
}

/// A standalone adapter must have its matching executable. Never replace a user wrapper.
#[no_mangle]
pub extern "C" fn faber_helper_plan_v1(
    linked: bool,
    needed: bool,
    executable: bool,
    exists: bool,
    owned: bool,
) -> u8 {
    match (linked, needed, executable, exists, owned) {
        (false, ..) | (_, false, ..) => 0,
        (_, _, true, false, _) => 1,
        (_, _, true, true, true) => 2,
        _ => 3,
    }
}

#[no_mangle]
pub extern "C" fn faber_project_root_v1(yaml: bool, lock: bool, git: bool, top: bool) -> u8 {
    if yaml || lock {
        1
    } else if git || top {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_orphan_pin_v1(release: bool, hash: bool) -> bool {
    release || hash
}
#[no_mangle]
pub extern "C" fn faber_valid_pack_v1(platform: bool, rules: bool) -> bool {
    platform && rules
}
#[no_mangle]
pub extern "C" fn faber_pack_binding_v1(present: bool, occupied: bool) -> bool {
    crate::guidelines::binding(present, occupied) == 1
}
#[no_mangle]
pub extern "C" fn faber_registry_source_v1(explicit: bool, pin: bool, stacks: bool) -> u8 {
    if !explicit {
        0
    } else if pin && stacks {
        1
    } else {
        2
    }
}
#[no_mangle]
pub extern "C" fn faber_registry_directory_v1(dir: bool, crosswalk: bool, web: bool) -> bool {
    dir && (crosswalk || web)
}
#[no_mangle]
pub extern "C" fn faber_contrast_plan_v1(
    stable: bool,
    unstable: bool,
    finished: bool,
    measured: bool,
) -> u8 {
    if !stable || unstable {
        0
    } else if !finished {
        1
    } else if measured {
        2
    } else {
        0
    }
}

/// Returns the first highest ranked match or count when there is no match.
///
/// # Safety
/// The caller supplies count readable bytes for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn faber_rule_selection_v1(ranks: *const u8, count: usize) -> usize {
    if ranks.is_null() || count == 0 || count > isize::MAX as usize {
        return count;
    }
    let ranks = unsafe { std::slice::from_raw_parts(ranks, count) };
    let mut best = 0;
    let mut selected = count;
    for (index, &rank) in ranks.iter().enumerate() {
        if rank > best {
            best = rank;
            selected = index
        }
    }
    selected
}

#[test]
fn first_best_match_wins() {
    for (ranks, expected) in [
        (vec![1, 2, 2], 1),
        (vec![0, 0], 2),
        (vec![], 0),
        (vec![2, 1], 0),
    ] {
        assert_eq!(
            unsafe { faber_rule_selection_v1(ranks.as_ptr(), ranks.len()) },
            expected
        );
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn unicode_match_and_whitespace() {
        let value = "图标 Größe";
        for term in ["  Größe  ", "图标", "GRÖßE", " "] {
            assert!(unsafe {
                faber_rule_search_v1(value.as_ptr(), value.len(), term.as_ptr(), term.len())
            });
        }
    }
    #[test]
    fn malformed_harvest_receipts() {
        assert!(!faber_harvest_decodable_v1(1, true));
        assert!(!faber_harvest_decodable_v1(0, false));
        assert!(!faber_harvest_consistent_v1(true, true, false, true, false));
    }
}
