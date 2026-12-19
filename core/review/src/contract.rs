//! Stable wire catalog. Native hosts only supply enum and optional field tags.
pub const LIMIT: usize = 64 * 1024;
pub fn access(op: u8) -> u8 {
    match op {
        0..=7 => 1,
        8 | 12 => 0,
        9..=11 | 13..=19 => 2,
        _ => 0,
    }
}
pub fn field(op: u8, key: u8) -> u8 {
    if op > 19 {
        return 0;
    }
    match (op, key) {
        (_, 0) | (8.., 1) => 2,
        (0 | 2 | 8, 2) => 0,
        (_, 2)
        | (8, 3)
        | (5 | 13, 4)
        | (14..=18, 5 | 9)
        | (13 | 14, 6)
        | (14 | 16..=18, 10)
        | (18, 12) => 2,
        (18, 6)
        | (13, 7 | 8 | 14)
        | (4, 11)
        | (19, 12)
        | (8, 13)
        | (8 | 9, 15)
        | (3 | 6 | 7, 16) => 1,
        _ => 0,
    }
}
pub fn coordinates(pair: bool, inside: bool, zoom: bool, cursor: bool, generation: bool) -> bool {
    pair && inside && zoom && cursor && generation
}
pub fn response(ok: bool, invalid: bool, gap: bool, conflict: bool) -> u8 {
    if ok {
        0
    } else if invalid {
        2
    } else if gap {
        3
    } else if conflict {
        4
    } else {
        5
    }
}
pub fn text(kind: u8, bytes: usize, blank: bool, control: bool, nul: bool, absolute: bool) -> bool {
    match kind {
        0 => bytes > 0 && bytes <= 128 && !blank && !control && !nul,
        1 => bytes > 0 && bytes <= 4096 && absolute && !nul,
        2 => bytes > 0 && bytes <= 8192 && !blank && !nul,
        _ => false,
    }
}
#[test]
fn required_and_optional_fields() {
    for op in 0..20 {
        assert_eq!(field(op, 0), 2);
        assert_eq!(field(op, 1), if access(op) == 1 { 0 } else { 2 });
        assert_eq!(field(op, 3) == 2, op == 8);
        assert_eq!(access(op) == 0, op == 8 || op == 12);
    }
    assert_eq!(field(20, 0), 0);
    assert_eq!(field(18, 12), 2);
    assert_eq!(field(19, 12), 1);
    assert!(text(2, 8192, false, true, false, false));
    assert!(!text(2, 8193, false, false, false, false));
    assert!(!text(0, 1, false, true, false, false));
}
