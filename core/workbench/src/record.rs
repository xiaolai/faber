//! Deterministic pin evidence plan shared by native previews and the daemon.
//! OS clocks, IDs, artifact storage and authenticated observations stay with callers.
pub fn pin_command(desktop: bool, valid: bool, theme: bool) -> u8 {
    if desktop && valid {
        1 + u8::from(theme)
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn faber_pin_transition_v1(resolved: bool, human: bool) -> u8 {
    if resolved {
        0
    } else {
        1 + u8::from(human)
    }
}

pub fn pin_scenario(desktop: bool, applied: bool) -> u8 {
    2 * u8::from(desktop) + u8::from(applied)
}

fn quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}

fn plan(input: &str, desktop: bool, width: u64, height: u64) -> Option<String> {
    let fields: Vec<_> = input.split('\0').collect();
    let [cli,dir,id,session,target,screen,name,title,kind,locale,appearance,applied,note]: [&str;13] = fields.try_into().ok()?;
    if !matches!(cli, "faber" | "faber-dev")
        || id.is_empty()
        || target.is_empty()
        || screen.is_empty()
    {
        return None;
    }
    let valid = (1..=65535).contains(&width) && (1..=65535).contains(&height);
    if !valid {
        return None;
    }
    let scenario = pin_scenario(desktop, !applied.is_empty());
    let appearance = if scenario & 1 == 1 {
        applied
    } else {
        appearance
    };
    let (name, kind, locale) = if scenario & 2 != 0 {
        (title, "Unverified", "Unverified")
    } else {
        (name, kind, locale)
    };
    let theme = appearance.to_ascii_lowercase();
    let mode = pin_command(
        desktop,
        valid,
        matches!(theme.as_str(), "system" | "dark" | "light"),
    );
    let client = quote(target);
    let mut command = format!("{cli} target set --id {client} --route {}", quote(screen));
    if mode == 2 {
        command.push_str(&format!(" --theme {theme}"));
    }
    if mode != 0 {
        command.push_str(&format!(" --width {width} --height {height}"));
    }
    command.push_str(&format!(" --json && {cli} inspect --target {client} --json && {cli} audit --live --target {client} --json"));
    let note = note
        .split([
            '\n', '\r', '\u{b}', '\u{c}', '\u{85}', '\u{2028}', '\u{2029}',
        ])
        .next()?
        .trim();
    let offline = format!("offline-{target}");
    let session = if session.is_empty() {
        &offline
    } else {
        session
    };
    let path = format!("~/{dir}/pins/{id}");
    Some(
        [
            session,
            name,
            appearance,
            kind,
            locale,
            note,
            &format!("{path}/node.png"),
            &format!("{path}/context-256.png"),
            &command,
        ]
        .join("\0"),
    )
}

/// NUL-delimited UTF-8 fields, no trailing separator. Returns required capacity,
/// zero on invalid input. A short buffer is left untouched.
///
/// # Safety
/// Input must be readable for len bytes. Non-null output must be writable for
/// capacity bytes and must not overlap input.
#[no_mangle]
pub unsafe extern "C" fn faber_pin_plan_v1(
    input: *const u8,
    len: usize,
    desktop: bool,
    width: u64,
    height: u64,
    output: *mut u8,
    capacity: usize,
) -> usize {
    if input.is_null() || len > isize::MAX as usize {
        return 0;
    }
    let Ok(text) = std::str::from_utf8(unsafe { std::slice::from_raw_parts(input, len) }) else {
        return 0;
    };
    let Some(result) = plan(text, desktop, width, height) else {
        return 0;
    };
    if !output.is_null() && capacity >= result.len() {
        unsafe {
            std::ptr::copy_nonoverlapping(result.as_ptr(), output, result.len());
        }
    }
    result.len()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn desktop_evidence_and_shell_arguments() {
        let data = [
            "faber-dev",
            ".faber-dev",
            "pin-a",
            "",
            "it's",
            "route $x",
            "normal",
            "title",
            "type",
            "locale",
            "Light",
            "DARK",
            "  hi\u{2028}hidden",
        ]
        .join("\0");
        let result = plan(&data, true, 800, 600).unwrap();
        let parts: Vec<_> = result.split('\0').collect();
        assert_eq!(
            &parts[..6],
            &[
                "offline-it's",
                "title",
                "DARK",
                "Unverified",
                "Unverified",
                "hi"
            ]
        );
        assert!(parts[8].contains(
            r#"--id 'it'\''s' --route 'route $x' --theme dark --width 800 --height 600"#
        ));
        assert!(!plan(&data, false, 800, 600).unwrap().contains("--width"));
        assert!(!plan(&data.replace("DARK", "custom"), true, 800, 600)
            .unwrap()
            .contains("--theme"));
        assert!(plan(&data, true, 65536, 600).is_none());
        assert!(plan("bad", false, 1, 1).is_none());
    }
}
