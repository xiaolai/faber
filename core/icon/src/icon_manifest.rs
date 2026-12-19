//! Versioned fixture validator. The transport is a sequence of little-endian
//! u64s. Strings are length-prefixed UTF-8, arrays are count-prefixed.
use super::fixture::*;

pub fn header(version: u64, direct: bool, missing: u64, stable: bool) -> u8 {
    match (version, direct, missing, stable) {
        (1, true, 0, true) => 0,
        (1, true, 0, false) => 4,
        (1, true, _, _) => 3,
        (1, false, _, _) => 2,
        _ => 1,
    }
}

pub fn binding(exact: bool, allowed: bool, locked: bool, line: u64, source: bool) -> u8 {
    match (exact, allowed, locked, line, source) {
        (false, ..) => 1,
        (_, false, ..) => 2,
        (_, _, false, ..) => 3,
        (_, _, _, 0, _) | (_, _, _, _, false) => 4,
        _ => 0,
    }
}

pub fn target(known: bool, seen: bool) -> u8 {
    match (known, seen) {
        (false, _) => 1,
        (_, true) => 2,
        _ => 0,
    }
}

#[repr(C)]
#[derive(Debug, Default, PartialEq)]
pub struct Issue {
    code: u64,
    state: u64,
    target: u64,
}
fn issue(code: u64) -> Issue {
    Issue {
        code,
        ..Issue::default()
    }
}
pub(crate) struct Input<'a>(pub(crate) &'a [u8]);
impl<'a> Input<'a> {
    fn take(&mut self, count: usize) -> Option<&'a [u8]> {
        let (value, rest) = self.0.split_at_checked(count)?;
        self.0 = rest;
        Some(value)
    }
    pub(crate) fn number(&mut self) -> Option<u64> {
        Some(u64::from_le_bytes(self.take(8)?.try_into().ok()?))
    }
    pub(crate) fn flag(&mut self) -> Option<bool> {
        match self.number()? {
            0 => Some(false),
            1 => Some(true),
            _ => None,
        }
    }
    pub(crate) fn string(&mut self) -> Option<&'a str> {
        let n = self.number()?.try_into().ok()?;
        std::str::from_utf8(self.take(n)?).ok()
    }
    fn validate(mut self) -> Option<Issue> {
        let version = self.number()?;
        let direct = self.string()? == "direct";
        let mut missing = 0;
        for index in 1..=6 {
            if self.string()?.trim().is_empty() && missing == 0 {
                missing = index;
            }
        }
        match header(version, direct, missing, self.flag()?) {
            0 => {}
            3 => return Some(issue(2 + missing)),
            4 => return Some(issue(9)),
            n => return Some(issue(n.into())),
        }
        if self.number()? != 3 {
            return Some(issue(10));
        }
        let points = [self.number()?, self.number()?, self.number()?];
        let spacing = faber_icon_spacing_v1(self.number()?);
        let locked = self.flag()?;
        let line = self.number()?;
        let file = self.string()?;
        let symbol = self.string()?;
        let invalid = binding(
            points == [4, 8, 12],
            spacing,
            locked,
            line,
            !file.is_empty() && !symbol.is_empty(),
        );
        if invalid != 0 {
            return Some(issue(9 + u64::from(invalid)));
        }
        let unsafe_policy = faber_icon_safety_v1(self.flag()?, self.flag()?, self.flag()?);
        if unsafe_policy != 0 {
            return Some(issue(13 + u64::from(unsafe_policy)));
        }
        let states = self.number()?;
        if states == 0 {
            return Some(issue(17));
        }
        for state in 0..states {
            if self.string()?.trim().is_empty() {
                return Some(issue(18));
            }
            let mut seen = 0u8;
            for index in 0..self.number()? {
                let name = self.string()?;
                let bit = TARGETS
                    .iter()
                    .position(|s| *s == name)
                    .map_or(0, |i| 1 << i);
                let error = target(bit != 0, seen & bit != 0);
                if error != 0 {
                    return Some(Issue {
                        code: 18 + u64::from(error),
                        state,
                        target: index,
                    });
                }
                seen |= bit;
            }
        }
        if self.string()?.trim().is_empty() {
            return Some(issue(21));
        }
        let timing = faber_icon_timing_v1(
            self.number()?,
            self.number()?,
            self.number()?,
            self.flag()?,
            self.number()? != 0,
        );
        if !self.0.is_empty() {
            return None;
        }
        Some(issue(if timing == 0 {
            0
        } else {
            21 + u64::from(timing)
        }))
    }
}

/// # Safety
/// The input must point to length readable bytes for the duration of this call.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_manifest_v1(bytes: *const u8, length: usize) -> Issue {
    if bytes.is_null() || length > isize::MAX as usize {
        return issue(255);
    }
    Input(unsafe { std::slice::from_raw_parts(bytes, length) })
        .validate()
        .unwrap_or(issue(255))
}

#[test]
fn bad_lengths_are_rejected_without_allocating() {
    assert_eq!(Input(&[255; 16]).validate(), None);
    assert_eq!(Input(&[]).validate(), None);
}
