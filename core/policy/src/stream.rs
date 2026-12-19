//! Preview stream ordering, subscription replacement, and frame scheduling.
pub fn publish(prior: bool, older: bool, same: bool, newer: bool, delta: bool, key: bool) -> u8 {
    if prior && (older || (same && !newer)) {
        0
    } else if !delta || key {
        2
    } else if prior && same {
        1
    } else {
        3
    }
}
#[no_mangle]
pub extern "C" fn faber_stream_publish_v1(
    prior: bool,
    generation: u64,
    seq: u64,
    previous: u64,
    last: u64,
    h264: bool,
    key: bool,
) -> u8 {
    publish(
        prior,
        generation < previous,
        generation == previous,
        seq > last,
        h264,
        key,
    )
}
#[no_mangle]
pub extern "C" fn faber_stream_buffer_v1(generation: u64, minimum: u64, count: usize) -> u8 {
    if generation < minimum {
        0
    } else if generation > minimum {
        3
    } else if count >= 2 {
        2
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_stream_listener_v1(pending: bool, bound: bool, closed: bool) -> u8 {
    if pending {
        0
    } else if !bound {
        1
    } else if closed {
        2
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_stream_subscribe_v1(
    named: bool,
    rate: i64,
    peer: bool,
    dedicated: bool,
    reuse: bool,
    count: usize,
) -> u8 {
    if !named || !(1..=240).contains(&rate) {
        0
    } else if peer && !dedicated && reuse {
        2
    } else if count >= 32 {
        3
    } else {
        1
    }
}
#[no_mangle]
pub extern "C" fn faber_stream_write_v1(writing: bool, socket: bool, frames: bool) -> bool {
    !writing && socket && frames
}
#[no_mangle]
pub extern "C" fn faber_stream_interval_v1(rate: i64) -> u64 {
    if (1..=240).contains(&rate) {
        1_000_000_000 / rate as u64
    } else {
        0
    }
}
#[no_mangle]
pub extern "C" fn faber_stream_expiry_v1() -> u32 {
    15
}
#[test]
fn subscription_limits_and_delta_cache() {
    for rate in [0, -1, 241, i64::MAX] {
        assert_eq!(
            faber_stream_subscribe_v1(true, rate, true, false, true, 0),
            0
        )
    }
    assert_eq!(
        faber_stream_subscribe_v1(true, 240, true, false, true, 32),
        2
    );
    assert_eq!(faber_stream_subscribe_v1(true, 1, true, true, true, 32), 3);
    assert_eq!(faber_stream_publish_v1(true, 5, 0, 4, 123, true, false), 3);
    assert_eq!(faber_stream_publish_v1(true, 4, 122, 4, 123, true, true), 0);
    assert_eq!(
        faber_stream_publish_v1(true, 4, 124, 4, 123, true, false),
        1
    );
}
