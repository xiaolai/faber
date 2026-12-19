//! Shared human/agent control policy. Numeric tags follow the UX wire contract.
pub fn lease([owner, frozen, pending, epoch, op]: [u64; 5]) -> [u64; 6] {
    let allowed = match op {
        1 => owner == 0 && frozen == 0,
        2 => owner == 1 && frozen == 0 && pending == 0,
        3 => owner == 1 && pending == 0,
        4 | 5 => true,
        6 => owner == 2 && frozen == 1,
        7 => owner == 2 && pending == 0,
        8 => pending == 1,
        _ => false,
    };
    let mut state = [allowed.into(), owner, frozen, pending, epoch, 0];
    if allowed {
        match op {
            1 => state[1] = 1,
            2 => state[3] = 1,
            3 => state[1] = 0,
            4 => state[1] = 2,
            5 => {
                state[1] = 2;
                state[2] = 1;
            }
            6 => state[2] = 0,
            7 => {
                state[1] = 1;
                state[2] = 0;
            }
            8 => state[3] = 0,
            _ => unreachable!(),
        }
        if matches!(op, 1 | 4 | 7) {
            state[4] = epoch.saturating_add(1);
        }
    }
    state[5] = (state[1] == 2 || state[2] == 1).into();
    state
}

pub fn escalate([confidence, radius, opt_in, retries, pressure, ambiguous]: [u64; 6]) -> [u64; 3] {
    match () {
        _ if radius == 2 && opt_in == 0 => [3, 1, retries],
        _ if pressure != 0 => [3, 2, retries],
        _ if radius >= 3 => [2, 3, retries],
        _ if ambiguous != 0 => [2, 4, retries],
        _ if confidence == 2 => [0, 0, 0],
        _ if retries < 2 => [1, 0, retries + 1],
        _ => [2, if confidence == 1 { 6 } else { 5 }, retries],
    }
}

fn recovery(stage: u64) -> u64 {
    match stage {
        0..=6 => stage + 1,
        7 => 10,
        8 => 2,
        9 => 1,
        _ => 0,
    }
}
fn legal(stage: u64, action: u64) -> bool {
    (stage < 10 && recovery(stage) == action)
        || matches!((stage, action), (1..=6, 8 | 9) | (3, 7) | (8 | 9, 10))
}
pub fn route([surface, stage, action]: [u64; 3]) -> [u64; 5] {
    let allowed = |channel: u64| channel < 4 && legal(stage, action);
    let next = if allowed(surface) { action % 10 } else { stage };
    [
        allowed(surface).into(),
        next,
        recovery(next),
        (allowed(0) == allowed(3)).into(),
        legal(next, recovery(next)).into(),
    ]
}

pub fn fence([op, s, rs, f, rf, p, rp, i, ri]: [u64; 9]) -> [u64; 3] {
    let same = s == rs && f == rf;
    let reason = match op {
        _ if s != rs => 1,
        _ if f != rf => 2,
        1 if p != rp => 3,
        2 if i != ri => 4,
        1..=3 => 0,
        _ => 2,
    };
    [reason, (same && p == rp).into(), (same && i == ri).into()]
}

pub fn projection([stage, owner, frozen, running, escalation, stale]: [u64; 6]) -> [u64; 6] {
    let badge = match (frozen, owner) {
        (0, 1 | 2) => owner,
        (0, _) => 0,
        _ => 3,
    };
    let primary = if stage >= 10 || running != 0 {
        11
    } else if frozen != 0 && owner == 2 {
        12
    } else {
        recovery(stage)
    };
    let secondary = match (primary, stage, owner) {
        (11 | 12, 7..=9, _) => 10,
        (11 | 12, _, _) => 0,
        (_, _, 2) => 12,
        (_, _, 1) => 11,
        _ => 0,
    };
    let (banner, reason) = match escalation {
        3 => (4, 2),
        0..=2 if stale != 0 => (5, 1),
        2 => (3, 3),
        _ => (
            if frozen != 0 {
                2
            } else {
                u64::from(running != 0)
            },
            if running != 0 { 4 } else { 0 },
        ),
    };
    let valid = |a| match a {
        11 => true,
        12 => owner == 2,
        10 => matches!(stage, 7..=9),
        1..=7 => a == recovery(stage),
        _ => false,
    };
    let sound = valid(primary)
        && (secondary == 0 || valid(secondary))
        && primary != secondary
        && !matches!((primary, secondary), (11, 12) | (12, 11))
        && (running == 0 || primary == 11 || secondary == 11);
    [badge, primary, secondary, banner, reason, sound.into()]
}

#[no_mangle]
pub extern "C" fn faber_observation_input_allowed_v1(session: u8, frame: u8, input: u8) -> u8 {
    fence([2, 1, session.into(), 1, frame.into(), 0, 0, 1, input.into()])[2] as u8
}
#[no_mangle]
pub extern "C" fn faber_host_allowed_v1(opt_in: u8) -> u8 {
    (escalate([2, 2, opt_in.into(), 0, 0, 0])[0] == 0).into()
}

/// A single web transport serializes all writers, including forwarded preview
/// input. Navigation changes the observation, never the pending write.
#[no_mangle]
pub extern "C" fn faber_transport_dispatch_v1(pending: u8) -> u8 {
    const AGENT: u64 = 1;
    const DISPATCH: u64 = 2;
    lease([AGENT, 0, pending.into(), 0, DISPATCH])[0] as u8
}

/// Project the next action at a completed RPC boundary. No agent is executing
/// at this point. A recommendation grants no control over the session.
#[repr(C)]
pub struct RouteStep {
    pub accepted: u8,
    pub stage: u8,
    pub next_action: u8,
}

#[no_mangle]
pub extern "C" fn faber_route_step_v1(surface: u8, stage: u8, action: u8) -> RouteStep {
    let [allowed, next, _, _, live] = route([surface.into(), stage.into(), action.into()]);
    let [_, primary, _, _, _, sound] = projection([next, 0, 0, 0, 0, 0]);
    RouteStep {
        accepted: (allowed & live & sound) as u8,
        stage: next as u8,
        next_action: primary as u8,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn pending_receipt_survives_takeover() {
        assert_eq!(lease([1, 0, 1, 9, 2]), [0, 1, 0, 1, 9, 0]);
        assert_eq!(lease([1, 0, 1, u64::MAX, 4]), [1, 2, 0, 1, u64::MAX, 1]);
        assert_eq!(lease([2, 0, 1, 10, 7])[0], 0);
        assert_eq!(lease([2, 0, 1, 10, 8])[3], 0);
    }
    #[test]
    fn host_and_input_fail_closed() {
        assert_eq!(faber_host_allowed_v1(0), 0);
        for bits in 0..8 {
            assert_eq!(
                faber_observation_input_allowed_v1(bits & 1, bits >> 1 & 1, bits >> 2),
                u8::from(bits == 7)
            );
        }
    }
}
