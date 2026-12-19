//! Pure review session reducer. Hosts retain opaque identifiers and pixels.
//! Recompute after every suspension so newly revoked or held frames win.
#[derive(Debug, Default, Copy, Clone)]
pub struct Session {
    pub revoked: bool,
    pub opening: bool,
    pub online: bool,
    pub connected_build: bool,
    pub busy: bool,
    pub draft: bool,
    pub has_frame: bool,
    pub newer: bool,
    pub held: bool,
    pub earlier: bool,
}

#[derive(Debug, Default, Copy, Clone)]
pub struct Input {
    pub cancelled: bool,
    pub selected: bool,
    pub moved: bool,
    pub expired: bool,
    pub note: bool,
    pub same_mark: bool,
    pub denied: bool,
    pub ok: bool,
    pub gap: bool,
}

#[derive(Debug, Copy, Clone, Default)]
pub struct Plan {
    pub preview: bool,
    pub enable: bool,
    pub leave: bool,
    pub select: bool,
    pub pin: bool,
    pub save: bool,
    pub reuse: bool,
    pub change_access: bool,
    pub keep_hold: bool,
    pub use_held: bool,
    pub earlier: bool,
    pub install: bool,
    pub reload: bool,
    pub accept_page: bool,
    pub remove: bool,
    pub accept: bool,
    pub opened: bool,
}

impl Session {
    pub fn plan(self, input: Input) -> Plan {
        let preview = !self.revoked && !self.opening && !self.online;
        let leave = !self.busy && !self.draft;
        let select = leave && !self.revoked;
        let pin = !self.revoked && self.online && self.has_frame && !self.busy;
        let save = pin && input.note;
        let remove = !self.revoked && input.denied;
        let accept = !self.revoked && !input.denied && input.ok;
        Plan {
            preview,
            enable: preview && self.connected_build,
            leave,
            select,
            pin,
            save,
            reuse: save && input.same_mark,
            change_access: select && self.online,
            keep_hold: !self.revoked && self.newer,
            use_held: !self.revoked && self.held,
            earlier: !self.revoked && self.earlier && self.online,
            install: !self.revoked && !input.cancelled && !self.draft && input.selected,
            reload: !self.revoked && (input.moved || input.expired),
            accept_page: accept && !input.moved,
            remove,
            accept,
            opened: self.opening && (accept || (!self.revoked && input.gap && !input.denied)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn guards_at_suspension_boundaries() {
        let mut s = Session {
            online: true,
            has_frame: true,
            ..Default::default()
        };
        let mut i = Input {
            ok: true,
            selected: true,
            note: true,
            same_mark: true,
            ..Default::default()
        };
        assert!(s.plan(i).reuse && s.plan(i).install && s.plan(i).accept_page);
        s.draft = true;
        assert!(!s.plan(i).install && !s.plan(i).change_access && s.plan(i).save);
        i.moved = true;
        assert!(s.plan(i).reload && !s.plan(i).accept_page);
        s.revoked = true;
        s.draft = false;
        let p = s.plan(i);
        assert!(!p.reload && !p.install && !p.reuse && !p.accept && !p.enable);
    }
}

/// Pick the next asynchronous effect from facts at the last suspension.
pub fn refresh(revoked: bool, pending: bool, opening: bool, online: bool, cursor: bool) -> u8 {
    if revoked || pending {
        0
    } else if opening {
        1
    } else if !online {
        2
    } else if cursor {
        3
    } else {
        4
    }
}
pub fn amend(op: u8, permitted: bool) -> u8 {
    match (op, permitted) {
        (9, true) => 1,
        (11, true) => 2,
        (12, true) => 3,
        _ => 0,
    }
}
pub fn advance(current: bool, matching: bool, accepted: bool, cancelled: bool) -> bool {
    current && matching && accepted && !cancelled
}
pub fn preview(known: bool, same: bool, fresh: bool) -> bool {
    !known || !same || !fresh
}
#[test]
fn revoked_and_stale_sessions_do_not_read() {
    assert_eq!(refresh(true, false, false, false, false), 0);
    assert_eq!(refresh(false, true, false, true, true), 0);
    assert!(!advance(true, false, true, false));
    assert!(!advance(true, true, true, true));
    assert!(preview(false, true, true));
}
