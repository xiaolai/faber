//! Workbench evidence sequence shared by CLI and MCP. Only a complete trace
//! with one initial observation and one per distinct route can succeed.
#[no_mangle]
pub extern "C" fn faber_smoke_confirm_v1(
    owned: bool,
    identity: bool,
    stable: bool,
    verified: bool,
    frame: bool,
    distinct: bool,
) -> bool {
    owned && identity && stable && verified && frame && distinct
}
#[no_mangle]
pub extern "C" fn faber_smoke_observe_v1(
    session: bool,
    epoch: bool,
    platform: bool,
    complete: bool,
    sampled: bool,
) -> u8 {
    if !session || !epoch || !platform {
        0
    } else if complete && !sampled {
        1
    } else {
        2
    }
}
pub fn loopstep(stage: u8, web: bool, first: bool) -> u8 {
    match stage {
        0 => 1,
        1 => 2,
        2 => 3,
        3 if web && !first => 4,
        3 | 4 => 5,
        5 => 6,
        6 => 7,
        _ => 0,
    }
}
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Evidence {
    method: u8,
    ok: bool,
    route: usize,
}
fn valid(rows: &[Evidence], routes: usize, web: bool) -> bool {
    if routes == 0 || routes > rows.len() || !rows.iter().all(|e| e.ok) {
        return false;
    }
    let mut it = rows.iter();
    let mut take = |method, route| {
        it.next()
            .is_some_and(|e| e.method == method && e.route == route)
    };
    // manifest, idle session inventory
    if !take(1, 0) || !take(2, 0) {
        return false;
    }
    for route in 0..=routes {
        let first = route == 0;
        let mut stage = loopstep(0, web, first);
        loop {
            let ok = match stage {
                1 if first => take(3, 0) && take(4, 0), // session.start + media.subscribe
                1 => take(5, route),                    // target.set
                2 => take(6, route),                    // media.preview
                3 => take(7, route),                    // inspect
                4 => take(8, route),                    // route.observed
                5 => take(9, route),                    // audit.run
                6 if route == routes => take(10, 0),    // session.stop
                6 => break,
                7 => break,
                _ => return false,
            };
            if !ok {
                return false;
            }
            stage = loopstep(stage, web, first);
        }
    }
    it.next().is_none()
}
/// # Safety
/// The borrowed trace contains count initialized rows.
#[no_mangle]
pub unsafe extern "C" fn faber_smoke_trace_v1(
    rows: *const Evidence,
    count: usize,
    routes: usize,
    web: bool,
) -> bool {
    if rows.is_null() || count > isize::MAX as usize / std::mem::size_of::<Evidence>() {
        return false;
    }
    valid(
        unsafe { std::slice::from_raw_parts(rows, count) },
        routes,
        web,
    )
}
#[test]
fn all_steps_and_route_ownership_required() {
    let rows: Vec<_> = [1, 2, 3, 4, 6, 7, 9, 5, 6, 7, 8, 9, 5, 6, 7, 8, 9, 10]
        .into_iter()
        .enumerate()
        .map(|(i, method)| Evidence {
            method,
            ok: true,
            route: match i {
                7..=11 => 1,
                12..=16 => 2,
                _ => 0,
            },
        })
        .collect();
    assert!(valid(&rows, 2, true));
    for i in 0..rows.len() {
        let mut copy = rows.clone();
        copy[i].ok = false;
        assert!(!valid(&copy, 2, true));
        copy.remove(i);
        assert!(!valid(&copy, 2, true));
    }
    let mut replay = rows.clone();
    for e in &mut replay[12..=16] {
        e.route = 1
    }
    assert!(!valid(&replay, 2, true));
    let native: Vec<_> = rows.into_iter().filter(|e| e.method != 8).collect();
    assert!(valid(&native, 2, false));
    assert!(!valid(&native, 2, true));
    assert!(!valid(&native, 1, false));
}

/// # Safety
/// The buffer must be readable for len bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_smoke_digest_v1(p: *const u8, len: usize) -> bool {
    !p.is_null()
        && len == 64
        && unsafe { std::slice::from_raw_parts(p, len) }
            .iter()
            .all(u8::is_ascii_hexdigit)
}
