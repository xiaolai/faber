//! Portable Studio startup, asset routing and digest framing.
use super::icon_manifest::Input;
#[no_mangle]
pub extern "C" fn faber_icon_startup_v1(project: bool, restored: bool) -> u8 {
    match (project, restored) {
        (false, true) => 0,
        (false, false) => 1,
        (true, true) => 2,
        (true, false) => 3,
    }
}
pub fn preference(available: [bool; 4]) -> usize {
    available.iter().position(|&v| v).map_or(0, |i| i + 1)
}
pub fn starter(index: u64) -> usize {
    match index {
        0 => 1,
        1 => 4,
        2 => 2,
        3 => 3,
        4 => 5,
        _ => 0,
    }
}
pub fn recovery_asset(safe: bool, svg: bool, valid: bool) -> u8 {
    match (safe, svg, valid) {
        (true, true, true) => 1,
        (true, false, true) => 2,
        _ => 0,
    }
}
fn option<'a>(args: &[&'a str], key: &str) -> Option<&'a str> {
    for (index, arg) in args.iter().enumerate() {
        if *arg == key {
            return Some(
                args.get(index + 1)
                    .copied()
                    .filter(|s| !s.starts_with("--"))
                    .unwrap_or("icon-studio.export-sheet"),
            );
        }
        if let Some(value) = arg
            .strip_prefix(key)
            .and_then(|tail| tail.strip_prefix('='))
        {
            return Some(value);
        }
    }
    None
}
fn pick(values: [Option<&str>; 4]) -> Option<&str> {
    let index = preference(values.map(|s| s.is_some()));
    values
        .get(index.checked_sub(1)?)
        .copied()
        .flatten()
        .map(str::trim)
        .filter(|s| !s.is_empty())
}
fn options(input: &[u8]) -> Option<[Option<&str>; 4]> {
    let mut input = Input(input);
    let mut env = [None; 4];
    for entry in &mut env {
        if input.flag()? {
            *entry = Some(input.string()?);
        }
    }
    let mut args = Vec::new();
    while !input.0.is_empty() {
        args.push(input.string()?);
    }
    Some([
        pick([
            option(&args, "--design-scene"),
            option(&args, "--design-fixture"),
            env[0],
            env[1],
        ]),
        pick([
            option(&args, "--design-fixture-app-name"),
            env[2],
            None,
            None,
        ])
        .or(Some("Faber Export Fixture")),
        pick([
            option(&args, "--design-fixture-appearance"),
            env[3],
            None,
            None,
        ]),
        option(&args, "--design-fixture-selection"),
    ])
}
pub type Emit = unsafe extern "C" fn(*mut std::ffi::c_void, u8, *const u8, usize);
/// # Safety
/// Bytes must be readable during this call. The emitter consumes borrowed data synchronously.
/// Operation 1 resolves fixture arguments. Operations 2 and 3 emit sorted unique
/// asset names and a selection fingerprint. Operation 4 emits digest chunks.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_fields_v1(
    op: u8,
    bytes: *const u8,
    n: usize,
    ctx: *mut std::ffi::c_void,
    emit: Emit,
) -> bool {
    if n > isize::MAX as usize || (bytes.is_null() && n > 0) {
        return false;
    }
    let input = if n == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(bytes, n) }
    };
    let send = |i: u8, field: &[u8]| unsafe { emit(ctx, i, field.as_ptr(), field.len()) };
    match op {
        1 => {
            let Some(values) = options(input) else {
                return false;
            };
            for (i, s) in values.iter().enumerate() {
                if let Some(value) = s {
                    send(i as u8, value.as_bytes());
                }
            }
        }
        2 | 3 => {
            let mut data = Input(input);
            let mut fields = std::collections::BTreeSet::new();
            while !data.0.is_empty() {
                let Some(name) = data.string() else {
                    return false;
                };
                fields.insert(name);
            }
            if op == 2 {
                for value in fields {
                    send(0, value.as_bytes());
                }
            } else {
                send(
                    0,
                    fields.into_iter().collect::<Vec<_>>().join(",").as_bytes(),
                );
            }
        }
        4 => {
            let mut data = Input(input);
            let mut fields: [&[u8]; 5] = [b"faber.export-scene-starter.v1", &[], &[], &[], &[]];
            for slot in &mut fields[1..4] {
                let Some(s) = data.string() else { return false };
                *slot = s.as_bytes();
            }
            fields[4] = data.0;
            for index in 0..5 {
                let field = fields[starter(index) - 1];
                send(0, &(field.len() as u64).to_be_bytes());
                send(0, field);
            }
        }
        _ => return false,
    }
    true
}
/// # Safety
/// The name must reference n readable bytes for this call.
#[no_mangle]
pub unsafe extern "C" fn faber_icon_asset_v1(
    name: *const u8,
    n: usize,
    safe: bool,
    valid: bool,
) -> u8 {
    if n == 0 || n > isize::MAX as usize || name.is_null() {
        return 0;
    }
    let name = unsafe { std::slice::from_raw_parts(name, n) };
    recovery_asset(
        safe,
        name.get(n.saturating_sub(4)..)
            .is_some_and(|s| s.eq_ignore_ascii_case(b".svg")),
        valid,
    )
}

#[no_mangle]
pub extern "C" fn faber_icon_autosave_v1(enabled: bool, rendered: bool, fixture: bool) -> bool {
    enabled && rendered && !fixture
}
#[no_mangle]
pub extern "C" fn faber_icon_starter_v1(template: bool, emblem: bool) -> u8 {
    match (template, emblem) {
        (true, _) => 1,
        (false, true) => 2,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_preview_source_v1(foreground: bool, ink: bool, rendered: bool) -> u8 {
    match (foreground && ink, rendered) {
        (true, true) => 2,
        (true, false) => 1,
        _ => 0,
    }
}
/// Tray commands have bits for white tint (2), attention (4) and notification (8).
/// 11 to 13 are dedicated desktop scale, template scale and favicon commands.
#[no_mangle]
pub extern "C" fn faber_icon_preview_job_v1(index: u64) -> u8 {
    match index {
        0 => 1,
        1 => 2,
        2 => 3,
        3 => 5,
        4 => 6,
        5 => 7,
        6 => 10,
        7 => 11,
        8 => 12,
        9 => 13,
        _ => 0,
    }
}
#[no_mangle]
pub extern "C" fn faber_icon_preview_value_v1(job: u8, plated: bool, available: bool) -> f64 {
    match job {
        11 => 0.88,
        12 => 0.84,
        13 => f64::from(!plated && available),
        _ => 0.,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn option_precedence() {
        assert_eq!(pick([Some("  "), Some("x"), None, None]), None);
        assert_eq!(
            option(&["--design-scene", "--unrelated"], "--design-scene"),
            Some("icon-studio.export-sheet")
        );
        assert_eq!(option(&["--design-scene="], "--design-scene"), Some(""));
        assert!(options(&[0; 31]).is_none());
    }
}
