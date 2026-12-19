//! SQLite transaction protocol. A failed BEGIN belongs to no transaction.
//! An unsuccessful COMMIT may still hold the write lock.
#[repr(u32)]
#[derive(Debug, Eq, PartialEq, Copy, Clone)]
pub enum Step {
    Begin,
    Apply,
    Commit,
    Rollback,
    Done,
    Failed,
}
impl Step {
    pub fn next(self, success: bool) -> Self {
        use Step::*;
        match (self, success) {
            (Begin, true) => Apply,
            (Apply, true) => Commit,
            (Commit, true) => Done,
            (Apply | Commit, false) => Rollback,
            _ => Failed,
        }
    }
}

pub fn transact(mut run: impl FnMut(Step) -> bool) -> bool {
    let mut step = Step::Begin;
    loop {
        match step {
            Step::Done => return true,
            Step::Failed => return false,
            _ => step = step.next(run(step)),
        }
    }
}

pub fn fits(used: u64, bytes: u64) -> bool {
    bytes > 0 && used.checked_add(bytes).is_some_and(|v| v <= 1 << 31)
}

pub const PAGE: u64 = 100;
pub fn more(count: u64) -> bool {
    count > PAGE
}

pub fn available(head: u64, position: u64) -> u64 {
    head.saturating_sub(position)
}

pub fn watch(following: bool, foreground: bool, recent: bool) -> bool {
    following && (!foreground || recent)
}

#[derive(Debug, Eq, PartialEq)]
pub struct Window {
    pub first: u64,
    pub cursor: u64,
    pub count: u64,
}

impl Window {
    /// Both views are returned oldest-first. Offset counts backward from the
    /// current head for history, and is the last delivered cursor for events.
    pub fn events(head: u64, position: u64, history: bool) -> Option<Self> {
        if head > i64::MAX as u64 || (!history && position > head) {
            return None;
        }
        let remaining = available(head, position);
        let count = PAGE.min(remaining);
        let cursor = if history { remaining } else { position + count };
        let first = if count > 0 { cursor - count + 1 } else { 0 };
        Some(Self {
            first,
            cursor,
            count,
        })
    }
}

/// Result codes are shared by the interactive and headless update ports.
/// A missing daemon is idle only when the on-disk checks are conclusive.
pub fn update_gate(known: bool, jobs: bool, sessions: bool, guests: bool, probe: u32) -> u32 {
    if !known {
        4
    } else if jobs {
        1
    } else if sessions || probe == 1 {
        2
    } else if guests {
        3
    } else if probe != 0 {
        5
    } else {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::{transact, Step::*, Window};

    #[test]
    fn window_cursors_are_gapless_and_never_advance_past_the_head() {
        for head in [0, 1, 99, 100, 101, 225, i64::MAX as u64] {
            for position in [0, 1, 100, 200, head, head + 1] {
                let page = Window::events(head, position, true).unwrap();
                assert_eq!(page.cursor, head.saturating_sub(position));
                assert!(page.count <= 100);
                if page.count > 0 {
                    assert_eq!(page.first + page.count - 1, page.cursor);
                }
                let stream = Window::events(head, position, false);
                if position > head {
                    assert_eq!(stream, None);
                } else {
                    let stream = stream.unwrap();
                    assert_eq!(stream.cursor, (position + 100).min(head));
                    assert_eq!(stream.count, page.count);
                    if stream.count > 0 {
                        assert_eq!(stream.first, position + 1);
                    }
                }
            }
        }
    }

    #[test]
    fn abort_only_owned_transactions_and_never_replay_body() {
        for (failure, expected) in [
            (Begin, vec![Begin]),
            (Apply, vec![Begin, Apply, Rollback]),
            (Commit, vec![Begin, Apply, Commit, Rollback]),
            (Failed, vec![Begin, Apply, Commit]),
        ] {
            let mut seen = vec![];
            let ok = transact(|s| {
                seen.push(s);
                s != failure && s != Rollback
            });
            assert_eq!(seen, expected);
            assert_eq!(ok, failure == Failed);
        }
    }
}
