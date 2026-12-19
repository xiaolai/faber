//! Review receipt integrity, ledger paging, and preview constraints.
pub fn bind(output: bool, owner: bool, cursor: bool, events: bool) -> bool {
    output && owner && cursor && events
}
pub fn object(existing: bool, valid: bool, fits: bool, commit: bool) -> u8 {
    match (existing, valid, fits, commit) {
        (true, ..) => 1,
        (_, false, ..) => 3,
        (_, _, false, _) => 0,
        (_, _, _, true) => 2,
        _ => 1,
    }
}
pub fn image(signature: bool, complete: bool, one: bool, bounded: bool) -> bool {
    signature && complete && one && bounded
}
pub fn fetch(board: bool, version: bool, digest: bool, matching: bool, cached: bool) -> u8 {
    if !(board && version && digest) {
        0
    } else if matching && cached {
        2
    } else {
        1
    }
}
pub const IMAGE_LIMIT: usize = 8 * 1024 * 1024;
pub fn png(bytes: &[u8], frames: usize, width: i64, height: i64) -> u8 {
    let signature = bytes.starts_with(b"\x89PNG\r\n\x1a\n");
    let complete = bytes.ends_with(b"\0\0\0\0IEND\xaeB`\x82");
    let bounded =
        bytes.len() <= IMAGE_LIMIT && width > 0 && height > 0 && width <= 32_000_000 / height;
    if image(signature, complete, frames == 1, bounded) {
        1
    } else if signature && complete && frames == 1 && !bounded {
        2
    } else {
        0
    }
}
pub fn next(offset: i64, rows: usize) -> i64 {
    if offset < 0 {
        return -1;
    }
    if crate::storage::more(rows as u64) {
        offset
            .checked_add(crate::storage::PAGE as i64)
            .unwrap_or(-1)
    } else {
        0
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn limits_and_overflow() {
        assert_eq!(next(i64::MAX, 101), -1);
        assert_eq!(next(10, 100), 0);
        assert_eq!(next(10, 101), 110);
        let mut data = b"\x89PNG\r\n\x1a\n\0\0\0\0IEND\xaeB`\x82".to_vec();
        assert_eq!(png(&data, 1, 8000, 4000), 1);
        assert_eq!(png(&data, 2, 8000, 4000), 0);
        assert_eq!(png(&data, 1, 8000, 4001), 2);
        assert_eq!(png(&data, 1, i64::MAX, i64::MAX), 2);
        data.pop();
        assert_eq!(png(&data, 1, 1, 1), 0);
    }
}
