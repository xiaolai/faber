//! Portable comparison board and layer ordering. Native images never cross the ABI.
pub fn permit(op: u8, found: bool, guard: bool) -> bool {
    match op {
        0 => found,
        1 => found && !guard,
        2 => !found,
        3 => found || guard,
        _ => false,
    }
}

pub fn step(distance: u64, room: u64) -> u64 {
    distance.min(room)
}

fn shifted(index: usize, count: usize, delta: i64) -> usize {
    let distance = delta.unsigned_abs();
    if delta < 0 {
        index - step(distance, index as u64) as usize
    } else {
        index + step(distance, (count - index - 1) as u64) as usize
    }
}

/// Return a pre-removal gap or -1 for an invalid or stationary move.
#[no_mangle]
pub extern "C" fn faber_icon_layer_gap_v1(index: usize, count: usize, delta: i64) -> isize {
    if index >= count || count > isize::MAX as usize {
        return -1;
    }
    let to = shifted(index, count, delta);
    if to == index {
        return -1;
    }
    (to + usize::from(to > index)) as isize
}

/// # Safety
/// The caller supplies n readable indices, each naming one original layer.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_restore_order_v1(
    indices: *const usize,
    n: usize,
    count: usize,
) -> bool {
    if n != count || indices.is_null() || n > isize::MAX as usize / size_of::<usize>() {
        return false;
    }
    let rows = unsafe { std::slice::from_raw_parts(indices, n) };
    let mut seen = vec![false; n];
    let valid = rows
        .iter()
        .all(|&i| i < n && !std::mem::replace(&mut seen[i], true));
    permit(1, valid, rows.iter().copied().eq(0..n))
}

#[repr(C)]
#[derive(Debug, Default)]
pub struct Plan {
    count: usize,
    selection: usize,
    toggle: usize,
    ok: bool,
}

fn plan(
    op: u8,
    flags: &[u8],
    target: usize,
    selected: usize,
    delta: i64,
) -> Option<(Plan, Vec<usize>)> {
    let n = flags.len();
    let known = target < n;
    let mut order: Vec<_> = (0..n).collect();
    let mut focus = (selected < n).then_some(selected);
    let mut toggle = n + 1;
    match op {
        0 => order.sort_by_key(|&i| flags[i] & 1 == 0),
        1 if permit(0, known, false) => focus = Some(target),
        2 if permit(0, known, false) => toggle = target,
        3 if permit(1, known, n == 1 && flags[0] & 2 != 0) => {
            order.remove(target);
        }
        4 => order.retain(|&i| permit(3, flags[i] & 1 != 0, flags[i] & 2 != 0)),
        5 | 6 if permit(2, known, false) => {
            order.push(n);
            if op == 6 {
                focus = Some(n);
            }
        }
        7 if permit(2, flags.iter().any(|f| f & 2 != 0), false) => order.insert(0, n),
        8 if permit(0, known, false) => {
            let to = shifted(target, n, delta);
            order.remove(target);
            order.insert(to, target);
        }
        9 => focus = None,
        _ => return None,
    }
    let selection = focus
        .and_then(|id| order.iter().position(|&v| v == id))
        .unwrap_or(order.len());
    Some((
        Plan {
            count: order.len(),
            selection,
            toggle,
            ok: true,
        },
        order,
    ))
}

/// # Safety
/// The caller supplies n flag bytes (pin=1, live=2), and separate writable
/// storage for n+1 indices. Source index n denotes the host's new record.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_compare_v1(
    op: u8,
    flags: *const u8,
    n: usize,
    target: usize,
    selected: usize,
    delta: i64,
    out: *mut usize,
) -> Plan {
    if (n != 0 && flags.is_null()) || out.is_null() || n >= isize::MAX as usize / size_of::<usize>()
    {
        return Plan::default();
    }
    let rows = if n == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(flags, n) }
    };
    let Some((result, order)) = plan(op, rows, target, selected, delta) else {
        return Plan::default();
    };
    unsafe { std::ptr::copy_nonoverlapping(order.as_ptr(), out, order.len()) };
    result
}

/// Decides whether `StudioViewModel.updateComparison` must read persisted state from disk
/// even when autosave is disabled (explicit reload with `comparisonFile == nil`).
#[no_mangle]
pub extern "C" fn faber_icon_compare_initial_load_v1(
    reload: bool,
    has_comparison_file: bool,
) -> bool {
    reload && !has_comparison_file
}

