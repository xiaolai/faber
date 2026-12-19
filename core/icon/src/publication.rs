//! Transaction coordinator for exports and document saves. The native host
//! performs synchronous, no-overwrite filesystem operations at named indices.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Plan {
    Missing,
    Conflict,
    Skip,
    Retire,
    Install,
    Replace,
}

pub fn install(source: bool, optional: bool, existing: u64, bundle: bool) -> Plan {
    match (source, optional, existing, bundle) {
        (false, false, _, _) => Plan::Missing,
        (_, _, 2, false) => Plan::Conflict,
        (false, _, 0, _) => Plan::Skip,
        (false, _, _, _) => Plan::Retire,
        (true, _, 0, _) => Plan::Install,
        _ => Plan::Replace,
    }
}

pub fn undo(installed: bool, backup: bool, conflict: bool) -> u8 {
    if conflict {
        4
    } else {
        u8::from(installed) | (u8::from(backup) << 1)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Effect {
    Probe,
    Backup,
    Install,
    Withdraw,
    Restore,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Outcome {
    Published,
    Missing,
    Conflict,
    Failed,
    Preserve,
}

pub fn publish(paths: &[&str], mut perform: impl FnMut(usize, Effect) -> Option<u8>) -> Outcome {
    use Effect::*;
    let mut journal = Vec::new();
    let mut seen = std::collections::BTreeSet::new();
    let result = (|| {
        for (i, &path) in paths.iter().enumerate() {
            if path.is_empty() || !seen.insert(path) {
                return Err(Outcome::Conflict);
            }
            let optional = matches!(
                path,
                "apple/Assets.car" | "apple/assetcatalog_generated_info.plist"
            );
            let bundle = matches!(
                path,
                "apple/AppIcon.icon" | "apple/AppIcon.appiconset" | "apple/MenuBarIcon.imageset"
            );
            let facts = perform(i, Probe)
                .filter(|n| *n < 6)
                .ok_or(Outcome::Failed)?;
            let plan = install(facts & 1 != 0, optional, u64::from(facts >> 1), bundle);
            match plan {
                Plan::Missing => return Err(Outcome::Missing),
                Plan::Conflict => return Err(Outcome::Conflict),
                Plan::Skip => continue,
                _ => {}
            }
            let backup = matches!(plan, Plan::Retire | Plan::Replace);
            if backup {
                perform(i, Backup).ok_or(Outcome::Failed)?;
            }
            journal.push((i, backup, false));
            if plan != Plan::Retire {
                perform(i, Install).ok_or(Outcome::Failed)?;
                journal.last_mut().unwrap().2 = true;
            }
        }
        Ok(())
    })();
    let Err(mut error) = result else {
        return Outcome::Published;
    };
    for (i, backup, installed) in journal.into_iter().rev() {
        // An unexpected destination is never ours to remove.
        let facts = perform(i, Probe);
        let conflict =
            matches!(facts, None | Some(6..)) || (!installed && matches!(facts, Some(2..)));
        let mask = undo(installed, backup, conflict);
        if mask == 4
            || (mask & 1 != 0 && perform(i, Withdraw).is_none())
            || (mask & 2 != 0 && perform(i, Restore).is_none())
        {
            error = Outcome::Preserve;
        }
    }
    error
}

pub fn slug_byte(byte: u8) -> u8 {
    match byte {
        b' ' => b'-',
        b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' => byte,
        _ => 0,
    }
}

pub fn application_id(explicit: &str, normalized_name: &str) -> String {
    if !explicit.trim().is_empty() {
        return explicit.trim().to_owned();
    }
    let slug: String = normalized_name
        .bytes()
        .map(slug_byte)
        .filter(|b| *b != 0)
        .map(char::from)
        .collect();
    if slug.is_empty() {
        "app".to_owned()
    } else {
        slug
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Effect::*;
    #[test]
    fn failed_install_restores_backups_in_reverse_order() {
        let mut effects = vec![];
        let result = publish(&["a", "b"], |i, op| {
            effects.push((i, op));
            match (i, op) {
                (1, Install) => None,
                (_, Probe) if effects.len() < 6 => Some(3),
                (1, Probe) => Some(1),
                (0, Probe) => Some(2),
                _ => Some(0),
            }
        });
        assert_eq!(result, Outcome::Failed);
        assert!(effects.ends_with(&[
            (1, Probe),
            (1, Restore),
            (0, Probe),
            (0, Withdraw),
            (0, Restore)
        ]));
    }
    #[test]
    fn never_remove_an_unowned_destination() {
        let result = publish(&["a"], |_, op| match op {
            Probe => Some(3),
            Backup => Some(0),
            Install => None,
            _ => panic!("foreign destination"),
        });
        assert_eq!(result, Outcome::Preserve);
    }
}
