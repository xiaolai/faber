//! CLI scan scope and exact shared Apple finding multiplicity.
use std::collections::HashMap;
#[no_mangle]
pub extern "C" fn faber_cli_worktree_v1(directory: bool, locked: bool, children: bool) -> bool {
    directory && !locked && children
}
#[no_mangle]
pub extern "C" fn faber_cli_proof_v1(passed: bool, failed: bool, finding: bool) -> u8 {
    if failed && !finding {
        2
    } else {
        u8::from(failed || passed)
    }
}
#[no_mangle]
pub extern "C" fn faber_cli_folder_v1(declared: bool, missing: bool, unscoped: bool) -> bool {
    !declared || missing || unscoped
}
#[no_mangle]
pub extern "C" fn faber_cli_path_v1(same: bool, ancestor: bool) -> bool {
    same || ancestor
}
pub fn route(slash: bool, authority: bool, parent: bool, full: bool) -> bool {
    slash && !(authority || parent || full)
}
#[no_mangle]
pub extern "C" fn faber_cli_route_v1(
    slash: bool,
    authority: bool,
    parent: bool,
    count: usize,
) -> bool {
    route(slash, authority, parent, count >= 16)
}
pub fn apple_rule(mac: bool, ios: bool) -> u8 {
    if mac {
        1
    } else {
        2 * u8::from(ios)
    }
}
pub fn merge(matched: bool, budget: bool) -> bool {
    matched && budget
}
#[no_mangle]
pub extern "C" fn faber_cli_token_order_v1(
    lhs: bool,
    rhs: bool,
    more: bool,
    equal: bool,
    alphabetical: bool,
) -> bool {
    if lhs != rhs {
        lhs
    } else if equal {
        alphabetical
    } else {
        more
    }
}

#[derive(Hash, PartialEq, Eq)]
struct Finding<'a> {
    rule: &'a str,
    path: &'a str,
    line: &'a str,
    snippet: &'a str,
    severity: String,
    confidence: String,
}
// Each field is prefixed by its little-endian UTF-8 byte count. No delimiter
// can merge a rule ID or path into an adjacent field of an unrelated finding.
fn read<'a>(input: &mut &'a [u8]) -> Option<Finding<'a>> {
    let mut field = || {
        let (size, rest) = input.split_at_checked(8)?;
        let n = usize::try_from(u64::from_le_bytes(size.try_into().ok()?)).ok()?;
        let (value, rest) = rest.split_at_checked(n)?;
        *input = rest;
        std::str::from_utf8(value).ok()
    };
    let raw = field()?.trim();
    let rule = match apple_rule(raw.starts_with("macos."), raw.starts_with("ios.")) {
        1 => &raw[6..],
        2 => &raw[4..],
        _ => raw,
    };
    Some(Finding {
        rule,
        path: field()?,
        line: field()?,
        snippet: field()?.trim(),
        severity: field()?.to_lowercase(),
        confidence: field()?.to_lowercase(),
    })
}
fn duplicates(mut input: &[u8], mac: usize, ios: &mut [u8]) -> Option<()> {
    let mut counts = HashMap::<Finding, usize>::new();
    for _ in 0..mac {
        *counts.entry(read(&mut input)?).or_default() += 1;
    }
    for flag in ios {
        let budget = counts.get_mut(&read(&mut input)?);
        let paired = merge(budget.is_some(), budget.as_deref().is_some_and(|x| *x > 0));
        if let Some(count) = budget.filter(|_| paired) {
            *count -= 1;
        }
        *flag = paired.into();
    }
    input.is_empty().then_some(())
}
/// # Safety
/// Input spans size bytes. Output must be disjoint and writable for ios bytes.
#[no_mangle]
pub unsafe extern "C" fn faber_cli_apple_duplicates_v1(
    input: *const u8,
    size: usize,
    mac: usize,
    ios: usize,
    output: *mut u8,
) -> bool {
    if input.is_null() || output.is_null() {
        return false;
    }
    unsafe {
        duplicates(
            std::slice::from_raw_parts(input, size),
            mac,
            std::slice::from_raw_parts_mut(output, ios),
        )
    }
    .is_some()
}
#[test]
fn only_matching_occurrences_can_share_evidence() {
    let mut bytes = Vec::new();
    for (rule, path) in [
        ("macos.x|y", "z"),
        ("ios.x", "y|z"),
        ("ios.x|y", "z"),
        ("ios.x|y", "z"),
    ] {
        for value in [rule, path, "1", "snippet", "error", "measured"] {
            bytes.extend_from_slice(&(value.len() as u64).to_le_bytes());
            bytes.extend_from_slice(value.as_bytes());
        }
    }
    let mut flags = [0; 3];
    assert_eq!(duplicates(&bytes, 1, &mut flags), Some(()));
    assert_eq!(flags, [0, 1, 0]);
    assert_eq!(duplicates(&bytes[..bytes.len() - 1], 1, &mut flags), None);
    assert!(!faber_cli_route_v1(true, false, false, 16));
}
