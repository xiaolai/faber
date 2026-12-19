//! Cross-host runtime and RPC contract decisions.
pub fn action(shape: bool, allowed: bool, required: bool) -> u8 {
    match (shape, allowed, required) {
        (false, ..) => 1,
        (_, false, _) => 2,
        (_, _, false) => 3,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_receipt_v1(
    identity: bool,
    rejected: bool,
    verified: bool,
    linked: bool,
) -> bool {
    identity && linked && !(rejected && verified)
}
#[no_mangle]
pub extern "C" fn faber_snapshot_v1(
    identity: bool,
    timed: bool,
    bracket: bool,
    skew: bool,
) -> bool {
    identity && timed && (!bracket || skew)
}
#[no_mangle]
pub extern "C" fn faber_proof_requirement_v1(
    valid: bool,
    passed: bool,
    quarantine: bool,
    incompatible: bool,
) -> u8 {
    match (valid, passed, quarantine, incompatible) {
        (false, ..) => 1,
        (true, _, true, true) => 3,
        (true, true, false, _) => 0,
        _ => 2,
    }
}
#[no_mangle]
pub extern "C" fn faber_remote_guest_v1(
    mac: bool,
    windows: bool,
    external: bool,
    vm: bool,
    start: bool,
    interactive: bool,
) -> bool {
    external && (mac || windows) && (start || (interactive && (mac || !vm)))
}
pub fn member(op: u8, flags: [bool; 6]) -> bool {
    match op {
        0 => flags[0],
        1 => flags[1],
        2 => flags[1] || flags[2],
        3..=6 => flags[usize::from(op) - 1],
        _ => false,
    }
}
#[no_mangle]
pub extern "C" fn faber_mobile_match_v1(
    managed: bool,
    absent: bool,
    prior: bool,
    legacy: bool,
    fingerprint: bool,
    stamps: bool,
) -> bool {
    if managed {
        fingerprint && stamps
    } else {
        absent && !prior && legacy
    }
}
#[no_mangle]
pub extern "C" fn faber_log_sequence_v1(previous: u64, seq: u64, end: u64) -> bool {
    previous < seq && seq <= end
}
#[no_mangle]
pub extern "C" fn faber_action_retry_v1(stale: bool) -> u8 {
    u8::from(stale)
}

#[repr(C)]
pub struct Pair {
    pub present: bool,
    pub count: usize,
    pub x: f64,
    pub y: f64,
}
impl Pair {
    fn valid(&self) -> bool {
        !self.present || (self.count == 2 && self.x.is_finite() && self.y.is_finite())
    }
}
#[repr(C)]
pub struct Action {
    pub op: u8,
    pub reference: bool,
    pub valid_ref: bool,
    pub target: bool,
    pub empty_target: bool,
    pub text: bool,
    pub key: bool,
    pub empty_key: bool,
    pub duration: bool,
    pub norm: Pair,
    pub xy: Pair,
    pub end: Pair,
    pub delta: Pair,
}
#[no_mangle]
pub extern "C" fn faber_action_shape_v1(a: Action) -> u8 {
    let selectors = [a.reference, a.target, a.norm.present, a.xy.present]
        .into_iter()
        .filter(|v| *v)
        .count();
    let shape = selectors <= 1
        && (!a.reference || a.valid_ref)
        && !a.empty_target
        && [&a.norm, &a.xy, &a.end, &a.delta]
            .into_iter()
            .all(Pair::valid)
        && (!a.norm.present
            || ((0.0..=1.0).contains(&a.norm.x) && (0.0..=1.0).contains(&a.norm.y)));
    let allowed = (selectors == 0 || matches!(a.op, 1..=4))
        && (!a.end.present || a.op == 3)
        && (!a.delta.present || a.op == 2)
        && (!a.text || a.op == 4)
        && (!a.key || a.op == 5)
        && (!a.duration || matches!(a.op, 3 | 7));
    let required = match a.op {
        1 => selectors == 1,
        2 => a.delta.present,
        3 => a.xy.present && a.end.present,
        4 => a.text,
        5 => a.key && !a.empty_key,
        6 => true,
        7 => a.duration,
        _ => false,
    };
    action(shape, allowed, required)
}

#[no_mangle]
pub extern "C" fn faber_inspect_request_v1(session: bool, timeout: u64, limit: i64) -> bool {
    session && timeout > 0 && (1..=200).contains(&limit)
}
#[no_mangle]
pub extern "C" fn faber_inspect_rect_v1(x: f64, y: f64, w: f64, h: f64) -> bool {
    [x, y, w, h].into_iter().all(f64::is_finite) && w >= 0. && h >= 0.
}
#[no_mangle]
pub extern "C" fn faber_inspect_image_v1(path: bool, count: usize, x: i64, y: i64) -> bool {
    path && count == 2 && (1..=65535).contains(&x) && (1..=65535).contains(&y)
}
#[no_mangle]
pub extern "C" fn faber_inspect_frame_v1(
    count: usize,
    finite: bool,
    som: bool,
    dimensions: bool,
    same: bool,
) -> u8 {
    if count != 6 || !finite {
        1
    } else if som && (!dimensions || same) {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_logs_valid_v1(count: usize, next: u64, after: u64) -> bool {
    count <= 200 && next >= after
}
/// # Safety
/// Reads len bytes of the borrowed string.
#[no_mangle]
pub unsafe extern "C" fn faber_inspect_token_v1(
    data: *const u8,
    len: usize,
    digest: bool,
    web: bool,
) -> bool {
    if data.is_null() || len > isize::MAX as usize {
        return false;
    }
    let b = unsafe { std::slice::from_raw_parts(data, len) };
    if digest {
        return web
            && len == 64
            && b.iter()
                .all(|v| v.is_ascii_hexdigit() && !v.is_ascii_uppercase());
    }
    element(b)
}

fn element(b: &[u8]) -> bool {
    b.starts_with(b"@e") && b.len() >= 3 && b[2] != b'0' && b[2..].iter().all(u8::is_ascii_digit)
}

pub fn node(valid: bool, fresh: bool, parent: bool, syntax: bool) -> bool {
    valid && fresh && (!parent || syntax)
}

fn nodes(mut data: &[u8], lengths: &[isize]) -> bool {
    let mut refs = std::collections::HashSet::new();
    let (pairs, tail) = lengths.as_chunks::<2>();
    if !tail.is_empty() {
        return false;
    }
    for pair in pairs {
        let Ok(n) = usize::try_from(pair[0]) else {
            return false;
        };
        let Some((id, rest)) = data.split_at_checked(n) else {
            return false;
        };
        let parent = pair[1] != -1;
        let Ok(m) = usize::try_from(if parent { pair[1] } else { 0 }) else {
            return false;
        };
        let Some((p, tail)) = rest.split_at_checked(m) else {
            return false;
        };
        if !node(element(id), refs.insert(id), parent, element(p)) {
            return false;
        }
        data = tail;
    }
    data.is_empty()
}

/// # Safety
/// Borrowed buffers contain len bytes and count aligned lengths, respectively.
/// Each pair represents ref and parentRef. -1 denotes an absent field.
#[no_mangle]
pub unsafe extern "C" fn faber_snapshot_nodes_v1(
    data: *const u8,
    len: usize,
    lengths: *const isize,
    count: usize,
) -> bool {
    if count == 0 {
        return len == 0;
    }
    if data.is_null()
        || lengths.is_null()
        || len > isize::MAX as usize
        || count > isize::MAX as usize / std::mem::size_of::<isize>()
    {
        return false;
    }
    unsafe {
        nodes(
            std::slice::from_raw_parts(data, len),
            std::slice::from_raw_parts(lengths, count),
        )
    }
}

pub fn ring(drop_event: bool, positive: bool, advanced: bool, full: bool) -> u8 {
    if drop_event {
        if positive {
            3
        } else {
            0
        }
    } else if !advanced {
        0
    } else if full {
        2
    } else {
        1
    }
}
#[repr(C)]
pub struct LogEffect {
    pub next: u64,
    pub effect: u8,
}
#[no_mangle]
pub extern "C" fn faber_log_effect_v1(
    seq: u64,
    count: usize,
    capacity: usize,
    drop_event: bool,
    skipped: u64,
) -> LogEffect {
    let next = faber_log_advance_v1(seq, if drop_event { skipped } else { 1 });
    LogEffect {
        next,
        effect: ring(drop_event, skipped > 0, next > seq, count >= capacity),
    }
}
#[test]
fn snapshot_fields_are_bounded_and_unique() {
    assert!(nodes(b"@e1@e2@e1", &[3, -1, 3, 3]));
    assert!(!nodes(b"@e1@e1", &[3, -1, 3, -1]));
    for lengths in [
        &[3, 0][..],
        &[3, -2],
        &[3, -1, 0],
        &[isize::MAX, -1],
        &[-1, 3],
        &[2, -1],
    ] {
        assert!(!nodes(b"@e1", lengths));
    }
    assert!(!nodes(b"@e1@e0", &[3, 3]));
    assert_eq!(faber_log_effect_v1(u64::MAX, 1, 1, false, 0).effect, 0);
    assert_eq!(faber_log_effect_v1(u64::MAX, 1, 1, true, 1).effect, 3);
}
#[repr(C)]
pub struct LogPage {
    offset: usize,
    count: usize,
    next: u64,
    lost: u64,
}
#[no_mangle]
pub extern "C" fn faber_log_page_v1(
    newest: u64,
    retained: usize,
    after: u64,
    limit: i64,
) -> LogPage {
    let base = newest.saturating_sub(retained as u64);
    let offset = after.saturating_sub(base).min(retained as u64) as usize;
    let count = (retained - offset).min(limit.clamp(1, 200) as usize);
    let lost = base.saturating_sub(after);
    LogPage {
        offset,
        count,
        next: if count == 0 {
            after
        } else {
            newest - (retained - offset - count) as u64
        },
        lost,
    }
}
#[no_mangle]
pub extern "C" fn faber_log_capacity_v1(n: i64) -> usize {
    n.max(1) as usize
}
#[no_mangle]
pub extern "C" fn faber_log_advance_v1(seq: u64, n: u64) -> u64 {
    seq.saturating_add(n)
}

struct Probe {
    name: &'static str,
    // 0 discovery, 1 boot, 2 capture, 3 act, 4 checkpoint, 5 posture, 6 audit.
    roles: &'static [u8],
}
macro_rules! probes {
    ($($name:literal => $($role:literal),+);+ $(;)?) => {
        &[$(Probe{name:$name, roles:&[$($role),+]}),+]
    };
}
fn probes(platform: u8) -> &'static [Probe] {
    match platform {
        1 => {
            probes!("tart"=>0,1,4;"clone"=>1,4;"boot"=>1,4;"screenCaptureKit"=>2;"axUIElement"=>3;"verifiedStop"=>1,4)
        }
        2 => {
            probes!("runtimeBuildMatch"=>0,1;"boot"=>1;"wdaMJPEG"=>2;"xcTestTree"=>3;"verifiedStop"=>1)
        }
        3 => {
            probes!("avdMatch"=>0,1;"emulatorSerial"=>1,2,3,5;"bootCompleted"=>1;"scrcpy"=>2;"uiAutomation"=>3;"posture"=>5;"verifiedStop"=>1)
        }
        4 => {
            probes!("qemuHVF"=>0,1,4;"qmpQueryCommands"=>4;"agentHealth"=>1,2,3;"wgc"=>2;"uia"=>3;"verifiedProcessExit"=>1,4)
        }
        5 => {
            probes!("limaJSONInventory"=>0,1,4;"grimPNG"=>2;"atSPI2"=>3;"notoSansCJKSC"=>6;"verifiedStop"=>1,4)
        }
        6 => {
            probes!("devEco61"=>0,1;"emulatorList"=>0,1;"emulatorStart"=>0,1;"hdcEmulator"=>1,2,3;"uiTestScreenCap"=>2;"dumpLayout"=>3;"verifiedStop"=>1)
        }
        7 => {
            probes!("browserRevision"=>0,1;"isolatedContext"=>1,2,3;"cdpScreencast"=>2;"dom"=>3;"ax"=>3;"axeCore"=>6;"verifiedStop"=>1)
        }
        _ => &[],
    }
}
#[repr(C)]
pub struct ProbeName {
    data: *const u8,
    len: usize,
}
#[no_mangle]
pub extern "C" fn faber_probe_name_v1(platform: u8, op: u8, index: usize) -> ProbeName {
    let name = probes(platform)
        .iter()
        .filter(|p| match op {
            7 => p.roles.contains(&0),
            8 => !p.roles.contains(&0),
            _ => member(
                op,
                std::array::from_fn(|i| p.roles.contains(&(i as u8 + 1))),
            ),
        })
        .nth(index)
        .map_or("", |p| p.name);
    ProbeName {
        data: name.as_ptr(),
        len: name.len(),
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inspect_requires_capture_and_act() {
        for id in 1..=7 {
            let requirements = |op| {
                (0..20)
                    .map(|i| faber_probe_name_v1(id, op, i))
                    .take_while(|n| n.len != 0)
                    .map(|n| unsafe { std::slice::from_raw_parts(n.data, n.len) })
                    .collect::<std::collections::BTreeSet<_>>()
            };
            let capture = requirements(1);
            let act = requirements(3);
            assert!(!capture.is_empty() && !act.is_empty());
            assert_eq!(requirements(2), &capture | &act);
            assert_eq!(
                (&requirements(7) | &requirements(8)).len(),
                probes(id).len()
            );
        }
    }
    #[test]
    fn ring_skips_evicted_prefix_even_at_sequence_limit() {
        let plan = faber_log_page_v1(u64::MAX, 0, 0, 1);
        assert_eq!(plan.lost, u64::MAX);
        let plan = faber_log_page_v1(404, 400, 2, 800);
        assert_eq!(
            (plan.offset, plan.count, plan.lost, plan.next),
            (0, 200, 2, 204)
        );
    }
}