/// Decides how a comparison tile's image source is hydrated:
/// `row_kind`: 0 = liveStudio, 1 = snapshot, 2 = projectIcon, 3 = importedFile.
/// Returns: 0 = liveStudio, 1 = reuseCached, 2 = unavailable, 3 = snapshot,
/// 4 = discoveredProjectIcon, 5 = importedFile.
#[no_mangle]
pub extern "C" fn faber_icon_compare_hydrate_source_v1(
    row_kind: u8,
    reload: bool,
    has_cached_matching_image: bool,
    has_url: bool,
    decoded_image: bool,
    matches_discovered_project_icon: bool,
) -> u8 {
    if row_kind == 0 {
        return 0;
    }
    if !reload && has_cached_matching_image {
        return 1;
    }
    if !has_url || !decoded_image {
        return 2;
    }
    match row_kind {
        1 => 3,
        2 if matches_discovered_project_icon => 4,
        _ => 5,
    }
}

/// Computes the next strictly monotonic snapshot number from existing snapshot indices.
/// Returns `0` on `u64::MAX` saturation so the host falls back to a unique UUID label.
///
/// # Safety
/// If `count > 0`, `existing` must point to `count` readable `u64` values.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_compare_next_snapshot_number_v1(
    existing: *const u64,
    count: usize,
) -> u64 {
    if count == 0 || existing.is_null() {
        return 1;
    }
    let slice = unsafe { std::slice::from_raw_parts(existing, count) };
    let maximum = slice.iter().copied().max().unwrap_or(0);
    maximum.checked_add(1).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn order_and_selection() {
        assert_eq!(plan(0, &[0, 1, 0, 1], 4, 4, 0).unwrap().1, [1, 3, 0, 2]);
        assert_eq!(plan(4, &[2, 0, 1], 3, 1, 0).unwrap().0.selection, 2);
        assert_eq!(plan(4, &[2, 0, 1], 3, 2, 0).unwrap().0.selection, 1);
        assert!(plan(3, &[2], 0, 0, 0).is_none());
        assert!(plan(5, &[1], 0, 0, 0).is_none());
        assert!(plan(7, &[2], 1, 0, 0).is_none());
        assert!(plan(3, &[], 0, 0, 0).is_none());
        assert_eq!(plan(6, &[], 0, 0, 0).unwrap().0.selection, 0);
    }

    #[test]
    fn comparison_hydration_and_monotonic_snapshots() {
        assert!(faber_icon_compare_initial_load_v1(true, false));
        assert!(!faber_icon_compare_initial_load_v1(true, true));
        assert!(!faber_icon_compare_initial_load_v1(false, false));

        assert_eq!(faber_icon_compare_hydrate_source_v1(0, true, false, false, false, false), 0);
        assert_eq!(faber_icon_compare_hydrate_source_v1(1, false, true, true, false, false), 1);
        assert_eq!(faber_icon_compare_hydrate_source_v1(1, true, true, true, false, false), 2);
        assert_eq!(faber_icon_compare_hydrate_source_v1(1, true, false, true, true, false), 3);
        assert_eq!(faber_icon_compare_hydrate_source_v1(2, true, false, true, true, true), 4);
        assert_eq!(faber_icon_compare_hydrate_source_v1(2, true, false, true, true, false), 5);

        unsafe {
            assert_eq!(faber_icon_compare_next_snapshot_number_v1(std::ptr::null(), 0), 1);
            let nums = [1u64, 5, 3];
            assert_eq!(faber_icon_compare_next_snapshot_number_v1(nums.as_ptr(), nums.len()), 6);
            let max_nums = [u64::MAX];
            assert_eq!(
                faber_icon_compare_next_snapshot_number_v1(max_nums.as_ptr(), max_nums.len()),
                0
            );
        }
    }

    #[test]
    fn all_gaps() {
        for n in 1..24 {
            for i in 0..n {
                for delta in [i64::MIN, -1, 0, 1, i64::MAX] {
                    let to = (i as i128 + delta as i128).clamp(0, n as i128 - 1) as usize;
                    let gap = faber_icon_layer_gap_v1(i, n, delta);
                    assert_eq!(
                        gap,
                        if to == i {
                            -1
                        } else {
                            (to + usize::from(to > i)) as isize
                        }
                    );
                    let (p, order) = plan(8, &vec![0; n], i, i, delta).unwrap();
                    assert_eq!((p.selection, order[to]), (to, i));
                }
            }
        }
    }
}
